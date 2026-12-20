import CMetrics
import CoreWLAN
import Foundation
import Combine
import PopBarCore
import PopBarPlatform
import PopBarDesign

/// 系统监控 —— 采集与健康评分(移植自 mole-demo 的状态页)。
/// 采样只在 Deck 的监控页可见时运行(start/stop 由 MonitorModule 控制),空闲时零开销。

enum ByteFormat {
    private static let formatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        f.zeroPadsFractionDigits = true
        return f
    }()

    static func string(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        return formatter.string(fromByteCount: bytes)
    }
}

// CMetrics 的 C 声明经 Native/CMetrics.h 桥接头文件导入

struct ProcessRow: Identifiable, Equatable {
    var id: Int { pid }
    let pid: Int
    let name: String
    let memoryBytes: UInt64
    let cpuPercent: Double
    let powerScore: Double
    let startKey: UInt64?

    init(
        pid: Int,
        name: String,
        memoryBytes: UInt64,
        cpuPercent: Double,
        powerScore: Double,
        startKey: UInt64? = nil
    ) {
        self.pid = pid
        self.name = name
        self.memoryBytes = memoryBytes
        self.cpuPercent = cpuPercent
        self.powerScore = powerScore
        self.startKey = startKey
    }
}

struct FanReading: Equatable {
    var rpm: Double
    var min: Double
    var max: Double
}

struct StatusSnapshot: Equatable {
    var cpuPercent: Double = 0
    var cpuUser: Double = 0
    var cpuSystem: Double = 0
    var loadAvg: [Double] = [0, 0, 0]
    var perCore: [Double] = []
    var cpuBrand: String = ""
    var pCores: Int = 0
    var eCores: Int = 0
    var pCoreLabel: String? = nil
    var eCoreLabel: String? = nil
    var cpuWatts: Double = 0
    /// 有真实功耗来源才显示瓦数,否则隐藏而不是显示 0W
    var hasCPUPower = false
    var hasGPUPower = false
    var hasGPUUtil = false
    var gpuName: String = ""
    var gpuMem: UInt64 = 0
    var gpuPercent: Double = 0
    var gpuWatts: Double = 0
    var aneWatts: Double = 0
    var dramWatts: Double = 0
    var chipWatts: Double = 0
    var cpuTemp: Double = 0
    var gpuTemp: Double = 0
    var cpuTempPeak: Double = 0
    var gpuTempPeak: Double = 0
    var memPercent: Double = 0
    var memUsed: UInt64 = 0
    var memPhys: UInt64 = 0
    var swapUsed: UInt64 = 0
    var memApp: UInt64 = 0
    var memWired: UInt64 = 0
    var memCompressed: UInt64 = 0
    var memCached: UInt64 = 0
    var memFree: UInt64 = 0
    var pressure: Int = 0
    var fans: [FanReading] = []
    /// SMC PSTR 整机功耗,0 表示没有
    var systemWatts: Double = 0
    var dcInWatts: Double = 0
    var batteryLevel: Double = 0
    var batteryHealth: Double = 100
    var batteryHealthRaw: Double = 100
    var hasOfficialBatteryHealth: Bool = false
    var batteryCycles: Int = 0
    var hasBattery: Bool = false
    var isCharging: Bool = false
    var isAC: Bool = false
    var batteryTemp: Double = 0
    var batteryVoltage: Double = 0
    /// 正:充电;负:放电
    var batteryWatts: Double = 0
    var timeToEmpty: Int = -1
    var timeToFull: Int = -1
    var adapterWatts: Int = 0
    var capacityNow: Int = 0
    var capacityFull: Int = 0
    var capacityDesign: Int = 0
    var diskTotal: UInt64 = 0
    var diskAvail: UInt64 = 0
    var diskRead: Double = 0
    var diskWrite: Double = 0
    var hasDiskSmart: Bool = false
    var diskBytesWritten: UInt64 = 0
    var diskBytesRead: UInt64 = 0
    var diskWearPercent: Int = 0
    var diskAvailableSpare: Int = 0
    var diskPowerOnHours: UInt64 = 0
    var diskTemp: Int = 0
    var diskCriticalWarning: UInt8 = 0
    var diskMediaErrors: UInt64 = 0
    var diskModel: String = ""
    var netDown: Double = 0
    var netUp: Double = 0
    var netIface: String = ""
    var netActiveCount: Int = 0
    var isWifi: Bool = false
    var netRxTotal: UInt64 = 0
    var netTxTotal: UInt64 = 0
    var groups: [ProcessGroup] = []
    var hasProcCPUSample: Bool = false
    var topPowerName: String = "—"
    var health = HealthReport(score: 100, band: L10n.t("很好", "Excellent"), factors: [])
    var thermalState: Int = 0
    var cpuHistory: [Double] = []
    var gpuHistory: [Double] = []
    var memHistory: [Double] = []
    var netDownHistory: [Double] = []
    var netUpHistory: [Double] = []
    var primed: Bool = false
}

