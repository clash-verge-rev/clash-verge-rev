import XCTest
@testable import ClashVergeCore

final class ConfigStoreTests: XCTestCase {
    private func makeTemp() throws -> (AppPaths, ConfigStore) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clash-verge-tests-\(UUID().uuidString)", isDirectory: true)
        let paths = AppPaths(home: url, isDevelopment: true)
        return (paths, ConfigStore(paths: paths))
    }

    func testBootstrapCreatesDefaultFilesAndCompanions() throws {
        let (paths, store) = try makeTemp()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        try store.bootstrap()

        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.configFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.clashFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.profilesFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.profileFile(named: "Merge.yaml").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.profileFile(named: "Script.js").path))

        let profiles = store.loadProfiles()
        XCTAssertNotNil(profiles.item(uid: "Merge"))
        XCTAssertNotNil(profiles.item(uid: "Script"))
        XCTAssertNil(profiles.current)
    }

    func testVergeConfigRoundTripPreservesUnknownKeys() throws {
        let yaml = """
        # existing settings
        app_log_level: debug
        theme_mode: dark
        language: zh
        enable_system_proxy: true
        verge_mixed_port: 7890
        custom_future_option: keep-me
        nested_unknown:
          answer: 42
        test_list:
          - uid: test-1
            name: Example
            url: https://example.com
        """
        let parsed = try YAMLValue.parse(yaml)
        let config = VergeConfig(yaml: parsed)
        XCTAssertEqual(config.appLogLevel, "debug")
        XCTAssertEqual(config.themeMode, .dark)
        XCTAssertEqual(config.language, "zh")
        XCTAssertTrue(config.enableSystemProxy)
        XCTAssertEqual(config.vergeMixedPort, 7890)
        XCTAssertEqual(config.testList.count, 1)
        XCTAssertEqual(config.testList.first?.uid, "test-1")
        XCTAssertEqual(config.extra["custom_future_option"]?.stringValue, "keep-me")
        XCTAssertEqual(config.extra["nested_unknown"]?["answer"]?.intValue, 42)

        let encoded = config.yaml()
        let reparsed = VergeConfig(yaml: encoded)
        XCTAssertEqual(reparsed.appLogLevel, "debug")
        XCTAssertEqual(reparsed.themeMode, .dark)
        XCTAssertEqual(reparsed.extra["custom_future_option"]?.stringValue, "keep-me")
        XCTAssertEqual(reparsed.testList.first?.url, "https://example.com")
        XCTAssertNil(reparsed.yaml().objectValue?["webdav_password"])
    }

    func testVergeDNSSettingsArePerProfile() {
        var config = VergeConfig()
        config.enableDnsSettings = false
        XCTAssertFalse(config.dnsOverrideEnabled(for: "p1"))
        config.setDNSOverride(enabled: true, profileUID: "p1")
        XCTAssertTrue(config.dnsOverrideEnabled(for: "p1"))
        XCTAssertFalse(config.dnsOverrideEnabled(for: "p2"))
        config.setDNSOverride(enabled: false, profileUID: nil)
        XCTAssertFalse(config.dnsOverrideEnabled(for: "other"))
        XCTAssertTrue(config.dnsOverrideEnabled(for: "p1"))
    }

    func testClashConfigDefaultsAndRoundTrip() throws {
        let (paths, store) = try makeTemp()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        try store.bootstrap()

        var config = store.loadClash()
        XCTAssertEqual(config.mixedPort, 7897)
        XCTAssertEqual(config.socksPort, 7898)
        XCTAssertEqual(config.httpPort, 7899)
        XCTAssertEqual(config.mode, .rule)
        XCTAssertEqual(config.controllerPort, 9097)
        XCTAssertFalse(config.tunEnabled)
        XCTAssertEqual(config.secret.count, 20)
        XCTAssertTrue(config.ipv6)
        XCTAssertTrue(config.unifiedDelay)

        config.allowLan = true
        config.tunEnabled = true
        config.tunStack = "gvisor"
        config.tunMTU = 1400
        config.mode = .global
        config["custom-list"] = .array([.string("a"), .int(2), .bool(true)])
        try store.saveClash(config)

        let reloaded = store.loadClash()
        XCTAssertTrue(reloaded.allowLan)
        XCTAssertTrue(reloaded.tunEnabled)
        XCTAssertEqual(reloaded.tunStack, "gvisor")
        XCTAssertEqual(reloaded.tunMTU, 1400)
        XCTAssertEqual(reloaded.mode, .global)
        XCTAssertEqual(reloaded["custom-list"]?.arrayValue?.count, 3)
        XCTAssertEqual(reloaded.secret, config.secret)
    }

    func testProfileIndexRoundTrip() throws {
        let yaml = """
        current: R1
        items:
          - uid: Merge
            type: merge
            file: Merge.yaml
          - uid: R1
            type: remote
            name: Provider
            file: R1.yaml
            url: https://example.com/sub
            updated: 1700000000
            option:
              update_interval: 1440
              allow_auto_update: true
              self_proxy: true
              merge: m1
              script: s1
            extra:
              upload: 10
              download: 20
              total: 100
              expire: 1800000000
            selected:
              - name: Proxy
                now: Node A
        """
        let index = ProfileIndex(yaml: try YAMLValue.parse(yaml))
        XCTAssertEqual(index.current, "R1")
        XCTAssertEqual(index.items.count, 2)
        let remote = try XCTUnwrap(index.currentProfile)
        XCTAssertEqual(remote.name, "Provider")
        XCTAssertEqual(remote.option?.updateInterval, 1440)
        XCTAssertEqual(remote.option?.selfProxy, true)
        XCTAssertEqual(remote.extra?.total, 100)
        XCTAssertEqual(remote.selected["Proxy"], "Node A")
        XCTAssertEqual(index.yaml()["current"]?.stringValue, "R1")
        let reparsed = ProfileIndex(yaml: index.yaml())
        XCTAssertEqual(reparsed.currentProfile?.selected["Proxy"], "Node A")
    }

    func testAtomicWriteAndProfileFileHelpers() throws {
        let (paths, store) = try makeTemp()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        try store.bootstrap()
        try store.writeProfileFile("sample.yaml", contents: "proxies: []\n")
        XCTAssertEqual(try store.readProfileFile("sample.yaml"), "proxies: []\n")
        store.deleteProfileFile("sample.yaml")
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.profileFile(named: "sample.yaml").path))
        let merged = try store.makeCompanion(.merge)
        XCTAssertNotNil(merged.file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.profileFile(named: merged.file!).path))
    }
}
