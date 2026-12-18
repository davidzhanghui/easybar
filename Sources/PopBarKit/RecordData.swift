import Cocoa
import PopBarCore
import PopBarPlatform
import PopBarDesign

// MARK: - 旁挂数据

/// 一次点击:t 为「已录制时长」(不含暂停),x/y 为录制区内的归一化坐标(左上原点)
struct ClickMark: Codable, Equatable {
    var t: Double
    var x: Double
    var y: Double
    /// 0 左键 / 1 右键 / 2 中键
    var button: Int = 0
}

/// 录制中打的标记点,导出时用来快速定位
struct RecordMarker: Codable, Equatable {
    var t: Double
}

/// 摄像头旁挂视频的在成品上的位置(归一化,左上原点)
struct CameraSidecar: Codable, Equatable {
    var file: String
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var mirror: Bool
}

/// 一段录制附带的全部元数据,存到 RecordData/<key>/sidecar.json
struct RecordSidecar: Codable, Equatable {
    var version: Int = 1
    /// 记下它属于哪个视频:清理孤儿目录时要用
    var videoPath: String = ""
    var duration: Double = 0
    var videoWidth: Int = 0
    var videoHeight: Int = 0
    /// 自由选区时的录制区(Cocoa 全局坐标);跟随窗口时为空
    var areaRect: [Double]?
    var windowID: UInt32?
    /// 录制时是否开了麦克风 —— 导出时用来判断第二条音轨是不是麦克风
    var micEnabled: Bool = false
    /// 录制时是否开了系统声音（nil 表示旧版本未记录，按兼容模式处理）
    var systemAudioEnabled: Bool? = nil
    /// 录制到的音轨数
    var audioTrackCount: Int? = nil
    /// 会话生命周期状态:recording | finishing | ready | recovering
    var status: String = "ready"
    var createdAt: Double? = nil
    var updatedAt: Double? = nil
    var missingSince: Double? = nil
    /// 摄像头文件相对主片起点的偏移（秒，正值表示摄像头更早开始）
    var cameraOffset: Double = 0
    var clicks: [ClickMark] = []
    var markers: [RecordMarker] = []
    var camera: CameraSidecar?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        videoPath = (try? c.decodeIfPresent(String.self, forKey: .videoPath)) ?? ""
        duration = (try? c.decodeIfPresent(Double.self, forKey: .duration)) ?? 0
        videoWidth = (try? c.decodeIfPresent(Int.self, forKey: .videoWidth)) ?? 0
        videoHeight = (try? c.decodeIfPresent(Int.self, forKey: .videoHeight)) ?? 0
        areaRect = try? c.decodeIfPresent([Double].self, forKey: .areaRect)
        windowID = try? c.decodeIfPresent(UInt32.self, forKey: .windowID)
        micEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .micEnabled)) ?? false
        systemAudioEnabled = try? c.decodeIfPresent(Bool.self, forKey: .systemAudioEnabled)
        audioTrackCount = try? c.decodeIfPresent(Int.self, forKey: .audioTrackCount)
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "ready"
        createdAt = try? c.decodeIfPresent(Double.self, forKey: .createdAt)
        updatedAt = try? c.decodeIfPresent(Double.self, forKey: .updatedAt)
        missingSince = try? c.decodeIfPresent(Double.self, forKey: .missingSince)
        cameraOffset = (try? c.decodeIfPresent(Double.self, forKey: .cameraOffset)) ?? 0
        clicks = (try? c.decodeIfPresent([ClickMark].self, forKey: .clicks)) ?? []
        markers = (try? c.decodeIfPresent([RecordMarker].self, forKey: .markers)) ?? []
        camera = try? c.decodeIfPresent(CameraSidecar.self, forKey: .camera)
    }

    var area: CGRect? {
        guard let a = areaRect, a.count == 4 else { return nil }
        return CGRect(x: a[0], y: a[1], width: a[2], height: a[3])
    }
}

/// 分段录制清单:记录临时片段路径,合并成功并验证前不清理源片段
struct RecordManifest: Codable, Equatable {
    var finalPath: String
    var segments: [String]
    var cameraSegments: [String]
    var container: String
    var createdAt: Double
}

struct RecoverableSession: Equatable {
    let directory: URL
    let videoPath: String?
    let hasCamera: Bool
    let updatedAt: Date
}

/// 旁挂数据的落盘位置。目录名用稳定哈希 —— String.hashValue 每次启动都不同,不能做目录名。
enum RecordDataStore {
    static var root: URL { PopBarConfig.directoryURL.appendingPathComponent("RecordData", isDirectory: true) }

