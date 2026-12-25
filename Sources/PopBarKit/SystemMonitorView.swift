import SwiftUI
import Cocoa
import PopBarCore
import PopBarPlatform
import PopBarDesign

/// 系统监控面板的 SwiftUI 内容(移植自 mole-demo 的状态页)。
/// 配色与 PopBar 其它面板一致:卡片底/描边取自 PanelTheme,文字用系统语义色,
/// 明暗外观自动适配;各指标的点缀色只用于小圆点、进度条和曲线。

extension PanelTheme {
    static var brandColor: Color { Color(nsColor: PanelTheme.brand) }
}

enum SysTheme {
    /// 与 RecordPanelKit.dyn 同一思路:随外观动态取色,不用在建面板时固化
    static func dyn(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    // v3：全部映射到 PopBarDesign 令牌（单色为主，强调色只给主数据）
    static let card = DS.surface
    static let cardBorder = DS.border
    static let brand = DS.accent
    static let secondary = DS.muted
    static let tertiary = DS.faint
    static let track = DS.surface2
    static let separator = DS.border
    static let headerTint = DS.surface2
    static let sheet = DS.surface

    static let cpu = DS.accent
    static let gpu = DS.success
    static let mem = DS.warning
    static let battery = DS.success
    static let disk = DS.accent
    static let net = DS.muted
    static let temp = DS.danger
}

struct SystemMonitorView: View {
    @ObservedObject var vm: SystemMonitorModel
    var onClose: () -> Void = {}

    var body: some View {
        VStack(spacing: 10) {
            // 小窗只滚动指标区，给进程搜索、列名和至少三行数据留出空间。
            ScrollView {
                metrics.padding(.vertical, 1)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 372)
            .layoutPriority(1)

            ProcessSection(groups: s.groups, pinned: vm.pinned, onTogglePin: vm.togglePin,
                           onOpen: vm.openDetail, onClose: onClose)
                .frame(minHeight: 154)
        }
        .overlay {
            if vm.detailKey != nil { ProcessDetailOverlay(vm: vm) }
        }
    }

    private var metrics: some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                HealthHero(report: s.health)
                    .frame(minWidth: 138, idealWidth: 170, maxWidth: 190)

                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        CPUTile(s: s)
                        GPUTile(s: s)
                    }
                    HStack(spacing: 10) {
                        MemoryTile(s: s)
                        BatteryTile(s: s)
                    }
                }
            }
            .frame(height: 236)

            HStack(spacing: 10) {
                DiskTile(s: s)
                NetworkTile(s: s)
                TempTile(s: s)
            }
            .frame(height: 124)
        }
    }

    private var s: SystemMonitorSnapshot { vm.snap }
}

typealias SystemMonitorSnapshot = StatusSnapshot

// MARK: - Health

private struct HealthHero: View {
    let report: HealthReport

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [tint.opacity(0.34), .clear],
                                         center: .center, startRadius: 6, endRadius: 64))
                    .frame(width: 104, height: 104)
                Image(systemName: report.symbolName)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [tint, tint.opacity(0.7)],
                                                    startPoint: .top, endPoint: .bottom))
                    .shadow(color: tint.opacity(0.4), radius: 12)
            }
            .frame(height: 84)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(report.score)")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(report.band)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
            }

            Text(report.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(SysTheme.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)

            if !report.factors.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(report.factors.prefix(3)) { f in
                        Text(f.sentence)
                            .font(.system(size: 10))
                            .foregroundStyle(SysTheme.tertiary)
                            .lineLimit(1)
                    }
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(14)
        .background(CardBackground())
    }

    private var tint: Color {
        if report.score > 84 { return Color(red: 0.22, green: 0.74, blue: 0.46) }
        if report.score > 64 { return Color(red: 0.30, green: 0.62, blue: 0.98) }
        if report.score > 44 { return Color(red: 0.95, green: 0.68, blue: 0.20) }
        return Color(red: 0.98, green: 0.45, blue: 0.28)
    }
}

// MARK: - Tiles

private struct CPUTile: View {
    let s: StatusSnapshot

    var body: some View {
        HUDTile(title: "CPU", accent: SysTheme.cpu, help: tip) {
            BigNumber(text: pct(s.cpuPercent), extra: s.cpuTemp > 0 ? temp(s.cpuTemp) : nil)
            PerCoreStrip(values: s.perCore)
                .frame(height: 24)
                .padding(.top, 4)
            FootRow(left: LoadLabel.from(percent: s.cpuPercent) + " · " + L10n.t("负载 ", "Load ")
                        + String(format: "%.2f", s.loadAvg.first ?? 0),
                    right: s.hasCPUPower ? watts(s.cpuWatts) : coreText)
        }
    }

