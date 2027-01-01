import XCTest
import Foundation
@testable import ClashVergeCore

final class HardeningTests: XCTestCase {
    func testOversizedUsageMetadataIsClampedAndSafeToSum() throws {
        let headers = [
            "Subscription-Userinfo": "upload=9223372036854775807; download=9223372036854775807; total=9223372036854775807; expire=9223372036854775807",
        ]
        let result = try SubscriptionDecoder.decode(
            data: Data("proxies: []\nrules: []\n".utf8),
            headers: headers,
            url: URL(string: "https://example.com/sub")!
        )
        let extra = try XCTUnwrap(result.extra)
        XCTAssertEqual(extra.upload, ProfileExtra.maxUsageValue)
        XCTAssertEqual(extra.download, ProfileExtra.maxUsageValue)
        XCTAssertEqual(extra.total, ProfileExtra.maxUsageValue)
        XCTAssertEqual(extra.expire, ProfileExtra.maxExpireValue)
        let sum = extra.upload.addingReportingOverflow(extra.download)
        XCTAssertFalse(sum.overflow)
        XCTAssertGreaterThanOrEqual(sum.partialValue, 0)
        let difference = extra.total.subtractingReportingOverflow(extra.download)
        XCTAssertFalse(difference.overflow)

        let fromYAML = ProfileExtra(yaml: try YAMLValue.parse("upload: 9223372036854775807\ndownload: 9223372036854775807\ntotal: 9223372036854775807\nexpire: 9223372036854775807\n"))
        XCTAssertEqual(fromYAML.upload, ProfileExtra.maxUsageValue)
        XCTAssertEqual(fromYAML.expire, ProfileExtra.maxExpireValue)
    }

    func testVergeConfigClampsBackupInterval() {
        let config = VergeConfig(yaml: try? YAMLValue.parse("auto_backup_interval_hours: 9223372036854775807\n"))
        XCTAssertEqual(config.autoBackupIntervalHours, 24 * 365)
        let negative = VergeConfig(yaml: try? YAMLValue.parse("auto_backup_interval_hours: -5\n"))
        XCTAssertEqual(negative.autoBackupIntervalHours, 1)
    }

    func testArchiveEntryValidationRejectsControlCharacters() {
        XCTAssertFalse(BackupService.isSafeArchiveEntry("profiles/evil\nname.yaml"))
        XCTAssertFalse(BackupService.isSafeArchiveEntry("profiles/evil\rname.yaml"))
        XCTAssertFalse(BackupService.isSafeArchiveEntry("profiles/evil\u{7F}name.yaml"))
        XCTAssertTrue(BackupService.isSafeArchiveEntry("profiles/good-name.yaml"))
    }

    func testProfileServiceRestoreModeBlocksWritesUntilExited() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("restore-mode-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(paths: AppPaths(home: root, isDevelopment: true))
        try store.bootstrap()
        let service = ProfileService(store: store)
        let item = try await service.createLocal(name: "Original")
        await service.enterRestoreMode()
        do {
            try await service.saveFile(uid: item.uid, contents: "proxies: []\n")
            XCTFail("saveFile must be rejected during restore")
        } catch let error as ProfileServiceError {
            XCTAssertEqual(error, .restoreInProgress)
        }
        do {
            _ = try await service.globalCompanion(.merge)
            XCTFail("globalCompanion must not mutate profiles.yaml during restore")
        } catch let error as ProfileServiceError {
            XCTAssertEqual(error, .restoreInProgress)
        }
        // Reads/reloads remain available during restore.
        let snapshot = await service.reload()
        XCTAssertEqual(snapshot.current, item.uid)
        await service.exitRestoreMode()
        try await service.saveFile(uid: item.uid, contents: "proxies: []\nrules: []\n")
    }
}