    private static let lock = NSLock()
    private static var protectedKeys: Set<String> = []

    /// FNV-1a 64 位:同一路径永远得到同一个 key
    static func stableKey(_ path: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in path.utf8 {
            hash ^= UInt64(b)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    static func key(for video: URL) -> String {
        stableKey(video.standardizedFileURL.path)
    }

    static func protect(for video: URL) {
        let k = key(for: video)
        lock.lock(); protectedKeys.insert(k); lock.unlock()
    }

    static func unprotect(for video: URL) {
        let k = key(for: video)
        lock.lock(); protectedKeys.remove(k); lock.unlock()
    }

    static func isProtected(key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return protectedKeys.contains(key)
    }

    static func directory(for video: URL) -> URL {
        root.appendingPathComponent(key(for: video), isDirectory: true)
    }

    static func sidecarURL(for video: URL) -> URL {
        directory(for: video).appendingPathComponent("sidecar.json")
    }

    static func manifestURL(for video: URL) -> URL {
        directory(for: video).appendingPathComponent("manifest.json")
    }

    /// 摄像头旁挂视频的落盘位置(写入前需确保父目录存在)
    static func cameraURL(for video: URL) -> URL {
        directory(for: video).appendingPathComponent("camera.mov")
    }

    /// 开录前先登记保护并写好 recording 状态,避免录制中途刷新历史误删 camera.mov
    static func beginSession(for video: URL, now: Date = Date()) {
        protect(for: video)
        var s = RecordSidecar()
        s.videoPath = video.path
        s.status = "recording"
        s.createdAt = now.timeIntervalSince1970
        s.updatedAt = now.timeIntervalSince1970
        save(s, for: video)
    }

    static func markStatus(_ status: String, for video: URL, now: Date = Date()) {
        var s = load(for: video) ?? RecordSidecar()
        if s.videoPath.isEmpty { s.videoPath = video.path }
        s.status = status
        if s.createdAt == nil { s.createdAt = now.timeIntervalSince1970 }
        s.updatedAt = now.timeIntervalSince1970
        save(s, for: video)
    }

    static func saveManifest(_ manifest: RecordManifest, for video: URL) {
        guard let data = try? JSONEncoder().encode(manifest) else { return }
        let dir = directory(for: video)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: manifestURL(for: video), options: .atomic)
    }

    static func removeManifest(for video: URL) {
        try? FileManager.default.removeItem(at: manifestURL(for: video))
    }

    static func save(_ sidecar: RecordSidecar, for video: URL) {
        guard let data = try? JSONEncoder().encode(sidecar) else { return }
        let dir = directory(for: video)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: sidecarURL(for: video), options: .atomic)
    }

    static func load(for video: URL) -> RecordSidecar? {
        guard let data = try? Data(contentsOf: sidecarURL(for: video)),
              let s = try? JSONDecoder().decode(RecordSidecar.self, from: data) else { return nil }
        return s
    }

    static func remove(for video: URL) {
        try? FileManager.default.removeItem(at: directory(for: video))
    }

