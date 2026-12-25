import CMetrics
import XCTest
@testable import PopBarCore
@testable import PopBarKit

final class SystemMonitorTests: XCTestCase {
    @MainActor
    func testBackgroundSamplerDoesNotOverflowStack() async throws {
        let model = SystemMonitorModel()
        model.start()
        defer { model.stop() }

        let deadline = Date().addingTimeInterval(5.0)
        while !model.snap.primed && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertTrue(model.snap.primed, "后台采样器应在超时前完成首轮采样")
        XCTAssertGreaterThan(model.snap.memPhys, 0, "物理内存应成功采集")
        XCTAssertFalse(model.snap.groups.isEmpty, "首轮应完成进程枚举与分组")
        XCTAssertTrue([0, 1, 2, 4].contains(model.snap.pressure), "内存压力级别应遵循 XNU 1/2/4 或未知 0")
    }

    func testHealthScoreAndPressureLabelFollowXNUValues() {
        let prevPref = L10n.preference
        L10n.preference = "zh"
        defer { L10n.preference = prevPref }

        // 1=正常(100), 2=警告(90), 4=严重(80), 0/3=未知(不扣分)
        let normal = HealthScore.evaluate(cpuPercent: 10, memoryPressure: 1, diskUsedPercent: 30, hasBattery: false, batteryHealth: 100, cycleCount: 0, thermalState: 0, diskIODelta: 0, uptimeSec: 100, driveFailing: false)
        XCTAssertEqual(normal.score, 100)
        XCTAssertEqual(PressureLabel.from(1), "压力正常")

        let warning = HealthScore.evaluate(cpuPercent: 10, memoryPressure: 2, diskUsedPercent: 30, hasBattery: false, batteryHealth: 100, cycleCount: 0, thermalState: 0, diskIODelta: 0, uptimeSec: 100, driveFailing: false)
        XCTAssertEqual(warning.score, 90)
        XCTAssertEqual(PressureLabel.from(2), "压力偏高")

        let critical = HealthScore.evaluate(cpuPercent: 10, memoryPressure: 4, diskUsedPercent: 30, hasBattery: false, batteryHealth: 100, cycleCount: 0, thermalState: 0, diskIODelta: 0, uptimeSec: 100, driveFailing: false)
        XCTAssertEqual(critical.score, 80)
        XCTAssertEqual(PressureLabel.from(4), "压力严重")

        let unknown = HealthScore.evaluate(cpuPercent: 10, memoryPressure: 0, diskUsedPercent: 30, hasBattery: false, batteryHealth: 100, cycleCount: 0, thermalState: 0, diskIODelta: 0, uptimeSec: 100, driveFailing: false)
        XCTAssertEqual(unknown.score, 100)
        XCTAssertEqual(PressureLabel.from(0), "压力未知")
    }

    func testVerifyTargetsRejectsPIDReuseAndMissingMemberStartKey() {
        let reuse = SystemMonitorActions.verifyTargets(
            pids: [101, 102],
            expectedStart: [101: 1000, 102: 2000],
            currentStartKey: { $0 == 101 ? 1000 : 9999 }
        )
        XCTAssertEqual(reuse, .changed)

        // 不在快照中的新成员也必须拒绝误杀
        let newMember = SystemMonitorActions.verifyTargets(
            pids: [101, 103],
            expectedStart: [101: 1000],
            currentStartKey: { $0 == 101 ? 1000 : 3000 }
        )
        XCTAssertEqual(newMember, .changed)

        let matched = SystemMonitorActions.verifyTargets(
            pids: [101, 102],
            expectedStart: [101: 1000, 102: 2000],
            currentStartKey: { $0 == 101 ? 1000 : nil }
        )
        XCTAssertEqual(matched, .ok([101]))
    }

