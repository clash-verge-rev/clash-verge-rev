import XCTest
@testable import ClashVergeCore

final class ProfileServiceTests: XCTestCase {
    private func makeService() throws -> (ProfileService, ConfigStore, AppPaths) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("profile-service-tests-\(UUID().uuidString)", isDirectory: true)
        let paths = AppPaths(home: url, isDevelopment: true)
        let store = ConfigStore(paths: paths)
        try store.bootstrap()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MihomoMockURLProtocol.self]
        let fetcher = SubscriptionFetcher(session: URLSession(configuration: configuration))
        return (ProfileService(store: store, fetcher: fetcher), store, paths)
    }

    override func tearDown() {
        MihomoMockURLProtocol.handler = nil
        super.tearDown()
    }

    func testCreateLocalCreatesCompanionsAndFirstProfileIsCurrent() async throws {
        let (service, store, paths) = try makeService()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let item = try await service.createLocal(name: "My Profile")
        XCTAssertEqual(item.type, .local)
        XCTAssertEqual(item.option?.merge != nil, true)
        XCTAssertEqual(item.option?.script != nil, true)
        XCTAssertEqual(item.option?.rules != nil, true)
        XCTAssertEqual(item.option?.proxies != nil, true)
        XCTAssertEqual(item.option?.groups != nil, true)
        let snapshot = await service.snapshot()
        XCTAssertEqual(snapshot.current, item.uid)
        XCTAssertEqual(snapshot.items.filter(\.isUserProfile).count, 1)
        XCTAssertEqual(snapshot.items.filter { !$0.isUserProfile }.count, 7) // Merge, Script + 5 companions
        let file = try XCTUnwrap(item.file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.profileFile(named: file).path))
        XCTAssertEqual(store.loadProfiles().current, item.uid)
    }

    func testImportRemoteParsesBodyHeadersAndPopulatesOptions() async throws {
        let (service, _, paths) = try makeService()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        MihomoMockURLProtocol.handler = { request in
            let headers = [
                "Content-Type": "text/yaml; charset=utf-8",
                "Content-Disposition": "attachment; filename=\"provider.yaml\"",
                "Profile-Update-Interval": "720",
                "Profile-Web-Page-Url": "https://example.org/",
                "Subscription-Userinfo": "upload=100; download=200; total=1000; expire=1900000000",
            ]
            let body = "proxies:\n  - name: Test Node\n    type: ss\n    server: example.com\n    port: 443\n    cipher: aes-128-gcm\n    password: secret\nrules:\n  - MATCH,DIRECT\n"
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (response, Data(body.utf8))
        }
        var option = ProfileOption()
        option.allowAutoUpdate = true
        option.timeoutSeconds = 12
        let item = try await service.importRemote(urlString: "https://example.com/sub", option: option)
        XCTAssertEqual(item.type, .remote)
        XCTAssertEqual(item.name, "provider.yaml")
        XCTAssertEqual(item.url, "https://example.com/sub")
        XCTAssertEqual(item.home, "https://example.org/")
        XCTAssertEqual(item.extra?.total, 1000)
        XCTAssertEqual(item.extra?.upload, 100)
        XCTAssertEqual(item.extra?.expire, 1900000000)
        XCTAssertEqual(item.option?.updateInterval, 43200)
        XCTAssertEqual(item.option?.timeoutSeconds, 12)
        XCTAssertEqual(item.option?.allowAutoUpdate, true)
        XCTAssertNotNil(item.option?.merge)
        let body = try await service.readFile(uid: item.uid)
        XCTAssertTrue(body.contains("Test Node"))
        let snapshot = await service.snapshot()
        XCTAssertEqual(snapshot.current, item.uid)
    }

    func testUpdateRemoteRefreshesFileAndUsage() async throws {
        let (service, _, paths) = try makeService()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        var counter = 0
        MihomoMockURLProtocol.handler = { request in
            counter += 1
            let body = "proxies:\n  - name: Node v\(counter)\n    type: ss\n    server: example.com\n    port: 443\n    cipher: aes-128-gcm\n    password: secret\nrules:\n  - MATCH,DIRECT\n"
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Subscription-Userinfo": "upload=1; download=2; total=300; expire=0"])!
            return (response, Data(body.utf8))
        }
        let item = try await service.importRemote(urlString: "https://example.com/sub")
        let updated = try await service.updateRemote(uid: item.uid)
        XCTAssertEqual(updated.extra?.total, 300)
        XCTAssertGreaterThanOrEqual(updated.updated ?? 0, item.updated ?? 0)
        let body = try await service.readFile(uid: item.uid)
        XCTAssertTrue(body.contains("Node v2"))
    }

    func testImportRejectsNonConfigBodyAndInvalidURL() async throws {
        let (service, _, paths) = try makeService()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        do {
            _ = try await service.importRemote(urlString: "ftp://example.com/sub")
            XCTFail("expected invalid URL")
        } catch let error as ProfileServiceError {
            XCTAssertEqual(error, .invalidURL)
        }
        MihomoMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
            return (response, Data("hello: world\n".utf8))
        }
        do {
            _ = try await service.importRemote(urlString: "https://example.com/sub")
            XCTFail("expected unsupported subscription content")
        } catch {
            // Either the subscription decoder rejects the body or profile validation does.
        }
        let snapshot = await service.snapshot()
        XCTAssertNil(snapshot.current)
        XCTAssertTrue(snapshot.userProfiles.isEmpty)
    }

    func testSaveFileValidationAndRollback() async throws {
        let (service, _, paths) = try makeService()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let item = try await service.createLocal(name: "Local")
        let original = try await service.readFile(uid: item.uid)
        do {
            try await service.saveFile(uid: item.uid, contents: "proxies: [unterminated\n")
            XCTFail("expected invalid YAML")
        } catch {}
        let afterRejectedSave = try await service.readFile(uid: item.uid)
        XCTAssertEqual(afterRejectedSave, original)

        try await service.saveFile(uid: item.uid, contents: "proxies: []\nrules:\n  - MATCH,DIRECT\n")
        let saved = try await service.readFile(uid: item.uid)
        XCTAssertTrue(saved.contains("MATCH,DIRECT"))

        let mergeUID = try XCTUnwrap(item.option?.merge)
        do {
            try await service.saveRawFile(uid: mergeUID, contents: "not: [valid")
            XCTFail("expected invalid merge YAML")
        } catch {}
        try await service.saveRawFile(uid: mergeUID, contents: "dns:\n  enable: true\n")
        let merge = try await service.rawFile(uid: mergeUID)
        XCTAssertTrue(merge.contains("enable: true"))

        let scriptUID = try XCTUnwrap(item.option?.script)
        do {
            try await service.saveRawFile(uid: scriptUID, contents: "function main(config) {")
            XCTFail("expected script validation error")
        } catch {}
        try await service.saveRawFile(uid: scriptUID, contents: "function main(config) { return config; }")
        let script = try await service.rawFile(uid: scriptUID)
        XCTAssertTrue(script.contains("function main"))
    }

    func testDeleteRemovesCompanionsAndSelectsNextProfile() async throws {
        let (service, _, paths) = try makeService()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let first = try await service.createLocal(name: "First")
        let second = try await service.createLocal(name: "Second")
        var snapshot = await service.snapshot()
        XCTAssertEqual(snapshot.current, first.uid)
        let companionFiles = ProfileCompanionKind.allCases.compactMap { kind -> String? in
            guard let uid = first.option?.companionUID(kind) else { return nil }
            return snapshot.item(uid: uid)?.file
        }
        XCTAssertEqual(companionFiles.count, 5)

        _ = try await service.delete(uid: first.uid)
        snapshot = await service.snapshot()
        XCTAssertEqual(snapshot.current, second.uid)
        XCTAssertNil(snapshot.item(uid: first.uid))
        XCTAssertEqual(snapshot.items.filter(\.isUserProfile).count, 1)
        for file in companionFiles {
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.profileFile(named: file).path), file)
        }
        // Deleting a non-user profile is rejected.
        do {
            _ = try await service.delete(uid: "Merge")
            XCTFail("expected not found")
        } catch {}
    }

    func testReorderMoveRecordSelectionAndHelpers() async throws {
        let (service, _, paths) = try makeService()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let a = try await service.createLocal(name: "A")
        let b = try await service.createLocal(name: "B")
        let c = try await service.createLocal(name: "C")
        let moved = try await service.move(uid: c.uid, toUserIndex: 0)
        XCTAssertEqual(moved.userProfiles.map(\.name), ["C", "A", "B"])
        let reordered = try await service.reorder(uid: a.uid, before: b.uid)
        XCTAssertEqual(reordered.userProfiles.map(\.name), ["C", "A", "B"])
        // Same order reorder is allowed, missing ids are ignored.
        let unchanged = try await service.reorder(uid: b.uid, before: a.uid)
        XCTAssertEqual(unchanged.userProfiles.map(\.uid), [c.uid, b.uid, a.uid])

        _ = try await service.recordSelection(uid: a.uid, group: "Proxy", node: "Node 1")
        let snapshot = await service.snapshot()
        XCTAssertEqual(snapshot.item(uid: a.uid)?.selected["Proxy"], "Node 1")
        let next = await service.nextUpdateDate(for: snapshot.item(uid: a.uid)!)
        XCTAssertNil(next)
    }
}