/// 采样在专用串行队列上：C 采集、进程 CPU 差分、可执行路径查询与分组都不占主线程。
/// CMSnapshot 含 1024 条进程（>100KB），在堆上复用缓冲并通过 pointer(to:) 读取，
/// 避免 GCD 后台线程（默认 512KB 栈）栈溢出。
private final class MonitorSampler: @unchecked Sendable {
    struct Result {
        var cpu: CMCPUSample
        var memory: CMMemorySample
        var chip: CMChipSample
        var temp: CMTempSample
        var sensors: CMSensorSample
        var battery: CMBatterySample
        var disk: CMDiskSample
        var net: CMNetCounters
        var nvmeSmart: CMNVMeSmart?
        var procsDiskioTotal: UInt64
        var driveFailing: Int32
        var uptimeSec: Double
        var elapsedSec: Double
        var info: CMSystemInfo?          // 仅第一次非 nil
        var groups: [ProcessGroup]?      // nil = 本轮没采进程
        var hasProcCPUSample: Bool
        var slow: Bool
    }

    private struct ProcIdentity: Hashable {
        let pid: Int
        let startKey: UInt64
    }

    private let queue = DispatchQueue(label: "popbar.monitor.sampler", qos: .utility)
    private let rawBuf: UnsafeMutablePointer<CMSnapshot>
    private var ptr: OpaquePointer?
    private var invalidated = false
    private var infoSent = false
    private var prevCPU: [ProcIdentity: UInt64] = [:]
    private var prevProcAt: Date?
    private var pathCache: [ProcIdentity: String?] = [:]
    private var hadPrevProcs = false
    private var lastSmartAt: Date?
    private var cachedSmart: CMNVMeSmart?

    init() {
        rawBuf = .allocate(capacity: 1)
        UnsafeMutableRawPointer(rawBuf).initializeMemory(
            as: UInt8.self, repeating: 0, count: MemoryLayout<CMSnapshot>.size
        )
    }

    deinit {
        if let p = ptr { cm_sampler_destroy(p) }
        rawBuf.deallocate()
    }

    func poll(procs: Bool, slow: Bool) async -> Result? {
        await withCheckedContinuation { cont in
            queue.async { cont.resume(returning: self.pollOnQueue(procs: procs, slow: slow)) }
        }
    }

    func invalidate() {
        queue.async {
            self.invalidated = true
            if let p = self.ptr { cm_sampler_destroy(p) }
            self.ptr = nil
        }
    }

