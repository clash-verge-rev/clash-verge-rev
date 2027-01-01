import XCTest
@testable import ClashVergeCore

final class CoreManagerTests: XCTestCase {
    private func makeScript(_ body: String) throws -> (URL, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("core-manager-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("fake-core")
        try ("#!/bin/sh\n" + body).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (dir, script)
    }

    func testStartAndStopFakeCore() async throws {
        let (dir, script) = try makeScript("trap 'exit 0' TERM\nwhile true; do sleep 0.1; done\n")
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = dir.appendingPathComponent("runtime.yaml")
        try "mode: rule\n".write(to: config, atomically: true, encoding: .utf8)

        let manager = CoreManager()
        let ready = expectation(description: "running")
        var didSignal = false
        manager.onStateChange = { state in
            if case .running = state, !didSignal {
                didSignal = true
                ready.fulfill()
            }
        }
        try manager.start(executable: script, configuration: config, home: dir)
        await fulfillment(of: [ready], timeout: 3)
        XCTAssertNotNil(manager.currentPID)
        if case .running = manager.currentState {} else { XCTFail("expected running") }

        await manager.stop(timeout: 2)
        if case .stopped = manager.currentState {} else { XCTFail("expected stopped") }
        XCTAssertNil(manager.currentPID)
    }

    func testUnexpectedExitReportsFailure() async throws {
        let (dir, script) = try makeScript("echo 'bind: address already in use' >&2\nexit 3\n")
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = dir.appendingPathComponent("runtime.yaml")
        try "mode: rule\n".write(to: config, atomically: true, encoding: .utf8)

        let manager = CoreManager()
        let failed = expectation(description: "failed")
        var failureMessage = ""
        manager.onStateChange = { state in
            if case .failed(let message) = state {
                failureMessage = message
                failed.fulfill()
            }
        }
        try manager.start(executable: script, configuration: config, home: dir)
        await fulfillment(of: [failed], timeout: 4)
        XCTAssertTrue(failureMessage.contains("status 3"), failureMessage)
    }

    func testMissingExecutableThrows() throws {
        let manager = CoreManager()
        let dir = FileManager.default.temporaryDirectory
        XCTAssertThrowsError(try manager.start(executable: dir.appendingPathComponent("does-not-exist"), configuration: dir.appendingPathComponent("x.yaml"), home: dir))
    }
}