    func testCoreTopologyCompactSupportsSuperCores() {
        let prevPref = L10n.preference
        L10n.preference = "zh"
        defer { L10n.preference = prevPref }

        XCTAssertEqual(CoreTopologyText.compact(pCores: 4, eCores: 6, logicalFallback: 10, pCoreLabel: "Super", eCoreLabel: "Efficiency"), "4S+6E")
        XCTAssertEqual(CoreTopologyText.detailLine(pCores: 4, eCores: 6, logicalFallback: 10, pCoreLabel: "Super", eCoreLabel: "Efficiency"), "4 超级核 + 6 能效核")
    }

    func testCMetrics64BitNetBaselineDelta() {
        guard let sampler = cm_sampler_create() else {
            XCTFail("cm_sampler_create 失败")
            return
        }
        defer { cm_sampler_destroy(sampler) }

        var first = CMSnapshot()
        XCTAssertEqual(cm_sampler_poll_ex(sampler, &first, 0), 0)
        XCTAssertEqual(first.net.has_delta, 0, "首帧应只建立网卡基线")

        var second = CMSnapshot()
        XCTAssertEqual(cm_sampler_poll_ex(sampler, &second, 0), 0)
        XCTAssertEqual(second.net.has_delta, 1, "第二帧起提供分接口 64 位增量")
    }

    @MainActor
    func testSelectionServiceCancelPendingInvalidatesInFlightFetch() async {
        let exp = expectation(description: "cancelled fetch completes with nil")
        SelectionService.fetch(expectedPID: -1) { result in
            XCTAssertNil(result)
            exp.fulfill()
        }
        SelectionService.cancelPending()
        await fulfillment(of: [exp], timeout: 1.5)
    }

    @MainActor
    func testConfigStoreDetectsSameLengthExternalEditWithinOneSecond() async throws {
        let oldEnv = getenv("EASYBAR_CONFIG_DIR").map { String(cString: $0) }
        let tmpDir = NSTemporaryDirectory() + "popbar-config-test-\(UUID().uuidString)"
        setenv("EASYBAR_CONFIG_DIR", tmpDir, 1)
        defer {
            if let oldEnv {
                setenv("EASYBAR_CONFIG_DIR", oldEnv, 1)
            } else {
                unsetenv("EASYBAR_CONFIG_DIR")
            }
            try? FileManager.default.removeItem(atPath: tmpDir)
        }

        let store = ConfigStore()
        store.start()
        var c = store.config
        c.language = "zh"
        try store.save(c)

        // 模拟 1 秒内外部原地等长修改（"zh" -> "en"，文件字节数完全相同）
        let raw = try String(contentsOf: PopBarConfig.fileURL, encoding: .utf8)
        let mutated = raw.replacingOccurrences(of: "\"language\" : \"zh\"", with: "\"language\" : \"en\"")
        XCTAssertNotEqual(raw, mutated, "配置中应包含 language 字段")
        XCTAssertEqual(raw.utf8.count, mutated.utf8.count, "应构造等长文件以验证纳秒级 stat 判重")
        try mutated.write(to: PopBarConfig.fileURL, atomically: false, encoding: .utf8)

        let deadline = Date().addingTimeInterval(2.0)
        while store.config.language != "en" && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(store.config.language, "en", "同秒内外部等长改动不应被误判为自身写入")
    }

    @MainActor
    func testBatteryHealthPrefersOfficialCapacityAndFallsBackToRaw() {
        let official = SystemMonitorModel.resolveBatteryHealth(officialPct: 100, rawPercent: 91.75)
        XCTAssertEqual(official.display, 100)
        XCTAssertTrue(official.isOfficial)

        let missing = SystemMonitorModel.resolveBatteryHealth(officialPct: nil, rawPercent: 91.75)
        XCTAssertEqual(missing.display, 91.75)
        XCTAssertFalse(missing.isOfficial)

        let zero = SystemMonitorModel.resolveBatteryHealth(officialPct: 0, rawPercent: 88.5)
        XCTAssertEqual(zero.display, 88.5)
        XCTAssertFalse(zero.isOfficial)

        let over = SystemMonitorModel.resolveBatteryHealth(officialPct: 105, rawPercent: 95.0)
        XCTAssertEqual(over.display, 95.0)
        XCTAssertFalse(over.isOfficial)
    }

