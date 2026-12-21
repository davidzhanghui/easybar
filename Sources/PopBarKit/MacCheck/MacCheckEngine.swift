import CMetrics
import CoreWLAN
import Foundation
import IOKit
import PopBarCore

/// 高性能两阶段硬件探测引擎：
/// - Phase 1（亚毫秒级，0 子进程）：sysctl + IOKit（序列号/机型名/电池/NVMe SMART）+ CoreWLAN + /etc/hosts 绕过检查 + 磁盘空间
/// - Phase 2（全并发 TaskGroup）：单次合并调用 `system_profiler`（6 类数据一次拉取）并行 `profiles` / `defaults`
enum MacCheckEngine {

    struct FastProbeResult: Sendable {
        var profile: MCDeviceProfile
        var rawModelIdentifier: String = ""
        var items: [MCCheckItem]
        var batteryCycles: Int?
        var batteryHealthPct: Int?
        var ssdWearPct: Int?
    }

    struct FullProbeResult: Sendable {
        var profile: MCDeviceProfile
        var items: [MCCheckItem]
        var batteryCycles: Int?
        var batteryHealthPct: Int?
        var ssdWearPct: Int?
    }

    // MARK: - Phase 1：原生零子进程极速探测（通常 < 15ms）

    static func runFastProbe() -> FastProbeResult {
        let t0 = DispatchTime.now().uptimeNanoseconds

        let chip = sysctlString("machdep.cpu.brand_string")
        let modelID = sysctlString("hw.model")
        let physCores = sysctlInt("hw.physicalcpu")
        let pCores = sysctlInt("hw.perflevel0.physicalcpu")
        let eCores = sysctlInt("hw.perflevel1.physicalcpu")
        let pCoreLabel = sysctlString("hw.perflevel0.name")
        let eCoreLabel = sysctlString("hw.perflevel1.name")
        let memBytes = ProcessInfo.processInfo.physicalMemory
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        #if arch(arm64)
        let arch = "Apple Silicon (arm64)"
        #else
        let arch = sysctlInt("sysctl.proc_translated") == 1 ? "Apple Silicon (Rosetta)" : "Intel (x86_64)"
        #endif

        let ioPlatform = readPlatformExpertInfo()
        let rawProduct = readIORegistryProductName() ?? friendlyModelFallback(modelID: modelID, chip: chip)
        let productName = localizeMarketingName(rawProduct)
        let serialInfo = MCSerialDecoder.decode(ioPlatform.serial)
        let yearText = inferModelYear(productName: rawProduct, serialInfo: serialInfo)

        let profile = MCDeviceProfile(
            marketingName: productName,
            modelIdentifier: modelID.isEmpty ? L10n.t("未知", "Unknown") : modelID,
            chip: chip.isEmpty ? L10n.t("未知芯片", "Unknown Chip") : chip,
            architecture: arch,
            physicalCores: physCores,
            pCores: pCores,
            eCores: eCores,
            memoryBytes: memBytes,
            macOSVersion: "macOS \(osVer)",
            serialNumber: ioPlatform.serial,
            modelYear: yearText,
            hardwareUUID: ioPlatform.uuid,
            scanElapsedMs: elapsedMs(since: t0),
            pCoreLabel: pCoreLabel.isEmpty ? nil : pCoreLabel,
            eCoreLabel: eCoreLabel.isEmpty ? nil : eCoreLabel
        )

        var items: [MCCheckItem] = []
        items.append(buildSpecsItem(profile: profile, serialInfo: serialInfo))

        let battery = probeBatteryNative()
        items.append(contentsOf: battery.items)

        let storage = probeStorageNative(nvmeInfo: nil)
        items.append(storage.item)

        items.append(probeWiFiNative())

        return FastProbeResult(
            profile: profile,
            rawModelIdentifier: modelID,
            items: items,
            batteryCycles: battery.cycles,
            batteryHealthPct: battery.healthPct,
            ssdWearPct: storage.wearPct
        )
    }

    // MARK: - Phase 2：并发外部探测（单次合并 system_profiler + 并行 profiles/defaults）