    private var coreText: String {
        CoreTopologyText.compact(
            pCores: s.pCores,
            eCores: s.eCores,
            logicalFallback: s.perCore.count,
            pCoreLabel: s.pCoreLabel,
            eCoreLabel: s.eCoreLabel
        )
    }

    private var tip: String {
        var lines: [String] = []
        if !s.cpuBrand.isEmpty { lines.append(s.cpuBrand) }
        lines.append(CoreTopologyText.detailLine(
            pCores: s.pCores,
            eCores: s.eCores,
            logicalFallback: s.perCore.count,
            pCoreLabel: s.pCoreLabel,
            eCoreLabel: s.eCoreLabel
        ))
        let idle = max(0, 100 - s.cpuUser - s.cpuSystem)
        lines.append(L10n.t("用户 \(pct1(s.cpuUser)) · 系统 \(pct1(s.cpuSystem)) · 空闲 \(pct1(idle))",
                            "User \(pct1(s.cpuUser)) · System \(pct1(s.cpuSystem)) · Idle \(pct1(idle))"))
        let la = s.loadAvg.map { String(format: "%.2f", $0) }.joined(separator: " / ")
        lines.append(L10n.t("平均负载(1/5/15 分钟) \(la)", "Load average (1/5/15 min) \(la)"))
        if s.hasCPUPower { lines.append(L10n.t("CPU 功耗 \(watts(s.cpuWatts))", "CPU power \(watts(s.cpuWatts))")) }
        if s.cpuTemp > 0 { lines.append(L10n.t("CPU 温度 \(temp(s.cpuTemp))", "CPU temperature \(temp(s.cpuTemp))")) }
        return lines.joined(separator: "\n")
    }
}

private struct GPUTile: View {
    let s: StatusSnapshot

    var body: some View {
        HUDTile(title: "GPU", accent: SysTheme.gpu, help: tip) {
            BigNumber(text: s.hasGPUUtil ? pct(s.gpuPercent) : "—", extra: s.gpuTemp > 0 ? temp(s.gpuTemp) : nil)
            Sparkline(values: s.gpuHistory, color: SysTheme.gpu)
                .frame(height: 24)
                .padding(.top, 4)
            FootRow(left: left, right: right)
        }
    }

    private var left: String {
        if s.aneWatts + s.dramWatts > 0 {
            return String(format: "ANE %.1fW · DRAM %.1fW", s.aneWatts, s.dramWatts)
        }
        return s.gpuName.isEmpty ? L10n.t("图形处理器", "Graphics") : s.gpuName
    }

    private var right: String {
        if s.hasGPUPower { return watts(s.gpuWatts) }
        if s.gpuMem > 0 { return L10n.t("显存 ", "VRAM ") + bytes(s.gpuMem) }
        return ""
    }

    private var tip: String {
        var lines: [String] = []
        if !s.gpuName.isEmpty { lines.append(s.gpuName) }
        lines.append(s.hasGPUUtil ? L10n.t("占用率 \(pct(s.gpuPercent))", "Utilization \(pct(s.gpuPercent))")
                                  : L10n.t("本机未提供 GPU 占用率", "GPU utilization unavailable on this Mac"))
        if s.gpuMem > 0 { lines.append(L10n.t("显存占用 \(bytes(s.gpuMem))", "GPU memory in use \(bytes(s.gpuMem))")) }
        if s.hasGPUPower { lines.append(L10n.t("GPU 功耗 \(watts(s.gpuWatts))", "GPU power \(watts(s.gpuWatts))")) }
        if s.aneWatts + s.dramWatts > 0 {
            lines.append(String(format: L10n.t("神经网络引擎 %.2fW · 内存 %.2fW", "Neural Engine %.2fW · DRAM %.2fW"),
                                s.aneWatts, s.dramWatts))
        }
        if s.gpuTemp > 0 { lines.append(L10n.t("GPU 温度 \(temp(s.gpuTemp))", "GPU temperature \(temp(s.gpuTemp))")) }
        return lines.joined(separator: "\n")
    }
}

private struct MemoryTile: View {
    let s: StatusSnapshot

    var body: some View {
        HUDTile(title: L10n.t("内存", "Memory"), accent: SysTheme.mem, help: tip) {
            BigNumber(text: pct(s.memPercent),
                      extra: PressureLabel.from(s.pressure),
                      extraColor: s.pressure == 4 ? .red : (s.pressure == 2 ? .orange : SysTheme.secondary))
            Sparkline(values: s.memHistory, color: SysTheme.mem, fill: true)
                .frame(height: 24)
                .padding(.top, 4)
            FootRow(left: "\(bytes(s.memUsed)) / \(bytes(s.memPhys))",
                    right: L10n.t("交换 ", "Swap ") + bytes(s.swapUsed))
        }
    }