    @MainActor
    func testApplyNVMeSmartPopulatesSnapshotAndClampsUnsafeDoubles() {
        var snap = StatusSnapshot()

        // valid == 0 应忽略
        var invalid = CMNVMeSmart()
        invalid.valid = 0
        invalid.percentage_used = 42
        invalid.bytes_written = 123_456
        SystemMonitorModel.applyNVMeSmart(invalid, to: &snap)
        XCTAssertFalse(snap.hasDiskSmart)
        XCTAssertEqual(snap.diskWearPercent, 0)
        XCTAssertEqual(snap.diskBytesWritten, 0)

        // 正常有效读数
        var valid = CMNVMeSmart()
        valid.valid = 1
        valid.percentage_used = 7
        valid.available_spare = 98
        valid.bytes_written = 12_345_678_901_234.0
        valid.bytes_read = 23_456_789_012_345.0
        valid.power_on_hours = 1234
        valid.temperature_celsius = 36
        valid.critical_warning = 0
        valid.media_errors = 0
        withUnsafeMutableBytes(of: &valid.model) { raw in
            let bytes = Array("APPLE SSD AP0512Z".utf8)
            for (i, b) in bytes.enumerated() where i < raw.count - 1 {
                raw[i] = b
            }
        }
        SystemMonitorModel.applyNVMeSmart(valid, to: &snap)
        XCTAssertTrue(snap.hasDiskSmart)
        XCTAssertEqual(snap.diskWearPercent, 7)
        XCTAssertEqual(snap.diskAvailableSpare, 98)
        XCTAssertEqual(snap.diskBytesWritten, 12_345_678_901_234)
        XCTAssertEqual(snap.diskBytesRead, 23_456_789_012_345)
        XCTAssertEqual(snap.diskPowerOnHours, 1234)
        XCTAssertEqual(snap.diskTemp, 36)
        XCTAssertEqual(snap.diskModel, "APPLE SSD AP0512Z")

        // NaN / 负数 / 超大值不应崩溃且应安全钳制
        var unsafe = CMNVMeSmart()
        unsafe.valid = 1
        unsafe.bytes_written = .nan
        unsafe.bytes_read = -500
        unsafe.percentage_used = -3
        unsafe.available_spare = -1
        SystemMonitorModel.applyNVMeSmart(unsafe, to: &snap)
        XCTAssertEqual(snap.diskBytesWritten, 0)
        XCTAssertEqual(snap.diskBytesRead, 0)
        XCTAssertEqual(snap.diskWearPercent, 0)
        XCTAssertEqual(snap.diskAvailableSpare, 0)

        var huge = CMNVMeSmart()
        huge.valid = 1
        huge.bytes_written = 1e30
        huge.bytes_read = .infinity
        SystemMonitorModel.applyNVMeSmart(huge, to: &snap)
        XCTAssertEqual(snap.diskBytesWritten, UInt64(9e18))
        XCTAssertEqual(snap.diskBytesRead, 0)
    }

    func testBatteryTileLayoutHealthRingThreshold() {
        XCTAssertEqual(BatteryTileLayout.healthRingMinWidth, 180)
        XCTAssertFalse(BatteryTileLayout.showsHealthRing(tileWidth: 0))
        XCTAssertFalse(BatteryTileLayout.showsHealthRing(tileWidth: 150))
        XCTAssertFalse(BatteryTileLayout.showsHealthRing(tileWidth: 179))
        XCTAssertTrue(BatteryTileLayout.showsHealthRing(tileWidth: 180))
        XCTAssertTrue(BatteryTileLayout.showsHealthRing(tileWidth: 245))
    }
}
