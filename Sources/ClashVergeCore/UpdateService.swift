import Foundation

public struct UpdateInfo: Equatable, Sendable {
    public let version: String
    public let name: String
    public let notes: String
    public let htmlURL: URL
    public let publishedAt: Date?
    public let downloadURL: URL?

    public init(
        version: String,
        name: String,
        notes: String,
        htmlURL: URL,
        publishedAt: Date? = nil,
        downloadURL: URL? = nil
    ) {
        self.version = version
        self.name = name
        self.notes = notes
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.downloadURL = downloadURL
    }
}

/// Checks GitHub Releases for a newer version of Clash Verge.
public final class UpdateService: @unchecked Sendable {
    public static let shared = UpdateService()

    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/clash-verge-rev/clash-verge-rev/releases/latest")!

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 30
            configuration.waitsForConnectivity = false
            configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            self.session = URLSession(configuration: configuration)
        }
    }

    public func checkForUpdate(currentVersion: String) async throws -> UpdateInfo? {
        var request = URLRequest(url: Self.latestReleaseURL, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ClashVerge/\(ClashDefaults.appVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AppError("Update check failed: \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw AppError("Update check failed: invalid server response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let suffix = body.isEmpty ? "" : ": \(String(body.prefix(200)))"
            throw AppError("Update check failed with HTTP \(http.statusCode)\(suffix)")
        }

        guard let info = try Self.parseRelease(data) else { return nil }
        return Self.isVersion(info.version, newerThan: currentVersion) ? info : nil
    }

    // MARK: Release parsing

    /// Parses a GitHub release payload. Returns `nil` for draft or prerelease entries.
    public static func parseRelease(_ data: Data) throws -> UpdateInfo? {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw AppError("Invalid release response: \(error.localizedDescription)")
        }
        guard let dictionary = object as? [String: Any] else {
            throw AppError("Invalid release response: expected a JSON object.")
        }
        if (dictionary["draft"] as? Bool) == true || (dictionary["prerelease"] as? Bool) == true {
            return nil
        }
        guard var tag = dictionary["tag_name"] as? String else {
            throw AppError("Release metadata is missing tag_name.")
        }
        tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if tag.hasPrefix("v") || tag.hasPrefix("V") {
            tag.removeFirst()
        }
        guard !tag.isEmpty else {
            throw AppError("Release tag is empty.")
        }

        let rawName = (dictionary["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = rawName.isEmpty ? tag : rawName
        let notes = dictionary["body"] as? String ?? ""

        guard let htmlString = dictionary["html_url"] as? String,
              let htmlURL = URL(string: htmlString),
              htmlURL.scheme != nil
        else {
            throw AppError("Release metadata is missing html_url.")
        }

        let publishedAt = parseDate(dictionary["published_at"] as? String)
            ?? parseDate(dictionary["created_at"] as? String)

        var downloadURL: URL?
        if let assets = dictionary["assets"] as? [[String: Any]] {
            let filters: [(String) -> Bool] = [
                { name in name.lowercased().hasSuffix(".dmg") && (name.lowercased().contains("arm64") || name.lowercased().contains("aarch64")) },
                { name in name.lowercased().hasSuffix(".dmg") },
                { name in name.lowercased().hasSuffix(".zip") && (name.lowercased().contains("arm64") || name.lowercased().contains("aarch64")) },
                { name in name.lowercased().hasSuffix(".zip") },
            ]
            outer: for matches in filters {
                for asset in assets {
                    let assetName = asset["name"] as? String ?? ""
                    guard matches(assetName),
                          let urlString = asset["browser_download_url"] as? String,
                          let url = URL(string: urlString)
                    else {
                        continue
                    }
                    downloadURL = url
                    break outer
                }
            }
        }

        return UpdateInfo(
            version: tag,
            name: name,
            notes: notes,
            htmlURL: htmlURL,
            publishedAt: publishedAt,
            downloadURL: downloadURL
        )
    }

    static func parseDate(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: value) { return date }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: value)
    }

    // MARK: Version comparison

    /// Returns true when `candidate` is a newer semantic version than `current`.
    /// Supports numeric components, optional `v` prefix, prerelease suffixes like `-alpha.1`, and ignores build metadata.
    public static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        compareVersions(candidate, current) == .orderedDescending
    }

    public static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = parseVersion(lhs)
        let b = parseVersion(rhs)
        let componentCount = max(a.core.count, b.core.count)
        for index in 0..<componentCount {
            let x = index < a.core.count ? a.core[index] : 0
            let y = index < b.core.count ? b.core[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }

        if a.prerelease.isEmpty && b.prerelease.isEmpty { return .orderedSame }
        if a.prerelease.isEmpty { return .orderedDescending }
        if b.prerelease.isEmpty { return .orderedAscending }

        let identifierCount = max(a.prerelease.count, b.prerelease.count)
        for index in 0..<identifierCount {
            if index >= a.prerelease.count { return .orderedAscending }
            if index >= b.prerelease.count { return .orderedDescending }
            let x = a.prerelease[index]
            let y = b.prerelease[index]
            switch (Int(x), Int(y)) {
            case let (xn?, yn?):
                if xn != yn { return xn < yn ? .orderedAscending : .orderedDescending }
            case (_?, nil):
                return .orderedAscending
            case (nil, _?):
                return .orderedDescending
            case (nil, nil):
                if x != y { return x < y ? .orderedAscending : .orderedDescending }
            }
        }
        return .orderedSame
    }

    private struct VersionParts {
        let core: [Int]
        let prerelease: [String]
    }

    private static func parseVersion(_ raw: String) -> VersionParts {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        if let plus = text.firstIndex(of: "+") {
            text = String(text[..<plus])
        }
        // The native rewrite appends `-native` to the upstream version it is based on; treat it
        // as a build label rather than a prerelease so upstream 2.6.1 is not "newer" than 2.6.1-native.
        if text.lowercased().hasSuffix("-native") {
            text = String(text.dropLast("-native".count))
        }
        var coreText = text
        var prereleaseText: String?
        if let dash = text.firstIndex(of: "-") {
            coreText = String(text[..<dash])
            prereleaseText = String(text[text.index(after: dash)...])
        }
        let core = coreText.split(separator: ".").map { component -> Int in
            let digits = component.prefix { $0.isNumber }
            return Int(digits) ?? 0
        }
        let prerelease = prereleaseText?
            .split(separator: ".")
            .map(String.init)
            .filter { !$0.isEmpty } ?? []
        return VersionParts(core: core, prerelease: prerelease)
    }
}