    private func pollOnQueue(procs: Bool, slow: Bool) -> Result? {
        guard !invalidated else { return nil }
        if ptr == nil { ptr = cm_sampler_create() }
        guard let ptr else { return nil }

        var info: CMSystemInfo?
        if !infoSent {
            infoSent = true
            var sysInfo = CMSystemInfo()
            cm_system_info(ptr, &sysInfo)
            info = sysInfo
        }

        var flags: Int32 = 0
        if procs { flags |= CM_POLL_PROCS }
        if slow { flags |= CM_POLL_SLOW }

        guard cm_sampler_poll_ex(ptr, rawBuf, flags) == 0 else { return nil }

        var groups: [ProcessGroup]?
        var procCPUSampled = false
        if procs {
            let now = Date()
            var rows: [ProcessRow] = []
            var newCPU: [ProcIdentity: UInt64] = [:]
            let procElapsed = prevProcAt.map { now.timeIntervalSince($0) } ?? 0
            let maxCPU = 100.0 * Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
            let procsPtr = UnsafePointer(rawBuf.pointer(to: \.procs)!)
            var paths: [Int: String] = [:]
            var newCache: [ProcIdentity: String?] = [:]
            procCPUSampled = hadPrevProcs && procElapsed > 0.05

            for p in copyProcs(procsPtr) {
                let sk = LibProc.startKey(p.pid)
                let dns: Double
                if let sk {
                    let ident = ProcIdentity(pid: p.pid, startKey: sk)
                    newCPU[ident] = p.cpu_ns
                    if procCPUSampled, let prev = prevCPU[ident], p.cpu_ns >= prev {
                        dns = Double(p.cpu_ns - prev)
                    } else {
                        dns = 0
                    }
                    let path = pathCache[ident] ?? LibProc.path(p.pid)
                    newCache[ident] = path
                    if let path { paths[p.pid] = path }
                } else {
                    dns = 0
                    if let path = LibProc.path(p.pid) {
                        paths[p.pid] = path
                    }
                }
                let cpuPct = procCPUSampled ? min(maxCPU, 100.0 * dns / (procElapsed * 1e9)) : 0
                rows.append(ProcessRow(
                    pid: p.pid,
                    name: p.name,
                    memoryBytes: p.phys_footprint,
                    cpuPercent: cpuPct,
                    powerScore: cpuPct,
                    startKey: sk
                ))
            }
            prevCPU = newCPU
            prevProcAt = now
            hadPrevProcs = true
            pathCache = newCache
            groups = ProcessGrouping.group(rows, paths: paths)
        }

        if slow {
            let now = Date()
            if lastSmartAt == nil || now.timeIntervalSince(lastSmartAt!) >= 60.0 {
                var s = CMNVMeSmart()
                if cm_read_nvme_smart(&s) != 0 {
                    cachedSmart = s
                }
                lastSmartAt = now
            }
        }

        return Result(
            cpu: rawBuf.pointer(to: \.cpu)!.pointee,
            memory: rawBuf.pointer(to: \.memory)!.pointee,
            chip: rawBuf.pointer(to: \.chip)!.pointee,
            temp: rawBuf.pointer(to: \.temp)!.pointee,
            sensors: rawBuf.pointer(to: \.sensors)!.pointee,
            battery: rawBuf.pointer(to: \.battery)!.pointee,
            disk: rawBuf.pointer(to: \.disk)!.pointee,
            net: rawBuf.pointer(to: \.net)!.pointee,
            nvmeSmart: slow ? cachedSmart : nil,
            procsDiskioTotal: rawBuf.pointer(to: \.procs.diskio_total)!.pointee,
            driveFailing: rawBuf.pointer(to: \.drive_failing)!.pointee,
            uptimeSec: rawBuf.pointer(to: \.uptime_sec)!.pointee,
            elapsedSec: rawBuf.pointer(to: \.elapsed_sec)!.pointee,
            info: info,
            groups: groups,
            hasProcCPUSample: procCPUSampled,
            slow: slow
        )
    }
}

@MainActor
final class SystemMonitorModel: ObservableObject {
    @Published var snap = StatusSnapshot()
    @Published var running = false
    /// 固定在表头的进程(仅内存,面板关闭后保留到应用退出)
    @Published var pinned: Set<String> = []
    /// 仅截图工具(shot)使用:只展示满足条件的进程组,避免把个人机器上的应用名截进文档图
    var groupFilter: ((ProcessGroup) -> Bool)?

    func togglePin(_ key: String) {
        if pinned.contains(key) { pinned.remove(key) } else { pinned.insert(key) }
    }

    // MARK: 进程详情(点击进程行打开)

    @Published var detailKey: String?
    @Published var detail: ProcessDetail?
    @Published var detailLoading = false
    /// 终止 / 强制退出的结果提示(详情窗底部)
    @Published var detailMessage: String?
    @Published var detailFailed = false
    private var detailSnapshot: ProcessGroup?
    private var inspectTask: Task<Void, Never>?

    /// 详情窗里显示的组:优先用最新采样,进程已退出则用打开时的快照
    var detailGroup: ProcessGroup? {
        guard let k = detailKey else { return nil }
        return snap.groups.first { $0.id == k } ?? detailSnapshot
    }
    var detailAlive: Bool { detailKey.map { k in snap.groups.contains { $0.id == k } } ?? false }

    func openDetail(_ g: ProcessGroup) {
        detailKey = g.id
        detailSnapshot = g
        detailMessage = nil
        loadDetail()
    }

    func loadDetail() {
        guard let g = detailGroup else { return }
        detail = nil
        detailLoading = true
        inspectTask?.cancel()
        let key = g.id
        inspectTask = Task { [weak self] in
            let d = await Task.detached(priority: .userInitiated) { ProcessInspector.inspect(g) }.value
            guard let self, !Task.isCancelled, self.detailKey == key else { return }
            self.detail = d
            self.detailLoading = false
        }
    }

    func closeDetail() {
        inspectTask?.cancel()
        detailKey = nil
        detail = nil
        detailSnapshot = nil
        detailLoading = false
        detailMessage = nil
    }

    func terminateDetail(force: Bool) {
        guard let g = detailGroup else { return }
        // 使用打开详情时采样的 startKeys 校验全部成员，防止确认期间 PID 复用或详情刷新引入未知新成员
        let expected = detail?.startKeys ?? g.memberStartKeys
        let r = SystemMonitorActions.terminate(g, force: force, expectedStart: expected)
        detailFailed = !(r == .done || r == .cancelled)
        switch r {
        case .cancelled: detailMessage = nil
        case .done: detailMessage = force ? L10n.t("已强制退出。", "Force quit.") : L10n.t("已发送终止信号。", "Terminate signal sent.")
        default: detailMessage = r.message
        }
    }