    private var tip: String {
        [
            L10n.t("已用 \(bytes(s.memUsed)) / \(bytes(s.memPhys))", "Used \(bytes(s.memUsed)) of \(bytes(s.memPhys))"),
            L10n.t("App 内存 \(bytes(s.memApp))", "App memory \(bytes(s.memApp))"),
            L10n.t("联动内存 \(bytes(s.memWired))", "Wired \(bytes(s.memWired))"),
            L10n.t("被压缩 \(bytes(s.memCompressed))", "Compressed \(bytes(s.memCompressed))"),
            L10n.t("缓存文件 \(bytes(s.memCached))", "Cached files \(bytes(s.memCached))"),
            L10n.t("空闲 \(bytes(s.memFree))", "Free \(bytes(s.memFree))"),
            L10n.t("已使用的交换 \(bytes(s.swapUsed))", "Swap used \(bytes(s.swapUsed))"),
            PressureLabel.from(s.pressure),
        ].joined(separator: "\n")
    }
}

enum BatteryTileLayout {
    static let healthRingMinWidth: CGFloat = 180
    static func showsHealthRing(tileWidth: CGFloat) -> Bool {
        tileWidth >= healthRingMinWidth
    }
}

private struct BatteryTile: View {
    let s: StatusSnapshot
    @State private var showHealthRing = false

    var body: some View {
        HUDTile(title: L10n.t("电池", "Battery"), accent: SysTheme.battery, help: s.hasBattery ? tip : nil) {
            if s.hasBattery {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(pct(s.batteryLevel))
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.72).layoutPriority(1)
                    Text(state)
                        .font(.system(size: 11))
                        .foregroundStyle(SysTheme.secondary)
                    Spacer(minLength: 0)
                    if showHealthRing {
                        BatteryRing(percent: s.batteryHealth).fixedSize()
                    }
                }
                Text(L10n.t("健康 \(pct(s.batteryHealth)) · \(s.batteryCycles) 循环",
                            "Health \(pct(s.batteryHealth)) · \(L10n.plural(s.batteryCycles, "cycle"))")
                     + (s.batteryTemp > 0 ? " · " + temp(s.batteryTemp) : ""))
                    .font(.system(size: 11))
                    .foregroundStyle(SysTheme.secondary)
                    .lineLimit(1)
                    .padding(.top, 8)
                Text(flowLine)
                    .font(.system(size: 11))
                    .foregroundStyle(SysTheme.secondary)
                    .lineLimit(1)
                    .padding(.top, 3)
            } else {
                Text(L10n.t("台式机", "Desktop"))
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text(L10n.t("无内置电池", "No built-in battery"))
                    .font(.system(size: 11))
                    .foregroundStyle(SysTheme.secondary)
                    .padding(.top, 2)
                if s.topPowerName != "—" {
                    Text(L10n.t("\(s.topPowerName) CPU 最高", "Top CPU: \(s.topPowerName)"))
                        .font(.system(size: 11))
                        .foregroundStyle(SysTheme.secondary)
                        .lineLimit(1)
                        .padding(.top, 8)
                }
            }
        }
        .onGeometryChange(for: Bool.self) {
            BatteryTileLayout.showsHealthRing(tileWidth: floor($0.size.width))
        } action: { showHealthRing = $0 }
    }

    /// 第三行:充放电功率与剩余时间;拿不到时退回 CPU 最高进程
    private var flowLine: String {
        let w = abs(s.batteryWatts)
        if s.isCharging, w >= 0.1 {
            let t = s.timeToFull > 0 ? L10n.t(" · 约 \(hm(s.timeToFull)) 充满", " · full in \(hm(s.timeToFull))") : ""
            return L10n.t("充电 ", "Charging ") + watts(w) + t
        }
        if !s.isAC, w >= 0.1 {
            let t = s.timeToEmpty > 0 ? L10n.t(" · 约剩 \(hm(s.timeToEmpty))", " · \(hm(s.timeToEmpty)) left") : ""
            return L10n.t("放电 ", "Discharging ") + watts(w) + t
        }
        if s.isAC, s.adapterWatts > 0 {
            if s.topPowerName != "—" {
                return L10n.t("适配器 \(s.adapterWatts)W · \(s.topPowerName) CPU 最高",
                              "\(s.adapterWatts)W adapter · Top CPU: \(s.topPowerName)")
            }
            return L10n.t("适配器 \(s.adapterWatts)W", "\(s.adapterWatts)W adapter")
        }
        if s.topPowerName != "—" {
            return L10n.t("\(s.topPowerName) CPU 最高", "Top CPU: \(s.topPowerName)")
        }
        return L10n.t("正在统计进程 CPU…", "Sampling process CPU…")
    }

    private var tip: String {
        var lines: [String] = []
        lines.append(L10n.t("电量 \(pct(s.batteryLevel)) · \(state)", "Charge \(pct(s.batteryLevel)) · \(state)"))
        if s.capacityFull > 0 {
            lines.append(L10n.t("容量 \(s.capacityNow) / \(s.capacityFull) mAh(设计 \(s.capacityDesign) mAh)",
                                "Capacity \(s.capacityNow) / \(s.capacityFull) mAh (design \(s.capacityDesign) mAh)"))
        }
        if s.hasOfficialBatteryHealth {
            lines.append(L10n.t("最大容量 \(pct(s.batteryHealth))（系统）· 循环 \(s.batteryCycles) 次",
                                "Maximum capacity \(pct(s.batteryHealth)) (macOS) · \(L10n.plural(s.batteryCycles, "cycle"))"))
            if Int(s.batteryHealthRaw.rounded()) != Int(s.batteryHealth.rounded()) {
                lines.append(L10n.t("原始容量比 \(pct(s.batteryHealthRaw))（含电池健康管理限容）",
                                    "Raw capacity ratio \(pct(s.batteryHealthRaw)) (including Battery Health Management)"))
            }
        } else {
            lines.append(L10n.t("健康 \(pct(s.batteryHealth)) · 循环 \(s.batteryCycles) 次",
                                "Health \(pct(s.batteryHealth)) · \(L10n.plural(s.batteryCycles, "cycle"))"))
        }
        if s.batteryTemp > 0 { lines.append(L10n.t("温度 ", "Temperature ") + String(format: "%.1f°C", s.batteryTemp)) }
        if s.batteryVoltage > 0 {
            lines.append(String(format: L10n.t("电压 %.2fV · 功率 %+.1fW", "Voltage %.2fV · Power %+.1fW"),
                                s.batteryVoltage, s.batteryWatts))
        }
        if s.timeToEmpty > 0 { lines.append(L10n.t("预计剩余 \(hm(s.timeToEmpty))", "Time remaining \(hm(s.timeToEmpty))")) }
        if s.timeToFull > 0 { lines.append(L10n.t("预计 \(hm(s.timeToFull)) 充满", "Full in \(hm(s.timeToFull))")) }
        if s.adapterWatts > 0 { lines.append(L10n.t("电源适配器 \(s.adapterWatts)W", "Power adapter \(s.adapterWatts)W")) }
        if s.topPowerName != "—" {
            lines.append(L10n.t("\(s.topPowerName) CPU 最高", "Top CPU: \(s.topPowerName)"))
        }
        return lines.joined(separator: "\n")
    }

    private var state: String {
        if s.isCharging { return L10n.t("充电中", "Charging") }
        if s.isAC { return s.batteryLevel >= 99 ? L10n.t("已充满", "Full") : L10n.t("电源适配器", "Plugged In") }
        return L10n.t("未充电", "On Battery")
    }
}

