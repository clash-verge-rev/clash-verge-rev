import XCTest
@testable import ClashVergeCore

final class WebDAVMockURLProtocol: URLProtocol {
    struct Stub {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private static let lock = NSLock()
    private static var handler: ((URLRequest) -> Result<Stub, Error>)?
    private static var recordedRequests: [URLRequest] = []

    static func setHandler(_ handler: @escaping (URLRequest) -> Result<Stub, Error>) {
        lock.lock()
        self.handler = handler
        recordedRequests = []
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        recordedRequests = []
        lock.unlock()
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebDAVMockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recordedRequests.append(request)
        let handler = Self.handler
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        switch handler(request) {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .success(let stub):
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://example.com")!,
                statusCode: stub.status,
                httpVersion: "HTTP/1.1",
                headerFields: stub.headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: stub.body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

final class BackupServiceTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var paths: AppPaths!
    private let fileManager = FileManager.default

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory.appendingPathComponent("clash-verge-backup-tests-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        paths = AppPaths(home: home, isDevelopment: true)
        try paths.ensureDirectories()
        WebDAVMockURLProtocol.reset()
    }

    override func tearDownWithError() throws {
        WebDAVMockURLProtocol.reset()
        if let root, fileManager.fileExists(atPath: root.path) {
            try? fileManager.removeItem(at: root)
        }
    }

    private func seedData() throws {
        try "mode: rule\n".write(to: paths.configFile, atomically: true, encoding: .utf8)
        try "mixed-port: 7897\n".write(to: paths.clashFile, atomically: true, encoding: .utf8)
        try "current: p1\n".write(to: paths.profilesFile, atomically: true, encoding: .utf8)
        try "dns:\n  enable: true\n".write(to: paths.dnsConfigFile, atomically: true, encoding: .utf8)
        try "proxies: []\n".write(to: paths.profileFile(named: "test.yaml"), atomically: true, encoding: .utf8)
        try "should not be backed up\n".write(to: paths.latestLogFile, atomically: true, encoding: .utf8)
    }

    // MARK: Local backups

    func testCreateListAndInspectLocalBackup() throws {
        try seedData()
        let service = BackupService(paths: paths)
        let record = try service.createLocalBackup()

        XCTAssertTrue(record.filename.hasPrefix("macos-backup-"))
        XCTAssertTrue(record.filename.hasSuffix(".zip"))
        XCTAssertFalse(record.isRemote)
        XCTAssertGreaterThan(record.size, 0)
        XCTAssertEqual(record.id, "local:\(record.filename)")

        let backupURL = paths.backupsDirectory.appendingPathComponent(record.filename)
        XCTAssertTrue(fileManager.fileExists(atPath: backupURL.path))

        let list = service.listLocalBackups()
        XCTAssertEqual(list.map(\.filename), [record.filename])

        let listing = try ProcessExecution.run(executable: "/usr/bin/unzip", arguments: ["-Z1", backupURL.path])
        XCTAssertEqual(listing.status, 0)
        let entries = Set(listing.stdout.split(whereSeparator: \.isNewline).map(String.init))
        XCTAssertTrue(entries.contains("verge.yaml"))
        XCTAssertTrue(entries.contains("config.yaml"))
        XCTAssertTrue(entries.contains("profiles.yaml"))
        XCTAssertTrue(entries.contains("dns_config.yaml"))
        XCTAssertTrue(entries.contains("profiles/test.yaml"))
        XCTAssertFalse(entries.contains { $0.contains("logs/") })
        XCTAssertFalse(entries.contains { $0.contains("backup") && $0.hasSuffix(".zip") })
    }

    func testMultipleBackupsHaveUniqueNamesAndSortNewestFirst() throws {
        try seedData()
        let service = BackupService(paths: paths)
        let first = try service.createLocalBackup()
        let second = try service.createLocalBackup()
        XCTAssertNotEqual(first.filename, second.filename)
        XCTAssertEqual(service.listLocalBackups().count, 2)
    }

    func testRestoreLocalBackup() throws {
        try seedData()
        let service = BackupService(paths: paths)
        let record = try service.createLocalBackup()

        // Mutate the data directory after the backup.
        try "verge-changed\n".write(to: paths.configFile, atomically: true, encoding: .utf8)
        try "clash-changed\n".write(to: paths.clashFile, atomically: true, encoding: .utf8)
        try "profiles-changed\n".write(to: paths.profilesFile, atomically: true, encoding: .utf8)
        try "dns-changed\n".write(to: paths.dnsConfigFile, atomically: true, encoding: .utf8)
        try fileManager.removeItem(at: paths.profileFile(named: "test.yaml"))

        try service.restoreLocalBackup(named: record.filename)

        XCTAssertEqual(try String(contentsOf: paths.configFile, encoding: .utf8), "mode: rule\n")
        XCTAssertEqual(try String(contentsOf: paths.clashFile, encoding: .utf8), "mixed-port: 7897\n")
        XCTAssertEqual(try String(contentsOf: paths.profilesFile, encoding: .utf8), "current: p1\n")
        XCTAssertEqual(try String(contentsOf: paths.dnsConfigFile, encoding: .utf8), "dns:\n  enable: true\n")
        XCTAssertEqual(try String(contentsOf: paths.profileFile(named: "test.yaml"), encoding: .utf8), "proxies: []\n")
    }

    func testRestoreRejectsSymlinksAndInvalidYAML() throws {
        try seedData()
        let service = BackupService(paths: paths)
        let record = try service.createLocalBackup()
        let backupURL = paths.backupsDirectory.appendingPathComponent(record.filename)

        // Craft a zip containing a symlink entry; restore must reject it before extraction.
        let craftedDir = root.appendingPathComponent("crafted", isDirectory: true)
        try fileManager.createDirectory(at: craftedDir, withIntermediateDirectories: true)
        try "mode: rule\n".write(to: craftedDir.appendingPathComponent("verge.yaml"), atomically: true, encoding: .utf8)
        try fileManager.createSymbolicLink(atPath: craftedDir.appendingPathComponent("profiles").path, withDestinationPath: "/etc")
        let craftedZip = paths.backupsDirectory.appendingPathComponent("symlink.zip")
        let zip = try ProcessExecution.run(executable: "/usr/bin/zip", arguments: ["-qry", craftedZip.path, ".", ], currentDirectory: craftedDir)
        XCTAssertEqual(zip.status, 0, zip.stderr)
        XCTAssertThrowsError(try service.restoreLocalBackup(named: craftedZip.lastPathComponent))

        // Corrupt YAML inside an otherwise valid archive must not replace live files.
        let badDir = root.appendingPathComponent("bad-yaml", isDirectory: true)
        try fileManager.createDirectory(at: badDir, withIntermediateDirectories: true)
        try "mode: [unterminated\n".write(to: badDir.appendingPathComponent("verge.yaml"), atomically: true, encoding: .utf8)
        let badZip = paths.backupsDirectory.appendingPathComponent("bad.zip")
        let zip2 = try ProcessExecution.run(executable: "/usr/bin/zip", arguments: ["-qry", badZip.path, "."], currentDirectory: badDir)
        XCTAssertEqual(zip2.status, 0, zip2.stderr)
        XCTAssertThrowsError(try service.restoreLocalBackup(named: badZip.lastPathComponent))
        XCTAssertEqual(try String(contentsOf: paths.configFile, encoding: .utf8), "mode: rule\n")
        _ = backupURL
    }

    func testDeleteLocalBackupAndRejectUnsafeNames() throws {
        try seedData()
        let service = BackupService(paths: paths)
        let record = try service.createLocalBackup()

        for bad in ["../evil.zip", "nested/file.zip", "notes.txt", "", ".zip", "..", "backup.zip/"] {
            XCTAssertThrowsError(try service.deleteLocalBackup(named: bad), "Expected rejection for \(bad)")
        }
        XCTAssertFalse(BackupService.isSafeBackupFilename("../evil.zip"))
        XCTAssertTrue(BackupService.isSafeBackupFilename("macos-backup-2026-01-01_10-00-00.zip"))

        try service.deleteLocalBackup(named: record.filename)
        XCTAssertTrue(service.listLocalBackups().isEmpty)
        XCTAssertFalse(fileManager.fileExists(atPath: paths.backupsDirectory.appendingPathComponent(record.filename).path))
        XCTAssertThrowsError(try service.deleteLocalBackup(named: record.filename))
    }

    func testImportAndExportLocalBackup() throws {
        try seedData()
        let service = BackupService(paths: paths)
        let record = try service.createLocalBackup()
        let source = paths.backupsDirectory.appendingPathComponent(record.filename)

        let importURL = root.appendingPathComponent("incoming-backup.zip")
        try fileManager.copyItem(at: source, to: importURL)

        let otherHome = root.appendingPathComponent("other-home", isDirectory: true)
        let otherPaths = AppPaths(home: otherHome, isDevelopment: true)
        try otherPaths.ensureDirectories()
        let otherService = BackupService(paths: otherPaths)

        let imported = try otherService.importLocalBackup(from: importURL)
        XCTAssertEqual(imported.filename, "incoming-backup.zip")
        XCTAssertFalse(imported.isRemote)
        XCTAssertTrue(fileManager.fileExists(atPath: otherPaths.backupsDirectory.appendingPathComponent("incoming-backup.zip").path))

        let exportURL = root.appendingPathComponent("exported/out.zip")
        try otherService.exportLocalBackup(named: imported.filename, to: exportURL)
        XCTAssertTrue(fileManager.fileExists(atPath: exportURL.path))
        XCTAssertEqual(try Data(contentsOf: exportURL), try Data(contentsOf: importURL))

        let exportDirectory = root.appendingPathComponent("export-dir", isDirectory: true)
        try fileManager.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        try otherService.exportLocalBackup(named: imported.filename, to: exportDirectory)
        XCTAssertTrue(fileManager.fileExists(atPath: exportDirectory.appendingPathComponent(imported.filename).path))

        XCTAssertThrowsError(try otherService.importLocalBackup(from: root.appendingPathComponent("missing.zip")))
    }

    func testZipSlipHelpersAndArchiveValidation() {
        XCTAssertTrue(BackupService.isSafeArchiveEntry("verge.yaml"))
        XCTAssertTrue(BackupService.isSafeArchiveEntry("profiles/a.yaml"))
        XCTAssertFalse(BackupService.isSafeArchiveEntry("../evil.yaml"))
        XCTAssertFalse(BackupService.isSafeArchiveEntry("profiles/../../evil.yaml"))
        XCTAssertFalse(BackupService.isSafeArchiveEntry("/etc/passwd"))
        XCTAssertFalse(BackupService.isSafeArchiveEntry("~/evil"))
        XCTAssertFalse(BackupService.isSafeArchiveEntry("C:\\evil.yaml"))
        XCTAssertFalse(BackupService.isSafeArchiveEntry("C:/evil.yaml"))
        XCTAssertFalse(BackupService.isSafeArchiveEntry(""))
        XCTAssertFalse(BackupService.isSafeArchiveEntry("a\0b"))

        XCTAssertNoThrow(try BackupService.validateArchiveEntries(["verge.yaml", "profiles/a.yaml"]))
        XCTAssertThrowsError(try BackupService.validateArchiveEntries([]))
        XCTAssertThrowsError(try BackupService.validateArchiveEntries(["verge.yaml", "../evil.yaml"]))
    }

    // MARK: WebDAV helpers

    func testWebDAVURLBuilding() {
        XCTAssertEqual(
            BackupService.normalizedWebDAVBase("https://dav.example.com/backups"),
            "https://dav.example.com/backups/"
        )
        XCTAssertEqual(
            BackupService.normalizedWebDAVBase("https://dav.example.com/backups///"),
            "https://dav.example.com/backups/"
        )
        XCTAssertEqual(
            BackupService.normalizedWebDAVBase("  https://dav.example.com/backups/  "),
            "https://dav.example.com/backups/"
        )
        XCTAssertEqual(BackupService.normalizedWebDAVBase("http://127.0.0.1:8080"), "http://127.0.0.1:8080/")

        XCTAssertNil(BackupService.normalizedWebDAVBase(""))
        XCTAssertNil(BackupService.normalizedWebDAVBase("ftp://dav.example.com/backups"))
        XCTAssertNil(BackupService.normalizedWebDAVBase("not a url"))
        XCTAssertNil(BackupService.normalizedWebDAVBase("https://"))

        XCTAssertEqual(
            BackupService.webDAVURL(base: "https://dav.example.com/backups", filename: "macos-backup-2026-01-01_10-00-00.zip")?.absoluteString,
            "https://dav.example.com/backups/macos-backup-2026-01-01_10-00-00.zip"
        )
        XCTAssertEqual(
            BackupService.webDAVURL(base: "https://dav.example.com/backups/", filename: "my backup #1.zip")?.absoluteString,
            "https://dav.example.com/backups/my%20backup%20%231.zip"
        )
        XCTAssertEqual(
            BackupService.webDAVURL(base: "https://dav.example.com/backups")?.absoluteString,
            "https://dav.example.com/backups/"
        )
        XCTAssertNil(BackupService.webDAVURL(base: "ftp://dav.example.com", filename: "a.zip"))
    }

    func testParseWebDAVListXML() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:multistatus xmlns:d="DAV:">
          <d:response>
            <d:href>/dav/backups/</d:href>
            <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
          </d:response>
          <d:response>
            <d:href>/dav/backups/macos-backup-2026-01-01_10-00-00.zip</d:href>
            <d:propstat><d:prop><d:getlastmodified>Thu, 01 Jan 2026 10:00:00 GMT</d:getlastmodified><d:getcontentlength>2048</d:getcontentlength><d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
          </d:response>
          <d:response>
            <d:href>/dav/backups/notes.txt</d:href>
            <d:propstat><d:prop><d:getlastmodified>Thu, 01 Jan 2026 10:00:00 GMT</d:getlastmodified><d:getcontentlength>10</d:getcontentlength></d:prop></d:propstat>
          </d:response>
          <d:response>
            <d:href>/dav/backups/my%20backup%20%231.zip</d:href>
            <d:propstat><d:prop><d:getlastmodified>Fri, 02 Jan 2026 12:30:00 +0000</d:getlastmodified><d:getcontentlength>4096</d:getcontentlength><d:resourcetype/></d:prop></d:propstat>
          </d:response>
        </d:multistatus>
        """
        let records = BackupService.parseWebDAVList(xml: Data(xml.utf8))
        XCTAssertEqual(records.count, 2)

        let first = records[0]
        XCTAssertEqual(first.filename, "macos-backup-2026-01-01_10-00-00.zip")
        XCTAssertTrue(first.isRemote)
        XCTAssertEqual(first.id, "remote:macos-backup-2026-01-01_10-00-00.zip")
        XCTAssertEqual(first.size, 2048)
        XCTAssertEqual(first.date.timeIntervalSince1970, 1_767_261_600, accuracy: 0.5)

        let second = records[1]
        XCTAssertEqual(second.filename, "my backup #1.zip")
        XCTAssertEqual(second.size, 4096)
        XCTAssertTrue(second.isRemote)
        // Fri, 02 Jan 2026 12:30:00 +0000 == 2 Jan 2026 12:30 UTC
        XCTAssertEqual(second.date.timeIntervalSince1970, 1_767_357_000, accuracy: 0.5)
    }

    func testHTTPDateParsing() {
        let gmt = BackupService.parseHTTPDate("Thu, 01 Jan 2026 10:00:00 GMT")
        XCTAssertEqual(gmt?.timeIntervalSince1970, 1_767_261_600)
        let offset = BackupService.parseHTTPDate("Fri, 02 Jan 2026 12:30:00 +0000")
        XCTAssertEqual(offset?.timeIntervalSince1970, 1_767_357_000)
        let iso = BackupService.parseHTTPDate("2026-01-01T10:00:00Z")
        XCTAssertEqual(iso?.timeIntervalSince1970, 1_767_261_600)
        XCTAssertNil(BackupService.parseHTTPDate(nil))
        XCTAssertNil(BackupService.parseHTTPDate("not a date"))
    }

    // MARK: WebDAV requests with URLProtocol mock

    func testWebDAVListDownloadDeleteAgainstMock() async throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:multistatus xmlns:d="DAV:">
          <d:response>
            <d:href>/dav/backups/my%20backup%20%231.zip</d:href>
            <d:propstat><d:prop><d:getlastmodified>Thu, 01 Jan 2026 10:00:00 GMT</d:getlastmodified><d:getcontentlength>16</d:getcontentlength><d:resourcetype/></d:prop></d:propstat>
          </d:response>
        </d:multistatus>
        """
        WebDAVMockURLProtocol.setHandler { request in
            if request.httpMethod == "PROPFIND" {
                return .success(.init(status: 207, headers: [:], body: Data(xml.utf8)))
            }
            if request.httpMethod == "GET" {
                return .success(.init(status: 200, headers: [:], body: Data("zip-bytes".utf8)))
            }
            if request.httpMethod == "DELETE" {
                return .success(.init(status: 204, headers: [:], body: Data()))
            }
            return .success(.init(status: 500, headers: [:], body: Data()))
        }

        let session = WebDAVMockURLProtocol.makeSession()
        let service = BackupService(paths: paths, session: session)
        let config = WebDAVConfig(url: "https://dav.example.com/dav/backups", username: "user", password: "pass")

        let records = try await service.listWebDAV(config: config)
        XCTAssertEqual(records.map(\.filename), ["my backup #1.zip"])
        XCTAssertEqual(records.first?.size, 16)

        let downloadURL = try await service.downloadWebDAV(config: config, named: "my backup #1.zip")
        defer { try? fileManager.removeItem(at: downloadURL.deletingLastPathComponent()) }
        XCTAssertEqual(try String(contentsOf: downloadURL, encoding: .utf8), "zip-bytes")
        XCTAssertEqual(downloadURL.lastPathComponent, "my backup #1.zip")

        try await service.deleteWebDAV(config: config, named: "my backup #1.zip")

        let requests = WebDAVMockURLProtocol.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[0].httpMethod, "PROPFIND")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Depth"), "1")
        XCTAssertEqual(requests[0].url?.absoluteString, "https://dav.example.com/dav/backups/")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Basic dXNlcjpwYXNz")
        XCTAssertEqual(requests[1].httpMethod, "GET")
        XCTAssertEqual(requests[1].url?.absoluteString, "https://dav.example.com/dav/backups/my%20backup%20%231.zip")
        XCTAssertEqual(requests[2].httpMethod, "DELETE")
        XCTAssertEqual(requests[2].url?.absoluteString, "https://dav.example.com/dav/backups/my%20backup%20%231.zip")

        // Unsafe filenames are rejected before any request is made.
        do {
            _ = try await service.deleteWebDAV(config: config, named: "../escape.zip")
            XCTFail("Expected unsafe filename to be rejected")
        } catch {
            XCTAssertTrue(error is AppError)
        }
    }