    static func runFullProbe(reusing fastInput: FastProbeResult? = nil) async -> FullProbeResult {
        let t0 = DispatchTime.now().uptimeNanoseconds

        let fastTask: Task<FastProbeResult, Never>? = fastInput == nil
            ? Task.detached(priority: .userInitiated) { runFastProbe() }
            : nil
        // 关键性能点：将多类 system_profiler 合并为一次进程调用与一次 JSON 解析，较串行调用提速 3–5 倍
        // macOS 26+ 已弃用 SPUSBDataType 并改由 SPUSBHostDataType 输出 USB 总线与设备
        let usbDataType = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
            ? "SPUSBHostDataType"
            : "SPUSBDataType"
        let spTask = Task.detached(priority: .userInitiated) {
            Shell.run(
                "/usr/sbin/system_profiler",
                [
                    "SPHardwareDataType",
                    "SPiBridgeDataType",
                    "SPPowerDataType",
                    "SPNVMeDataType",
                    "SPBluetoothDataType",
                    usbDataType,
                    "SPThunderboltDataType",
                    "-json",
                ],
                timeout: 12,
                maxOutput: 8 << 20
            )
        }
        let mdmTask = Task.detached(priority: .userInitiated) {
            Shell.run("/usr/bin/profiles", ["status", "-type", "enrollment"], timeout: 5)
        }
        let icloudTask = Task.detached(priority: .userInitiated) {
            Shell.run("/usr/bin/defaults", ["read", "MobileMeAccounts", "Accounts"], timeout: 5)
        }

        let fast: FastProbeResult
        if let fastInput {
            fast = fastInput
        } else if let fastTask {
            fast = await fastTask.value
        } else {
            fast = runFastProbe()
        }
        let spOut = await spTask.value
        let mdmOut = await mdmTask.value
        let icloudOut = await icloudTask.value

        let spValid = spOut.ok && !spOut.truncated
        let spJSON: [String: Any] = spValid
            ? ((try? JSONSerialization.jsonObject(with: spOut.stdout)) as? [String: Any] ?? [:])
            : [:]
        let spParsedValid = spValid && !spJSON.isEmpty

        // 用 SPHardwareDataType 校准机型名称、芯片名（防 Rosetta 下显示 VirtualApple）与序列号
        var profile = fast.profile
        let hwDict = (spJSON["SPHardwareDataType"] as? [[String: Any]])?.first ?? [:]
        if let spName = hwDict["machine_name"] as? String, !spName.isEmpty,
           profile.marketingName == profile.modelIdentifier || fast.rawModelIdentifier.isEmpty {
            profile.marketingName = localizeMarketingName(spName)
        }
        if profile.modelIdentifier == L10n.t("未知", "Unknown"),
           let spModel = (hwDict["machine_model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !spModel.isEmpty {
            profile.modelIdentifier = spModel
        }
        if let chipType = (hwDict["chip_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !chipType.isEmpty, chipType.lowercased() != "unknown" {
            profile.chip = chipType
        } else if let cpuType = (hwDict["cpu_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !cpuType.isEmpty, cpuType.lowercased() != "unknown",
                  profile.chip.isEmpty || profile.chip.contains("VirtualApple") {
            profile.chip = cpuType
        }
        if profile.serialNumber.isEmpty, let sn = hwDict["serial_number"] as? String {
            profile.serialNumber = sn
        }
        profile.scanElapsedMs = fast.profile.scanElapsedMs + elapsedMs(since: t0)

        let serialInfo = MCSerialDecoder.decode(profile.serialNumber)
        var items: [MCCheckItem] = []

        // 1. 硬件规格
        items.append(buildSpecsItem(profile: profile, serialInfo: serialInfo, hwDict: hwDict))

        // 2. 电池（结合 Phase 2 SPPowerDataType 官方最大容量口径 + 原生 IOKit 底层遥测）
        let battery = probeBatteryNative(spPowerInfo: spJSON["SPPowerDataType"] as? [[String: Any]])
        items.append(contentsOf: battery.items)

        // 3. 安全与锁定（双源防篡改序列号/机型 + 安全芯片 + MDM & 绕过痕迹 + Apple ID + 激活锁）
        let ioSerial = fast.profile.serialNumber
        let appleIDState = evaluateAppleIDState(icloudOut)
        items.append(contentsOf: buildSecurityItems(
            profile: profile,
            ioSerial: ioSerial,
            ioModel: fast.rawModelIdentifier,
            serialInfo: serialInfo,
            hwDict: hwDict,
            spJSON: spJSON,
            spValid: spParsedValid,
            mdmOutput: mdmOut.text,
            appleIDState: appleIDState
        ))

        // 4. 存储与 NVMe SMART（IOKit C 直读 + SPNVMeDataType 合并 TRIM / SMART 状态）
        let storage = probeStorageNative(nvmeInfo: spJSON["SPNVMeDataType"] as? [[String: Any]])
        items.append(storage.item)

        // 5. 网络（复用 Phase 1 原生 CoreWLAN Wi-Fi + SPBluetoothDataType 蓝牙）
        if let wifi = fast.items.first(where: { $0.id == "network.wifi" }) {
            items.append(wifi)
        } else {
            items.append(probeWiFiNative())
        }
        items.append(buildBluetoothItem(spJSON: spJSON))

        // 6. 接口（USB + Thunderbolt）
        items.append(buildPortsItem(spJSON: spJSON))

        return FullProbeResult(
            profile: profile,
            items: items,
            batteryCycles: battery.cycles,
            batteryHealthPct: battery.healthPct,
            ssdWearPct: storage.wearPct
        )
    }

    // MARK: - 1. 硬件规格

    private static func buildSpecsItem(
        profile: MCDeviceProfile,
        serialInfo: MCSerialInfo,
        hwDict: [String: Any] = [:]
    ) -> MCCheckItem {
        var details: [MCDetailPair] = [
            .init(L10n.t("机型名称", "Model Name"), profile.marketingName),
            .init(L10n.t("机型标识", "Model Identifier"), profile.modelIdentifier, mono: true),
            .init(L10n.t("芯片", "Chip"), profile.chip),
            .init(L10n.t("架构", "Architecture"), profile.architecture),
        ]
        if !profile.coreTopologyDisplay.isEmpty {
            details.append(.init(L10n.t("处理器核心", "CPU Cores"), profile.coreTopologyDisplay))
        }
        details.append(.init(L10n.t("物理内存", "Memory"), profile.memoryDisplay))
        details.append(.init(L10n.t("系统版本", "macOS"), profile.macOSVersion))
        if !profile.modelYear.isEmpty {
            details.append(.init(L10n.t("推算年款", "Model Year"), profile.modelYear))
            if let age = MCSerialDecoder.estimatedAgeText(modelYear: profile.modelYear) {
                details.append(.init(L10n.t("预计机龄", "Estimated Age"), age))
            }
        }
        if !profile.serialNumber.isEmpty {
            details.append(.init(L10n.t("序列号", "Serial Number"), profile.serialNumber, mono: true))
        }
        if let modelNum = hwDict["model_number"] as? String, !modelNum.isEmpty {
            details.append(.init(L10n.t("型号编号", "Part Number"), modelNum, mono: true))
            if let region = MCSerialDecoder.regionLabel(forPartNumber: modelNum) {
                details.append(.init(L10n.t("销售地区", "Sales Region"), region))
            }
        }
        if let year = serialInfo.estimatedYear, let week = serialInfo.estimatedWeek {
            details.append(.init(L10n.t("出厂批次", "Manufacture Batch"), L10n.t("\(year) 年第 \(week) 周", "Year \(year), Week \(week)")))
        }
        if let factory = serialInfo.factory {
            details.append(.init(L10n.t("代工厂", "Factory"), factory))
        }
        if !profile.hardwareUUID.isEmpty {
            details.append(.init(L10n.t("硬件 UUID", "Hardware UUID"), profile.hardwareUUID, mono: true))
        }

        return MCCheckItem(
            id: "specs.overview",
            category: .specs,
            title: L10n.t("硬件基础规格", "Hardware Specification"),
            status: .pass,
            summary: "\(profile.chip) · \(profile.memoryDisplay) · \(profile.modelIdentifier)",
            details: details
        )
    }

    // MARK: - 2. 电池（纯 IOKit AppleSmartBattery 直读，零子进程）

    struct NativeBatteryResult {
        var items: [MCCheckItem]
        var cycles: Int?
        var healthPct: Int?
    }

    /// 从 `SPPowerDataType` 提取 macOS 官方“最大容量”百分比、健康状态与电池序列号
    static func parseSystemBatteryHealth(from spPowerInfo: [[String: Any]]?) -> (maxCapacityPct: Int?, condition: String?, serial: String?) {
        guard let list = spPowerInfo else { return (nil, nil, nil) }
        guard let batteryEntry = list.first(where: {
            ($0["_name"] as? String) == "spbattery_information" || $0["sppower_battery_health_info"] != nil
        }) else {
            return (nil, nil, nil)
        }
        let healthInfo = batteryEntry["sppower_battery_health_info"] as? [String: Any]
        let modelInfo = batteryEntry["sppower_battery_model_info"] as? [String: Any]

        var maxPct: Int? = nil
        if let n = healthInfo?["sppower_battery_health_maximum_capacity"] as? Int {
            maxPct = min(100, max(1, n))
        } else if let s = healthInfo?["sppower_battery_health_maximum_capacity"] as? String {
            let digits = s.filter(\.isNumber)
            if let n = Int(digits) {
                maxPct = min(100, max(1, n))
            }
        }
        let condition = (healthInfo?["sppower_battery_health"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let serial = (modelInfo?["sppower_battery_serial_number"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            maxPct,
            (condition?.isEmpty == false) ? condition : nil,
            (serial?.isEmpty == false) ? serial : nil
        )
    }

    private static func probeBatteryNative(spPowerInfo: [[String: Any]]? = nil) -> NativeBatteryResult {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else {
            return NativeBatteryResult(
                items: [MCCheckItem(
                    id: "battery.status",
                    category: .battery,
                    title: L10n.t("电池状态", "Battery"),
                    status: .unsupported,
                    summary: L10n.t("台式 Mac 无内置电池", "Desktop Mac without an internal battery")
                )],
                cycles: nil,
                healthPct: nil
            )
        }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = propsRef?.takeRetainedValue() as? [String: Any] else {
            return NativeBatteryResult(
                items: [MCCheckItem(
                    id: "battery.status",
                    category: .battery,
                    title: L10n.t("电池状态", "Battery"),
                    status: .warning,
                    summary: L10n.t("未能读取电池传感器属性", "Unable to read battery sensor properties")
                )],
                cycles: nil,
                healthPct: nil
            )
        }
        return buildBatteryResult(ioDict: dict, spPowerInfo: spPowerInfo)
    }

    static func buildBatteryResult(ioDict dict: [String: Any], spPowerInfo: [[String: Any]]? = nil) -> NativeBatteryResult {
        let spHealth = parseSystemBatteryHealth(from: spPowerInfo)
        let cycles: Int? = {
            if let c = dict["CycleCount"] as? Int, c >= 0 { return c }
            return nil
        }()
        let designCyclesRaw = dict["DesignCycleCount9C"] as? Int ?? 0
        let designCycles = designCyclesRaw > 0 ? designCyclesRaw : 1000
        let designCap: Int? = {
            if let d = dict["DesignCapacity"] as? Int, d > 0 { return d }
            return nil
        }()
        // Apple Silicon 上 AppleRawMaxCapacity 为真实 mAh；MaxCapacity 常为百分比 100
        let rawMaxCap: Int? = {
            if let v = dict["AppleRawMaxCapacity"] as? Int, v > 0 { return v }
            if let v = dict["NominalChargeCapacity"] as? Int, v > 0 { return v }
            if let v = dict["MaxCapacity"] as? Int, v > 100 { return v }
            return nil
        }()
        let rawCurCap: Int? = {
            if let v = dict["AppleRawCurrentCapacity"] as? Int, v >= 0 { return v }
            return nil
        }()
        let currentPct: Int? = {
            if let p = dict["CurrentCapacity"] as? Int, (0...100).contains(p) { return p }
            if let c = rawCurCap, let m = rawMaxCap, m > 0 {
                return min(100, max(0, Int((Double(c) * 100.0 / Double(m)).rounded())))
            }
            return nil
        }()
        let tempRaw = dict["Temperature"] as? Int ?? 0
        let tempC = tempRaw > 0 ? Double(tempRaw) / 100.0 : nil
        let voltageMv = dict["Voltage"] as? Int ?? 0
        let isCharging = dict["IsCharging"] as? Bool
        let extConnected = dict["ExternalConnected"] as? Bool
        let ioSerial = (dict["BatterySerialNumber"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let batteryDataSerial = ((dict["BatteryData"] as? [String: Any])?["Serial"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let batterySerial = !ioSerial.isEmpty ? ioSerial : (!batteryDataSerial.isEmpty ? batteryDataSerial : (spHealth.serial ?? ""))
        let adapterDict = dict["AdapterDetails"] as? [String: Any]
        let adapterWatts = adapterDict?["Watts"] as? Int

        let rawMaxRatioPct: Int? = {
            guard let designCap, let rawMaxCap, designCap > 0, rawMaxCap > 0 else { return nil }
            return min(100, max(1, Int((Double(rawMaxCap) * 100.0 / Double(designCap)).rounded())))
        }()
        let officialHealthPct = spHealth.maxCapacityPct
        let healthPct = officialHealthPct ?? rawMaxRatioPct

        let cycleWarnThreshold = Int((Double(designCycles) * 0.8).rounded())
        let cycleMidThreshold = Int((Double(designCycles) * 0.4).rounded())
        let cycleStatus: MCStatus
        let cycleSummary: String
        var cycleDetails: [MCDetailPair] = []
        if let cycles {
            cycleStatus = cycles >= cycleWarnThreshold ? .warning : .pass
            if cycles >= cycleWarnThreshold {
                cycleSummary = L10n.t("循环 \(cycles) 次，已接近设计寿命上限（\(designCycles) 次）", "\(cycles) cycles, approaching the \(designCycles)-cycle rating")
            } else if cycles >= cycleMidThreshold {
                cycleSummary = L10n.t("循环 \(cycles) 次，属于中度使用", "\(cycles) cycles, moderate usage")
            } else {
                cycleSummary = L10n.t("循环 \(cycles) 次，损耗较轻", "\(cycles) cycles, light wear")
            }
            let usedCycleRatio = String(format: "%.1f%%", Double(cycles) * 100.0 / Double(designCycles))
            cycleDetails.append(.init(L10n.t("循环次数", "Cycle Count"), "\(cycles)"))
            cycleDetails.append(.init(L10n.t("设计循环上限", "Rated Cycle Limit"), L10n.t("\(designCycles) 次", "\(designCycles) cycles")))
            cycleDetails.append(.init(L10n.t("已用循环比例", "Cycle Usage"), usedCycleRatio))
        } else {
            cycleStatus = .warning
            cycleSummary = L10n.t("未能读取电池循环次数", "Unable to read battery cycle count")
            cycleDetails.append(.init(L10n.t("循环次数", "Cycle Count"), L10n.t("未知", "Unknown")))
            cycleDetails.append(.init(L10n.t("设计循环上限", "Rated Cycle Limit"), L10n.t("\(designCycles) 次", "\(designCycles) cycles")))
        }

        let conditionLower = (spHealth.condition ?? "").lowercased()
        let isConditionAbnormal = !conditionLower.isEmpty && conditionLower != "good" && conditionLower != "normal"
        let healthStatus: MCStatus
        let healthSummary: String
        if let healthPct {
            healthStatus = (isConditionAbnormal || healthPct < 75) ? .critical : (healthPct < 82 ? .warning : .pass)
            if isConditionAbnormal || healthPct < 75 {
                healthSummary = L10n.t("健康度 \(healthPct)%，建议检修或更换电池", "Health \(healthPct)%, battery service recommended")
            } else if healthPct < 82 {
                healthSummary = L10n.t("健康度 \(healthPct)%，已出现明显衰减", "Health \(healthPct)%, noticeable wear")
            } else if let official = officialHealthPct, let raw = rawMaxRatioPct, official - raw >= 2 {
                healthSummary = L10n.t(
                    "系统最大容量 \(official)%（当前限容充至 \(raw)%），状态良好",
                    "System capacity \(official)% (currently capped at \(raw)%), good condition"
                )
            } else if officialHealthPct != nil {
                healthSummary = L10n.t("系统最大容量 \(healthPct)%，状态良好", "System capacity \(healthPct)%, good condition")
            } else {
                healthSummary = L10n.t("原始容量估算 \(healthPct)%，状态良好", "Estimated capacity \(healthPct)%, good condition")
            }
        } else if isConditionAbnormal {
            healthStatus = .critical
            healthSummary = L10n.t("电池状态异常（\(spHealth.condition ?? "")），建议检修", "Battery condition abnormal (\(spHealth.condition ?? ""))")
        } else {
            healthStatus = .warning
            healthSummary = L10n.t("未能读取电池容量健康度", "Unable to read battery maximum capacity")
        }

        var healthDetails: [MCDetailPair] = []
        if let official = officialHealthPct {
            healthDetails.append(.init(L10n.t("系统最大容量（官方）", "System Max Capacity"), "\(official)%"))
            if let raw = rawMaxRatioPct, official - raw >= 2 {
                healthDetails.append(.init(
                    L10n.t("实际满充比例", "Effective Full Charge"),
                    L10n.t("\(raw)%（受电池健康管理动态限容影响）", "\(raw)% (throttled by Battery Health Management)")
                ))
            } else if let raw = rawMaxRatioPct {
                healthDetails.append(.init(L10n.t("原始容量估算（mAh 比值）", "Estimated Ratio (mAh)"), "\(raw)%"))
            }
        } else if let raw = rawMaxRatioPct {
            healthDetails.append(.init(L10n.t("原始容量估算（mAh 比值）", "Estimated Capacity (mAh Ratio)"), "\(raw)%"))
        } else {
            healthDetails.append(.init(L10n.t("最大容量健康度", "Maximum Capacity"), L10n.t("未知", "Unknown")))
        }
        if let cond = spHealth.condition {
            let localizedCond: String
            if conditionLower == "good" || conditionLower == "normal" {
                localizedCond = L10n.t("正常", "Normal")
            } else {
                localizedCond = cond
            }
            healthDetails.append(.init(L10n.t("电池状态", "Condition"), localizedCond))
        }
        if let currentPct {
            healthDetails.append(.init(L10n.t("当前电量", "Current Charge"), "\(currentPct)%"))
        }
        if let rawMaxCap {
            healthDetails.append(.init(L10n.t("当前满充容量", "Full Charge Capacity"), "\(rawMaxCap) mAh"))
        }
        if let designCap {
            healthDetails.append(.init(L10n.t("出厂设计容量", "Design Capacity"), "\(designCap) mAh"))
        }
        if isCharging != nil || extConnected != nil {
            let powerText = (isCharging == true)
                ? L10n.t("充电中", "Charging")
                : ((extConnected == true) ? L10n.t("已接外接电源", "AC Connected") : L10n.t("电池供电", "On Battery"))
            healthDetails.append(.init(L10n.t("电源状态", "Power State"), powerText))
        }
        if let tempC {
            healthDetails.append(.init(L10n.t("电池温度", "Temperature"), String(format: "%.1f °C", tempC)))
        }
        if voltageMv > 0 {
            healthDetails.append(.init(L10n.t("当前电压", "Voltage"), String(format: "%.2f V", Double(voltageMv) / 1000.0)))
        }
        if let adapterWatts, adapterWatts > 0 {
            healthDetails.append(.init(L10n.t("适配器功率", "Adapter Power"), "\(adapterWatts) W"))
        }
        if !batterySerial.isEmpty {
            healthDetails.append(.init(L10n.t("电池序列号", "Battery Serial"), batterySerial, mono: true))
        }

        let itemCycle = MCCheckItem(
            id: "battery.cycles",
            category: .battery,
            title: L10n.t("电池循环次数", "Battery Cycle Count"),
            status: cycleStatus,
            summary: cycleSummary,
            details: cycleDetails
        )
        let itemHealth = MCCheckItem(
            id: "battery.health",
            category: .battery,
            title: L10n.t("电池容量与状态", "Battery Health & Power"),
            status: healthStatus,
            summary: healthSummary,
            details: healthDetails
        )
        return NativeBatteryResult(items: [itemCycle, itemHealth], cycles: cycles, healthPct: healthPct)
    }

    // MARK: - 3. 安全与锁定（MDM、绕过痕迹、激活锁、Apple ID、安全芯片、序列号）

    struct MDMBypassCheck: Sendable, Equatable {
        var blockedHostsLines: [String] = []
        var forgedMarkerFiles: [String] = []
        var suspicious: Bool { !blockedHostsLines.isEmpty || !forgedMarkerFiles.isEmpty }
    }

    static let mdmProtectedHosts: Set<String> = [
        "deviceenrollment.apple.com",
        "mdmenrollment.apple.com",
        "iprofiles.apple.com",
        "acmdm.apple.com",
    ]

    /// 纯函数解析 `/etc/hosts`，检出重定向 Apple MDM/DEP 注册域名的有效行
    static func detectBlockedMDMHosts(in hostsText: String) -> [String] {
        var matched: [String] = []
        for rawLine in hostsText.split(whereSeparator: \.isNewline) {
            let clean = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let parts = clean.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let domains = parts.dropFirst().map { tok -> String in
                let lower = tok.lowercased()
                return lower.hasSuffix(".") ? String(lower.dropLast()) : lower
            }
            if domains.contains(where: { mdmProtectedHosts.contains($0) }) {
                matched.append(String(clean).trimmingCharacters(in: .whitespaces))
            }
        }
        return matched
    }

    private static func checkMDMBypass(mdmEnrolled: Bool?) -> MDMBypassCheck {
        var out = MDMBypassCheck()
        if let hosts = try? String(contentsOfFile: "/etc/hosts", encoding: .utf8) {
            out.blockedHostsLines = detectBlockedMDMHosts(in: hosts)
        }
        let dir = "/var/db/ConfigurationProfiles/Settings"
        let fm = FileManager.default
        let hasInstalled = fm.fileExists(atPath: "\(dir)/.cloudConfigProfileInstalled")
        let hasNotFound = fm.fileExists(atPath: "\(dir)/.cloudConfigRecordNotFound")
        if hasInstalled && hasNotFound && mdmEnrolled != true {
            out.forgedMarkerFiles = [".cloudConfigProfileInstalled", ".cloudConfigRecordNotFound"]
        }
        return out
    }

    private static func parseYesNoFlag(in text: String, after marker: String) -> Bool? {
        guard let r = text.range(of: marker) else { return nil }
        let tail = text[r.upperBound...].trimmingCharacters(in: .whitespaces)
        if tail.hasPrefix("Yes") { return true }
        if tail.hasPrefix("No") { return false }
        return nil
    }

    enum MCAppleIDState: Sendable, Equatable {
        case signedIn
        case signedOut
        case unknown(String?)
    }

    static func evaluateAppleIDState(_ out: Shell.Output) -> MCAppleIDState {
        if out.truncated {
            return .unknown(L10n.t("账户输出被截断", "Account output truncated"))
        }
        switch out.status {
        case .exited(0):
            let trimmed = out.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.contains("AccountID") {
                return .signedIn
            }
            if trimmed == "()" || trimmed.isEmpty {
                return .signedOut
            }
            return .unknown(L10n.t("未识别的账户输出格式", "Unrecognized account output"))
        case .exited(1):
            let errLower = out.stderr.lowercased()
            if errLower.contains("does not exist") {
                return .signedOut
            }
            return .unknown(out.error)
        case .exited, .signaled, .timedOut, .spawnFailed:
            return .unknown(out.error)
        }
    }

    static func buildSerialIntegrityItem(
        ioSerial: String,
        spSerial: String,
        ioModel: String,
        spModel: String,
        spValid: Bool,
        serialInfo: MCSerialInfo
    ) -> MCCheckItem {
        let cleanIOSerial = ioSerial.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanIOModel = ioModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSPSerial = spValid ? spSerial.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let cleanSPModel = spValid ? spModel.trimmingCharacters(in: .whitespacesAndNewlines) : ""

        let serialBoth = !cleanIOSerial.isEmpty && !cleanSPSerial.isEmpty
        let serialMismatch = serialBoth && cleanIOSerial != cleanSPSerial
        let modelBoth = !cleanIOModel.isEmpty && !cleanSPModel.isEmpty
        let modelMismatch = modelBoth && cleanIOModel != cleanSPModel
        let displaySerial = !cleanIOSerial.isEmpty ? cleanIOSerial : cleanSPSerial

        let modelCheckValue: String = {
            if modelMismatch {
                return L10n.t("不一致（\(cleanIOModel) 与 \(cleanSPModel)）", "Mismatch (\(cleanIOModel) vs \(cleanSPModel))")
            }
            if modelBoth {
                return L10n.t("双源一致（\(cleanIOModel)）", "Verified match (\(cleanIOModel))")
            }
            let single = !cleanIOModel.isEmpty ? cleanIOModel : cleanSPModel
            if !single.isEmpty {
                return L10n.t("仅单源（\(single)，无法完成双源核验）", "Single source only (\(single); unverified)")
            }
            return L10n.t("未知（双源均未读到）", "Unknown (both sources unavailable)")
        }()

        var serialDetails: [MCDetailPair] = [
            .init(L10n.t("IOKit 序列号", "IOKit Serial"), cleanIOSerial.isEmpty ? L10n.t("未读到", "Unavailable") : cleanIOSerial, mono: !cleanIOSerial.isEmpty),
            .init(L10n.t("系统信息序列号", "System Profiler Serial"), !spValid ? L10n.t("读取失败或超时", "Read failed") : (cleanSPSerial.isEmpty ? L10n.t("未读到", "Unavailable") : cleanSPSerial), mono: spValid && !cleanSPSerial.isEmpty),
            .init(L10n.t("机型双源核对", "Model Cross-Check"), modelCheckValue),
        ]
        if !displaySerial.isEmpty {
            serialDetails.append(.init(
                L10n.t("编码格式", "Format"),
                serialInfo.isRandomized
                    ? L10n.t("10 位随机号（2021 年后新规）", "10-char randomized (2021+)")
                    : L10n.t("\(displaySerial.count) 位传统编码", "\(displaySerial.count)-char legacy")
            ))
        }
        if let y = serialInfo.estimatedYear, let w = serialInfo.estimatedWeek {
            serialDetails.append(.init(L10n.t("推算出厂时间", "Estimated Build"), L10n.t("\(y) 年第 \(w) 周", "Year \(y), Week \(w)")))
        }

        if serialMismatch || modelMismatch {
            return MCCheckItem(
                id: "security.serial",
                category: .security,
                title: L10n.t("序列号与机型防篡改核验", "Serial & Model Integrity"),
                status: .critical,
                summary: L10n.t("IOKit 与系统信息读取到的序列号或机型不一致，存在篡改风险", "IOKit and System Profiler disagree on serial or model identifier"),
                details: serialDetails,
                riskNotice: L10n.t(
                    "两条独立底层通道读取的序列号或机型标识不一致，可能存在软件伪造或主板刷写异常。请勿仅凭软件截图交易，务必与底壳镭雕及 Apple 官网核对。",
                    "Two independent low-level queries disagree on serial number or model ID, indicating possible spoofing or logic-board tampering. Verify against chassis engraving and Apple's website."
                )
            )
        }
        if serialBoth && modelBoth {
            return MCCheckItem(
                id: "security.serial",
                category: .security,
                title: L10n.t("序列号与机型防篡改核验", "Serial & Model Integrity"),
                status: .pass,
                summary: L10n.t("双源核验一致（\(displaySerial)），请与机身底壳及 Apple 官网保修页核对", "Cross-check passed (\(displaySerial)); verify with chassis engraving and Apple coverage"),
                details: serialDetails
            )
        }
        if !displaySerial.isEmpty {
            return MCCheckItem(
                id: "security.serial",
                category: .security,
                title: L10n.t("序列号与机型防篡改核验", "Serial & Model Integrity"),
                status: .warning,
                summary: L10n.t("仅单源读取到序列号或机型（\(displaySerial)），无法完成双源防篡改核验", "Only one source returned serial or model (\(displaySerial)); dual-source check incomplete"),
                details: serialDetails
            )
        }
        return MCCheckItem(
            id: "security.serial",
            category: .security,
            title: L10n.t("序列号与机型防篡改核验", "Serial & Model Integrity"),
            status: .warning,
            summary: L10n.t("未读取到主板序列号，存在换板或虚拟机环境风险", "Logic board serial missing; check for VM or board replacement"),
            details: serialDetails
        )
    }

    private static func buildSecurityItems(
        profile: MCDeviceProfile,
        ioSerial: String,
        ioModel: String,
        serialInfo: MCSerialInfo,
        hwDict: [String: Any],
        spJSON: [String: Any],
        spValid: Bool,
        mdmOutput: String,
        appleIDState: MCAppleIDState
    ) -> [MCCheckItem] {
        var out: [MCCheckItem] = []

        // 3.1 序列号与机型双源交叉防篡改核验（IOKit vs system_profiler）
        let spSerial = (hwDict["serial_number"] as? String) ?? ""
        let spModel = (hwDict["machine_model"] as? String) ?? ""
        out.append(buildSerialIntegrityItem(
            ioSerial: ioSerial,
            spSerial: spSerial,
            ioModel: ioModel,
            spModel: spModel,
            spValid: spValid,
            serialInfo: serialInfo
        ))

        // 3.2 安全芯片 / 启动安全性
        let iBridge = (spJSON["SPiBridgeDataType"] as? [[String: Any]])?.first
        let isArm = profile.architecture.contains("Apple Silicon")
        let secureTitle = L10n.t("安全芯片", "Security Chip")
        if isArm {
            out.append(MCCheckItem(
                id: "security.chip",
                category: .security,
                title: secureTitle,
                status: .pass,
                summary: L10n.t("Apple Silicon 内置安全隔区（Secure Enclave）", "Apple Silicon integrated Secure Enclave"),
                details: [.init(L10n.t("芯片类型", "Security Engine"), "Apple Silicon Secure Enclave")]
            ))
        } else if let model = iBridge?["ibridge_model_name"] as? String, !model.isEmpty {
            let boot = (iBridge?["ibridge_boot_uuid"] as? String) ?? ""
            var d: [MCDetailPair] = [.init(L10n.t("安全芯片", "Chip"), model)]
            if !boot.isEmpty { d.append(.init("Boot UUID", boot, mono: true)) }
            out.append(MCCheckItem(
                id: "security.chip",
                category: .security,
                title: secureTitle,
                status: .pass,
                summary: L10n.t("检测到 \(model)", "Detected \(model)"),
                details: d
            ))
        } else {
            out.append(MCCheckItem(
                id: "security.chip",
                category: .security,
                title: secureTitle,
                status: .unsupported,
                summary: L10n.t("未检测到独立 T2 安全芯片（老款 Intel 机型）", "No discrete T2 security chip (older Intel Mac)")
            ))
        }

        // 3.3 MDM 监管与绕过检测
        let dep = parseYesNoFlag(in: mdmOutput, after: "Enrolled via DEP:")
        let mdm = parseYesNoFlag(in: mdmOutput, after: "MDM enrollment:")
        let bypass = checkMDMBypass(mdmEnrolled: mdm)
        let mdmDetails: [MCDetailPair] = [
            .init(L10n.t("DEP 自动注册", "DEP Auto-Enrollment"), dep.map { $0 ? L10n.t("是", "Yes") : L10n.t("否", "No") } ?? L10n.t("未知", "Unknown")),
            .init(L10n.t("MDM 已监管", "MDM Enrolled"), mdm.map { $0 ? L10n.t("是", "Yes") : L10n.t("否", "No") } ?? L10n.t("未知", "Unknown")),
            .init(L10n.t("hosts 屏蔽注册域名", "Blocked MDM Hosts"), bypass.blockedHostsLines.isEmpty ? L10n.t("无", "None") : bypass.blockedHostsLines.joined(separator: L10n.semicolonSeparator)),
            .init(L10n.t("伪造云配置标记", "Forged Cloud Markers"), bypass.forgedMarkerFiles.isEmpty ? L10n.t("无", "None") : bypass.forgedMarkerFiles.joined(separator: L10n.listSeparator)),
        ]

        if mdm != true && bypass.suspicious {
            out.append(MCCheckItem(
                id: "security.mdm",
                category: .security,
                title: L10n.t("MDM 设备监管", "Device Management (MDM)"),
                status: .critical,
                summary: L10n.t("疑似存在脚本绕过 MDM 痕迹", "Suspected scripted MDM bypass traces found"),
                details: mdmDetails,
                riskNotice: L10n.t(
                    "本机表面显示未监管，但检测到 hosts 屏蔽 Apple 注册服务器或伪造的云配置标记。重装或升级系统后极可能重新锁回原企业管理，二手机交易请高度警惕。",
                    "This Mac appears unmanaged, yet hosts-file blocking or forged cloud-config markers were found. Reinstalling or updating macOS will likely re-lock it to an organization."
                )
            ))
        } else if mdm == true {
            out.append(MCCheckItem(
                id: "security.mdm",
                category: .security,
                title: L10n.t("MDM 设备监管", "Device Management (MDM)"),
                status: .critical,
                summary: L10n.t("此机处于企业或学校 MDM 监管之下", "Enrolled in organization MDM"),
                details: mdmDetails,
                riskNotice: L10n.t(
                    "该设备受远程 MDM 监管，管理方可施加限制或远程抹除，普通重装系统无法解除。购买前必须确认原机构已在 Apple Business Manager 解绑。",
                    "Managed by an organization’s MDM. Reinstalling macOS will not remove DEP enrollment. Require proof of release before buying."
                )
            ))
        } else if dep == true {
            out.append(MCCheckItem(
                id: "security.mdm",
                category: .security,
                title: L10n.t("MDM 设备监管", "Device Management (MDM)"),
                status: .warning,
                summary: L10n.t("存在 DEP 自动注册记录，重装联网后可能重新受管", "DEP record present; reinstalling online may re-enroll MDM"),
                details: mdmDetails,
                riskNotice: L10n.t(
                    "检测到 DEP 记录，抹掉重装系统时可能自动拉回企业监管。",
                    "DEP enrollment flag detected; erasing macOS may trigger automatic management."
                )
            ))
        } else if mdm == nil {
            out.append(MCCheckItem(
                id: "security.mdm",
                category: .security,
                title: L10n.t("MDM 设备监管", "Device Management (MDM)"),
                status: .warning,
                summary: L10n.t("未能确认 MDM 状态，请在系统设置中核查描述文件", "Couldn’t verify MDM status; check Profiles in System Settings"),
                details: mdmDetails
            ))
        } else {
            out.append(MCCheckItem(
                id: "security.mdm",
                category: .security,
                title: L10n.t("MDM 设备监管", "Device Management (MDM)"),
                status: .pass,
                summary: L10n.t("未受 MDM 监管，未发现绕过痕迹", "Not enrolled in MDM; no bypass traces found"),
                details: mdmDetails
            ))
        }

        // 3.4 激活锁（保留开启 / 关闭 / 未知三态，避免未知输出或查询失败导致误判）
        let lockRaw = spValid ? ((hwDict["activation_lock_status"] as? String) ?? "") : ""
        out.append(buildActivationLockItem(rawStatus: lockRaw, spValid: spValid, appleIDState: appleIDState))

        // 3.5 Apple ID 登录状态
        let appleIDItem: MCCheckItem = {
            switch appleIDState {
            case .signedIn:
                return MCCheckItem(
                    id: "security.appleID",
                    category: .security,
                    title: L10n.t("Apple ID 登录状态", "Apple ID Sign-In"),
                    status: .warning,
                    summary: L10n.t("当前系统已登录 Apple ID（自检属正常，二手机过户前请确认退出）", "An Apple ID is currently signed in (normal for self-check; sign out before resale)"),
                    details: [.init(L10n.t("iCloud 账户", "iCloud Account"), L10n.t("已登录", "Signed in"))]
                )
            case .signedOut:
                return MCCheckItem(
                    id: "security.appleID",
                    category: .security,
                    title: L10n.t("Apple ID 登录状态", "Apple ID Sign-In"),
                    status: .pass,
                    summary: L10n.t("未检测到已登录的 Apple ID", "No Apple ID signed in"),
                    details: [.init(L10n.t("iCloud 账户", "iCloud Account"), L10n.t("未登录", "Signed out"))]
                )
            case .unknown(let reason):
                var details: [MCDetailPair] = [.init(L10n.t("iCloud 账户", "iCloud Account"), L10n.t("未知", "Unknown"))]
                if let reason, !reason.isEmpty {
                    details.append(.init(L10n.t("查询异常", "Query Detail"), reason))
                }
                return MCCheckItem(
                    id: "security.appleID",
                    category: .security,
                    title: L10n.t("Apple ID 登录状态", "Apple ID Sign-In"),
                    status: .warning,
                    summary: L10n.t("未能确认本机 Apple ID 登录状态，请在系统设置核查", "Couldn’t verify local Apple ID status; check System Settings"),
                    details: details
                )
            }
        }()
        out.append(appleIDItem)

        return out
    }

    static func buildActivationLockItem(rawStatus: String, appleIDSignedIn: Bool) -> MCCheckItem {
        buildActivationLockItem(rawStatus: rawStatus, spValid: true, appleIDState: appleIDSignedIn ? .signedIn : .signedOut)
    }

    static func buildActivationLockItem(rawStatus: String, spValid: Bool = true, appleIDState: MCAppleIDState) -> MCCheckItem {
        let trimmed = rawStatus.trimmingCharacters(in: .whitespacesAndNewlines)
        guard spValid, !trimmed.isEmpty else {
            return MCCheckItem(
                id: "security.activationLock",
                category: .security,
                title: L10n.t("激活锁（查找我的 Mac）", "Activation Lock"),
                status: .warning,
                summary: L10n.t("未能读取激活锁状态，请在系统信息或设置中手动核查", "Unable to read Activation Lock status; check System Information"),
                details: [.init(L10n.t("系统原始状态", "Raw Status"), spValid ? L10n.t("空值", "Empty") : L10n.t("系统信息读取失败", "System Profiler failed"))]
            )
        }

        let lower = trimmed.lowercased()
        let isExplicitDisabled = lower.contains("disabled")
            || lower.contains("not_enabled")
            || lower.contains("not enabled")
            || lower == "off"
            || lower == "no"
            || lower == "false"
        if isExplicitDisabled {
            return MCCheckItem(
                id: "security.activationLock",
                category: .security,
                title: L10n.t("激活锁（查找我的 Mac）", "Activation Lock"),
                status: .pass,
                summary: L10n.t("激活锁已关闭", "Activation Lock is disabled"),
                details: [.init(L10n.t("系统原始状态", "Raw Status"), trimmed, mono: true)]
            )
        }

        let isExplicitEnabled = lower.contains("enabled") || lower == "on" || lower == "yes" || lower == "true"
        guard isExplicitEnabled else {
            return MCCheckItem(
                id: "security.activationLock",
                category: .security,
                title: L10n.t("激活锁（查找我的 Mac）", "Activation Lock"),
                status: .warning,
                summary: L10n.t("激活锁状态未知（\(trimmed)），无法确认是否关闭，请手动核查", "Activation Lock status unknown (\(trimmed)); verify manually"),
                details: [.init(L10n.t("系统原始状态", "Raw Status"), trimmed, mono: true)]
            )
        }

        switch appleIDState {
        case .signedIn:
            return MCCheckItem(
                id: "security.activationLock",
                category: .security,
                title: L10n.t("激活锁（查找我的 Mac）", "Activation Lock"),
                status: .warning,
                summary: L10n.t("激活锁已开启（本机已登录 Apple ID，但无法核验锁是否归属当前账号，二手机过户前必须确认关闭）",
                                "Activation Lock is enabled (local Apple ID signed in, though lock ownership cannot be verified locally; disable before resale)"),
                details: [.init(L10n.t("系统原始状态", "Raw Status"), trimmed, mono: true)],
                riskNotice: L10n.t("激活锁已开启。自检请确认绑定的正是本人账号；若为二手机交易，过户前必须让原机主退出 iCloud 并关闭「查找我的 Mac」，否则重装系统将要求输入原账号密码。",
                                   "Activation Lock is active. For resale, the previous owner must turn off Find My Mac before erasing, or macOS reinstall will ask for their Apple ID password.")
            )
        case .signedOut:
            return MCCheckItem(
                id: "security.activationLock",
                category: .security,
                title: L10n.t("激活锁（查找我的 Mac）", "Activation Lock"),
                status: .critical,
                summary: L10n.t("激活锁已开启且当前未登录 Apple ID，二手机交易高风险",
                                "Activation Lock is enabled with no local Apple ID signed in (high resale risk)"),
                details: [.init(L10n.t("系统原始状态", "Raw Status"), trimmed, mono: true)],
                riskNotice: L10n.t("当前系统未登录 Apple ID 却仍处于激活锁状态，重装系统将要求输入原机主 Apple ID 密码，二手机交易请勿直接付款。",
                                   "Activation Lock is active even though no Apple ID is signed in locally; erasing this Mac will require the previous owner's Apple ID.")
            )
        case .unknown(let reason):
            var details: [MCDetailPair] = [.init(L10n.t("系统原始状态", "Raw Status"), trimmed, mono: true)]
            if let reason, !reason.isEmpty {
                details.append(.init(L10n.t("Apple ID 查询", "Apple ID Check"), reason))
            }
            return MCCheckItem(
                id: "security.activationLock",
                category: .security,
                title: L10n.t("激活锁（查找我的 Mac）", "Activation Lock"),
                status: .warning,
                summary: L10n.t("激活锁已开启，且未能确认本机 Apple ID 登录状态，请手动核查归属",
                                "Activation Lock is enabled, and local Apple ID status could not be verified; verify ownership"),
                details: details,
                riskNotice: L10n.t("激活锁处于开启状态且无法读取本机 iCloud 账户。若为二手机交易，务必确认关闭「查找我的 Mac」后再付款。",
                                   "Activation Lock is enabled and local iCloud sign-in state is unknown. Verify Find My Mac is off before buying.")
            )
        }
    }

    // MARK: - 4. 存储与 NVMe SMART（纯 C IOKit 直读 + 卷容量）

    struct StorageProbeOut {
        var item: MCCheckItem
        var wearPct: Int?
    }

    private static func probeStorageNative(nvmeInfo: [[String: Any]]?) -> StorageProbeOut {
        var totalBytes: Int64 = 0
        var rawAvailBytes: Int64 = 0
        var importantAvailBytes: Int64 = 0
        let rootURL = URL(fileURLWithPath: "/")
        if let vals = try? rootURL.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
        ]) {
            totalBytes = Int64(vals.volumeTotalCapacity ?? 0)
            rawAvailBytes = Int64(vals.volumeAvailableCapacity ?? 0)
            importantAvailBytes = vals.volumeAvailableCapacityForImportantUsage ?? 0
        }

        var smart = CMNVMeSmart()
        let hasSmart = cm_read_nvme_smart(&smart) != 0
        return buildStorageProbe(
            totalBytes: totalBytes,
            rawAvailBytes: rawAvailBytes,
            importantAvailBytes: importantAvailBytes,
            smart: hasSmart ? smart : nil,
            nvmeInfo: nvmeInfo
        )
    }

    static func buildStorageProbe(
        totalBytes: Int64,
        rawAvailBytes: Int64,
        importantAvailBytes: Int64,
        smart: CMNVMeSmart?,
        nvmeInfo: [[String: Any]]?
    ) -> StorageProbeOut {
        let spDrives = (nvmeInfo ?? []).flatMap { ($0["_items"] as? [[String: Any]]) ?? [] }
        let smartBSD = smart.map { cStringField($0.bsd_name) } ?? ""
        let smartSerial = smart.map { cStringField($0.serial) } ?? ""
        let smartModel = smart.map { cStringField($0.model) } ?? ""

        let spMatched: [String: Any]? = {
            if !smartBSD.isEmpty,
               let hit = spDrives.first(where: { (($0["bsd_name"] as? String) ?? "") == smartBSD }) {
                return hit
            }
            if !smartSerial.isEmpty,
               let hit = spDrives.first(where: { (($0["device_serial"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") == smartSerial }) {
                return hit
            }
            if !smartModel.isEmpty,
               let hit = spDrives.first(where: { (($0["device_model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") == smartModel }) {
                return hit
            }
            if let internalHit = spDrives.first(where: {
                let rem = (($0["removable_media"] as? String) ?? "").lowercased()
                let det = (($0["detachable_drive"] as? String) ?? "").lowercased()
                return rem == "no" || det == "no"
            }) {
                return internalHit
            }
            return spDrives.first
        }()

        let spBSD = (spMatched?["bsd_name"] as? String) ?? ""
        let spSerial = ((spMatched?["device_serial"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let driveConflict: Bool = {
            guard smart != nil, spMatched != nil else { return false }
            if !smartBSD.isEmpty && !spBSD.isEmpty && smartBSD != spBSD { return true }
            if !smartSerial.isEmpty && !spSerial.isEmpty && smartSerial != spSerial { return true }
            return false
        }()

        var details: [MCDetailPair] = []
        if let spMatched, !driveConflict,
           let physBytes = (spMatched["size_in_bytes"] as? NSNumber)?.doubleValue, physBytes > 0 {
            details.append(.init(L10n.t("物理硬盘容量", "Physical SSD Capacity"), formatBytes(physBytes)))
        }
        if totalBytes > 0 {
            details.append(.init(L10n.t("系统卷总容量", "Volume Capacity"), formatBytes(Double(totalBytes))))
            if importantAvailBytes > 0 && rawAvailBytes > 0 && abs(importantAvailBytes - rawAvailBytes) >= 1_000_000_000 {
                details.append(.init(L10n.t("可用空间（含可清除）", "Available (incl. Purgeable)"), formatBytes(Double(importantAvailBytes))))
                details.append(.init(L10n.t("实际未分配空间", "Free Space"), formatBytes(Double(rawAvailBytes))))
            } else {
                let shownAvail = importantAvailBytes > 0 ? importantAvailBytes : rawAvailBytes
                details.append(.init(L10n.t("当前可用空间", "Available Space"), formatBytes(Double(shownAvail))))
            }
        }

        var status: MCStatus = .pass
        var summaryParts: [String] = []
        var wearPct: Int? = nil

        let spSmartStatus = (spMatched?["smart_status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let spTrim = (spMatched?["spnvme_trim_support"] as? String) ?? ""
        if let spMatched {
            let spTitlePrefix = driveConflict ? L10n.t("系统枚举盘 ", "Enumerated Drive ") : ""
            if !spBSD.isEmpty {
                details.append(.init(spTitlePrefix + L10n.t("磁盘标识", "Disk Identifier"), spBSD, mono: true))
            }
            if !spSmartStatus.isEmpty {
                details.append(.init(spTitlePrefix + L10n.t("系统 SMART 状态", "System SMART Status"), spSmartStatus))
                if !spSmartStatus.lowercased().contains("verified") {
                    status = .critical
                }
            }
            if !spTrim.isEmpty {
                details.append(.init(spTitlePrefix + L10n.t("TRIM 支持", "TRIM Support"), spTrim))
            }
            if driveConflict, let physBytes = (spMatched["size_in_bytes"] as? NSNumber)?.doubleValue, physBytes > 0 {
                details.append(.init(spTitlePrefix + L10n.t("物理硬盘容量", "Physical Capacity"), formatBytes(physBytes)))
            }
        }

        if let smart {
            let fwStr = cStringField(smart.firmware)
            if !smartBSD.isEmpty && (driveConflict || spBSD.isEmpty) {
                details.append(.init(L10n.t("IOKit NVMe 设备", "NVMe Device"), smartBSD, mono: true))
            }
            details.append(.init(L10n.t("通道类型", "Bus Location"), smart.is_internal != 0 ? L10n.t("内建", "Internal") : L10n.t("外置或未标明", "External / Unspecified")))
            if !smartModel.isEmpty { details.append(.init(L10n.t("SSD 型号", "SSD Model"), smartModel, mono: true)) }
            if !fwStr.isEmpty { details.append(.init(L10n.t("固件版本", "Firmware"), fwStr, mono: true)) }

            let wear = Int(smart.percentage_used)
            wearPct = wear
            details.append(.init(L10n.t("已消耗寿命", "Percentage Used"), "\(wear)%"))
            details.append(.init(L10n.t("剩余备用块", "Available Spare"), "\(smart.available_spare)%"))
            details.append(.init(L10n.t("累计写入量（TBW）", "Total Data Written"), formatBytes(smart.bytes_written)))
            details.append(.init(L10n.t("累计读取量", "Total Data Read"), formatBytes(smart.bytes_read)))
            details.append(.init(L10n.t("通电总时长", "Power-On Hours"), L10n.t("\(smart.power_on_hours) 小时", "\(smart.power_on_hours) hrs")))
            details.append(.init(L10n.t("通电次数", "Power Cycles"), "\(smart.power_cycles)"))
            details.append(.init(L10n.t("异常断电次数", "Unsafe Shutdowns"), "\(smart.unsafe_shutdowns)"))
            details.append(.init(L10n.t("硬盘温度", "SSD Temperature"), "\(smart.temperature_celsius) °C"))
            details.append(.init(L10n.t("介质错误计数", "Media Errors"), "\(smart.media_errors)"))

            if smart.critical_warning != 0 || smart.media_errors > 0 || wear >= 90 || smart.available_spare < smart.available_spare_threshold {
                status = .critical
            } else if status != .critical && wear >= 50 {
                status = .warning
            }
            if status == .pass && (smart.is_internal == 0 || driveConflict) {
                status = .warning
            }
            summaryParts.append(L10n.t("已写入 \(formatBytes(smart.bytes_written))", "Written \(formatBytes(smart.bytes_written))"))
            summaryParts.append(L10n.t("寿命消耗 \(wear)%", "\(wear)% wear"))
            summaryParts.append(L10n.t("通电 \(smart.power_on_hours) 小时", "\(smart.power_on_hours) hrs"))
            if driveConflict {
                summaryParts.append(L10n.t("多盘标识未对齐，请核对", "Drive IDs differ; verify target"))
            }
        } else {
            if let spMatched, let name = spMatched["_name"] as? String {
                details.append(.init(L10n.t("设备名", "Drive"), name))
            }
            if !spSmartStatus.isEmpty {
                summaryParts.append("SMART: \(spSmartStatus)")
            } else {
                // 两路 SMART 均无数据时不可默认正常，明确标示寿命未测
                status = .warning
                let shownAvail = importantAvailBytes > 0 ? importantAvailBytes : rawAvailBytes
                if totalBytes > 0 {
                    summaryParts.append(L10n.t(
                        "仅读取到卷容量（\(formatBytes(Double(totalBytes)))，可用 \(formatBytes(Double(shownAvail)))），SSD SMART 寿命未测",
                        "Volume only (\(formatBytes(Double(totalBytes))) total, \(formatBytes(Double(shownAvail))) free); SSD SMART unverified"
                    ))
                } else {
                    summaryParts.append(L10n.t("未能读取磁盘 SMART 与容量信息", "Unable to read SSD SMART or capacity"))
                }
            }
        }

        let risk: String? = (status == .critical)
            ? L10n.t("NVMe SSD 报告严重告警、介质错误或寿命即将耗尽，请立即备份数据并谨慎交易。",
                     "NVMe SSD reports critical warnings, media errors, or near-exhausted lifespan.")
            : nil

        return StorageProbeOut(
            item: MCCheckItem(
                id: "storage.nvme",
                category: .storage,
                title: L10n.t("内建 SSD 与 SMART 寿命", "Internal SSD & SMART"),
                status: status,
                summary: summaryParts.joined(separator: " · "),
                details: details,
                riskNotice: risk
            ),
            wearPct: wearPct
        )
    }

    private static func cStringField<T>(_ value: T) -> String {
        withUnsafeBytes(of: value) { raw -> String in
            guard let p = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return "" }
            return String(cString: p).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    // MARK: - 5. 网络（Wi-Fi 原生 CoreWLAN + 蓝牙 SPBluetoothDataType）

    private static func probeWiFiNative() -> MCCheckItem {
        guard let iface = CWWiFiClient.shared().interface() else {
            return MCCheckItem(
                id: "network.wifi",
                category: .network,
                title: "Wi-Fi",
                status: .unsupported,
                summary: L10n.t("未检测到无线网卡", "No Wi-Fi hardware detected")
            )
        }
        let channel = iface.wlanChannel()
        let bandLabel: String? = channel.flatMap { ch in
            switch ch.channelBand {
            case .band2GHz: return "2.4 GHz"
            case .band5GHz: return "5 GHz"
            case .band6GHz: return "6 GHz"
            default: return nil
            }
        }
        return buildWiFiItem(
            powerOn: iface.powerOn(),
            hardwareAddress: iface.hardwareAddress(),
            ssid: iface.ssid(),
            rssi: iface.rssiValue(),
            transmitRate: iface.transmitRate(),
            phyModeRaw: iface.activePHYMode().rawValue,
            channelNumber: channel?.channelNumber,
            channelBand: bandLabel
        )
    }

    static func buildWiFiItem(
        powerOn: Bool,
        hardwareAddress: String?,
        ssid: String?,
        rssi: Int,
        transmitRate: Double,
        phyModeRaw: Int,
        channelNumber: Int?,
        channelBand: String?
    ) -> MCCheckItem {
        var details: [MCDetailPair] = [
            .init(L10n.t("开关状态", "Power"), powerOn ? L10n.t("已开启", "On") : L10n.t("已关闭", "Off")),
        ]
        if let mac = hardwareAddress, !mac.isEmpty {
            details.append(.init(L10n.t("网卡 MAC", "MAC Address"), mac, mono: true))
        }

        let cleanSSID = ssid?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasSSID = !cleanSSID.isEmpty
        // macOS 14+ 无定位权限时 ssid() 会返回 nil，但已关联网络仍可从信道/速率/RSSI/PHY 感知
        let isAssociated = powerOn && (hasSSID || channelNumber != nil || phyModeRaw != 0 || transmitRate > 0 || rssi < 0)

        if isAssociated {
            details.append(.init(
                L10n.t("当前网络", "Network"),
                hasSSID ? cleanSSID : L10n.t("已连接（系统隐私已隐藏 SSID）", "Connected (SSID hidden by macOS privacy)")
            ))
            if rssi < 0 {
                details.append(.init(L10n.t("信号强度（RSSI）", "Signal (RSSI)"), "\(rssi) dBm"))
            }
            if transmitRate > 0 {
                details.append(.init(L10n.t("协商速率", "Link Rate"), String(format: "%.0f Mbps", transmitRate)))
            }
            if phyModeRaw != 0 {
                details.append(.init(L10n.t("协议标准", "PHY Mode"), phyLabel(rawValue: phyModeRaw)))
            }
            if let ch = channelNumber {
                let chText = channelBand.map { "\($0) · \(L10n.t("信道 \(ch)", "Ch \(ch)"))" } ?? "\(ch)"
                details.append(.init(L10n.t("信道与频段", "Channel & Band"), chText))
            }

            var summaryParts: [String] = [
                hasSSID
                    ? L10n.t("已连接「\(cleanSSID)」", "Connected to \"\(cleanSSID)\"")
                    : L10n.t("已连接 Wi-Fi（SSID 已受隐私保护）", "Wi-Fi connected (SSID hidden by privacy)"),
            ]
            if rssi < 0 { summaryParts.append("\(rssi) dBm") }
            if transmitRate > 0 { summaryParts.append("\(Int(transmitRate.rounded())) Mbps") }
            return MCCheckItem(
                id: "network.wifi",
                category: .network,
                title: "Wi-Fi",
                status: .pass,
                summary: summaryParts.joined(separator: " · "),
                details: details
            )
        }
        return MCCheckItem(
            id: "network.wifi",
            category: .network,
            title: "Wi-Fi",
            status: powerOn ? .pass : .warning,
            summary: powerOn ? L10n.t("Wi-Fi 网卡正常（当前未连接网络）", "Wi-Fi adapter active (not connected)") : L10n.t("Wi-Fi 当前已关闭", "Wi-Fi is turned off"),
            details: details
        )
    }

    private static func phyLabel(rawValue: Int) -> String {
        // 按标准 CoreWLAN rawValue 匹配，兼顾旧版 macOS 15 SDK（无 .mode11be 符号）与新版 macOS SDK（0 警告）
        switch rawValue {
        case 0: return L10n.t("未连接", "None")
        case 1: return "802.11a"
        case 2: return "802.11b"
        case 3: return "802.11g"
        case 4: return "Wi-Fi 4 (802.11n)"
        case 5: return "Wi-Fi 5 (802.11ac)"
        case 6: return "Wi-Fi 6/6E (802.11ax)"
        case 7: return "Wi-Fi 7 (802.11be)"
        default: return "Wi-Fi"
        }
    }

    static func buildBluetoothItem(spJSON: [String: Any]) -> MCCheckItem {
        guard let list = spJSON["SPBluetoothDataType"] as? [[String: Any]],
              let first = list.first,
              let ctrl = first["controller_properties"] as? [String: Any] else {
            return MCCheckItem(
                id: "network.bluetooth",
                category: .network,
                title: L10n.t("蓝牙控制器", "Bluetooth Controller"),
                status: .warning,
                summary: L10n.t("未能读取蓝牙控制器信息", "Unable to read Bluetooth controller")
            )
        }
        let state = (ctrl["controller_state"] as? String) ?? ""
        let chipset = (ctrl["controller_chipset"] as? String) ?? ""
        let addr = (ctrl["controller_address"] as? String) ?? ""
        let isOn = state.lowercased().contains("on")
        let connectedList = (first["device_connected"] as? [[String: Any]]) ?? []
        let connectedNames = connectedList.compactMap { $0.keys.first?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let connected = connectedList.count

        var details: [MCDetailPair] = [
            .init(L10n.t("控制器状态", "State"), isOn ? L10n.t("已开启", "On") : L10n.t("已关闭", "Off")),
        ]
        if !chipset.isEmpty { details.append(.init(L10n.t("芯片方案", "Chipset"), chipset)) }
        if !addr.isEmpty { details.append(.init(L10n.t("硬件地址", "Address"), addr, mono: true)) }
        details.append(.init(L10n.t("已连接设备", "Connected Devices"), "\(connected)"))
        if !connectedNames.isEmpty {
            details.append(.init(L10n.t("已连接列表", "Connected List"), connectedNames.prefix(6).joined(separator: L10n.listSeparator)))
        }

        return MCCheckItem(
            id: "network.bluetooth",
            category: .network,
            title: L10n.t("蓝牙控制器", "Bluetooth Controller"),
            status: isOn ? .pass : .warning,
            summary: isOn
                ? L10n.t("蓝牙工作正常（已连接 \(connected) 台设备）", "Bluetooth active (\(connected) connected)")
                : L10n.t("蓝牙处于关闭状态，无法验证射频", "Bluetooth is off; radio unverified"),
            details: details
        )
    }

    // MARK: - 6. USB & 雷雳接口

    static func buildPortsItem(spJSON: [String: Any]) -> MCCheckItem {
        let hostBuses = (spJSON["SPUSBHostDataType"] as? [[String: Any]]) ?? []
        let legacyBuses = (spJSON["SPUSBDataType"] as? [[String: Any]]) ?? []
        let usbBuses = hostBuses.isEmpty ? legacyBuses : hostBuses
        let tbBuses = (spJSON["SPThunderboltDataType"] as? [[String: Any]]) ?? []

        var usbDeviceNames: [String] = []
        func collectUSB(_ nodes: [[String: Any]]) {
            for node in nodes {
                let isDevice = node["vendor_id"] != nil || node["USBDeviceKeyVendorID"] != nil
                if let name = node["_name"] as? String, !name.isEmpty, isDevice {
                    usbDeviceNames.append(name)
                }
                if let children = node["_items"] as? [[String: Any]] {
                    collectUSB(children)
                }
            }
        }
        collectUSB(usbBuses)

        let tbCount = tbBuses.count
        var details: [MCDetailPair] = [
            .init(L10n.t("USB 总线数", "USB Buses"), "\(usbBuses.count)"),
            .init(L10n.t("雷雳总线数", "Thunderbolt Buses"), "\(tbCount)"),
            .init(L10n.t("已枚举 USB 外设", "Enumerated USB Devices"), "\(usbDeviceNames.count)"),
        ]
        if !usbDeviceNames.isEmpty {
            details.append(.init(L10n.t("外设列表", "Device List"), usbDeviceNames.prefix(8).joined(separator: L10n.listSeparator)))
        }

        return MCCheckItem(
            id: "ports.bus",
            category: .ports,
            title: L10n.t("USB 与雷雳控制器", "USB & Thunderbolt Buses"),
            status: (usbBuses.isEmpty && tbCount == 0) ? .warning : .pass,
            summary: L10n.t("\(tbCount) 条雷雳总线 · \(usbBuses.count) 条 USB 总线 · \(usbDeviceNames.count) 个在线设备",
                            "\(tbCount) TB buses · \(usbBuses.count) USB buses · \(usbDeviceNames.count) devices"),
            details: details
        )
    }

    // MARK: - 原生 IOKit / sysctl 工具函数

    private static func sysctlString(_ key: String) -> String {
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 1 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(key, &buf, &size, nil, 0) == 0 else { return "" }
        return String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sysctlInt(_ key: String) -> Int {
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(key, &v, &size, nil, 0) == 0 else { return 0 }
        return Int(v)
    }

    private static func readPlatformExpertInfo() -> (serial: String, uuid: String) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return ("", "") }
        defer { IOObjectRelease(service) }
        let sn = (IORegistryEntryCreateCFProperty(service, kIOPlatformSerialNumberKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String) ?? ""
        let uuid = (IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String) ?? ""
        return (sn.trimmingCharacters(in: .whitespacesAndNewlines), uuid.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 直接从 IORegistry 读取 product-name（等价 `ioreg -ar -k product-name`，但无需派生子进程）
    private static func readIORegistryProductName() -> String? {
        var it: io_iterator_t = 0
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &it) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(it) }
        var entry = IOIteratorNext(it)
        while entry != 0 {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(it)
            }
            if let prop = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
                if let data = prop as? Data,
                   let str = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: CharacterSet.controlCharacters.union(.whitespacesAndNewlines)),
                   !str.isEmpty {
                    return str
                }
                if let str = prop as? String, !str.isEmpty {
                    return str.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return nil
    }

    private static let legacyIntelModels: [String: String] = [
        "MacBookPro16,1": "MacBook Pro (16-inch, 2019)",
        "MacBookPro16,2": "MacBook Pro (13-inch, 2020)",
        "MacBookPro16,3": "MacBook Pro (13-inch, 2020)",
        "MacBookPro16,4": "MacBook Pro (16-inch, 2019)",
        "MacBookPro15,1": "MacBook Pro (15-inch, 2018)",
        "MacBookPro15,2": "MacBook Pro (13-inch, 2019)",
        "MacBookAir9,1": "MacBook Air (2020)",
        "MacBookAir8,2": "MacBook Air (2019)",
        "Macmini8,1": "Mac mini (2018)",
        "iMac20,1": "iMac (27-inch, 2020)",
        "iMac20,2": "iMac (27-inch, 2020)",
        "iMac19,1": "iMac (27-inch, 2019)",
        "iMacPro1,1": "iMac Pro (2017)",
    ]

    private static func friendlyModelFallback(modelID: String, chip: String) -> String {
        if let mapped = legacyIntelModels[modelID] { return mapped }
        if modelID.hasPrefix("MacBookPro") { return "MacBook Pro" }
        if modelID.hasPrefix("MacBookAir") { return "MacBook Air" }
        if modelID.hasPrefix("Macmini") { return "Mac mini" }
        if modelID.hasPrefix("iMac") { return "iMac" }
        if !modelID.isEmpty { return modelID }
        return chip.isEmpty ? "Mac" : "Mac (\(chip))"
    }

    static func localizeMarketingName(_ raw: String) -> String {
        guard !L10n.isEnglish else { return raw }
        return raw
            .replacingOccurrences(of: "-inch", with: " 英寸")
            .replacingOccurrences(of: "‑inch", with: " 英寸")
            .replacingOccurrences(of: " (", with: "（")
            .replacingOccurrences(of: "(", with: "（")
            .replacingOccurrences(of: ")", with: "）")
            .replacingOccurrences(of: ", ", with: "，")
    }

    static func inferModelYear(productName: String, serialInfo: MCSerialInfo) -> String {
        if let range = productName.range(of: #"\b20[12]\d\b"#, options: .regularExpression) {
            return String(productName[range])
        }
        if let y = serialInfo.estimatedYear {
            return "\(y)"
        }
        return ""
    }

    static func formatBytes(_ bytes: Double) -> String {
        if bytes <= 0 { return "0 B" }
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var value = bytes
        var idx = 0
        while value >= 1000 && idx < units.count - 1 {
            value /= 1000
            idx += 1
        }
        return idx >= 3 ? String(format: "%.2f %@", value, units[idx]) : String(format: "%.0f %@", value, units[idx])
    }

    private static func elapsedMs(since t0: UInt64) -> Int {
        Int((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
    }
}
