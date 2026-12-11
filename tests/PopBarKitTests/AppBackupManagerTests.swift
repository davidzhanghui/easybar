import XCTest
@testable import PopBarKit

final class AppBackupManagerTests: XCTestCase {
    @MainActor
    func testPreferencesWhitelistExportAndImport() throws {
        let suiteName = "com.shulan.easybar.backup-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 写入白名单键与非白名单键
        defaults.set(240.0, forKey: "deck.sidebarWidth")
        defaults.set(["2026-12-11": 2], forKey: "PopBarPomodoroCounts")
        defaults.set("pending-update-json", forKey: "PopBarUpdatePendingJSON")
        defaults.set("keep-me", forKey: "SomeUnrelatedSystemKey")

        let data = try XCTUnwrap(AppBackupManager.exportPreferencesPlist(from: defaults))
        let exported = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        )
        XCTAssertEqual(exported["deck.sidebarWidth"] as? Double, 240.0)
        XCTAssertNotNil(exported["PopBarPomodoroCounts"])
        XCTAssertNil(exported["PopBarUpdatePendingJSON"])
        XCTAssertNil(exported["SomeUnrelatedSystemKey"])

        // 模拟本地值变更，然后导入恢复
        defaults.set(320.0, forKey: "deck.sidebarWidth")
        defaults.set(["a"], forKey: "PopBarSuggestedIDs")

        AppBackupManager.importPreferencesPlist(data, into: defaults)

        XCTAssertEqual(defaults.double(forKey: "deck.sidebarWidth"), 240.0)
        XCTAssertNil(defaults.object(forKey: "PopBarSuggestedIDs"), "备份中未包含的白名单键应被清理以与备份保持一致")
        XCTAssertEqual(defaults.string(forKey: "SomeUnrelatedSystemKey"), "keep-me", "非白名单键应保持不变")
    }

    @MainActor
    func testDefaultBackupFilenameFormat() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let name = AppBackupManager.defaultBackupFilename(now: date)
        XCTAssertTrue(name.hasPrefix("EasyBar-Backup-"))
        XCTAssertTrue(name.hasSuffix(".tar.gz"))
    }
}