    private var sampler: MonitorSampler?
    private var task: Task<Void, Never>?
    private var lastPoll: Date?
    private var lastProc: Date?
    private var lastSlow: Date?
    private var fallbackDiskDelta: UInt64 = 0
    private var prevDiskIO: UInt64 = 0
    private var haveDiskIO = false
    private var prevDiskRead: UInt64 = 0
    private var prevDiskWrite: UInt64 = 0
    private var haveDiskBytes = false
    private var prevRx: UInt64 = 0
    private var prevTx: UInt64 = 0
    private var haveNet = false
    private var cpuTempHist: [(Date, Double)] = []
    private var gpuTempHist: [(Date, Double)] = []
    private var display = StatusSnapshot()
    private var wifiIfaceName: String?
    private var officialBatteryHealth: Int?
    private var lastOfficialBatteryHealthAt: Date?
    private var batteryHealthTask: Task<Void, Never>?

    static func resolveBatteryHealth(officialPct: Int?, rawPercent: Double) -> (display: Double, isOfficial: Bool) {
        if let officialPct, (1...100).contains(officialPct) {
            return (Double(officialPct), true)
        }
        return (rawPercent, false)
    }

    static func applyNVMeSmart(_ smart: CMNVMeSmart, to snap: inout StatusSnapshot) {
        guard smart.valid != 0 else { return }
        snap.hasDiskSmart = true
        snap.diskBytesWritten = clampNonNegativeDoubleToUInt64(smart.bytes_written)
        snap.diskBytesRead = clampNonNegativeDoubleToUInt64(smart.bytes_read)
        snap.diskWearPercent = max(0, Int(smart.percentage_used))
        snap.diskAvailableSpare = max(0, Int(smart.available_spare))
        snap.diskPowerOnHours = smart.power_on_hours
        snap.diskTemp = Int(smart.temperature_celsius)
        snap.diskCriticalWarning = smart.critical_warning
        snap.diskMediaErrors = smart.media_errors
        snap.diskModel = cChars(smart.model).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func clampNonNegativeDoubleToUInt64(_ v: Double) -> UInt64 {
        guard v.isFinite, v > 0 else { return 0 }
        return UInt64(min(v, 9e18))
    }

    func start() {
        guard !running else { return }
        resetRateBaselines()
        wifiIfaceName = CWWiFiClient.shared().interface()?.interfaceName
        running = true
        sampler = MonitorSampler()
        task = Task { [weak self] in
            await self?.tick()
            while let self, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                await self.tick()
            }
        }
    }

    func stop() {
        running = false
        task?.cancel()
        task = nil
        batteryHealthTask?.cancel()
        batteryHealthTask = nil
        sampler?.invalidate()
        sampler = nil
        lastPoll = nil
        lastProc = nil
        lastSlow = nil
        resetRateBaselines()
    }

    private func refreshOfficialBatteryHealthIfNeeded(now: Date) {
        guard batteryHealthTask == nil else { return }
        let cooldown: TimeInterval = officialBatteryHealth != nil ? 600 : 60
        if let last = lastOfficialBatteryHealthAt, now.timeIntervalSince(last) < cooldown {
            return
        }
        batteryHealthTask = Task { [weak self] in
            let out = await Shell.run(
                Shell.Request(
                    "/usr/sbin/system_profiler",
                    ["SPPowerDataType", "-json"],
                    timeout: 8,
                    maxOutput: 2 << 20
                )
            )
            let maxPct: Int?
            if out.ok, !out.truncated,
               let json = try? JSONSerialization.jsonObject(with: out.stdout) as? [String: Any] {
                maxPct = MacCheckEngine.parseSystemBatteryHealth(from: json["SPPowerDataType"] as? [[String: Any]]).maxCapacityPct
            } else {
                maxPct = nil
            }
            guard let self else { return }
            self.batteryHealthTask = nil
            guard !Task.isCancelled else { return }
            self.lastOfficialBatteryHealthAt = Date()
            if let maxPct, (1...100).contains(maxPct) {
                self.officialBatteryHealth = maxPct
                if self.running, self.display.hasBattery {
                    let resolved = Self.resolveBatteryHealth(officialPct: maxPct, rawPercent: self.display.batteryHealthRaw)
                    self.display.batteryHealth = resolved.display
                    self.display.hasOfficialBatteryHealth = resolved.isOfficial
                    self.snap = self.display
                }
            }
        }
    }