private struct DiskTile: View {
    let s: StatusSnapshot

    var body: some View {
        HUDTile(title: L10n.t("磁盘", "Disk"),
                accent: SysTheme.disk,
                trailing: smartSummary,
                trailingColor: smartColor,
                help: tip) {
            let used = s.diskTotal > s.diskAvail ? s.diskTotal - s.diskAvail : 0
            let usedFrac = frac(used: used, total: s.diskTotal)
            Text(L10n.t("可用 ", "Free ") + bytes(s.diskAvail))
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .monospacedDigit()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(SysTheme.track)
                    Capsule()
                        .fill(SysTheme.disk)
                        .frame(width: max(6, geo.size.width * usedFrac))
                }
            }
            .frame(height: 6)
            .padding(.top, 8)
            Text(L10n.t("共 \(bytes(s.diskTotal)) · 已用 \(pct(usedFrac * 100))",
                        "\(bytes(s.diskTotal)) total · \(pct(usedFrac * 100)) used"))
                .font(.system(size: 11))
                .foregroundStyle(SysTheme.secondary)
                .lineLimit(1)
                .padding(.top, 6)
            FootRow(left: L10n.t("读 ", "R ") + rate(s.diskRead), right: L10n.t("写 ", "W ") + rate(s.diskWrite))
        }
    }

    private var smartSummary: String? {
        guard s.hasDiskSmart else { return nil }
        return L10n.t("累计写 \(bytes(s.diskBytesWritten)) · 损耗 \(s.diskWearPercent)%",
                      "Written \(bytes(s.diskBytesWritten)) · \(s.diskWearPercent)% wear")
    }

    private var smartColor: Color {
        if s.diskCriticalWarning != 0 || s.diskMediaErrors > 0 || s.diskWearPercent >= 90 {
            return .red
        }
        if s.diskWearPercent >= 50 {
            return .orange
        }
        return SysTheme.secondary
    }

    private var tip: String {
        let used = s.diskTotal > s.diskAvail ? s.diskTotal - s.diskAvail : 0
        let usedPct = frac(used: used, total: s.diskTotal) * 100
        var lines: [String] = [
            L10n.t("可用 \(bytes(s.diskAvail)) / 共 \(bytes(s.diskTotal))（已用 \(pct(usedPct))）",
                   "Free \(bytes(s.diskAvail)) of \(bytes(s.diskTotal)) (\(pct(usedPct)) used)"),
            L10n.t("实时读取 \(rate(s.diskRead)) · 写入 \(rate(s.diskWrite))",
                   "Read \(rate(s.diskRead)) · Write \(rate(s.diskWrite))"),
        ]
        if s.hasDiskSmart {
            if !s.diskModel.isEmpty { lines.append(s.diskModel) }
            lines.append(L10n.t("累计写入 \(bytes(s.diskBytesWritten)) · 累计读取 \(bytes(s.diskBytesRead))",
                                "Total written \(bytes(s.diskBytesWritten)) · Total read \(bytes(s.diskBytesRead))"))
            let remaining = max(0, 100 - s.diskWearPercent)
            lines.append(L10n.t("损耗程度 \(s.diskWearPercent)%（剩余寿命 \(remaining)%）· 备用块 \(s.diskAvailableSpare)%",
                                "Wear \(s.diskWearPercent)% (\(remaining)% life left) · Spare \(s.diskAvailableSpare)%"))
            var meta = L10n.t("通电 \(s.diskPowerOnHours) 小时", "Power-on \(L10n.plural(Int(s.diskPowerOnHours), "hr"))")
            if s.diskTemp > 0 {
                meta += L10n.t(" · 温度 \(s.diskTemp)°C", " · Temp \(s.diskTemp)°C")
            }
            lines.append(meta)
            if s.diskCriticalWarning != 0 || s.diskMediaErrors > 0 {
                lines.append(L10n.t("异常告警：警告标记 \(s.diskCriticalWarning) · 介质错误 \(s.diskMediaErrors)",
                                    "SMART warning: critical flag \(s.diskCriticalWarning) · media errors \(s.diskMediaErrors)"))
            }
        }
        return lines.joined(separator: "\n")
    }
}