    /// 移入废纸篓（与视频删除保持可恢复一致性）
    @discardableResult
    static func trash(for video: URL) -> Bool {
        let dir = directory(for: video)
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return true }
        do {
            try fm.trashItem(at: dir, resultingItemURL: nil)
            return true
        } catch {
            return false
        }
    }

    /// 重新关联原片路径时把旁挂目录迁到新路径的 key 下
    @discardableResult
    static func relink(from oldURL: URL, to newURL: URL) -> Bool {
        let fm = FileManager.default
        let oldDir = directory(for: oldURL)
        let newDir = directory(for: newURL)
        if oldDir.standardizedFileURL != newDir.standardizedFileURL,
           fm.fileExists(atPath: oldDir.path),
           !fm.fileExists(atPath: newDir.path) {
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
            do {
                try fm.moveItem(at: oldDir, to: newDir)
            } catch {
                return false
            }
        }
        if var s = load(for: newURL) {
            s.videoPath = newURL.path
            s.missingSince = nil
            s.updatedAt = Date().timeIntervalSince1970
            save(s, for: newURL)
        }
        return true
    }

    /// 位于外接/网络卷（/Volumes/<name>/...）且卷当前未挂载时返回 true
    static func isOnUnmountedVolume(_ path: String) -> Bool {
        guard path.hasPrefix("/Volumes/") else { return false }
        let comps = (path as NSString).pathComponents
        guard comps.count >= 3 else { return false }
        let volRoot = "/\(comps[1])/\(comps[2])"
        return !FileManager.default.fileExists(atPath: volRoot)
    }

    /// 扫描未完成或待恢复会话（崩溃/强退遗留）
    static func recoverableSessions() -> [RecoverableSession] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var out: [RecoverableSession] = []
        for dir in dirs {
            guard !isProtected(key: dir.lastPathComponent) else { continue }
            let file = dir.appendingPathComponent("sidecar.json")
            let data = try? Data(contentsOf: file)
            let s = data.flatMap { try? JSONDecoder().decode(RecordSidecar.self, from: $0) }
            let items = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            let hasCam = items.contains { $0.hasPrefix("camera") && $0.hasSuffix(".mov") }
            let hasManifest = items.contains("manifest.json")
            let inProgress = s.map { ["recording", "finishing", "recovering"].contains($0.status) } ?? true
            guard inProgress && (hasCam || hasManifest) else { continue }
            let mtime = latestModificationDate(in: dir) ?? Date.distantPast
            out.append(RecoverableSession(directory: dir, videoPath: s?.videoPath, hasCamera: hasCam, updatedAt: mtime))
        }
        return out.sorted { $0.updatedAt > $1.updatedAt }
    }

    static func directorySize(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if vals?.isRegularFile == true { total += Int64(vals?.fileSize ?? 0) }
        }
        return total
    }

    static func totalBytes() -> Int64 {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.reduce(0) { $0 + directorySize($1) }
    }

    static func clearUnprotectedOrphans() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs where !isProtected(key: dir.lastPathComponent) {
            try? fm.removeItem(at: dir)
        }
    }

    private static func latestModificationDate(in dir: URL) -> Date? {
        let fm = FileManager.default
        var latest = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for u in items {
            if let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                if latest == nil || d > latest! { latest = d }
            }
        }
        return latest
    }

    static func pruneOrphans() {
        pruneOrphans(now: Date())
    }

    /// 后台清理孤儿目录,避免阻塞主线程枚举和解码
    static func pruneOrphansAsync(trackedPaths: Set<String> = []) {
        DispatchQueue.global(qos: .utility).async {
            pruneOrphans(now: Date(), trackedPaths: trackedPaths)
        }
    }

    /// 带保护期、宽限期与离线卷保护的旁挂清理:
    /// - 活动/收尾会话（protectedKeys）永不删除
    /// - 缺失或损坏的 sidecar、recording/finishing/recovering 状态在宽限期内保留，便于崩溃恢复
    /// - 外接卷未挂载时保留
    /// - 历史外且已失效超过宽限期的才清理；未跟踪的旧 ready 目录超过预算按最旧优先回收
    static func pruneOrphans(now: Date = Date(),
                             gracePeriod: TimeInterval = 7 * 24 * 3600,
                             maxUntrackedBytes: Int64 = 2 * 1024 * 1024 * 1024,
                             trackedPaths: Set<String> = []) {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var untrackedReady: [(dir: URL, updatedAt: Double, bytes: Int64)] = []

        for dir in dirs {
            guard !isProtected(key: dir.lastPathComponent) else { continue }
            let file = dir.appendingPathComponent("sidecar.json")
            guard let data = try? Data(contentsOf: file),
                  var s = try? JSONDecoder().decode(RecordSidecar.self, from: data) else {
                // sidecar 缺失或损坏:若在宽限期内（例如正在初始化或刚崩溃），不能直接删
                let mtime = latestModificationDate(in: dir) ?? now
                if now.timeIntervalSince(mtime) >= gracePeriod {
                    try? fm.removeItem(at: dir)
                }
                continue
            }

            if ["recording", "finishing", "recovering"].contains(s.status) {
                let mtime = s.updatedAt.map { Date(timeIntervalSince1970: $0) }
                    ?? latestModificationDate(in: dir) ?? now
                let videoExists = !s.videoPath.isEmpty && fm.fileExists(atPath: s.videoPath)
                if !videoExists && now.timeIntervalSince(mtime) >= gracePeriod {
                    try? fm.removeItem(at: dir)
                }
                continue
            }

            if !s.videoPath.isEmpty && fm.fileExists(atPath: s.videoPath) {
                if s.missingSince != nil {
                    s.missingSince = nil
                    s.updatedAt = now.timeIntervalSince1970
                    if let updated = try? JSONEncoder().encode(s) {
                        try? updated.write(to: file, options: .atomic)
                    }
                }
                if !trackedPaths.isEmpty && !trackedPaths.contains(s.videoPath) {
                    let t = s.updatedAt ?? s.createdAt ?? (latestModificationDate(in: dir)?.timeIntervalSince1970 ?? 0)
                    untrackedReady.append((dir, t, directorySize(dir)))
                }
                continue
            }

            // 视频不存在:若位于未挂载卷，先保留，等卷重新挂载
            if !s.videoPath.isEmpty && isOnUnmountedVolume(s.videoPath) {
                continue
            }

            // 记录首次缺失时间,过宽限期再清理
            let firstMissing = s.missingSince ?? (s.updatedAt ?? now.timeIntervalSince1970)
            if s.missingSince == nil {
                s.missingSince = now.timeIntervalSince1970
                if let updated = try? JSONEncoder().encode(s) {
                    try? updated.write(to: file, options: .atomic)
                }
                if gracePeriod > 0 { continue }
            }
            if now.timeIntervalSince1970 - firstMissing >= gracePeriod {
                try? fm.removeItem(at: dir)
            }
        }

        // N3: 历史列表外（被 limit 挤出）的旁挂目录总占用超预算时，按最旧优先回收
        if maxUntrackedBytes > 0, !untrackedReady.isEmpty {
            var total = untrackedReady.reduce(Int64(0)) { $0 + $1.bytes }
            if total > maxUntrackedBytes {
                for item in untrackedReady.sorted(by: { $0.updatedAt < $1.updatedAt }) {
                    guard total > maxUntrackedBytes else { break }
                    try? fm.removeItem(at: item.dir)
                    total -= item.bytes
                }
            }
        }
    }
}