    private func resetRateBaselines() {
        fallbackDiskDelta = 0
        prevDiskIO = 0
        haveDiskIO = false
        prevDiskRead = 0
        prevDiskWrite = 0
        haveDiskBytes = false
        prevRx = 0
        prevTx = 0
        haveNet = false
        display.netDown = 0
        display.netUp = 0
        display.diskRead = 0
        display.diskWrite = 0
        display.hasProcCPUSample = false
    }

    private func tick() async {
        guard let sampler else { return }
        let now = Date()
        if let last = lastPoll, now.timeIntervalSince(last) < 0.5 {
            return
        }
        lastPoll = now

        let wantProcs = lastProc == nil || now.timeIntervalSince(lastProc!) >= 1.0
        let wantSlow = lastSlow == nil || now.timeIntervalSince(lastSlow!) >= 2.0

        guard let r = await sampler.poll(procs: wantProcs, slow: wantSlow),
              running, self.sampler === sampler else { return }

        if wantProcs { lastProc = now }
        if wantSlow { lastSlow = now }

        var next = display
        if let info = r.info {
            next.cpuBrand = cChars(info.cpu_brand).trimmingCharacters(in: .whitespaces)
            next.pCores = Int(info.pcores)
            next.eCores = Int(info.ecores)
            let pLab = cChars(info.pcore_name).trimmingCharacters(in: .whitespaces)
            let eLab = cChars(info.ecore_name).trimmingCharacters(in: .whitespaces)
            next.pCoreLabel = pLab.isEmpty ? nil : pLab
            next.eCoreLabel = eLab.isEmpty ? nil : eLab
        }
        let cpu = blend(display.cpuPercent, r.cpu.package_percent)
        next.cpuPercent = cpu
        next.cpuUser = blend(display.cpuUser, r.cpu.user_percent)
        next.cpuSystem = blend(display.cpuSystem, r.cpu.system_percent)
        next.loadAvg = [r.cpu.load_avg.0, r.cpu.load_avg.1, r.cpu.load_avg.2]
        next.perCore = copyCores(r.cpu)
        next.hasCPUPower = r.chip.has_cpu_power != 0
        next.hasGPUPower = r.chip.has_gpu_power != 0
        next.hasGPUUtil = r.chip.has_gpu_util != 0
        next.gpuName = cChars(r.chip.gpu_name)
        next.gpuMem = r.chip.gpu_mem_bytes
        next.cpuWatts = blend(display.cpuWatts, r.chip.cpu_watts)
        next.gpuPercent = blend(display.gpuPercent, r.chip.gpu_percent)
        next.gpuWatts = blend(display.gpuWatts, r.chip.gpu_watts)
        next.aneWatts = r.chip.ane_watts
        next.dramWatts = r.chip.dram_watts
        next.chipWatts = next.cpuWatts + next.gpuWatts + next.aneWatts + next.dramWatts

        if r.slow {
            next.fans = copyFans(r.sensors)
            next.systemWatts = r.sensors.system_watts > 0 ? blend(display.systemWatts, r.sensors.system_watts) : 0
            next.dcInWatts = r.sensors.dcin_watts

            if r.temp.have_cpu != 0 {
                next.cpuTemp = blend(display.cpuTemp == 0 ? r.temp.cpu_temp : display.cpuTemp, r.temp.cpu_temp)
                cpuTempHist.append((now, next.cpuTemp))
            }
            if r.temp.have_gpu != 0 {
                next.gpuTemp = blend(display.gpuTemp == 0 ? r.temp.gpu_temp : display.gpuTemp, r.temp.gpu_temp)
                gpuTempHist.append((now, next.gpuTemp))
            }
        }
        let cutoff = now.addingTimeInterval(-300)
        cpuTempHist.removeAll { $0.0 < cutoff }
        gpuTempHist.removeAll { $0.0 < cutoff }
        next.cpuTempPeak = cpuTempHist.map(\.1).max() ?? next.cpuTemp
        next.gpuTempPeak = gpuTempHist.map(\.1).max() ?? next.gpuTemp

        next.memPercent = blend(display.memPercent, r.memory.used_percent)
        next.memUsed = r.memory.used_bytes
        next.memPhys = r.memory.phys_bytes
        next.swapUsed = r.memory.swap_used
        next.memApp = r.memory.app_bytes
        next.memWired = r.memory.wired_bytes
        next.memCompressed = r.memory.compressed_bytes
        next.memCached = r.memory.cached_bytes
        next.memFree = r.memory.free_bytes
        next.pressure = Int(r.memory.pressure_level)

        if r.slow {
            next.hasBattery = r.battery.has_battery != 0
            next.batteryLevel = r.battery.level_percent
            next.batteryHealthRaw = r.battery.health_percent
            let resolvedHealth = Self.resolveBatteryHealth(
                officialPct: officialBatteryHealth,
                rawPercent: r.battery.health_percent
            )
            next.batteryHealth = resolvedHealth.display
            next.hasOfficialBatteryHealth = resolvedHealth.isOfficial
            next.batteryCycles = Int(r.battery.cycle_count)
            next.isCharging = r.battery.is_charging != 0
            next.isAC = r.battery.is_ac != 0
            next.batteryTemp = r.battery.temperature
            next.batteryVoltage = r.battery.voltage
            next.batteryWatts = blend(display.batteryWatts, r.battery.watts)
            next.timeToEmpty = Int(r.battery.time_to_empty)
            next.timeToFull = Int(r.battery.time_to_full)
            next.adapterWatts = Int(r.battery.adapter_watts)
            next.capacityNow = Int(r.battery.cur_capacity_mah)
            next.capacityFull = Int(r.battery.max_capacity_mah)
            next.capacityDesign = Int(r.battery.design_capacity_mah)
            if next.hasBattery {
                refreshOfficialBatteryHealthIfNeeded(now: now)
            }
            if let smart = r.nvmeSmart {
                Self.applyNVMeSmart(smart, to: &next)
            }
        }

        next.diskTotal = r.disk.total_bytes
        next.diskAvail = r.disk.available_important
        next.netIface = cChars(r.net.iface)
        next.netActiveCount = Int(r.net.active_iface_count)
        next.isWifi = !next.netIface.isEmpty && wifiIfaceName == next.netIface

        // 仅在存在有效采样间隔时计算速率，首帧或切回后只建立基线，防止把离开期间的累计值压进首帧速率
        let validInterval = r.elapsedSec > 0.05
        if validInterval && haveNet && r.net.has_delta != 0 {
            next.netDown = Double(r.net.rx_delta) / r.elapsedSec
            next.netUp = Double(r.net.tx_delta) / r.elapsedSec
        } else {
            next.netDown = 0
            next.netUp = 0
        }
        prevRx = r.net.rx_bytes
        prevTx = r.net.tx_bytes
        haveNet = true
        next.netRxTotal = r.net.rx_bytes
        next.netTxTotal = r.net.tx_bytes

        // 磁盘读写:优先用 IOBlockStorageDriver 的累计字节(不受进程退出影响),没有再退回进程 rusage 之和
        var diskDelta: UInt64 = 0
        let dRead = r.disk.read_bytes, dWrite = r.disk.write_bytes
        if dRead > 0 || dWrite > 0 {
            if validInterval, haveDiskBytes, dRead >= prevDiskRead, dWrite >= prevDiskWrite {
                let dr = dRead - prevDiskRead, dw = dWrite - prevDiskWrite
                diskDelta = dr + dw
                next.diskRead = blend(display.diskRead, Double(dr) / r.elapsedSec)
                next.diskWrite = blend(display.diskWrite, Double(dw) / r.elapsedSec)
            } else {
                next.diskRead = 0
                next.diskWrite = 0
            }
            prevDiskRead = dRead
            prevDiskWrite = dWrite
            haveDiskBytes = true
        } else if wantProcs {
            if validInterval, haveDiskIO, r.procsDiskioTotal >= prevDiskIO {
                diskDelta = r.procsDiskioTotal - prevDiskIO
            }
            prevDiskIO = r.procsDiskioTotal
            haveDiskIO = true
            fallbackDiskDelta = diskDelta
        } else {
            diskDelta = validInterval ? fallbackDiskDelta : 0
        }

        if let groups = r.groups {
            next.groups = groups.filter { groupFilter?($0) ?? true }
            next.hasProcCPUSample = r.hasProcCPUSample
            if r.hasProcCPUSample, let top = next.groups.first, top.cpuPercent >= 0.5 {
                next.topPowerName = top.name
            } else {
                next.topPowerName = "—"
            }
        }

        append(&next.cpuHistory, cpu)
        append(&next.gpuHistory, next.gpuPercent)
        append(&next.memHistory, next.memPercent)
        append(&next.netDownHistory, next.netDown)
        append(&next.netUpHistory, next.netUp)

        let diskUsedPct: Double
        if next.diskTotal > 0, next.diskTotal > next.diskAvail {
            diskUsedPct = 100.0 * Double(next.diskTotal - next.diskAvail) / Double(next.diskTotal)
        } else {
            diskUsedPct = 0
        }
        let thermal = ProcessInfo.processInfo.thermalState.rawValue
        next.thermalState = thermal
        next.health = HealthScore.evaluate(
            cpuPercent: cpu,
            memoryPressure: next.pressure,
            diskUsedPercent: diskUsedPct,
            hasBattery: next.hasBattery,
            batteryHealth: next.batteryHealth,
            cycleCount: next.batteryCycles,
            thermalState: thermal,
            diskIODelta: diskDelta,
            uptimeSec: r.uptimeSec,
            driveFailing: r.driveFailing != 0 || (next.hasDiskSmart && (next.diskCriticalWarning != 0 || next.diskMediaErrors > 0))
        )
        next.primed = true

        display = next
        snap = next
    }

