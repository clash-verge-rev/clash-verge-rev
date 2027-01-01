import Foundation

public struct WebDAVConfig: Equatable, Sendable {
    public var url: String
    public var username: String
    public var password: String

    public init(url: String, username: String, password: String) {
        self.url = url
        self.username = username
        self.password = password
    }
}

public struct BackupRecord: Identifiable, Equatable, Sendable {
    public let filename: String
    public let date: Date
    public let size: Int64
    public let isRemote: Bool

    public var id: String { (isRemote ? "remote:" : "local:") + filename }

    public init(filename: String, date: Date, size: Int64, isRemote: Bool) {
        self.filename = filename
        self.date = date
        self.size = size
        self.isRemote = isRemote
    }
}

/// Creates, restores, and synchronises local zip backups of the Clash Verge data directory.
public final class BackupService: @unchecked Sendable {
    public static let shared = BackupService()

    /// The files at the root of the data directory that are included in a backup.
    public static let backupFileNames = ["verge.yaml", "config.yaml", "profiles.yaml", "dns_config.yaml"]
    public static let profilesDirectoryName = "profiles"
    static let maxArchiveEntries = 10_000
    static let maxArchiveUncompressedBytes = 512 * 1024 * 1024
    static let maxRestoredFileBytes = 64 * 1024 * 1024

    private let paths: AppPaths
    private let session: URLSession
    private let fileManager: FileManager

    public init(paths: AppPaths = .standard, session: URLSession? = nil) {
        self.paths = paths
        self.fileManager = .default
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 330
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
    }

    // MARK: Local backups

    public func createLocalBackup() throws -> BackupRecord {
        let fm = fileManager
        guard fm.fileExists(atPath: paths.home.path) else {
            throw AppError("Data directory does not exist at \(paths.home.path).")
        }
        do {
            try fm.createDirectory(at: paths.backupsDirectory, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.backupsDirectory.path)
        } catch {
            throw AppError("Unable to create backup directory: \(error.localizedDescription)")
        }

        let staging = try makeTemporaryDirectory(prefix: "clash-verge-backup-stage")
        defer { try? fm.removeItem(at: staging) }

        do {
            for name in Self.backupFileNames {
                let source = paths.home.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                if fm.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                    let destination = staging.appendingPathComponent(name)
                    if name == "verge.yaml", let text = try? String(contentsOf: source, encoding: .utf8) {
                        // Keep the live WebDAV endpoint out of archives; the password is in the Keychain anyway.
                        var value = (try? YAMLValue.parse(text)) ?? .object([:])
                        if var map = value.objectValue {
                            for key in ["webdav_url", "webdav_username", "webdav_password"] { map.removeValue(forKey: key) }
                            value = .object(map)
                        }
                        try value.serialize().write(to: destination, atomically: true, encoding: .utf8)
                    } else {
                        try fm.copyItem(at: source, to: destination)
                    }
                }
            }
            if fm.fileExists(atPath: paths.profilesDirectory.path) {
                try fm.copyItem(
                    at: paths.profilesDirectory,
                    to: staging.appendingPathComponent(Self.profilesDirectoryName, isDirectory: true)
                )
            }
        } catch {
            throw AppError("Failed to stage backup files: \(error.localizedDescription)")
        }

        let filename = uniqueLocalFilename()
        let destination = paths.backupsDirectory.appendingPathComponent(filename)
        let temporaryZip = paths.backupsDirectory.appendingPathComponent(".tmp-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: temporaryZip) }

        let result: CommandResult
        do {
            result = try ProcessExecution.run(
                executable: "/usr/bin/ditto",
                arguments: ["-c", "-k", "--norsrc", "--noqtn", staging.path, temporaryZip.path]
            )
        } catch {
            throw AppError("Failed to create backup archive: \(error.localizedDescription)")
        }
        guard result.status == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppError("Failed to create backup archive\(detail.isEmpty ? "" : ": \(detail)")")
        }

