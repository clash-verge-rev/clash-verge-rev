import XCTest
@testable import ClashVergeCore

final class ServicesMiscTests: XCTestCase {
    private let fileManager = FileManager.default

    private func makeTemporaryDirectory(_ label: String) throws -> URL {
        let url = fileManager.temporaryDirectory.appendingPathComponent("clash-verge-\(label)-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - LaunchAtLogin

    func testLaunchAgentPlistIsValidPropertyList() throws {
        let plist = LaunchAgentPlist.make(
            bundleID: "io.github.clash-verge-rev.clash-verge-rev",
            executablePath: "/Applications/Clash Verge.app/Contents/MacOS/ClashVerge",
            labelSuffix: "login"
        )
        let data = Data(plist.utf8)
        let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let dictionary = try XCTUnwrap(object as? [String: Any])
        XCTAssertEqual(dictionary["Label"] as? String, "io.github.clash-verge-rev.clash-verge-rev.login")
        XCTAssertEqual(dictionary["ProgramArguments"] as? [String], ["/Applications/Clash Verge.app/Contents/MacOS/ClashVerge"])
        XCTAssertEqual(dictionary["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(dictionary["KeepAlive"] as? Bool, nil)
    }

    func testLaunchAgentPlistEscapesXML() throws {
        let path = "/Users/a&b/<App> \"Quoted\"/Contents/MacOS/Clash"
        let plist = LaunchAgentPlist.make(bundleID: "io.example.test", executablePath: path)
        let object = try PropertyListSerialization.propertyList(from: Data(plist.utf8), options: [], format: nil)
        let dictionary = try XCTUnwrap(object as? [String: Any])
        XCTAssertEqual(dictionary["Label"] as? String, "io.example.test")
        XCTAssertEqual(dictionary["ProgramArguments"] as? [String], [path])
        XCTAssertEqual(dictionary["RunAtLoad"] as? Bool, true)
        XCTAssertFalse(plist.contains("<App>"))
        XCTAssertTrue(plist.contains("&amp;"))
    }

    func testLaunchAtLoginServiceManagesPlistInInjectedHome() throws {
        let home = try makeTemporaryDirectory("launch-home")
        defer { try? fileManager.removeItem(at: home) }

        let service = LaunchAtLoginService(
            homeDirectory: home,
            useServiceManagement: false,
            bundleID: "io.example.launch-test",
            executablePath: "/tmp/Example App"
        )
        let expectedURL = home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("io.example.launch-test.plist")
        XCTAssertEqual(service.launchAgentURL.standardizedFileURL, expectedURL.standardizedFileURL)
        XCTAssertFalse(service.isEnabled)
        XCTAssertFalse(fileManager.fileExists(atPath: expectedURL.path))

        try service.setEnabled(true)
        XCTAssertTrue(service.isEnabled)
        XCTAssertTrue(fileManager.fileExists(atPath: expectedURL.path))

        let data = try Data(contentsOf: expectedURL)
        let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let dictionary = try XCTUnwrap(object as? [String: Any])
        XCTAssertEqual(dictionary["Label"] as? String, "io.example.launch-test")
        XCTAssertEqual(dictionary["ProgramArguments"] as? [String], ["/tmp/Example App"])
        XCTAssertEqual(dictionary["RunAtLoad"] as? Bool, true)

        // Only the injected temp directory was touched.
        XCTAssertFalse(fileManager.fileExists(atPath: fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/io.example.launch-test.plist").path))

        try service.setEnabled(false)
        XCTAssertFalse(service.isEnabled)
        XCTAssertFalse(fileManager.fileExists(atPath: expectedURL.path))

        // Disabling again is idempotent.
        try service.setEnabled(false)
        XCTAssertFalse(service.isEnabled)
    }

    // MARK: - NetworkInfo

    func testSystemInformationIsPopulated() {
        let info = NetworkInfoService.systemInformation()
        XCTAssertFalse(info.osVersion.isEmpty)
        XCTAssertTrue(info.osVersion.contains("."))
        XCTAssertFalse(info.hostname.isEmpty)
        XCTAssertFalse(info.architecture.isEmpty)
        XCTAssertFalse(info.appVersion.isEmpty)
    }

    func testInterfacesAreUniqueAndWellFormed() {
        let interfaces = NetworkInfoService.interfaces()
        let ids = interfaces.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        for interface in interfaces {
            XCTAssertEqual(interface.id, interface.name)
            XCTAssertFalse(interface.addresses.isEmpty, "Interface \(interface.name) has no addresses")
            XCTAssertNotEqual(interface.name, "lo0")
            XCTAssertEqual(Set(interface.addresses).count, interface.addresses.count)
        }
    }

    func testParsePublicIPPayloads() {
        let ipinfo = """
        {"ip":"203.0.113.9","city":"Tokyo","region":"Tokyo","country":"JP","loc":"35.68,139.76","org":"AS9009 Example ISP","timezone":"Asia/Tokyo"}
        """
        let info = NetworkInfoService.parsePublicIP(Data(ipinfo.utf8))
        XCTAssertEqual(info, PublicIPInfo(
            ip: "203.0.113.9",
            city: "Tokyo",
            region: "Tokyo",
            country: "JP",
            org: "AS9009 Example ISP",
            timezone: "Asia/Tokyo"
        ))

        let ipSB = """
        {"ip":"198.51.100.4","city":"Singapore","region":"Singapore","country":"SG","organization":"Example Cloud","timezone":"Asia/Singapore"}
        """
        let sbInfo = NetworkInfoService.parsePublicIP(Data(ipSB.utf8))
        XCTAssertEqual(sbInfo?.ip, "198.51.100.4")
        XCTAssertEqual(sbInfo?.org, "Example Cloud")
        XCTAssertEqual(sbInfo?.country, "SG")
        XCTAssertEqual(sbInfo?.city, "Singapore")

        XCTAssertNil(NetworkInfoService.parsePublicIP(Data("not json".utf8)))
        XCTAssertNil(NetworkInfoService.parsePublicIP(Data("{}".utf8)))
        XCTAssertNil(NetworkInfoService.parsePublicIP(Data(#"{"ip":""}"#.utf8)))
        XCTAssertNil(NetworkInfoService.parsePublicIP(Data(#"{"city":"Nowhere"}"#.utf8)))
    }

    // MARK: - UpdateService

    func testVersionComparison() {
        XCTAssertTrue(UpdateService.isVersion("2.6.1", newerThan: "2.6.0"))
        XCTAssertFalse(UpdateService.isVersion("2.6.0", newerThan: "2.6.1"))
        XCTAssertFalse(UpdateService.isVersion("2.6.1", newerThan: "2.6.1"))
        XCTAssertFalse(UpdateService.isVersion("2.6.1", newerThan: "2.6.2"))

        XCTAssertTrue(UpdateService.isVersion("v2.6.1", newerThan: "2.6.0"))
        XCTAssertFalse(UpdateService.isVersion("v2.6.1", newerThan: "v2.6.1"))

        XCTAssertTrue(UpdateService.isVersion("2.10.0", newerThan: "2.9.9"))
        XCTAssertFalse(UpdateService.isVersion("2.9.9", newerThan: "2.10.0"))

        XCTAssertTrue(UpdateService.isVersion("2.6.1", newerThan: "2.6.1-alpha"))
        XCTAssertFalse(UpdateService.isVersion("2.6.1-alpha", newerThan: "2.6.1"))
        XCTAssertTrue(UpdateService.isVersion("2.6.1-beta", newerThan: "2.6.1-alpha"))
        XCTAssertTrue(UpdateService.isVersion("2.6.1-beta.2", newerThan: "2.6.1-beta.1"))
        XCTAssertTrue(UpdateService.isVersion("2.6.1-alpha.10", newerThan: "2.6.1-alpha.2"))
        XCTAssertTrue(UpdateService.isVersion("2.6.1-alpha.1", newerThan: "2.6.1-alpha"))
        XCTAssertFalse(UpdateService.isVersion("2.6.1-alpha", newerThan: "2.6.1-alpha.1"))

        // Release > prerelease
        XCTAssertTrue(UpdateService.isVersion("2.6.1", newerThan: "2.6.1-rc.1"))
        // Numeric identifiers sort before alphanumeric identifiers
        XCTAssertTrue(UpdateService.isVersion("2.6.1-alpha.beta", newerThan: "2.6.1-alpha.1"))
        // Trailing zero components are equivalent
        XCTAssertFalse(UpdateService.isVersion("2.6", newerThan: "2.6.0"))
        XCTAssertTrue(UpdateService.isVersion("2.7", newerThan: "2.6.9"))
        // Build metadata ignored
        XCTAssertFalse(UpdateService.isVersion("2.6.1+build.5", newerThan: "2.6.1"))
        XCTAssertTrue(UpdateService.isVersion("2.6.2+build.5", newerThan: "2.6.1"))

        // Current native build version comparison: `-native` is a build label, not a prerelease.
        XCTAssertTrue(UpdateService.isVersion("2.6.2", newerThan: "2.6.1-native"))
        XCTAssertFalse(UpdateService.isVersion("2.6.0", newerThan: "2.6.1-native"))
        XCTAssertFalse(UpdateService.isVersion("2.6.1", newerThan: "2.6.1-native"))
        XCTAssertFalse(UpdateService.isVersion("2.6.1-native", newerThan: "2.6.1"))
        XCTAssertTrue(UpdateService.isVersion("2.6.1-native", newerThan: "2.6.1-alpha"))
    }

    func testParseReleaseJSON() throws {
        let json = """
        {
          "tag_name": "v2.7.0",
          "name": "Clash Verge v2.7.0",
          "body": "## Changes\\n- Something new",
          "html_url": "https://github.com/clash-verge-rev/clash-verge-rev/releases/tag/v2.7.0",
          "published_at": "2026-02-01T12:00:00Z",
          "draft": false,
          "prerelease": false,
          "assets": [
            {"name": "notes.txt", "browser_download_url": "https://example.com/notes.txt"},
            {"name": "Clash.Verge_2.7.0_x64.dmg", "browser_download_url": "https://example.com/x64.dmg"},
            {"name": "Clash.Verge_2.7.0_aarch64.dmg", "browser_download_url": "https://example.com/arm64.dmg"}
          ]
        }
        """
        let info = try XCTUnwrap(try UpdateService.parseRelease(Data(json.utf8)))
        XCTAssertEqual(info.version, "2.7.0")
        XCTAssertEqual(info.name, "Clash Verge v2.7.0")
        XCTAssertTrue(info.notes.contains("Something new"))
        XCTAssertEqual(info.htmlURL.absoluteString, "https://github.com/clash-verge-rev/clash-verge-rev/releases/tag/v2.7.0")
        XCTAssertNotNil(info.publishedAt)
        XCTAssertEqual(info.publishedAt?.timeIntervalSince1970, 1_769_947_200)
        XCTAssertEqual(info.downloadURL?.absoluteString, "https://example.com/arm64.dmg")
    }

    func testParseReleaseAssetFallbackAndErrors() throws {
        let zipOnly = """
        {
          "tag_name": "2.8.0",
          "name": "",
          "body": "",
          "html_url": "https://example.com/release",
          "assets": [
            {"name": "app.zip", "browser_download_url": "https://example.com/app.zip"}
          ]
        }
        """
        let zipInfo = try XCTUnwrap(try UpdateService.parseRelease(Data(zipOnly.utf8)))
        XCTAssertEqual(zipInfo.version, "2.8.0")
        XCTAssertEqual(zipInfo.name, "2.8.0")
        XCTAssertEqual(zipInfo.notes, "")
        XCTAssertNil(zipInfo.publishedAt)
        XCTAssertEqual(zipInfo.downloadURL?.absoluteString, "https://example.com/app.zip")

        let noAssets = """
        {"tag_name": "v2.9.0", "name": "No assets", "body": "x", "html_url": "https://example.com/r"}
        """
        let noAssetsInfo = try XCTUnwrap(try UpdateService.parseRelease(Data(noAssets.utf8)))
        XCTAssertNil(noAssetsInfo.downloadURL)

        let draft = """
        {"tag_name": "v3.0.0", "name": "Draft", "body": "", "html_url": "https://example.com/r", "draft": true}
        """
        XCTAssertNil(try UpdateService.parseRelease(Data(draft.utf8)))

        let prerelease = """
        {"tag_name": "v3.0.0-beta.1", "name": "Beta", "body": "", "html_url": "https://example.com/r", "prerelease": true}
        """
        XCTAssertNil(try UpdateService.parseRelease(Data(prerelease.utf8)))

        XCTAssertThrowsError(try UpdateService.parseRelease(Data("not json".utf8)))
        XCTAssertThrowsError(try UpdateService.parseRelease(Data(#"{"tag_name":"v1.0.0"}"#.utf8)))
    }

    // MARK: - Diagnostics

    func testRedactRemovesSecrets() {
        let input = """
        secret: abc123
        webdav_password: hunter2
          password = "letmein"
        normal line stays
        2026-01-01 [INFO] Authorization: Bearer sk-secret-token
        url https://dav.example.com/ https://user:pass@dav.example.com/path
        """
        let output = DiagnosticsService.redact(input)
        XCTAssertFalse(output.contains("abc123"))
        XCTAssertFalse(output.contains("hunter2"))
        XCTAssertFalse(output.contains("letmein"))
        XCTAssertFalse(output.contains("sk-secret-token"))
        XCTAssertFalse(output.contains("user:pass"))
        XCTAssertTrue(output.contains("normal line stays"))
        XCTAssertTrue(output.contains("[REDACTED]"))
        XCTAssertTrue(output.contains("://[REDACTED]@dav.example.com/path"))
    }

    func testMakeReportContainsKeyFieldsAndRedactsLogs() throws {
        let home = try makeTemporaryDirectory("diag-home")
        defer { try? fileManager.removeItem(at: home) }
        let paths = AppPaths(home: home, isDevelopment: true)
        try paths.ensureDirectories()

        try "secret: abc123\nwebdav_password: hunter2\nmode: rule\n".write(to: paths.configFile, atomically: true, encoding: .utf8)
        try "mixed-port: 7897\nsecret: topsecret\n".write(to: paths.clashFile, atomically: true, encoding: .utf8)
        try "current: null\n".write(to: paths.profilesFile, atomically: true, encoding: .utf8)
        try "profile-data\n".write(to: paths.profileFile(named: "work.yaml"), atomically: true, encoding: .utf8)

        var logLines: [String] = []
        for index in 1...100 {
            if index == 50 {
                logLines.append("2026-01-01 [INFO] secret: logsecret")
            } else if index == 60 {
                logLines.append("2026-01-01 [INFO] Authorization: Bearer sk-12345")
            } else {
                logLines.append(String(format: "2026-01-01 [INFO] line-%03d", index))
            }
        }
        logLines.append("last-log-line")
        try (logLines.joined(separator: "\n") + "\n").write(to: paths.latestLogFile, atomically: true, encoding: .utf8)

        let desktop = try makeTemporaryDirectory("diag-desktop")
        defer { try? fileManager.removeItem(at: desktop) }
        let service = DiagnosticsService(paths: paths, desktopDirectory: desktop)
        let report = service.makeReport(
            coreVersion: "1.19.1",
            corePath: "/opt/homebrew/bin/mihomo",
            coreState: "running",
            profileCount: 2,
            runningMode: "Rule"
        )

        XCTAssertTrue(report.contains("1.19.1"))
        XCTAssertTrue(report.contains("/opt/homebrew/bin/mihomo"))
        XCTAssertTrue(report.contains("Core State: running"))
        XCTAssertTrue(report.contains("Running Mode: Rule"))
        XCTAssertTrue(report.contains(home.path))
        XCTAssertTrue(report.contains("Profile Count: 2"))
        XCTAssertTrue(report.contains("verge.yaml"))
        XCTAssertTrue(report.contains("verge.yaml") && report.contains("config.yaml") && report.contains("profiles.yaml"))
        XCTAssertTrue(report.contains("profiles/work.yaml"))
        XCTAssertTrue(report.contains("last-log-line"))
        // 101 log lines total; the report keeps only the last 80 (lines 22...100 plus last-log-line).
        XCTAssertTrue(report.contains("line-022"))
        XCTAssertFalse(report.contains("line-021"))
        XCTAssertFalse(report.contains("line-001"))
        XCTAssertTrue(report.contains("[REDACTED]"))

        XCTAssertFalse(report.contains("abc123"))
        XCTAssertFalse(report.contains("hunter2"))
        XCTAssertFalse(report.contains("topsecret"))
        XCTAssertFalse(report.contains("logsecret"))
        XCTAssertFalse(report.contains("sk-12345"))

        // Export to injected directory
        let exported = try service.exportReport(report)
        defer { try? fileManager.removeItem(at: exported) }
        XCTAssertTrue(exported.path.hasPrefix(desktop.path))
        XCTAssertTrue(exported.lastPathComponent.hasPrefix("clash-verge-diagnostics-"))
        XCTAssertTrue(exported.lastPathComponent.hasSuffix(".txt"))
        XCTAssertEqual(try String(contentsOf: exported, encoding: .utf8), report)

        let secondExport = try service.exportReport(report)
        defer { try? fileManager.removeItem(at: secondExport) }
        XCTAssertNotEqual(exported, secondExport)
    }

    func testMakeReportWithoutLogsOrFiles() throws {
        let home = try makeTemporaryDirectory("diag-empty")
        defer { try? fileManager.removeItem(at: home) }
        let paths = AppPaths(home: home.appendingPathComponent("missing"), isDevelopment: true)
        let service = DiagnosticsService(paths: paths)
        let report = service.makeReport(coreVersion: nil, corePath: nil, coreState: "stopped", profileCount: 0, runningMode: "Rule")
        XCTAssertTrue(report.contains("Core Version: unknown"))
        XCTAssertTrue(report.contains("Core Path: not found"))
        XCTAssertTrue(report.contains("Core State: stopped"))
        XCTAssertTrue(report.contains("Profile Count: 0"))
        XCTAssertTrue(report.contains("no application log available") || report.contains("data directory not readable"))
    }

    func testExportReportFallsBackToTemporaryDirectory() throws {
        let bogusDesktop = try makeTemporaryDirectory("diag-file")
        defer { try? fileManager.removeItem(at: bogusDesktop) }
        // Make the "desktop" path a regular file so it cannot be used as a directory.
        let filePath = bogusDesktop.appendingPathComponent("not-a-directory")
        try Data("x".utf8).write(to: filePath)
        let paths = AppPaths(home: try makeTemporaryDirectory("diag-home2"), isDevelopment: true)
        defer { try? fileManager.removeItem(at: paths.home) }
        let service = DiagnosticsService(paths: paths, desktopDirectory: filePath)
        let exported = try service.exportReport("hello report")
        defer { try? fileManager.removeItem(at: exported) }
        XCTAssertTrue(exported.path.hasPrefix(fileManager.temporaryDirectory.path))
        XCTAssertEqual(try String(contentsOf: exported, encoding: .utf8), "hello report")
    }
}
