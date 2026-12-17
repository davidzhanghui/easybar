import CMetrics
import XCTest
@testable import PopBarCore
@testable import PopBarKit

final class MacCheckTests: XCTestCase {

    func testSerialDecoderLegacyAndRandomized() {
        // 10 位新规随机序列号
        let rand = MCSerialDecoder.decode("H2W9X7Q1KP")
        XCTAssertTrue(rand.isRandomized)
        XCTAssertNil(rand.estimatedYear)
        XCTAssertNil(rand.estimatedWeek)

        // 12 位旧规序列号（C02 = Quanta Shanghai，Y = 2019 上半年，4 = 第 4 周）
        let legacy = MCSerialDecoder.decode("C02Y41ABCDEF")
        XCTAssertFalse(legacy.isRandomized)
        XCTAssertEqual(legacy.estimatedYear, 2019)
        XCTAssertEqual(legacy.estimatedWeek, 4)
        XCTAssertEqual(legacy.factory, "Quanta Computer (Shanghai)")

        // 下半年周数应从 27 开始
        let h2 = MCSerialDecoder.decode("FVFZ12345678")
        XCTAssertEqual(h2.estimatedYear, 2019)
        XCTAssertEqual(h2.estimatedWeek, 27)
        // 11 位早期序列号同样应能解码
        let legacy11 = MCSerialDecoder.decode("C02Y41ABCDE")
        XCTAssertFalse(legacy11.isRandomized)
        XCTAssertEqual(legacy11.estimatedYear, 2019)
        XCTAssertEqual(legacy11.estimatedWeek, 4)

        // 预计机龄与中文营销名本地化
        XCTAssertNotNil(MCSerialDecoder.estimatedAgeText(modelYear: "2021", nowYear: 2026))
        XCTAssertNil(MCSerialDecoder.estimatedAgeText(modelYear: "invalid", nowYear: 2026))
        let prevPref = L10n.preference
        L10n.preference = "zh"
        XCTAssertEqual(MacCheckEngine.localizeMarketingName("MacBook Pro (14-inch, 2021)"), "MacBook Pro（14 英寸，2021）")
        L10n.preference = prevPref
    }

    func testMDMBypassHostsDetection() {
        let sample = """
        # normal comment
        127.0.0.1 localhost
        # 0.0.0.0 deviceenrollment.apple.com
        0.0.0.0 deviceenrollment.apple.com
        127.0.0.1\tmdmenrollment.apple.com. # trailing comment
        ::1 iprofiles.apple.com
        """
        let hits = MacCheckEngine.detectBlockedMDMHosts(in: sample)
        XCTAssertEqual(hits.count, 3)
        XCTAssertTrue(hits[0].contains("deviceenrollment.apple.com"))
        XCTAssertTrue(hits[1].contains("mdmenrollment.apple.com"))
        XCTAssertTrue(hits[2].contains("iprofiles.apple.com"))

        let clean = """
        127.0.0.1 localhost
        255.255.255.255 broadcasthost
        """
        XCTAssertTrue(MacCheckEngine.detectBlockedMDMHosts(in: clean).isEmpty)
    }

    func testReportScoringRules() {
        let allPass = [
            MCCheckItem(id: "a", category: .specs, title: "A", status: .pass, summary: ""),
            MCCheckItem(id: "b", category: .battery, title: "B", status: .pass, summary: ""),
        ]
        XCTAssertEqual(MCReport.computeScore(items: allPass), 100)

        let oneWarn = allPass + [
            MCCheckItem(id: "c", category: .network, title: "C", status: .warning, summary: ""),
        ]
        XCTAssertEqual(MCReport.computeScore(items: oneWarn), 90)

        // 存在严重红旗时，分数封顶不超过 55
        let oneCritical = allPass + [
            MCCheckItem(id: "d", category: .security, title: "D", status: .critical, summary: ""),
        ]
        XCTAssertLessThanOrEqual(MCReport.computeScore(items: oneCritical), 55)
    }