    private func blend(_ old: Double, _ new: Double) -> Double {
        if !display.primed { return new }
        return 0.5 * old + 0.5 * new
    }

    private func append(_ hist: inout [Double], _ value: Double) {
        hist.append(value)
        if hist.count > 120 { hist.removeFirst(hist.count - 120) }
    }
}

private struct CProc {
    var pid: Int
    var name: String
    var phys_footprint: UInt64
    var cpu_ns: UInt64
    var diskio: UInt64
}

private func copyFans(_ s: CMSensorSample) -> [FanReading] {
    let n = max(0, min(Int(s.fan_count), Int(CM_MAX_FANS)))
    let rpm = withUnsafeBytes(of: s.fan_rpm) { Array($0.bindMemory(to: Double.self)) }
    let lo = withUnsafeBytes(of: s.fan_min) { Array($0.bindMemory(to: Double.self)) }
    let hi = withUnsafeBytes(of: s.fan_max) { Array($0.bindMemory(to: Double.self)) }
    return (0..<n).map { FanReading(rpm: rpm[$0], min: lo[$0], max: hi[$0]) }
}

private func copyCores(_ cpu: CMCPUSample) -> [Double] {
    let count = max(0, min(Int(cpu.core_count), Int(CM_MAX_CORES)))
    return withUnsafeBytes(of: cpu.per_core) { raw in
        let ptr = raw.bindMemory(to: Double.self)
        return (0..<count).map { min(100, max(0, ptr[$0])) }
    }
}