private struct NetworkTile: View {
    let s: StatusSnapshot

    var body: some View {
        HUDTile(title: L10n.t("网络", "Network"), accent: SysTheme.net,
                help: [
                    ifaceHelpLine,
                    L10n.t("下载 \(rate(s.netDown)) · 上传 \(rate(s.netUp))", "Down \(rate(s.netDown)) · Up \(rate(s.netUp))"),
                    L10n.t("开机以来 ↓\(bytes(s.netRxTotal)) ↑\(bytes(s.netTxTotal))",
                           "Since boot ↓\(bytes(s.netRxTotal)) ↑\(bytes(s.netTxTotal))"),
                ].joined(separator: "\n")) {
            Text(rate(s.netDown + s.netUp))
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .monospacedDigit()
            DualSparkline(down: s.netDownHistory, up: s.netUpHistory)
                .frame(height: 24)
                .padding(.top, 4)
            FootRow(left: ifaceLabel,
                    right: "↓\(rate(s.netDown)) ↑\(rate(s.netUp))")
        }
    }

    private var ifaceHelpLine: String {
        let base = s.netIface.isEmpty ? "—" : (s.isWifi ? "Wi-Fi (\(s.netIface))" : s.netIface)
        if s.netActiveCount > 1 {
            return L10n.t("主接口 \(base)（汇总 \(s.netActiveCount) 个活动接口总流量）",
                          "Primary \(base) (total across \(s.netActiveCount) active interfaces)")
        }
        return L10n.t("接口 ", "Interface ") + base
    }

    private var ifaceLabel: String {
        if s.netActiveCount > 1 {
            return s.isWifi ? L10n.t("总流量 · Wi-Fi", "Total · Wi-Fi") : L10n.t("总流量", "Total")
        }
        if s.isWifi { return "Wi-Fi" }
        return s.netIface.isEmpty ? L10n.t("网络", "Network") : s.netIface
    }
}

private struct TempTile: View {
    let s: StatusSnapshot