    func testAIAdvisorMemoryBudgets() {
        let tiers16 = MCAIAdvisor.evaluate(totalMemoryGB: 16, isAppleSilicon: true)
        XCTAssertEqual(MCAIAdvisor.usableBudgetGB(totalMemoryGB: 16, isAppleSilicon: true), 12)
        XCTAssertEqual(tiers16.first(where: { $0.id == "3b" })?.fit, .smooth)
        XCTAssertEqual(tiers16.first(where: { $0.id == "14b" })?.fit, .tight)
        XCTAssertEqual(tiers16.first(where: { $0.id == "70b" })?.fit, .insufficient)

        let tiers64 = MCAIAdvisor.evaluate(totalMemoryGB: 64, isAppleSilicon: true)
        XCTAssertEqual(tiers64.first(where: { $0.id == "32b" })?.fit, .smooth)
        XCTAssertEqual(tiers64.first(where: { $0.id == "70b" })?.fit, .tight)
        XCTAssertEqual(MCAIAdvisor.sweetSpot(totalMemoryGB: 64, isAppleSilicon: true)?.id, "32b")
        XCTAssertEqual(MCAIAdvisor.resourceLinks.count, 4)
    }

    @MainActor
    func testPortSpeedLabelsAndKeyboardMapping() {
        XCTAssertEqual(MCPortsLiveModel.usbSpeedLabel(3), "USB 3.0 (5 Gbps)")
        XCTAssertEqual(MCPortsLiveModel.usbSpeedLabel(4), "USB 3.1 (10 Gbps)")
        XCTAssertEqual(MCPortsLiveModel.usbSpeedLabel(5), "USB 3.2 (20 Gbps)")
        XCTAssertEqual(MCKeyboardLayout.altVirtualKeyMap[160], 99)
        XCTAssertEqual(MCKeyboardLayout.mediaToFunctionKey[21], 97)
        XCTAssertEqual(MCKeyboardLayout.mediaToFunctionKey[17], 101)
    }