// MARK: - 窗口几何

/// 读某个窗口当前的 Cocoa 全局 frame。
/// 跟随窗口录制时用它在「点击发生的那一刻」取准窗口位置,而不是等下一次轮询。
enum CGWindowGeometry {
    static func cocoaFrame(of windowID: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let w = list.first,
              let bounds = w[kCGWindowBounds as String] as? [String: CGFloat],
              let r = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              r.width >= 1, r.height >= 1 else { return nil }
        return Screen.cocoaRect(from: r)
    }
}

// MARK: - 点击采集

/// 录制期间的鼠标点击采集。
/// 用 NSEvent 全局监听而不是 CGEvent tap:鼠标事件的全局监听不需要「辅助功能」权限
/// (只有键盘事件才需要),少一个新 TCC 授权。
@MainActor
final class ClickRecorder {
    /// 已录制时长(不含暂停);暂停时返回负值表示「不要记录」
    var durationProvider: () -> TimeInterval = { -1 }
    /// 当前录制区(Cocoa 全局坐标);窗口跟随时每次点击实时取窗口 frame
    var areaProvider: () -> CGRect? = { nil }
    /// PopBar 自己的面板 / 红框:落在这些矩形里的点击不算画面内的点击
    var ownRectsProvider: () -> [CGRect] = { [] }

    private(set) var clicks: [ClickMark] = []
    private var monitor: Any?

    static let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    var isRunning: Bool { monitor != nil }

    func start() {
        stop()
        clicks = []
        // 全局监听器回调在主线程投递,assumeIsolated 是安全的
        monitor = NSEvent.addGlobalMonitorForEvents(matching: Self.mask) { [weak self] event in
            MainActor.assumeIsolated { self?.record(event) }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func record(_ event: NSEvent) {
        let t = durationProvider()
        guard t >= 0 else { return }        // 暂停中 / 还没开录
        let p = NSEvent.mouseLocation
        guard let area = areaProvider() else { return }
        if ownRectsProvider().contains(where: { $0.contains(p) }) { return }
        guard let (x, y) = Self.normalize(p, in: area) else { return }
        let index: Int
        switch event.type {
        case .rightMouseDown: index = 1
        case .otherMouseDown: index = 2
        default: index = 0
        }
        clicks.append(ClickMark(t: t, x: x, y: y, button: index))
    }

    /// 全局点 → 录制区内归一化坐标(左上原点);落在区域外返回 nil
    static func normalize(_ p: CGPoint, in area: CGRect) -> (Double, Double)? {
        guard area.width > 0, area.height > 0 else { return nil }
        let x = (p.x - area.minX) / area.width
        let y = 1 - (p.y - area.minY) / area.height
        guard x >= 0, x <= 1, y >= 0, y <= 1 else { return nil }
        return (Double(x), Double(y))
    }
}