    var body: some View {
        HUDTile(title: L10n.t("温度", "Temperature"), accent: SysTheme.temp, help: tip) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(s.cpuTemp > 0 ? temp(s.cpuTemp) : "—")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("/").foregroundStyle(SysTheme.secondary)
                Text(s.gpuTemp > 0 ? temp(s.gpuTemp) : "—")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            HStack(spacing: 8) {
                TempBar(label: "CPU", value: s.cpuTemp)
                TempBar(label: "GPU", value: s.gpuTemp)
            }
            .padding(.top, 6)
            FootRow(left: left, right: right)
        }
    }

    private var peak: String {
        s.cpuTemp > 0
            ? L10n.t("5 分钟峰值 \(temp(s.cpuTempPeak))/\(temp(s.gpuTempPeak))",
                     "5-min peak \(temp(s.cpuTempPeak))/\(temp(s.gpuTempPeak))")
            : L10n.t("本机未提供温度传感器", "No temperature sensors")
    }

    /// 有风扇显示转速(MacBook Air 等无风扇机型显示峰值)
    private var left: String {
        guard !s.fans.isEmpty else { return peak }
        let rpm = s.fans.map { String(format: "%.0f", $0.rpm) }.joined(separator: "/")
        return L10n.t("风扇 ", s.fans.count == 1 ? "Fan " : "Fans ") + rpm + " RPM"
    }

    private var right: String {
        if s.systemWatts > 0 { return L10n.t("整机 ", "System ") + watts(s.systemWatts) }
        return ThermalLabel.from(s.thermalState)
    }

    private var tip: String {
        var lines: [String] = [peak, L10n.t("散热状态 ", "Thermal state ") + ThermalLabel.from(s.thermalState)]
        if s.fans.isEmpty {
            lines.append(L10n.t("无风扇或风扇不可读", "No fans reported"))
        } else {
            for (i, f) in s.fans.enumerated() {
                let range = f.max > 0 ? String(format: "(%.0f–%.0f)", f.min, f.max) : ""
                lines.append(L10n.t("风扇 \(i + 1) ", "Fan \(i + 1) ") + String(format: "%.0f rpm ", f.rpm) + range)
            }
        }
        if s.systemWatts > 0 { lines.append(L10n.t("整机功耗 ", "System power ") + watts(s.systemWatts)) }
        if s.dcInWatts > 0 { lines.append(L10n.t("电源输入 ", "Power input ") + watts(s.dcInWatts)) }
        return lines.joined(separator: "\n")
    }
}

private struct TempBar: View {
    let label: String
    let value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(SysTheme.secondary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(SysTheme.track)
                    Capsule()
                        .fill(SysTheme.temp)
                        .frame(width: max(4, geo.size.width * min(1, value / 100)))
                }
            }
            .frame(height: 5)
        }
    }
}

// MARK: - Process table

/// 小图标缓存:App 用应用图标,其余用可执行文件图标
@MainActor
enum IconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for g: ProcessGroup) -> NSImage {
        if let i = cache[g.id] { return i }
        let base: NSImage
        if let p = g.appPath ?? g.exePath { base = NSWorkspace.shared.icon(forFile: p) }
        else { base = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil) ?? NSImage() }
        let i = (base.copy() as? NSImage) ?? base
        i.size = NSSize(width: 32, height: 32)
        cache[g.id] = i
        return i
    }
}

private struct ProcessSection: View {
    let groups: [ProcessGroup]
    let pinned: Set<String>
    let onTogglePin: (String) -> Void
    let onOpen: (ProcessGroup) -> Void
    let onClose: () -> Void
    @State private var query = ""