    func testHistoryStoreRoundTrip() {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("popbar-mc-hist-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let rep = MCReport(generatedAt: Date(timeIntervalSince1970: 1_700_000_000), appVersion: "3.7.1", profile: nil, items: [])
        let s1 = MCSavedSnapshot(id: UUID(), savedAt: Date(timeIntervalSince1970: 100), deviceName: "Mac A", serial: "SN1", score: 95, batteryCycles: 12, batteryHealthPct: 99, ssdWearPct: 1, report: rep)
        let s2 = MCSavedSnapshot(id: UUID(), savedAt: Date(timeIntervalSince1970: 200), deviceName: "Mac B", serial: "SN2", score: 80, batteryCycles: 320, batteryHealthPct: 86, ssdWearPct: 6, report: rep)

        XCTAssertTrue(MCHistoryStore.save([s1, s2], to: tmp))
        let loaded = MCHistoryStore.load(from: tmp)
        XCTAssertEqual(loaded.count, 2)
        // 按时间倒序排列
        XCTAssertEqual(loaded[0].serial, "SN2")
        XCTAssertEqual(loaded[1].serial, "SN1")
    }

    func testFastProbePerformanceAndModuleRegistration() async {
        // Phase 1 原生零子进程探测必须足够快（且能读出本机基础字段）
        let fast = MacCheckEngine.runFastProbe()
        XCTAssertFalse(fast.profile.chip.isEmpty)
        XCTAssertGreaterThan(fast.profile.memoryGB, 0)
        XCTAssertFalse(fast.items.isEmpty)
        XCTAssertLessThan(fast.profile.scanElapsedMs, 1500, "原生 Phase 1 探测不应耗时过长")

        // CMetrics NVMe SMART C 接口烟雾测试（不崩溃，若本机是 NVMe SSD 应返回合法温度与范围）
        var smart = CMNVMeSmart()
        if cm_read_nvme_smart(&smart) != 0 {
            XCTAssertEqual(smart.valid, 1)
            XCTAssertGreaterThan(smart.temperature_celsius, -20)
            XCTAssertLessThan(smart.temperature_celsius, 120)
            XCTAssertGreaterThanOrEqual(smart.percentage_used, 0)
        }

        // 默认配置中 maccheck 模块默认关闭且可注册查找
        XCTAssertEqual(ConfigMigration.moduleDefaults["maccheck"], false)
        await MainActor.run {
            XCTAssertNotNil(ModuleRegistry.shared.module("maccheck"))
        }
    }

    func testMarkdownReportIncludesAllDetailsAndAIFit() {
        let prevPref = L10n.preference
        L10n.preference = "zh"
        defer { L10n.preference = prevPref }

        let profile = MCDeviceProfile(
            marketingName: "MacBook Air（13 英寸，M5）",
            modelIdentifier: "Mac17,3",
            chip: "Apple M5",
            architecture: "Apple Silicon (arm64)",
            physicalCores: 10,
            pCores: 4,
            eCores: 6,
            memoryBytes: 16 * 1_073_741_824,
            macOSVersion: "macOS Version 26.5.2 (Build 25F84)",
            serialNumber: "G7M09YWJNH",
            modelYear: "2025",
            hardwareUUID: "EA73F8D1-DBFA-5072-B1BC-7F4BEC01B058",
            scanElapsedMs: 333
        )

        let items: [MCCheckItem] = [
            MCCheckItem(
                id: "specs.overview",
                category: .specs,
                title: "硬件基础规格",
                status: .pass,
                summary: "Apple M5 · 16 GB · Mac17,3",
                details: [
                    MCDetailPair("型号编号", "MDH74CH/A", mono: true),
                    MCDetailPair("硬件 UUID", "EA73F8D1-DBFA-5072-B1BC-7F4BEC01B058", mono: true),
                ]
            ),
            MCCheckItem(
                id: "security.mdm",
                category: .security,
                title: "MDM 设备监管",
                status: .critical,
                summary: "此机处于企业监管之下",
                details: [
                    MCDetailPair("原始输出 | 检测", "Enrolled via DEP\nProfile A", mono: false),
                ],
                riskNotice: "此机存在 MDM 远程管理风险，请谨慎购买"
            ),
            MCCheckItem(
                id: MCInteractiveKind.diskSpeed.resultID,
                category: .interactive,
                title: MCInteractiveKind.diskSpeed.title,
                status: .pass,
                summary: "顺序读取 3200 MB/s · 顺序写入 2800 MB/s",
                details: [
                    MCDetailPair("顺序读取", "3200 MB/s", mono: true),
                    MCDetailPair("顺序写入", "2800 MB/s", mono: true),
                ]
            ),
        ]

        let report = MCReport(
            generatedAt: Date(timeIntervalSince1970: 1_766_000_000),
            appVersion: "3.9.0",
            profile: profile,
            items: items
        )

        let md = MCReportMarkdown.render(report)

        // 设备基础档案全字段
        XCTAssertTrue(md.contains("## 设备基础档案"))
        XCTAssertTrue(md.contains("`Mac17,3`"))
        XCTAssertTrue(md.contains("10 核（4 性能 + 6 能效）"))
        XCTAssertTrue(md.contains("`G7M09YWJNH`"))
        XCTAssertTrue(md.contains("`EA73F8D1-DBFA-5072-B1BC-7F4BEC01B058`"))
        XCTAssertTrue(md.contains("`333 ms`"))

        // 高风险提醒
        XCTAssertTrue(md.contains("## 高风险项提示"))
        XCTAssertTrue(md.contains("此机存在 MDM 远程管理风险，请谨慎购买"))

        // 系统检测分类与完整键值（含管道符与换行转义）
        XCTAssertTrue(md.contains("## 系统检测明细"))
        XCTAssertTrue(md.contains("### 硬件规格"))
        XCTAssertTrue(md.contains("`MDH74CH/A`"))
        XCTAssertTrue(md.contains("原始输出 \\| 检测"))
        XCTAssertTrue(md.contains("Enrolled via DEP<br>Profile A"))

        // 交互测试全列表（含已测详情与未测试项，区分实测/跳过/待测）
        XCTAssertTrue(md.contains("## 硬件交互测试"))
        XCTAssertTrue(md.contains("已实测 1 / 10"))
        XCTAssertTrue(md.contains("`3200 MB/s`"))
        XCTAssertTrue(md.contains("未测试"))

        // AI 本地大模型算力评估
        XCTAssertTrue(md.contains("## AI 本地大模型算力评估"))
        XCTAssertTrue(md.contains("安全可用模型内存约 12 GB"))
        XCTAssertTrue(md.contains("推荐甜点档"))
        XCTAssertTrue(md.contains("Qwen3-8B"))
        XCTAssertFalse(md.contains("Qwen3-72B"))
        XCTAssertTrue(md.contains("Qwen2.5-72B"))
        XCTAssertTrue(md.contains("Mistral-Large-123B"))
        XCTAssertTrue(md.contains("Qwen3-235B-A22B"))
    }

    func testUSBHostDataTypeAndLegacyFallback() {
        let prevPref = L10n.preference
        L10n.preference = "zh"
        defer { L10n.preference = prevPref }

        let hostJSON: [String: Any] = [
            "SPUSBHostDataType": [
                [
                    "_name": "USB 3.1 Bus",
                    "Driver": "AppleT8142USBXHCI",
                ],
                [
                    "_name": "USB 3.1 Bus",
                    "Driver": "AppleT8142USBXHCI",
                    "_items": [
                        [
                            "_name": "iPhone",
                            "USBDeviceKeyVendorID": "0x05ac",
                        ],
                    ],
                ],
            ],
            "SPUSBDataType": [],
            "SPThunderboltDataType": [
                ["_name": "Thunderbolt Bus 0"],
                ["_name": "Thunderbolt Bus 1"],
            ],
        ]
        let hostItem = MacCheckEngine.buildPortsItem(spJSON: hostJSON)
        XCTAssertEqual(hostItem.status, .pass)
        XCTAssertTrue(hostItem.summary.contains("2 条雷雳总线 · 2 条 USB 总线 · 1 个在线设备"))
        XCTAssertTrue(hostItem.details.contains(where: { $0.key == "外设列表" && $0.value == "iPhone" }))

        let legacyJSON: [String: Any] = [
            "SPUSBDataType": [
                [
                    "_name": "USB 3.1 Bus",
                    "_items": [
                        ["_name": "YubiKey", "vendor_id": "0x1050"],
                    ],
                ],
            ],
            "SPThunderboltDataType": [],
        ]
        let legacyItem = MacCheckEngine.buildPortsItem(spJSON: legacyJSON)
        XCTAssertTrue(legacyItem.summary.contains("0 条雷雳总线 · 1 条 USB 总线 · 1 个在线设备"))
        XCTAssertTrue(legacyItem.details.contains(where: { $0.key == "外设列表" && $0.value == "YubiKey" }))
    }

    func testWiFiHiddenSSIDAssociationDetection() {
        let prevPref = L10n.preference
        L10n.preference = "zh"
        defer { L10n.preference = prevPref }

        // 无定位权限时 ssid 为 nil，但信道/RSSI/速率/PHY 均表明已连接
        let connected = MacCheckEngine.buildWiFiItem(
            powerOn: true,
            hardwareAddress: "c0:c7:db:a4:2c:f3",
            ssid: nil,
            rssi: -61,
            transmitRate: 390,
            phyModeRaw: 5,
            channelNumber: 153,
            channelBand: "5 GHz"
        )
        XCTAssertEqual(connected.status, .pass)
        XCTAssertTrue(connected.summary.contains("已连接 Wi-Fi"))
        XCTAssertTrue(connected.summary.contains("-61 dBm"))
        XCTAssertTrue(connected.summary.contains("390 Mbps"))
        XCTAssertTrue(connected.details.contains(where: { $0.key == "信道与频段" && $0.value == "5 GHz · 信道 153" }))

        // 真正的未关联状态
        let disconnected = MacCheckEngine.buildWiFiItem(
            powerOn: true,
            hardwareAddress: "c0:c7:db:a4:2c:f3",
            ssid: nil,
            rssi: 0,
            transmitRate: 0,
            phyModeRaw: 0,
            channelNumber: nil,
            channelBand: nil
        )
        XCTAssertTrue(disconnected.summary.contains("当前未连接网络"))
    }

    func testBatterySystemHealthParserAndCoreLabelsAndRegion() {
        let spPower: [[String: Any]] = [
            [
                "_name": "spbattery_information",
                "sppower_battery_health_info": [
                    "sppower_battery_health": "Good",
                    "sppower_battery_health_maximum_capacity": "100%",
                ],
                "sppower_battery_model_info": [
                    "sppower_battery_serial_number": "F8YHPG0030E0000G42",
                ],
            ],
        ]
        let parsed = MacCheckEngine.parseSystemBatteryHealth(from: spPower)
        XCTAssertEqual(parsed.maxCapacityPct, 100)
        XCTAssertEqual(parsed.condition, "Good")
        XCTAssertEqual(parsed.serial, "F8YHPG0030E0000G42")

        // Apple M5 Super + Efficiency 核心拓扑文案
        let prevPref = L10n.preference
        defer { L10n.preference = prevPref }
        let m5 = MCDeviceProfile(
            marketingName: "MacBook Air",
            modelIdentifier: "Mac17,3",
            chip: "Apple M5",
            architecture: "Apple Silicon (arm64)",
            physicalCores: 10,
            pCores: 4,
            eCores: 6,
            memoryBytes: 16 * 1_073_741_824,
            macOSVersion: "macOS 26.5.2",
            serialNumber: "G7M09YWJNH",
            modelYear: "",
            hardwareUUID: "UUID",
            scanElapsedMs: 10,
            pCoreLabel: "Super",
            eCoreLabel: "Efficiency"
        )
        L10n.preference = "zh"
        XCTAssertEqual(m5.coreTopologyDisplay, "10 核（4 超级 + 6 能效）")
        L10n.preference = "en"
        XCTAssertEqual(m5.coreTopologyDisplay, "10 cores (4 Super + 6 Efficiency)")

        // 销售地区后缀解析
        L10n.preference = "zh"
        XCTAssertEqual(MCSerialDecoder.regionLabel(forPartNumber: "MDH74CH/A"), "中国大陆（国行）")
        XCTAssertEqual(MCSerialDecoder.regionLabel(forPartNumber: "MK183LL/A"), "美国")
        XCTAssertNil(MCSerialDecoder.regionLabel(forPartNumber: "UNKNOWN"))
    }

    func testActivationLockSelfCheckVsOrphanLock() {
        let prevPref = L10n.preference
        L10n.preference = "zh"
        defer { L10n.preference = prevPref }

        let selfCheck = MacCheckEngine.buildActivationLockItem(rawStatus: "activation_lock_enabled", appleIDSignedIn: true)
        XCTAssertEqual(selfCheck.status, .warning)
        XCTAssertNotNil(selfCheck.riskNotice)
        XCTAssertEqual(MCReport.computeScore(items: [selfCheck]), 90)

        let orphanLock = MacCheckEngine.buildActivationLockItem(rawStatus: "activation_lock_enabled", appleIDSignedIn: false)
        XCTAssertEqual(orphanLock.status, .critical)
        XCTAssertNotNil(orphanLock.riskNotice)
        XCTAssertLessThanOrEqual(MCReport.computeScore(items: [orphanLock]), 55)

        let unlocked = MacCheckEngine.buildActivationLockItem(rawStatus: "activation_lock_disabled", appleIDSignedIn: false)
        XCTAssertEqual(unlocked.status, .pass)
        XCTAssertNil(unlocked.riskNotice)
    }

    func testFullProbeLiveReportSmoke() async {
        let prevPref = L10n.preference
        L10n.preference = "zh"
        defer { L10n.preference = prevPref }

        let full = await MacCheckEngine.runFullProbe()
        let rep = MCReport(generatedAt: Date(), appVersion: "3.9.0", profile: full.profile, items: full.items)
        let md = MCReportMarkdown.render(rep)

        XCTAssertFalse(full.profile.coreTopologyDisplay.isEmpty)
        XCTAssertFalse(md.contains("Qwen3-72B"))
        XCTAssertTrue(md.contains("Qwen2.5-72B"))
        XCTAssertNotNil(full.items.first(where: { $0.id == "ports.bus" }))
        XCTAssertNotNil(full.items.first(where: { $0.id == "network.wifi" }))
        XCTAssertNotNil(full.items.first(where: { $0.id == "storage.nvme" }))
        XCTAssertNotNil(full.items.first(where: { $0.id == "security.activationLock" }))
    }

    func testActivationLockUnknownEmptyAndAppleIDFailureDoNotFalsePass() {
        let prevPref = L10n.preference
        L10n.preference = "zh"
        defer { L10n.preference = prevPref }

        let unknownVal = MacCheckEngine.buildActivationLockItem(rawStatus: "unknown", spValid: true, appleIDState: .signedOut)
        XCTAssertEqual(unknownVal.status, .warning)
        XCTAssertTrue(unknownVal.summary.contains("未知"))

        let emptyVal = MacCheckEngine.buildActivationLockItem(rawStatus: "", spValid: true, appleIDState: .signedOut)
        XCTAssertEqual(emptyVal.status, .warning)

        let spFailed = MacCheckEngine.buildActivationLockItem(rawStatus: "activation_lock_disabled", spValid: false, appleIDState: .signedOut)
        XCTAssertEqual(spFailed.status, .warning)

        // defaults 查询失败/超时/截断应判定为 .unknown，激活锁开启时不误触发 .critical 55 分封顶
        let timedOut = Shell.Output(status: .timedOut, stdout: Data(), stderr: "", truncated: false)
        let idState = MacCheckEngine.evaluateAppleIDState(timedOut)
        if case .unknown = idState {
            let lockWhenUnknownID = MacCheckEngine.buildActivationLockItem(rawStatus: "activation_lock_enabled", spValid: true, appleIDState: idState)
            XCTAssertEqual(lockWhenUnknownID.status, .warning)
            XCTAssertEqual(MCReport.computeScore(items: [lockWhenUnknownID]), 90)
        } else {
            XCTFail("Apple ID 查询超时必须返回 .unknown")
        }

        let truncated = Shell.Output(status: .exited(0), stdout: Data("()".utf8), stderr: "", truncated: true)
        if case .unknown = MacCheckEngine.evaluateAppleIDState(truncated) {
            // expected
        } else {
            XCTFail("截断输出必须返回 .unknown")
        }
    }

    func testSerialIntegrityRequiresBothSourcesForCrossCheck() {
        let info = MCSerialDecoder.decode("G7M09YWJNH")
        let singleSource = MacCheckEngine.buildSerialIntegrityItem(
            ioSerial: "G7M09YWJNH",
            spSerial: "",
            ioModel: "",
            spModel: "Mac17,3",
            spValid: true,
            serialInfo: info
        )
        XCTAssertEqual(singleSource.status, .warning, "仅单源可读时不得宣称双源一致通过")

        let dualPass = MacCheckEngine.buildSerialIntegrityItem(
            ioSerial: "G7M09YWJNH",
            spSerial: "G7M09YWJNH",
            ioModel: "Mac17,3",
            spModel: "Mac17,3",
            spValid: true,
            serialInfo: info
        )
        XCTAssertEqual(dualPass.status, .pass)

        let mismatch = MacCheckEngine.buildSerialIntegrityItem(
            ioSerial: "G7M09YWJNH",
            spSerial: "OTHER12345",
            ioModel: "Mac17,3",
            spModel: "Mac17,3",
            spValid: true,
            serialInfo: info
        )
        XCTAssertEqual(mismatch.status, .critical)
    }

    func testBatteryMissingFieldsAndBHMDirection() {
        let prevPref = L10n.preference
        L10n.preference = "zh"
        defer { L10n.preference = prevPref }

        // 缺失 CycleCount 与容量字段时保留未知，不默认 0 次和 100%
        let missing = MacCheckEngine.buildBatteryResult(ioDict: [:], spPowerInfo: nil)
        XCTAssertNil(missing.cycles)
        XCTAssertNil(missing.healthPct)
        XCTAssertEqual(missing.items[0].status, .warning)
        XCTAssertEqual(missing.items[1].status, .warning)

        // 新电池 rawMaxRatioPct (100%) 高于官方 (97%) 时不应误报 BHM 动态限容
        let spPower: [[String: Any]] = [[
            "_name": "spbattery_information",
            "sppower_battery_health_info": [
                "sppower_battery_health": "Good",
                "sppower_battery_health_maximum_capacity": "97%",
            ],
        ]]
        let higherRaw = MacCheckEngine.buildBatteryResult(ioDict: [
            "CycleCount": 10,
            "DesignCapacity": 4000,
            "AppleRawMaxCapacity": 4100,
        ], spPowerInfo: spPower)
        XCTAssertFalse(higherRaw.items[1].summary.contains("限容"))
        XCTAssertFalse(higherRaw.items[1].details.contains(where: { $0.value.contains("动态限容") }))

        // 官方 97%、实际充至 80% 时应识别动态限容
        let bhmActive = MacCheckEngine.buildBatteryResult(ioDict: [
            "CycleCount": 10,
            "DesignCapacity": 4000,
            "AppleRawMaxCapacity": 3200,
        ], spPowerInfo: spPower)
        XCTAssertTrue(bhmActive.items[1].summary.contains("限容"))
    }

    func testStorageSmartMissingDoesNotPassAndDetectsDriveConflict() {
        let prevPref = L10n.preference
        L10n.preference = "zh"
        defer { L10n.preference = prevPref }

        // 两路 SMART 均无数据时不可默认 .pass
        let missing = MacCheckEngine.buildStorageProbe(
            totalBytes: 500_000_000_000,
            rawAvailBytes: 200_000_000_000,
            importantAvailBytes: 220_000_000_000,
            smart: nil,
            nvmeInfo: nil
        )
        XCTAssertEqual(missing.item.status, .warning)
        XCTAssertTrue(missing.item.summary.contains("未测"))

        // C 层与 system_profiler 盘标识冲突时应提示核对且不判 .pass
        var smart = CMNVMeSmart()
        smart.valid = 1
        smart.is_internal = 1
        smart.percentage_used = 5
        smart.available_spare = 100
        smart.available_spare_threshold = 10
        withUnsafeMutableBytes(of: &smart.bsd_name) { ptr in
            _ = "disk2".utf8CString.withUnsafeBytes { memcpy(ptr.baseAddress!, $0.baseAddress!, min(ptr.count, $0.count)) }
        }
        let sp: [[String: Any]] = [[
            "_items": [[
                "bsd_name": "disk0",
                "smart_status": "Verified",
                "size_in_bytes": 500_000_000_000,
            ]],
        ]]
        let conflict = MacCheckEngine.buildStorageProbe(
            totalBytes: 500_000_000_000,
            rawAvailBytes: 200_000_000_000,
            importantAvailBytes: 220_000_000_000,
            smart: smart,
            nvmeInfo: sp
        )
        XCTAssertEqual(conflict.item.status, .warning)
        XCTAssertTrue(conflict.item.summary.contains("未对齐"))
    }

    func testAIAdvisor128GBBudgetDoesNotRecommend235BAsSmooth() {
        let tiers128 = MCAIAdvisor.evaluate(totalMemoryGB: 128, isAppleSilicon: true)
        XCTAssertEqual(MCAIAdvisor.usableBudgetGB(totalMemoryGB: 128, isAppleSilicon: true), 96)
        XCTAssertEqual(tiers128.first(where: { $0.id == "120b" })?.fit, .smooth)
        XCTAssertEqual(tiers128.first(where: { $0.id == "235b" })?.fit, .insufficient)
        XCTAssertEqual(tiers128.first(where: { $0.id == "671b" })?.fit, .insufficient)
    }

    func testHistoryStoreLoadResultPreservesCorruptFileAndExportGating() async throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("popbar-mc-corrupt-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        if case .notFound = MCHistoryStore.loadResult(from: tmp) {
            // expected
        } else {
            XCTFail("不存在的历史文件应返回 .notFound")
        }

        try Data("{\"corrupt\": true".utf8).write(to: tmp)
        if case .failed = MCHistoryStore.loadResult(from: tmp) {
            // expected
        } else {
            XCTFail("损坏 JSON 必须返回 .failed 避免覆盖原文件")
        }

        await MainActor.run {
            let model = MacCheckModel()
            model.loadHistory(from: tmp)
            XCTAssertNotNil(model.historyLoadError)
            XCTAssertFalse(model.canExportOrSave)
        }
    }

