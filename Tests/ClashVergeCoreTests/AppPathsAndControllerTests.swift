import XCTest
import Foundation
@testable import ClashVergeCore

final class AppPathsAndControllerTests: XCTestCase {
    func testLocateCorePrefersUserChosenBinaryOverDownloadedBuilds() throws {
        guard ProcessInfo.processInfo.environment["CLASH_VERGE_CORE"] == nil else {
            throw XCTSkip("CLASH_VERGE_CORE is set in the test environment")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("app-paths-tests-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let paths = AppPaths(home: home, isDevelopment: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: paths.coreDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.downloadedCoresDirectory, withIntermediateDirectories: true)
        let chosen = paths.coreDirectory.appendingPathComponent("mihomo")
        let downloaded = paths.downloadedCoresDirectory.appendingPathComponent("verge-mihomo")
        for url in [chosen, downloaded] {
            try "#!/bin/sh\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let located = try XCTUnwrap(paths.locateCore(named: "verge-mihomo"))
        XCTAssertEqual(located.resolvingSymlinksInPath().path, chosen.resolvingSymlinksInPath().path)
    }

    func testControllerAddressParsingAndNormalisation() {
        let colonOnly = ClashConfig.parseControllerAddress(":9097")
        XCTAssertEqual(colonOnly?.host, "127.0.0.1")
        XCTAssertEqual(colonOnly?.port, 9097)

        let ipv6 = ClashConfig.parseControllerAddress("[::1]:9097")
        XCTAssertEqual(ipv6?.host, "::1")
        XCTAssertEqual(ipv6?.port, 9097)
        XCTAssertEqual(ClashConfig.normalizedControllerAddress(host: "::1", port: 9097), "[::1]:9097")

        let lan = ClashConfig.parseControllerAddress("0.0.0.0:9097")
        XCTAssertEqual(lan?.host, "0.0.0.0")
        XCTAssertEqual(lan?.port, 9097)

        for invalid in ["", "9097", "http://127.0.0.1:9097", "host:0", "host:70000", "host:abc", "bad host:9097", "host/path:9097", "user@host:9097"] {
            XCTAssertNil(ClashConfig.parseControllerAddress(invalid), invalid)
        }

        let config = ClashConfig(yaml: try? YAMLValue.parse("external-controller: \":9097\"\nsecret: \"\"\n"))
        XCTAssertEqual(config.controllerHost, "127.0.0.1")
        XCTAssertEqual(config.controllerPort, 9097)
        XCTAssertEqual(config.secret.count, 20)

        let ipv6Config = ClashConfig(yaml: try? YAMLValue.parse("external-controller: \"[::1]:9191\"\n"))
        XCTAssertEqual(ipv6Config.controllerHost, "::1")
        XCTAssertEqual(ipv6Config.controllerPort, 9191)
    }

    func testCorruptExistingConfigIsNeverOverwrittenByBootstrap() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("corrupt-config-tests-\(UUID().uuidString)", isDirectory: true)
        let paths = AppPaths(home: root, isDevelopment: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        let corruptProfiles = "current: [unterminated\n"
        try corruptProfiles.write(to: paths.profilesFile, atomically: true, encoding: .utf8)
        let store = ConfigStore(paths: paths)
        try store.bootstrap()
        XCTAssertEqual(try String(contentsOf: paths.profilesFile, encoding: .utf8), corruptProfiles)
        XCTAssertThrowsError(try store.tryLoadProfiles())

        let corruptVerge = "theme_mode: [broken\n"
        try corruptVerge.write(to: paths.configFile, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try store.tryLoadVerge())
        // bootstrap does not touch an existing config file either
        try store.bootstrap()
        XCTAssertEqual(try String(contentsOf: paths.configFile, encoding: .utf8), corruptVerge)
    }

    func testProfileFilePathsAreConfinedAndUnknownItemFieldsSurvive() throws {
        let yaml = """
        current: p1
        items:
          - uid: p1
            type: remote
            name: Safe
            file: p1.yaml
            proxy_chains:
              Proxy:
                name: chain-1
                nodes: [A, B]
            custom_field: kept
          - uid: p2
            type: local
            name: Escape
            file: "../../evil.yaml"
            option:
              update_interval: 999999999999
        """
        let index = ProfileIndex(yaml: try YAMLValue.parse(yaml))
        let safe = try XCTUnwrap(index.item(uid: "p1"))
        XCTAssertEqual(safe.file, "p1.yaml")
        XCTAssertNotNil(safe.unknownFields["proxy_chains"])
        XCTAssertEqual(safe.unknownFields["custom_field"]?.stringValue, "kept")
        let escape = try XCTUnwrap(index.item(uid: "p2"))
        XCTAssertNil(escape.file)
        XCTAssertEqual(escape.option?.updateInterval, ProfileUpdateLimits.maxIntervalMinutes)
        let reparsed = ProfileIndex(yaml: index.yaml())
        XCTAssertNotNil(reparsed.item(uid: "p1")?.unknownFields["proxy_chains"])

        for invalid in ["../evil.yaml", "nested/file.yaml", "..", ".", "", "~/evil.yaml", "a\\\\b.yaml"] {
            XCTAssertFalse(ConfigStore.isSafeProfileFileName(invalid), invalid)
        }
        XCTAssertTrue(ConfigStore.isSafeProfileFileName("R123.yaml"))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("profile-path-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(paths: AppPaths(home: root, isDevelopment: true))
        XCTAssertNil(store.safeProfileURL(named: "../escape.yaml"))
        XCTAssertThrowsError(try store.writeProfileFile("../escape.yaml", contents: "x"))
    }

    func testSchedulingDateArithmeticDoesNotOverflow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("schedule-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(paths: AppPaths(home: root, isDevelopment: true))
        try store.bootstrap()
        let service = ProfileService(store: store)
        var item = ProfileItem(uid: "p", type: .remote, name: "P")
        item.updated = 1_700_000_000
        item.option = ProfileOption()
        item.option?.updateInterval = Int.max
        let date = await service.nextUpdateDate(for: item)
        let clamped = try XCTUnwrap(date)
        XCTAssertEqual(clamped.timeIntervalSince1970, 1_700_000_000 + Double(ProfileUpdateLimits.maxIntervalMinutes) * 60, accuracy: 1)
    }
}