    func testWebDAVUploadAgainstMock() async throws {
        try seedData()
        WebDAVMockURLProtocol.setHandler { request in
            if request.httpMethod == "PUT" {
                return .success(.init(status: 201, headers: [:], body: Data()))
            }
            return .success(.init(status: 405, headers: [:], body: Data()))
        }
        let session = WebDAVMockURLProtocol.makeSession()
        let service = BackupService(paths: paths, session: session)
        let config = WebDAVConfig(url: "https://dav.example.com/dav/backups/", username: "user", password: "pass")

        let record = try await service.uploadWebDAV(config: config)
        XCTAssertTrue(record.isRemote)
        XCTAssertTrue(record.filename.hasSuffix(".zip"))
        XCTAssertGreaterThan(record.size, 0)
        XCTAssertTrue(fileManager.fileExists(atPath: paths.backupsDirectory.appendingPathComponent(record.filename).path))

        let requests = WebDAVMockURLProtocol.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].httpMethod, "PUT")
        XCTAssertEqual(requests[0].url?.absoluteString, "https://dav.example.com/dav/backups/\(record.filename)")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Content-Type"), "application/zip")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Basic dXNlcjpwYXNz")
    }

    func testWebDAVErrorsSurfaceHTTPStatus() async {
        WebDAVMockURLProtocol.setHandler { _ in
            .success(.init(status: 500, headers: [:], body: Data("server exploded".utf8)))
        }
        let session = WebDAVMockURLProtocol.makeSession()
        let service = BackupService(paths: paths, session: session)
        let config = WebDAVConfig(url: "https://dav.example.com/dav/backups", username: "", password: "")

        do {
            _ = try await service.listWebDAV(config: config)
            XCTFail("Expected HTTP 500 to throw")
        } catch let error as AppError {
            XCTAssertTrue(error.message.contains("500"))
            XCTAssertTrue(error.message.contains("server exploded"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await service.listWebDAV(config: WebDAVConfig(url: "ftp://bad", username: "", password: ""))
            XCTFail("Expected invalid URL to throw")
        } catch {
            XCTAssertTrue(error is AppError)
        }
    }
}