    /// 按应用名、PID(任一成员)或路径过滤,不区分大小写;固定行排在最前
    private var filtered: [ProcessGroup] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let base = q.isEmpty ? groups : groups.filter { g in
            g.name.lowercased().contains(q)
                || (g.appPath ?? g.exePath ?? "").lowercased().contains(q)
                || g.members.contains { String($0.pid).contains(q) || $0.name.lowercased().contains(q) }
        }
        return base.filter { pinned.contains($0.id) } + base.filter { !pinned.contains($0.id) }
    }

    var body: some View {
        let shown = filtered
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(L10n.t("进程", "Processes"))
                    .font(.system(size: 12, weight: .semibold))
                Text(query.isEmpty ? "\(groups.count)" : "\(shown.count) / \(groups.count)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(SysTheme.secondary)
                Spacer()
                searchField
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)

            columns(nil, L10n.t("名称", "Name"), L10n.t("内存", "Memory"), "%CPU",
                    "PID", trailing: false)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(SysTheme.secondary)
                .padding(.horizontal, 14)
                .padding(.bottom, 5)

            Rectangle().fill(SysTheme.separator).frame(height: 1)

            if groups.isEmpty {
                Text(L10n.t("正在采样进程…", "Sampling processes…"))
                    .font(.system(size: 11))
                    .foregroundStyle(SysTheme.secondary)
                    .padding(14)
            } else if shown.isEmpty {
                Text(L10n.t("没有匹配的进程", "No matching processes"))
                    .font(.system(size: 11))
                    .foregroundStyle(SysTheme.secondary)
                    .padding(14)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shown) { g in
                            GroupRow(group: g, pinned: pinned.contains(g.id), onOpen: onOpen) {
                                columns(g, g.name, ProcessText.bytes(g.memoryBytes),
                                        String(format: "%.1f%%", g.cpuPercent),
                                        String(g.mainPID),
                                        pin: pinned.contains(g.id), menu: { menuItems(g) })
                            }
                            .contextMenu { menuItems(g) }
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10))
                .foregroundStyle(SysTheme.secondary)
            TextField(L10n.t("搜索应用、PID 或路径", "Search app, PID, or path"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .onExitCommand { query.isEmpty ? onClose() : (query = "") }   // Esc:先清空,再关闭
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(SysTheme.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(width: 190, height: 22)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(SysTheme.track))
    }

    /// 右键菜单与行尾「…」按钮共用
    @ViewBuilder
    private func menuItems(_ g: ProcessGroup) -> some View {
        let isPinned = pinned.contains(g.id)
        Button { onTogglePin(g.id) } label: {
            Label(isPinned ? L10n.t("取消固定", "Unpin Row") : L10n.t("固定行", "Pin Row"),
                  systemImage: isPinned ? "pin.slash" : "pin")
        }
        Divider()
        Button { onOpen(g) } label: {
            Label(L10n.t("为什么在运行？", "Why Is This Running?"), systemImage: "lightbulb")
        }
        Button { SystemMonitorActions.revealInFinder(g) } label: {
            Label(L10n.t("在访达中显示", "Show in Finder"), systemImage: "folder")
        }
        Divider()
        Button { SystemMonitorActions.copy(g.name) } label: {
            Label(L10n.t("复制进程名称", "Copy Process Name"), systemImage: "doc.on.doc")
        }
        Button { SystemMonitorActions.copy(String(g.mainPID)) } label: {
            Label(L10n.t("复制 PID", "Copy PID"), systemImage: "doc.on.doc")
        }
        Divider()
        Button { SystemMonitorActions.terminateAndReport(g, force: false) } label: {
            Label(L10n.t("终止", "Terminate"), systemImage: "rectangle.portrait.and.arrow.right")
        }
        Button(role: .destructive) { SystemMonitorActions.terminateAndReport(g, force: true) } label: {
            Label(L10n.t("强制退出", "Force Quit"), systemImage: "xmark.circle")
        }
    }

    /// group 为 nil 表示表头(只占位,保证列对齐)
    private func columns(_ g: ProcessGroup?, _ name: String, _ mem: String, _ cpu: String,
                         _ pid: String, trailing: Bool = true, pin: Bool = false,
                         @ViewBuilder menu: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if let g {
                    Image(nsImage: IconCache.icon(for: g))
                        .resizable().frame(width: 16, height: 16)
                } else {
                    Color.clear.frame(width: 16, height: 16)
                }
                if pin {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(SysTheme.brand)
                }
                Text(name).lineLimit(1)
                if let g, g.count > 1 {
                    Text(verbatim: String(g.count))
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(SysTheme.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(SysTheme.track))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(mem).frame(width: 80, alignment: .trailing)
            Text(cpu).frame(width: 56, alignment: .trailing)
            Text(pid).frame(width: 54, alignment: .trailing).foregroundStyle(SysTheme.secondary)
            Group {
                if trailing {
                    Menu { menu() } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(SysTheme.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                } else {
                    Color.clear
                }
            }
            .frame(width: 22, height: 16)
        }
    }
}

/// 一行:悬停高亮,点击打开详情(「…」按钮自己处理点击,不会触发)。
/// 点击用底层的 Button 接收而不是 onTapGesture:搜索框有焦点时 SwiftUI 会把手势的第一次点击
/// 用来取消焦点,导致要点两次;Button 没有这个问题
private struct GroupRow<Content: View>: View {
    let group: ProcessGroup
    let pinned: Bool
    let onOpen: (ProcessGroup) -> Void
    @ViewBuilder let content: Content
    @State private var hover = false

    var body: some View {
        ZStack {
            Button { onOpen(group) } label: {
                Rectangle().fill(hover ? SysTheme.track : Color.clear)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            content
                .font(.system(size: 11).monospacedDigit())
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
        }
        .onHover { hover = $0 }
    }
}

// MARK: - Shared chrome

struct CardBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(SysTheme.card)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(SysTheme.cardBorder, lineWidth: 1))
    }
}