private func cChars<T>(_ value: T) -> String {
    withUnsafeBytes(of: value) { raw in
        guard let base = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return "" }
        return String(cString: base)
    }
}

private func copyProcs(_ samplePtr: UnsafePointer<CMProcSample>) -> [CProc] {
    let count = max(0, min(Int(samplePtr.pointer(to: \.count)!.pointee), Int(CM_MAX_PROCS)))
    let rowsPtr = UnsafeRawPointer(samplePtr.pointer(to: \.rows)!)
        .assumingMemoryBound(to: CMProcRow.self)
    var out: [CProc] = []
    out.reserveCapacity(count)
    for i in 0..<count {
        let rowPtr = rowsPtr.advanced(by: i)
        let namePtr = UnsafeRawPointer(rowPtr.pointer(to: \.name)!)
            .assumingMemoryBound(to: CChar.self)
        out.append(CProc(
            pid: Int(rowPtr.pointer(to: \.pid)!.pointee),
            name: String(cString: namePtr),
            phys_footprint: rowPtr.pointer(to: \.phys_footprint)!.pointee,
            cpu_ns: rowPtr.pointer(to: \.cpu_ns)!.pointee,
            diskio: rowPtr.pointer(to: \.diskio)!.pointee
        ))
    }
    return out
}

// MARK: - Health score

struct HealthFactor: Identifiable, Equatable {
    let id: String
    let title: String
    let points: Int

    var sentence: String { L10n.t("\(title)，影响 \(points) 分", "\(title) (−\(points))") }
}

struct HealthReport: Equatable {
    var score: Int
    var band: String
    var factors: [HealthFactor]

    var subtitle: String {
        if let first = factors.first {
            return first.title
        }
        return L10n.t("当前指标正常", "All metrics look normal")
    }

    var symbolName: String {
        if score > 84 { return "sun.max.fill" }
        if score > 64 { return "sun.max.fill" }
        if score > 44 { return "cloud.sun.fill" }
        return "cloud.fill"
    }
}

