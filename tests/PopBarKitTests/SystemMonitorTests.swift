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
}