private struct HUDTile<Content: View>: View {
    let title: String
    let accent: Color
    var trailing: String? = nil
    var trailingColor: Color = SysTheme.secondary
    /// 悬停提示:放不进卡片的明细
    var help: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Circle().fill(accent).frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(SysTheme.secondary)
                Spacer(minLength: 0)
                if let trailing, !trailing.isEmpty {
                    Text(trailing)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(trailingColor)
                        .lineLimit(1)
                }
            }
            .padding(.bottom, 7)
            content
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
        .contentShape(Rectangle())
        .help(help ?? "")
    }
}

private struct BigNumber: View {
    let text: String
    var extra: String?
    var extraColor: Color = SysTheme.secondary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .monospacedDigit()
            if let extra {
                Text(extra)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(extraColor)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct FootRow: View {
    let left: String
    let right: String

    var body: some View {
        HStack(spacing: 6) {
            Text(left).lineLimit(1)
            Spacer(minLength: 0)
            Text(right).lineLimit(1)
        }
        .font(.system(size: 10))
        .foregroundStyle(SysTheme.secondary)
        .padding(.top, 5)
    }
}

private struct PerCoreStrip: View {
    let values: [Double]

    var body: some View {
        GeometryReader { geo in
            let n = max(values.count, 1)
            let gap: CGFloat = 2
            let w = max(2, (geo.size.width - gap * CGFloat(n - 1)) / CGFloat(n))
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, v in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(SysTheme.cpu.opacity(0.35 + 0.65 * min(1, v / 100)))
                        .frame(width: w, height: max(3, geo.size.height * CGFloat(min(1, v / 100))))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

private struct Sparkline: View {
    let values: [Double]
    let color: Color
    var fill: Bool = false

    var body: some View {
        GeometryReader { geo in
            let pts = points(in: geo.size)
            if pts.count >= 2 {
                Path { p in
                    p.move(to: pts[0])
                    for pt in pts.dropFirst() { p.addLine(to: pt) }
                }
                .stroke(color.opacity(0.9), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
                if fill {
                    Path { p in
                        p.move(to: CGPoint(x: pts[0].x, y: geo.size.height))
                        p.addLine(to: pts[0])
                        for pt in pts.dropFirst() { p.addLine(to: pt) }
                        p.addLine(to: CGPoint(x: pts.last!.x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(color.opacity(0.14))
                }
            }
        }
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard values.count >= 2 else { return [] }
        let maxV = max(values.max() ?? 1, 1)
        let minV = min(values.min() ?? 0, 0)
        let span = max(maxV - minV, 1)
        return values.enumerated().map { i, v in
            CGPoint(x: size.width * CGFloat(i) / CGFloat(values.count - 1),
                    y: size.height * (1 - CGFloat((v - minV) / span)))
        }
    }
}

private struct DualSparkline: View {
    let down: [Double]
    let up: [Double]

    var body: some View {
        ZStack {
            Sparkline(values: down, color: Color(red: 0.22, green: 0.74, blue: 0.52), fill: true)
            Sparkline(values: up, color: SysTheme.disk)
        }
    }
}

private struct BatteryRing: View {
    let percent: Double

    var body: some View {
        ZStack {
            Circle().stroke(SysTheme.track, lineWidth: 4)
            Circle()
                .trim(from: 0, to: min(1, percent / 100))
                .stroke(SysTheme.battery, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(String(format: "%.0f", percent))
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
        }
        .frame(width: 30, height: 30)
    }
}

// MARK: - Format

private func pct(_ v: Double) -> String { String(format: "%.0f%%", v) }
private func pct1(_ v: Double) -> String { String(format: "%.1f%%", v) }
private func hm(_ minutes: Int) -> String { String(format: "%d:%02d", minutes / 60, minutes % 60) }
private func temp(_ v: Double) -> String { String(format: "%.0f°", v) }
private func watts(_ v: Double) -> String { String(format: "%.1fW", v) }
private func bytes(_ v: UInt64) -> String { ByteFormat.string(Int64(clamping: v)) }

private func rate(_ v: Double) -> String {
    if v < 1024 { return String(format: "%.0f B/s", max(0, v)) }
    if v < 1024 * 1024 { return String(format: "%.0f KB/s", v / 1024) }
    return String(format: "%.1f MB/s", v / 1024 / 1024)
}

private func frac(used: UInt64, total: UInt64) -> CGFloat {
    guard total > 0 else { return 0 }
    return CGFloat(used) / CGFloat(total)
}