    @MainActor
    func testInteractiveSummaryCountsSkippedSeparatelyAndOverviewPrimaryItem() {
        let prevPref = L10n.preference
        L10n.preference = "zh"
        defer { L10n.preference = prevPref }

        let items = [
            MCCheckItem(id: "security.serial", category: .security, title: "序列号", status: .pass, summary: "序列号一致"),
            MCCheckItem(id: "security.mdm", category: .security, title: "MDM", status: .critical, summary: "存在 MDM 监管"),
            MCCheckItem(id: MCInteractiveKind.touchID.resultID, category: .interactive, title: "Touch ID", status: .skipped, summary: "已跳过"),
        ]
        let rep = MCReport(generatedAt: Date(), appVersion: "3.9.2", profile: nil, items: items)
        let sum = MCReportContent.interactiveSummary(for: rep)
        XCTAssertEqual(sum.tested, 0, "跳过项不能算作已实测")
        XCTAssertEqual(sum.skipped, 1)
        XCTAssertEqual(sum.pending, MCInteractiveKind.allCases.count - 1)

        let md = MCReportMarkdown.render(rep)
        XCTAssertTrue(md.contains("跳过 1 项"))
        XCTAssertTrue(md.contains("已实测 0 / \(MCInteractiveKind.allCases.count)"))

        let model = MacCheckModel()
        model.applyFullProbeResult(MacCheckEngine.FullProbeResult(
            profile: MCDeviceProfile(
                marketingName: "Mac", modelIdentifier: "Mac17,3", chip: "Apple M5",
                architecture: "Apple Silicon (arm64)", physicalCores: 10, pCores: 4, eCores: 6,
                memoryBytes: 16 * 1_073_741_824, macOSVersion: "macOS 26.5.2",
                serialNumber: "SN", modelYear: "2025", hardwareUUID: "UUID", scanElapsedMs: 10
            ),
            items: items,
            batteryCycles: nil,
            batteryHealthPct: nil,
            ssdWearPct: nil
        ))
        XCTAssertTrue(model.canExportOrSave)
        XCTAssertEqual(model.primaryItem(for: .security)?.summary, "存在 MDM 监管")
    }

    func testStressKernelProducesDependentNonZeroOutputAndDiskCancelCleansUp() async throws {
        let a = MCStressKernel.runBatch(seed: 0.001, count: 10_000)
        let b = MCStressKernel.runBatch(seed: 0.002, count: 10_000)
        XCTAssertEqual(a.ops, 10_000)
        XCTAssertNotEqual(a.result.bitPattern, 0)
        XCTAssertNotEqual(a.result.bitPattern, b.result.bitPattern)

        // 临时目录测速 16 MiB 并立即取消，验证旧任务不会发布结果且临时文件清理干净
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("popbar-disk-cancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        await MainActor.run {
            let disk = MCDiskSpeedModel()
            disk.tempDirectoryURL = tmpDir
            disk.sizeMB = 16
            disk.start()
            disk.cancel()
            XCTAssertFalse(disk.running)
            XCTAssertFalse(disk.finished)
        }
        try await Task.sleep(nanoseconds: 600_000_000)
        let leftover = try FileManager.default.contentsOfDirectory(atPath: tmpDir.path)
        XCTAssertTrue(leftover.isEmpty, "取消测速后应清理所有临时文件，残留：\(leftover)")
    }
}