enum HealthScore {
    static func evaluate(
        cpuPercent: Double,
        memoryPressure: Int,
        diskUsedPercent: Double,
        hasBattery: Bool,
        batteryHealth: Double,
        cycleCount: Int,
        thermalState: Int,
        diskIODelta: UInt64,
        uptimeSec: Double,
        driveFailing: Bool
    ) -> HealthReport {
        var score = 100
        var factors: [HealthFactor] = []

        if cpuPercent > 85 {
            factors.append(.init(id: "cpu", title: L10n.t("CPU 负载偏高", "High CPU load"), points: 20))
            score = 80
        } else if cpuPercent > 50 {
            factors.append(.init(id: "cpu", title: L10n.t("CPU 负载偏高", "High CPU load"), points: 10))
            score = 90
        }

        // XNU kern.memorystatus_vm_pressure_level: 1=正常(不扣分), 2=警告(-10), 4=严重(-20), 0/未知(不扣分)
        if memoryPressure == 2 {
            factors.append(.init(id: "memory", title: L10n.t("内存压力偏高", "High memory pressure"), points: 10))
            score -= 10
        } else if memoryPressure == 4 {
            factors.append(.init(id: "memory", title: L10n.t("内存压力严重", "Critical memory pressure"), points: 20))
            score -= 20
        }

        if diskUsedPercent > 93 {
            factors.append(.init(id: "disk", title: L10n.t("磁盘空间不足", "Low disk space"), points: 20))
            score -= 20
        } else if diskUsedPercent > 80 {
            factors.append(.init(id: "disk", title: L10n.t("磁盘空间不足", "Low disk space"), points: 10))
            score -= 10
        }

        if hasBattery && cycleCount >= 801 {
            factors.append(.init(id: "batteryCycles", title: L10n.t("电池老化", "Battery aging"), points: 10))
            score -= 10
        }

        if hasBattery {
            if batteryHealth <= 59 {
                factors.append(.init(id: "batteryHealth", title: L10n.t("电池健康度偏低", "Low battery health"), points: 20))
                score -= 20
            } else if batteryHealth < 80 {
                factors.append(.init(id: "batteryHealth", title: L10n.t("电池健康度偏低", "Low battery health"), points: 10))
                score -= 10
            }
        }

        if thermalState == 2 {
            factors.append(.init(id: "thermal", title: L10n.t("温度偏高", "Running hot"), points: 5))
            score -= 5
        } else if thermalState == 3 {
            factors.append(.init(id: "thermal", title: L10n.t("温度偏高", "Running hot"), points: 15))
            score -= 15
        }

        if diskIODelta > 150 * 1024 * 1024 {
            factors.append(.init(id: "diskIO", title: L10n.t("磁盘读写繁忙", "Heavy disk I/O"), points: 5))
            score -= 5
        }

        if uptimeSec > 14 * 86400 {
            factors.append(.init(id: "uptime", title: L10n.t("很久没重启了", "Long uptime, consider a restart"), points: 6))
            score -= 6
        } else if uptimeSec > 7 * 86400 {
            factors.append(.init(id: "uptime", title: L10n.t("很久没重启了", "Long uptime, consider a restart"), points: 3))
            score -= 3
        }

        if driveFailing {
            let pts: Int
            if score - 44 > 30 {
                pts = score - 44
            } else {
                pts = 30
            }
            factors.append(.init(id: "driveFailing", title: L10n.t("硬盘存在故障风险", "Drive failure risk"), points: pts))
            score -= pts
        }

        score = max(0, min(100, score))
        let band: String
        if score > 84 {
            band = L10n.t("很好", "Excellent")
        } else if score > 64 {
            band = L10n.t("良好", "Good")
        } else if score > 44 {
            band = L10n.t("一般", "Fair")
        } else {
            band = L10n.t("需要留意", "Needs attention")
        }
        return HealthReport(score: score, band: band, factors: factors)
    }
}

enum LoadLabel {
    /// 按 CPU 占用率分档。原先按芯片瓦数分档,Apple Silicon 日常远低于 20W、Intel 拿不到功耗,
    /// 结果几乎永远显示「低负载」;占用率在两种架构上都可靠
    static func from(percent: Double) -> String {
        if percent < 25 { return L10n.t("低负载", "Light") }
        if percent < 60 { return L10n.t("正常", "Normal") }
        if percent < 85 { return L10n.t("繁忙", "Busy") }
        return L10n.t("高负载", "Heavy")
    }
}

enum PressureLabel {
    static func from(_ level: Int) -> String {
        switch level {
        case 1: return L10n.t("压力正常", "Pressure OK")
        case 2: return L10n.t("压力偏高", "Pressure high")
        case 4: return L10n.t("压力严重", "Pressure critical")
        default: return L10n.t("压力未知", "Pressure unknown")
        }
    }
}

enum ThermalLabel {
    static func from(_ state: Int) -> String {
        switch state {
        case 2: return L10n.t("偏热", "Warm")
        case 3: return L10n.t("过热", "Hot")
        default: return L10n.t("正常", "Normal")
        }
    }
}