        do {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: temporaryZip, to: destination)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        } catch {
            throw AppError("Failed to save backup archive: \(error.localizedDescription)")
        }

        return Self.makeLocalRecord(url: destination, fileManager: fm)
            ?? BackupRecord(filename: filename, date: Date(), size: 0, isRemote: false)
    }

    public func listLocalBackups() -> [BackupRecord] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: paths.backupsDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let records = urls.compactMap { url -> BackupRecord? in
            guard url.pathExtension.lowercased() == "zip" else { return nil }
            return Self.makeLocalRecord(url: url, fileManager: fileManager)
        }
        return records.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.filename > rhs.filename
        }
    }

    public func deleteLocalBackup(named: String) throws {
        let url = try localBackupURL(named: named)
        guard fileManager.fileExists(atPath: url.path) else {
            throw AppError("Backup not found: \(named)")
        }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            throw AppError("Failed to delete backup: \(error.localizedDescription)")
        }
    }

    public func restoreLocalBackup(named: String) throws {
        let url = try localBackupURL(named: named)
        guard fileManager.fileExists(atPath: url.path) else {
            throw AppError("Backup not found: \(named)")
        }
        try restoreArchive(at: url)
    }

    public func importLocalBackup(from url: URL) throws -> BackupRecord {
        let name = url.lastPathComponent
        guard Self.isSafeBackupFilename(name) else {
            throw AppError("Invalid backup filename: \(name)")
        }
        guard fileManager.fileExists(atPath: url.path) else {
            throw AppError("Backup file not found at \(url.path).")
        }
        let source = url.standardizedFileURL
        let destination = paths.backupsDirectory.appendingPathComponent(name).standardizedFileURL

        if source == destination {
            return Self.makeLocalRecord(url: destination, fileManager: fileManager)
                ?? BackupRecord(filename: name, date: Date(), size: 0, isRemote: false)
        }

        do {
            try fileManager.createDirectory(at: paths.backupsDirectory, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: source, to: destination)
        } catch {
            throw AppError("Failed to import backup: \(error.localizedDescription)")
        }
        return Self.makeLocalRecord(url: destination, fileManager: fileManager)
            ?? BackupRecord(filename: name, date: Date(), size: 0, isRemote: false)
    }

    public func exportLocalBackup(named: String, to url: URL) throws {
        let source = try localBackupURL(named: named)
        guard fileManager.fileExists(atPath: source.path) else {
            throw AppError("Backup not found: \(named)")
        }

        var destination = url
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory), isDirectory.boolValue {
            destination = destination.appendingPathComponent(named)
        }
        guard destination.standardizedFileURL != source.standardizedFileURL else { return }

        do {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: source, to: destination)
        } catch {
            throw AppError("Failed to export backup: \(error.localizedDescription)")
        }
    }

    // MARK: WebDAV

    public func listWebDAV(config: WebDAVConfig) async throws -> [BackupRecord] {
        guard let url = Self.webDAVURL(base: config.url) else {
            throw AppError("Invalid or insecure WebDAV URL.")
        }
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:getlastmodified/><d:getcontentlength/><d:resourcetype/></d:prop></d:propfind>
        """
        let request = makeRequest(
            url: url,
            method: "PROPFIND",
            config: config,
            timeout: 30,
            body: body.data(using: .utf8),
            headers: ["Depth": "1", "Content-Type": "application/xml; charset=utf-8"]
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppError("WebDAV list failed: invalid server response.")
        }
        guard http.statusCode == 200 || http.statusCode == 207 else {
            throw httpFailure("list", status: http.statusCode, data: data)
        }
        let records = Self.parseWebDAVList(xml: data)
        return records.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.filename > rhs.filename
        }
    }

    public func uploadWebDAV(config: WebDAVConfig) async throws -> BackupRecord {
        guard Self.normalizedWebDAVBase(config.url) != nil else {
            throw AppError("Invalid or insecure WebDAV URL.")
        }
        let record = try createLocalBackup()
        guard let url = Self.webDAVURL(base: config.url, filename: record.filename) else {
            throw AppError("Invalid or insecure WebDAV URL.")
        }
        let localURL = paths.backupsDirectory.appendingPathComponent(record.filename)
        let payload: Data
        do {
            payload = try Data(contentsOf: localURL)
        } catch {
            throw AppError("Failed to read local backup: \(error.localizedDescription)")
        }

        let request = makeRequest(
            url: url,
            method: "PUT",
            config: config,
            timeout: 300,
            body: payload,
            headers: ["Content-Type": "application/zip"]
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppError("WebDAV upload failed: invalid server response.")
        }
        guard [200, 201, 204].contains(http.statusCode) else {
            throw httpFailure("upload", status: http.statusCode, data: data)
        }
        return BackupRecord(filename: record.filename, date: record.date, size: record.size, isRemote: true)
    }

    public func downloadWebDAV(config: WebDAVConfig, named: String) async throws -> URL {
        guard Self.isSafeBackupFilename(named) else {
            throw AppError("Invalid backup filename: \(named)")
        }
        guard let url = Self.webDAVURL(base: config.url, filename: named) else {
            throw AppError("Invalid or insecure WebDAV URL.")
        }
        let request = makeRequest(url: url, method: "GET", config: config, timeout: 300)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppError("WebDAV download failed: invalid server response.")
        }
        guard http.statusCode == 200 else {
            throw httpFailure("download", status: http.statusCode, data: data)
        }

        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("clash-verge-webdav-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent(named)
            try data.write(to: destination, options: .atomic)
            return destination
        } catch {
            throw AppError("Failed to save downloaded backup: \(error.localizedDescription)")
        }
    }

    public func deleteWebDAV(config: WebDAVConfig, named: String) async throws {
        guard Self.isSafeBackupFilename(named) else {
            throw AppError("Invalid backup filename: \(named)")
        }
        guard let url = Self.webDAVURL(base: config.url, filename: named) else {
            throw AppError("Invalid or insecure WebDAV URL.")
        }
        let request = makeRequest(url: url, method: "DELETE", config: config, timeout: 30)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppError("WebDAV delete failed: invalid server response.")
        }
        guard http.statusCode == 200 || http.statusCode == 204 else {
            throw httpFailure("delete", status: http.statusCode, data: data)
        }
    }

    // MARK: WebDAV helpers

    private func makeRequest(
        url: URL,
        method: String,
        config: WebDAVConfig,
        timeout: TimeInterval,
        body: Data? = nil,
        headers: [String: String] = [:]
    ) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue("ClashVerge/\(ClashDefaults.appVersion) (macOS WebDAV-Client)", forHTTPHeaderField: "User-Agent")
        if !config.username.isEmpty || !config.password.isEmpty {
            let token = Data("\(config.username):\(config.password)".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func httpFailure(_ operation: String, status: Int, data: Data) -> AppError {
        let body = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if body.isEmpty {
            return AppError("WebDAV \(operation) failed with HTTP \(status).")
        }
        return AppError("WebDAV \(operation) failed with HTTP \(status): \(String(body.prefix(200)))")
    }

    /// Normalises a WebDAV base URL so it always has a scheme, host, and trailing slash.
    public static func normalizedWebDAVBase(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil
        else {
            return nil
        }
        // Basic auth over cleartext is only acceptable on the local machine.
        if scheme == "http" && !isLoopbackHost(host) { return nil }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path + "/"
        return components.string
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        let lower = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if lower == "localhost" || lower == "::1" { return true }
        let parts = lower.split(separator: ".")
        return parts.count == 4 && parts.first == "127" && parts.allSatisfy { Int($0).map { $0 >= 0 && $0 <= 255 } ?? false }
    }

    private static let unreservedCharacters: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    /// Builds a URL for the WebDAV directory or a specific file inside it.
    public static func webDAVURL(base: String, filename: String? = nil) -> URL? {
        guard let normalized = normalizedWebDAVBase(base),
              var components = URLComponents(string: normalized) else { return nil }
        guard let filename, !filename.isEmpty else {
            return components.url
        }
        let encoded = filename.addingPercentEncoding(withAllowedCharacters: unreservedCharacters) ?? filename
        let basePath = components.percentEncodedPath.hasSuffix("/") ? components.percentEncodedPath : components.percentEncodedPath + "/"
        components.percentEncodedPath = basePath + encoded
        return components.url
    }

    public static func isSafeBackupFilename(_ name: String) -> Bool {
        guard !name.isEmpty, name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        guard !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { return false }
        guard name != ".", name != ".." else { return false }
        guard name.lowercased().hasSuffix(".zip"), name.count > 4 else { return false }
        return true
    }

    /// Returns false for archive paths that could escape the extraction directory (zip-slip).
    public static func isSafeArchiveEntry(_ rawPath: String) -> Bool {
        guard !rawPath.isEmpty, !rawPath.contains("\0") else { return false }
        let path = rawPath.replacingOccurrences(of: "\\", with: "/")
        if path.hasPrefix("/") { return false }
        if path.hasPrefix("~") { return false }
        if path.count >= 2 {
            let first = path[path.startIndex]
            let second = path[path.index(after: path.startIndex)]
            if first.isLetter && second == ":" { return false }
        }
        // Reject control characters (including newlines) so entry names cannot confuse
        // the archive listings used for pre-extraction validation.
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        if components.contains("..") { return false }
        return true
    }

    static func validateArchiveEntries(_ entries: [String]) throws {
        guard !entries.isEmpty else {
            throw AppError("Backup archive is empty.")
        }
        for entry in entries {
            guard isSafeArchiveEntry(entry) else {
                throw AppError("Backup archive contains an unsafe path: \(entry)")
            }
        }
    }

    public static func parseHTTPDate(_ value: String?) -> Date? {
        guard var raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasSuffix(" +0000") {
            raw = String(raw.dropLast(6)) + " GMT"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
        ]
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) { return date }
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: raw) { return date }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: raw)
    }

    /// Parses a WebDAV PROPFIND multistatus XML document into backup records for `.zip` files.
    public static func parseWebDAVList(xml: Data) -> [BackupRecord] {
        let parser = XMLParser(data: xml)
        let delegate = WebDAVListParserDelegate()
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        _ = parser.parse()

        var records: [BackupRecord] = []
        for entry in delegate.entries {
            guard let href = entry.href, !href.isEmpty else { continue }
            let path = href.components(separatedBy: "?").first ?? href
            if path.hasSuffix("/") || entry.isCollection { continue }
            let decoded = path.removingPercentEncoding ?? path
            let filename = (decoded as NSString).lastPathComponent
            guard isSafeBackupFilename(filename) else { continue }

            let date = parseHTTPDate(entry.lastModified) ?? Date(timeIntervalSince1970: 0)
            let sizeText = entry.contentLength?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let size = Int64(sizeText) ?? 0
            records.append(BackupRecord(filename: filename, date: date, size: size, isRemote: true))
        }
        return records
    }

    // MARK: Local helpers

    private func localBackupURL(named: String) throws -> URL {
        guard Self.isSafeBackupFilename(named) else {
            throw AppError("Invalid backup filename: \(named)")
        }
        return paths.backupsDirectory.appendingPathComponent(named)
    }

    private func uniqueLocalFilename() -> String {
        let stamp = Self.timestampString(Date())
        var candidate = "macos-backup-\(stamp).zip"
        var index = 2
        while fileManager.fileExists(atPath: paths.backupsDirectory.appendingPathComponent(candidate).path) {
            candidate = "macos-backup-\(stamp)-\(index).zip"
            index += 1
        }
        return candidate
    }

    private static func timestampString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: date)
    }

    private static func makeLocalRecord(url: URL, fileManager: FileManager) -> BackupRecord? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let date = (attributes[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        return BackupRecord(filename: url.lastPathComponent, date: date, size: size, isRemote: false)
    }

    private func makeTemporaryDirectory(prefix: String) throws -> URL {
        let url = fileManager.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw AppError("Unable to create temporary directory: \(error.localizedDescription)")
        }
        return url
    }

    private func readRestrictedFile(at url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values.fileSize, size > Self.maxRestoredFileBytes {
            throw AppError("Backup archive contains a file that is too large to restore.")
        }
        return try Data(contentsOf: url)
    }

    /// Rejects symlinks, special files, oversized archives, non-Unix archives, and zip
    /// bombs before extraction. Every entry name must be accounted for exactly once.
    private func validateArchiveMetadata(at zipURL: URL, expectedEntries: [String]) throws {
        let result: CommandResult
        do {
            result = try ProcessExecution.run(executable: "/usr/bin/unzip", arguments: ["-Z", "-l", zipURL.path])
        } catch {
            throw AppError("Failed to inspect backup archive: \(error.localizedDescription)")
        }
        guard result.status == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppError("Invalid backup archive\(detail.isEmpty ? "" : ": \(detail)")")
        }
        let pattern = #"^([-dlbcps?][rwxStTs-]{9})\s+\S+\s+(\S+)\s+(\d+)\s+\S+\s+\d+\s+\S+\s+\S+\s+\S+\s+(.*)$"#
        let regex = try NSRegularExpression(pattern: pattern)
        let summaryRegex = try NSRegularExpression(pattern: #"^\d+ files?,.*$"#)
        var entryCount = 0
        var totalUncompressed = 0
        var parsedNames = Set<String>()
        for rawLine in result.stdout.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.isEmpty { continue }
            if line.hasPrefix("Archive:") || line.hasPrefix("Zip file size:") || line.hasPrefix("There is no zipfile comment") {
                continue
            }
            let range = NSRange(location: 0, length: (line as NSString).length)
            if summaryRegex.firstMatch(in: line, range: range) != nil { continue }
            guard let match = regex.firstMatch(in: line, range: range),
                  let modeRange = Range(match.range(at: 1), in: line),
                  let originRange = Range(match.range(at: 2), in: line),
                  let sizeRange = Range(match.range(at: 3), in: line),
                  let nameRange = Range(match.range(at: 4), in: line) else {
                throw AppError("Backup archive contains an unsupported or malformed entry.")
            }
            let mode = String(line[modeRange])
            let origin = String(line[originRange]).lowercased()
            let name = String(line[nameRange])
            if origin != "unx" {
                throw AppError("Backup archive uses an unsupported non-Unix format.")
            }
            guard let kind = mode.first else {
                throw AppError("Backup archive contains an unreadable entry.")
            }
            if kind == "l" {
                throw AppError("Backup archive contains a symbolic link, which is not allowed.")
            }
            guard kind == "-" || kind == "d" else {
                throw AppError("Backup archive contains an unsupported file type.")
            }
            guard let size = Int(line[sizeRange]), size >= 0 else {
                throw AppError("Backup archive contains an unreadable entry.")
            }
            guard size <= Self.maxArchiveUncompressedBytes,
                  totalUncompressed <= Self.maxArchiveUncompressedBytes - size else {
                throw AppError("Backup archive is too large to restore safely.")
            }
            guard parsedNames.insert(name).inserted else {
                throw AppError("Backup archive contains duplicate entry names.")
            }
            entryCount += 1
            totalUncompressed += size
            if entryCount > Self.maxArchiveEntries {
                throw AppError("Backup archive is too large to restore safely.")
            }
        }
        guard entryCount > 0 else {
            throw AppError("Backup archive is empty.")
        }
        guard entryCount == expectedEntries.count, parsedNames == Set(expectedEntries) else {
            throw AppError("Backup archive entries could not be verified.")
        }
    }

    private func restoreArchive(at zipURL: URL) throws {
        let listResult: CommandResult
        do {
            listResult = try ProcessExecution.run(executable: "/usr/bin/unzip", arguments: ["-Z1", zipURL.path])
        } catch {
            throw AppError("Failed to inspect backup archive: \(error.localizedDescription)")
        }
        guard listResult.status == 0 else {
            let detail = listResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppError("Invalid backup archive\(detail.isEmpty ? "" : ": \(detail)")")
        }

        let entries = listResult.stdout
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.isEmpty }
        try Self.validateArchiveEntries(entries)
        try validateArchiveMetadata(at: zipURL, expectedEntries: entries)

        let staging = try makeTemporaryDirectory(prefix: "clash-verge-backup-restore")
        defer { try? fileManager.removeItem(at: staging) }

        let extractResult: CommandResult
        do {
            extractResult = try ProcessExecution.run(
                executable: "/usr/bin/ditto",
                arguments: ["-x", "-k", zipURL.path, staging.path]
            )
        } catch {
            throw AppError("Failed to extract backup archive: \(error.localizedDescription)")
        }
        guard extractResult.status == 0 else {
            let detail = extractResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppError("Failed to extract backup archive\(detail.isEmpty ? "" : ": \(detail)")")
        }

        // Defence in depth: verify every extracted item stays inside the staging directory.
        let stagingPath = staging.standardizedFileURL.path
        guard let enumerator = fileManager.enumerator(
            at: staging,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey],
            options: []
        ) else {
            throw AppError("Unable to inspect the extracted backup archive.")
        }
        for case let item as URL in enumerator {
            let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            if values?.isSymbolicLink == true {
                throw AppError("Backup archive contains a symbolic link, which is not allowed.")
            }
            let path = item.standardizedFileURL.path
            guard path == stagingPath || path.hasPrefix(stagingPath + "/") else {
                throw AppError("Backup archive contains an unsafe path.")
            }
        }

        do {
            // Validate the YAML settings before replacing the live files.
            for name in Self.backupFileNames {
                let source = staging.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                    continue
                }
                let data = try readRestrictedFile(at: source)
                guard let text = String(data: data, encoding: .utf8) else {
                    throw AppError("Backup contains an unreadable \(name).")
                }
                do {
                    let parsed = try YAMLValue.parse(text)
                    guard parsed.isNull || parsed.objectValue != nil else {
                        throw AppError("Backup contains an invalid \(name).")
                    }
                } catch let error as AppError {
                    throw error
                } catch {
                    throw AppError("Backup contains an invalid \(name).")
                }
            }
            try fileManager.createDirectory(at: paths.home, withIntermediateDirectories: true)
            for name in Self.backupFileNames {
                let source = staging.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                    continue
                }
                let data = try readRestrictedFile(at: source)
                try data.write(to: paths.home.appendingPathComponent(name), options: .atomic)
            }

            let extractedProfiles = staging.appendingPathComponent(Self.profilesDirectoryName, isDirectory: true)
            var profilesIsDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: extractedProfiles.path, isDirectory: &profilesIsDirectory), profilesIsDirectory.boolValue {
                try fileManager.createDirectory(at: paths.profilesDirectory, withIntermediateDirectories: true)
                let items = try fileManager.contentsOfDirectory(
                    at: extractedProfiles,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: []
                )
                for item in items {
                    let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values?.isSymbolicLink != true, values?.isRegularFile == true else { continue }
                    let data = try readRestrictedFile(at: item)
                    try data.write(
                        to: paths.profilesDirectory.appendingPathComponent(item.lastPathComponent),
                        options: .atomic
                    )
                }
            }
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError("Failed to restore backup: \(error.localizedDescription)")
        }
    }
}

// MARK: - WebDAV XML parsing

private final class WebDAVListParserDelegate: NSObject, XMLParserDelegate {
    struct Entry {
        var href: String?
        var lastModified: String?
        var contentLength: String?
        var isCollection = false
    }

    var entries: [Entry] = []
    private var current: Entry?
    private var captureElement: String?
    private var buffer = ""

    private func localName(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init)?.lowercased() ?? name.lowercased()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = localName(elementName)
        if name == "response" {
            current = Entry()
            captureElement = nil
            buffer = ""
            return
        }
        guard current != nil else { return }
        switch name {
        case "collection":
            current?.isCollection = true
            captureElement = nil
        case "href", "getlastmodified", "getcontentlength":
            captureElement = name
            buffer = ""
        default:
            captureElement = nil
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard captureElement != nil else { return }
        buffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = localName(elementName)
        if name == "response" {
            if let current {
                entries.append(current)
            }
            current = nil
            captureElement = nil
            buffer = ""
            return
        }
        guard current != nil, let captureElement else { return }
        guard name == captureElement else { return }
        let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch captureElement {
        case "href":
            if current?.href == nil { current?.href = value }
        case "getlastmodified":
            if current?.lastModified == nil, !value.isEmpty { current?.lastModified = value }
        case "getcontentlength":
            if current?.contentLength == nil, !value.isEmpty { current?.contentLength = value }
        default:
            break
        }
        self.captureElement = nil
        buffer = ""
    }
}
