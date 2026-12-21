import Cocoa
import ScreenCaptureKit
@preconcurrency import AVFoundation
import UserNotifications
import PopBarCore
import PopBarPlatform
import PopBarDesign

// MARK: - 纯逻辑(无副作用,便于测试)

enum RecordUtil {
    /// H.264 要求偶数边长:向下对齐,最小 2 px
    static func evenPixel(_ value: CGFloat) -> Int {
        guard value.isFinite else { return 2 }
        let clamped = min(max(value.rounded(), 2), 65536)
        return max(Int(clamped) & ~1, 2)
    }

    static func outputPixelSize(area: CGRect, recordScale: Int) -> CGSize {
        let s = CGFloat(recordScale == 1 ? 1 : 2)
        return CGSize(width: CGFloat(evenPixel(area.width * s)),
                      height: CGFloat(evenPixel(area.height * s)))
    }

    /// 选区(Cocoa 全局,左下原点) → SCK sourceRect(display 左上原点)
    static func sourceRect(global rect: CGRect, screenFrame: CGRect) -> CGRect {
        CGRect(x: rect.minX - screenFrame.minX,
               y: screenFrame.maxY - rect.maxY,
               width: rect.width, height: rect.height)
    }

    /// mm:ss;超过 1 小时显示 h:mm:ss
    static func durationText(_ t: TimeInterval) -> String {
        guard t.isFinite else { return "00:00" }
        let clamped = min(max(t, 0), 3600 * 999)
        let total = max(Int(clamped.rounded()), 0)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    static func fileStem(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "EasyBar-Rec-" + f.string(from: date)
    }

    /// 同名则追加 -2、-3 …
    static func uniqueURL(in dir: URL, stem: String, ext: String) -> URL {
        var url = dir.appendingPathComponent("\(stem).\(ext)")
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(stem)-\(i).\(ext)")
            i += 1
        }
        return url
    }

    /// 录制码率粗估(byte/s):按「每像素每帧多少 bit」的经验系数,
    /// 用途是让用户在录之前对体积有个概念,不追求精确。
    static func estimatedBytesPerSecond(width: Int, height: Int, fps: Int, codec: String) -> Double {
        let bpp = codec == "hevc" ? 0.05 : 0.07
        return Double(max(width, 0)) * Double(max(height, 0)) * Double(max(fps, 1)) * bpp / 8
    }

    static func byteText(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(max(bytes, 0)) B" }
        let kb = Double(bytes) / 1024
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1024)
    }

    /// GIF 体积粗估:帧数 × 宽 × 高 × 0.3 byte
    static func gifBytes(frames: Int, width: Int, height: Int) -> Int64 {
        Int64(max(frames, 0)) * Int64(max(width, 0)) * Int64(max(height, 0)) * 3 / 10
    }

    static func fileSize(_ url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }
}

/// 按屏幕记住上次录屏选区(M2 FR-16)
enum RecordRectMemory {
    static func key(_ screen: NSScreen) -> String {
        if let uuid = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenUUID")] as? String, !uuid.isEmpty {
            return uuid
        }
        if let num = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
           let cfUUID = CGDisplayCreateUUIDFromDisplayID(num)?.takeRetainedValue() {
            return CFUUIDCreateString(nil, cfUUID) as String
        }
        return "\(Int(screen.frame.width))x\(Int(screen.frame.height))"
    }

    static func encode(_ rect: CGRect) -> String {
        "\(Int(rect.minX.rounded())),\(Int(rect.minY.rounded())),\(Int(rect.width.rounded())),\(Int(rect.height.rounded()))"
    }

    static func decode(_ s: String) -> CGRect? {
        let p = s.split(separator: ",").compactMap { Double($0) }
        guard p.count == 4, p[2] >= 2, p[3] >= 2 else { return nil }
        return CGRect(x: p[0], y: p[1], width: p[2], height: p[3])
    }

    static func encodeLocal(_ localRect: CGRect) -> String {
        "local:" + encode(localRect)
    }

    static func decodeLocal(_ s: String, screenFrame: CGRect) -> CGRect? {
        if s.hasPrefix("local:") {
            return decode(String(s.dropFirst(6)))
        }
        return decode(s)?.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
    }

    static func rect(for screen: NSScreen) -> CGRect? {
        guard let s = ConfigStore.shared.config.snap.record.lastRects[key(screen)] else { return nil }
        return decode(s)
    }

    static func localRect(for screen: NSScreen) -> CGRect? {
        guard let s = ConfigStore.shared.config.snap.record.lastRects[key(screen)] else { return nil }
        return decodeLocal(s, screenFrame: screen.frame)
    }

    static func save(_ rect: CGRect, screen: NSScreen) {
        var c = ConfigStore.shared.config
        c.snap.record.lastRects[key(screen)] = encode(rect)
        try? ConfigStore.shared.save(c)
    }

    static func saveLocal(_ localRect: CGRect, screen: NSScreen) {
        var c = ConfigStore.shared.config
        c.snap.record.lastRects[key(screen)] = encodeLocal(localRect)
        try? ConfigStore.shared.save(c)
    }
}

/// 麦克风(M3):只有开启麦克风时才触发授权
enum MicPermission {
    static func ensure() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { c in
                AVCaptureDevice.requestAccess(for: .audio) { c.resume(returning: $0) }
            }
        case .denied, .restricted:
            await MainActor.run { denyAlert() }
            return false
        @unknown default:
            return false
        }
    }

    /// id → 名称;列表为空表示没有可用设备
    static func devices() -> [(id: String, name: String)] {
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external],
                                                       mediaType: .audio, position: .unspecified)
        return session.devices.map { (id: $0.uniqueID, name: $0.localizedName) }
    }

    static func deviceID(matching nameOrID: String) -> String? {
        guard !nameOrID.isEmpty else { return nil }
        let list = devices()
        return list.first { $0.id == nameOrID }?.id ?? list.first { $0.name == nameOrID }?.id
    }

    @MainActor private static func denyAlert() {
        let a = NSAlert()
        a.messageText = L10n.t("需要「麦克风」权限", "Microphone Permission Required")
        a.informativeText = L10n.t(
            "录屏带麦克风需要麦克风权限。\n请在 系统设置 → 隐私与安全性 → 麦克风 中允许 EasyBar。",
            "Microphone access is required to record microphone audio.\nAllow EasyBar in System Settings → Privacy & Security → Microphone.")
        a.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        a.addButton(withTitle: L10n.t("取消", "Cancel"))
        NSApp.activateForUI()
        if a.runModal() == .alertFirstButtonReturn,
           let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(u)
        }
    }
}

/// 麦克风音量测试:AVCaptureSession 配置、提交与启停全部放在同一串行队列,按代际隔离防竞态。
/// 授权由调用方先 MicPermission.ensure,这里只做采集。
final class MicLevelMonitor: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private var session: AVCaptureSession?
    private let queue = DispatchQueue(label: "PopBarMicLevel")
    private let genLock = NSLock()
    private var generation: UInt64 = 0
    private(set) var running = false
    /// 电平 0..1(-60dB..0dB 映射),主线程回调
    var onLevel: ((Float) -> Void)?
    /// 实际启动/停止结果回调（主线程）
    var onStateChange: ((Bool) -> Void)?

    private func bumpGeneration() -> UInt64 {
        genLock.lock(); defer { genLock.unlock() }
        generation &+= 1
        return generation
    }

    private func currentGeneration() -> UInt64 {
        genLock.lock(); defer { genLock.unlock() }
        return generation
    }

    /// deviceUID 传 nil 或空串时用系统默认输入
    func start(deviceUID: String?) {
        let gen = bumpGeneration()
        let uid = deviceUID
        queue.async { [weak self] in
            guard let self else { return }
            self.session?.stopRunning()
            self.session = nil
            guard self.currentGeneration() == gen else { return }

            let device = uid.flatMap({ $0.isEmpty ? nil : $0 })
                .flatMap { AVCaptureDevice(uniqueID: $0) }
                ?? AVCaptureDevice.default(for: .audio)
            guard let device else {
                self.finishStart(ok: false, gen: gen)
                return
            }

            let s = AVCaptureSession()
            s.beginConfiguration()
            guard let input = try? AVCaptureDeviceInput(device: device), s.canAddInput(input) else {
                s.commitConfiguration()
                self.finishStart(ok: false, gen: gen)
                return
            }
            s.addInput(input)
            let output = AVCaptureAudioDataOutput()
            guard s.canAddOutput(output) else {
                s.commitConfiguration()
                self.finishStart(ok: false, gen: gen)
                return
            }
            s.addOutput(output)
            output.setSampleBufferDelegate(self, queue: self.queue)
            s.commitConfiguration()

            guard self.currentGeneration() == gen else {
                self.finishStart(ok: false, gen: gen)
                return
            }
            s.startRunning()
            let ok = s.isRunning && self.currentGeneration() == gen
            if ok {
                self.session = s
            } else {
                s.stopRunning()
            }
            self.finishStart(ok: ok, gen: gen)
        }
    }

    private func finishStart(ok: Bool, gen: UInt64) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.currentGeneration() == gen else { return }
            self.running = ok
            self.onStateChange?(ok)
        }
    }

    func stop() {
        _ = bumpGeneration()
        running = false
        queue.async { [weak self] in
            guard let self else { return }
            self.session?.stopRunning()
            self.session = nil
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
              let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var length = 0
        var data: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                          totalLengthOut: &length, dataPointerOut: &data) == noErr,
              let data, length > 0 else { return }
        var sum: Float = 0
        var n = 0
        if asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 {
            n = length / MemoryLayout<Float>.size
            data.withMemoryRebound(to: Float.self, capacity: n) { p in
                for i in 0..<n { sum += p[i] * p[i] }
            }
        } else {
            n = length / MemoryLayout<Int16>.size
            data.withMemoryRebound(to: Int16.self, capacity: n) { p in
                for i in 0..<n { let f = Float(p[i]) / 32768; sum += f * f }
            }
        }
        guard n > 0 else { return }
        let db = 20 * log10(max(sqrt(sum / Float(n)), 1e-5))
        let level = min(max((db + 60) / 60, 0), 1)
        DispatchQueue.main.async { self.onLevel?(level) }
    }
}

// MARK: - 完成通知

enum RecordNotify {
    static let categoryID = "PopBarRecordDone"
    /// 旧版通知上的「导出 GIF」按钮;分类里已不再注册,只为兼容历史通知的点击
    static let gifActionID = "PopBarRecordGIF"
    static let exportActionID = "PopBarRecordExport"
    static let playActionID = "PopBarRecordPlay"
    /// GIF 成品只给「播放」:再导出 GIF / 编辑没有意义
    static let gifCategoryID = "PopBarRecordDoneGIF"
    static let pathKey = "path"

    private static var prepared = false

    /// 屏幕采集结束后,macOS 要把「屏幕共享中」状态撤掉,约 200~250ms 后通知中心会重建列表
    /// 并清空当前横幅(日志:Clearing banner to update root model)。通知抢在这之前投递,
    /// 横幅刚出现几十毫秒就被清掉 —— 所以投递前至少等采集结束这么久。
    static let postCaptureDelay: TimeInterval = 1.0
    private static var captureEndedAt: Date?

    /// 录屏的 SCStream 停止时调用
    static func markCaptureEnded() { captureEndedAt = Date() }

    /// 启动时调用:装上 delegate + 注册分类。
    /// 必须在应用启动早期执行——App 重启后点击历史通知的 action 时,
    /// 系统仍会投递响应,delegate 没装上就会被静默丢弃(点了没反应)。
    /// 不在这里请求通知授权,避免首次启动就弹窗。
    static func prepare() {
        guard !prepared else { return }
        prepared = true
        let center = UNUserNotificationCenter.current()
        center.delegate = NotificationRouter.shared
        let play = UNNotificationAction(identifier: playActionID,
                                        title: L10n.t("播放", "Play"), options: [])
        let edit = UNNotificationAction(identifier: exportActionID,
                                        title: L10n.t("编辑并导出", "Edit & Export"), options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: categoryID, actions: [play, edit],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: gifCategoryID, actions: [play],
                                   intentIdentifiers: [], options: []),
        ])
    }

    static func saved(_ url: URL, duration: TimeInterval, interrupted: Bool, title: String? = nil) {
        let size = RecordUtil.fileSize(url)
        let detail = "\(RecordUtil.durationText(duration)) · \(RecordUtil.byteText(size))"
        let titleText = title ?? (interrupted ? L10n.t("录制已中断，已保存", "Recording interrupted — partial video saved")
                                             : L10n.t("录屏已保存", "Recording saved"))
        prepare()
        let wait = captureEndedAt.map { postCaptureDelay - Date().timeIntervalSince($0) } ?? 0
        Task {
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            await deliver(url: url, title: titleText, body: detail)
        }
    }

    /// 先确认通知授权再投递；未授权 / 失败则用浮动条兜底（系统拒绝时 add 往往不报错）
    private static func deliver(url: URL, title: String, body: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let allowed: Bool
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            allowed = true
        case .notDetermined:
            allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default:
            allowed = false
        }
        let text = "\(title) · \(body)"
        guard allowed else {
            await MainActor.run { fallback(url, text: text) }
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = url.pathExtension.lowercased() == "gif" ? gifCategoryID : categoryID
        content.userInfo = [pathKey: url.path]
        content.sound = .default
        do {
            try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        } catch {
            await MainActor.run { fallback(url, text: text) }
        }
    }

    /// 未授权 / 通知失败时的兜底:浮动条 + 在 Finder 中显示
    @MainActor static func fallback(_ url: URL, text: String) {
        FloatingBarController.shared.showResult(text, buttons: [
            (L10n.t("在 Finder 中显示", "Show in Finder"), { NSWorkspace.shared.activateFileViewerSelecting([url]) }),
        ])
    }
}

enum RecordNotificationAction: Equatable {
    case gif, export, play, reveal, ignore
}

final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()

    static func routeAction(_ identifier: String) -> RecordNotificationAction {
        switch identifier {
        case RecordNotify.gifActionID: return .gif
        case RecordNotify.exportActionID: return .export
        case RecordNotify.playActionID: return .play
        case UNNotificationDefaultActionIdentifier: return .reveal
        default: return .ignore
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = Self.routeAction(response.actionIdentifier)
        if action != .ignore,
           let path = response.notification.request.content.userInfo[RecordNotify.pathKey] as? String {
            let url = URL(fileURLWithPath: path)
            if !FileManager.default.fileExists(atPath: url.path) {
                Task { @MainActor in
                    NSSound.beep()
                    FloatingBarController.shared.showResult(L10n.t("文件不存在或已被移动", "File not found or has been moved"))
                }
            } else {
                switch action {
                case .gif:
                    Task { @MainActor in RecordExportController.shared.show(url: url, format: .gif) }
                case .export:
                    Task { @MainActor in RecordExportController.shared.show(url: url) }
                case .play:
                    NSWorkspace.shared.open(url)
                case .reveal:
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                case .ignore:
                    break
                }
            }
        }
        completionHandler()
    }

    /// 前台也显示横幅(accessory 应用默认不弹)
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler:
                                @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

// MARK: - 录屏会话

enum RecordStartError: LocalizedError {
    case targetWindowClosed

    var errorDescription: String? {
        switch self {
        case .targetWindowClosed:
            return L10n.t("目标窗口已关闭或不可用，请重新选择录屏区域", "The target window is closed or unavailable. Please select a recording area again.")
        }
    }
}

enum RecordState: Equatable {
    case idle, starting, countingDown, recording, paused, finishing
}

/// 片段回调隔离门控:按代际 token 唯一放行一次结果,阻止超时/旧片段回调误触新段
struct SegmentCallbackGate {
    enum Outcome: Equatable { case finished, failed, streamError, timedOut }

    private(set) var activeToken: UInt64 = 0
    private(set) var finished = true
    private(set) var outcome: Outcome?

    mutating func begin() -> UInt64 {
        activeToken &+= 1
        finished = false
        outcome = nil
        return activeToken
    }

    @discardableResult
    mutating func finish(token: UInt64, outcome: Outcome) -> Bool {
        guard token == activeToken, !finished else { return false }
        finished = true
        self.outcome = outcome
        return true
    }
}

/// 一次录屏 = 一个或多个 SCStream 片段(暂停会切成多段)→ 收尾时合并成单个文件
@MainActor
final class RecordSession: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    static let shared = RecordSession()
    /// 开始/结束/暂停状态变化
    static let stateChanged = Notification.Name("PopBarRecordStateChanged")
    /// 计时每秒刷新(userInfo: ["duration": TimeInterval])
    static let ticked = Notification.Name("PopBarRecordTicked")

    private(set) var state: RecordState = .idle
    private(set) var isRecording = false
    private(set) var isPaused = false
    /// 暂停/继续切换中,避免重入
    private(set) var isBusy = false
    var isFinishing: Bool { finishing }

    private var activeConfig: RecordConfig?
    private var pendingStop = false
    private var pendingStopInterrupted = false
    private var segmentDurations: [TimeInterval] = []
    private var cameraSegments: [URL] = []
    private var cameraStartDate: Date?
    private var screenStartDate: Date?
    private var currentSegmentToken: UInt64 = 0
    private var callbackGate = SegmentCallbackGate()

    private var filter: SCContentFilter?
    /// 整屏/区域模式录的显示器;每段开录前用它重建过滤器(按窗口录时为 nil)
    private var filterDisplay: SCDisplay?
    private var screen: NSScreen?
    private var rect: CGRect?
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var border: RecordBorderWindow?
    private var panel: RecordPanel?
    // MARK: v2
    /// 选区吸附到的窗口:非空时按窗口录,窗口移动/缩放自动跟随
    private var windowID: CGWindowID?
    /// 窗口当前的 Cocoa 全局 frame(轮询刷新;点击时再实时取一次)
    private var windowFrame: CGRect?
    /// 倒计时中的取消标记
    private var countdownCancelled = false
    private var countdownPanel: RecordCountdownPanel?
    private let clickRecorder = ClickRecorder()
    private var markers: [RecordMarker] = []
    private let camera = CameraRecorder()
    private var cameraPanel: RecordCameraPanel?
    private var cameraOverlay: CameraSidecar?
    private var cameraFailed = false
    /// 上一次下发给 SCStream 的输出尺寸,用来判断窗口缩放后要不要 updateConfiguration
    private var lastAppliedSize = CGSize.zero
    private var timer: Timer?
    private var startedAt = Date()
    private var accumulated: TimeInterval = 0
    private var segments: [URL] = []
    private var tempDir: URL?
    private var finalURL: URL?
    private var gifMode = false
    /// start() 的 await 窗口内防止重入(isRecording 还没置位)
    private var starting = false
    private var finishing = false
    private var segmentFinished = false
    /// 最后一段写盘失败(didFailWithError):完成通知按 interrupted 文案
    private var lastSegmentFailed = false
    private var finishWaits: [CheckedContinuation<Void, Never>] = []
    /// waitFinish 的兜底任务按代际校验,旧任务不许唤醒新段的等待者
    private var finishGeneration = 0

    private func setState(_ newState: RecordState) {
        state = newState
        NotificationCenter.default.post(name: Self.stateChanged, object: self)
    }

    /// 已录制时长(暂停不计)
    var duration: TimeInterval {
        guard isRecording else { return accumulated }
        return accumulated + (isPaused ? 0 : Date().timeIntervalSince(startedAt))
    }

    // MARK: 启动

    /// rect 为 Cocoa 全局坐标;nil = 整屏。windowID 非空时按该窗口录并跟随窗口。
    func start(screen: NSScreen, rect: CGRect?, gif: Bool = false,
               windowID: CGWindowID? = nil) async throws {
        guard !isRecording, !starting, !isBusy, !finishing else { return }
        starting = true
        setState(.starting)
        defer {
            starting = false
            if !isRecording && !finishing { setState(.idle) }
        }
        // 上次会话残留状态归位(stop 与 pause 并发时 pause 的 Task 可能晚于收尾写状态)
        isPaused = false
        isBusy = false
        pendingStop = false
        pendingStopInterrupted = false
        lastSegmentFailed = false
        countdownCancelled = false
        markers = []
        segmentDurations = []
        cameraSegments = []
        cameraStartDate = nil
        screenStartDate = nil
        cameraFailed = false
        cameraOverlay = nil
        let cfg = ConfigStore.shared.config.snap.record
        activeConfig = cfg
        // 录之前再过一次权限:长时间挂着时系统可能已经撤销
        guard ScreenPermission.ensure() else { activeConfig = nil; return }
        // 直录 GIF 无声输出,不请求麦克风授权
        if !gif && cfg.microphone, !(await MicPermission.ensure()) {
            activeConfig = nil
            throw CocoaError(.fileReadNoPermission)
        }
        guard await Self.diskSpaceOK() else { activeConfig = nil; return }

        let dir = Self.outputDirectory()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            activeConfig = nil
            throw CocoaError(.fileNoSuchFile)
        }
        self.screen = screen
        self.rect = rect
        self.windowID = windowID
        windowFrame = windowID.flatMap { CGWindowGeometry.cocoaFrame(of: $0) } ?? rect
        gifMode = gif

        // 按窗口录:严禁在目标窗口消失时退回整屏录制
        if let windowID {
            guard let win = content.windows.first(where: { $0.windowID == windowID }) else {
                self.windowID = nil
                self.windowFrame = nil
                activeConfig = nil
                throw RecordStartError.targetWindowClosed
            }
            filterDisplay = nil
            filter = SCContentFilter(desktopIndependentWindow: win)
        } else {
            filterDisplay = display
            filter = SCContentFilter(display: display, excludingWindows: [])
        }

        accumulated = 0
        segments = []
        let dest = RecordUtil.uniqueURL(in: dir, stem: RecordUtil.fileStem(Date()), ext: cfg.container)
        finalURL = dest
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EasyBar-Rec-\(UUID().uuidString)", isDirectory: true)
        RecordDataStore.beginSession(for: dest)

        // 倒计时:留出切窗口、摆好界面、对准鼠标的时间,这段不进片子
        if cfg.countdown > 0 {
            setState(.countingDown)
            let ok = await runCountdown(seconds: cfg.countdown)
            if !ok {
                isRecording = false
                filter = nil
                RecordDataStore.unprotect(for: dest)
                RecordDataStore.remove(for: dest)
                finalURL = nil
                self.rect = nil
                self.windowID = nil
                windowFrame = nil
                activeConfig = nil
                cleanupTemp()
                return
            }
            // 倒计时的这几秒里用户可能已经把窗口挪走或关闭,重新检查目标
            if let windowID {
                let recheck = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let latestFrame = CGWindowGeometry.cocoaFrame(of: windowID)
                guard let win = recheck?.windows.first(where: { $0.windowID == windowID }),
                      let latestFrame else {
                    isRecording = false
                    filter = nil
                    RecordDataStore.unprotect(for: dest)
                    RecordDataStore.remove(for: dest)
                    finalURL = nil
                    self.rect = nil
                    self.windowID = nil
                    windowFrame = nil
                    activeConfig = nil
                    cleanupTemp()
                    throw RecordStartError.targetWindowClosed
                }
                windowFrame = latestFrame
                filter = SCContentFilter(desktopIndependentWindow: win)
            }
        }

        if !gif && cfg.camera.enabled {
            let area = recordArea ?? screen.frame
            if area.width < RecordCameraLayout.minAreaSide || area.height < RecordCameraLayout.minAreaSide {
                FloatingBarController.shared.showResult(
                    L10n.t("选区过小，已自动关闭摄像头画中画", "Selection too small; camera PiP disabled"))
            } else {
                await startCameraSegment(cfg)
            }
        }
        // 红框、控制条、悬停提示先建好(暂不显示),startSegment 建过滤器时才能把它们排除掉
        prepareUI()
        BarTooltip.shared.prepare()

        do {
            try await startSegment()
            screenStartDate = Date()
            saveManifest(finalURL: dest, container: cfg.container)
        } catch {
            hideUI()
            await stopCameraSession()
            RecordDataStore.unprotect(for: dest)
            RecordDataStore.remove(for: dest)
            cleanupTemp()
            finalURL = nil
            activeConfig = nil
            isRecording = false
            throw error
        }
        isRecording = true
        startedAt = Date()
        showUI()
        await refreshDisplayFilter()   // 兜底:显示后再按实际窗口刷新一次
        startTimer()
        if cfg.click.recordClicks { startClickRecording() }
        setState(.recording)
    }

    /// 倒计时期间再按一次热键 / Esc 可取消
    func cancelCountdown() { countdownCancelled = true }

    var isCountingDown: Bool { countdownPanel != nil }

    /// 在录制区中央显示大号倒数;返回 false = 用户取消
    private func runCountdown(seconds: Int) async -> Bool {
        let area = recordArea ?? screen?.frame ?? .zero
        let p = RecordCountdownPanel(rect: area, seconds: seconds)
        p.setEscapeHint(SelectionMonitor.shared.tapInstalled)
        countdownPanel = p
        p.orderFrontRegardless()
        defer {
            p.orderOut(nil)
            p.close()
            countdownPanel = nil
        }
        for n in stride(from: seconds, through: 1, by: -1) {
            if countdownCancelled { return false }
            p.setNumber(n)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return !countdownCancelled
    }

    // MARK: 摄像头

    private func startCameraSegment(_ cfg: RecordConfig) async {
        guard await CameraPermission.ensure() else {
            cameraOverlay = nil
            return
        }
        guard let video = finalURL else { return }
        let device = CameraPermission.device(matching: cfg.camera.device)
        let aspect = device.map { CameraPermission.aspect($0) } ?? 4.0 / 3.0
        let size = RecordCameraLayout.panelSize(width: CGFloat(cfg.camera.size), aspect: aspect)
        let area = recordArea ?? screen?.frame ?? .zero
        let ov = RecordCameraLayout.overlay(panelSize: size, area: area.size, position: cfg.camera.position)
        let sidecar = CameraSidecar(file: "camera.mov", x: ov.x, y: ov.y, width: ov.w, height: ov.h,
                                    mirror: cfg.camera.mirror)
        let camSegURL = RecordDataStore.directory(for: video)
            .appendingPathComponent("camera-seg-\(cameraSegments.count + 1).mov")
        if cameraStartDate == nil { cameraStartDate = Date() }
        guard let layer = await camera.start(output: camSegURL,
                                             deviceID: cfg.camera.device,
                                             mirror: cfg.camera.mirror) else {
            cameraFailed = true
            if cameraSegments.isEmpty { cameraOverlay = nil }
            return
        }
        cameraSegments.append(camSegURL)
        cameraOverlay = sidecar
        let panel = RecordCameraPanel(frame: RecordCameraLayout.cocoaFrame(area: area, overlay: ov),
                                      preview: layer)
        cameraPanel = panel
        panel.orderFrontRegardless()
    }

    private func stopCameraSession() async {
        await camera.stop()
        cameraPanel?.orderOut(nil)
        cameraPanel?.close()
        cameraPanel = nil
    }

    // MARK: 标记点与点击

    /// 打一个标记点(热键 / 面板按钮)
    func addMarker() {
        guard isRecording, !isPaused else { return }
        markers.append(RecordMarker(t: duration))
        panel?.setMarkerCount(markers.count)
    }

    private func startClickRecording() {
        clickRecorder.durationProvider = { [weak self] in
            guard let self, self.isRecording, !self.isPaused else { return -1 }
            return self.duration
        }
        clickRecorder.areaProvider = { [weak self] in self?.currentClickArea() }
        clickRecorder.ownRectsProvider = { [weak self] in self?.ownUIRects() ?? [] }
        clickRecorder.start()
    }

    /// 点击换算用的录制区。跟随窗口时实时取窗口 frame —— 轮询间隔内的移动也能算准。
    private func currentClickArea() -> CGRect? {
        if let windowID { return CGWindowGeometry.cocoaFrame(of: windowID) }
        if let rect { return rect }
        return screen?.frame
    }

    /// PopBar 自己的窗口:落在这些区域里的点击不算画面内的点击
    private func ownUIRects() -> [CGRect] {
        var rects: [CGRect] = []
        if let panel, panel.isVisible { rects.append(panel.frame) }
        // 红框(border)和倒计时层的 frame 覆盖整个录制区且忽略鼠标,不能算「自己的 UI」,
        // 否则区域内的点击会被全部丢掉

        if let cameraPanel, cameraPanel.isVisible { rects.append(cameraPanel.frame) }
        return rects
    }

    /// 录制区:Cocoa 全局坐标
    private var recordArea: CGRect? {
        if windowID != nil { return windowFrame }
        if let rect { return rect }
        return screen?.frame
    }

    /// 成片像素尺寸(与 SCStreamConfiguration 保持一致,使用开录冻结的配置)
    private func videoPixelSize() -> CGSize {
        let cfg = activeConfig ?? ConfigStore.shared.config.snap.record
        let area = recordArea ?? .zero
        return RecordUtil.outputPixelSize(area: area, recordScale: cfg.scale)
    }

    // MARK: 停止 / 暂停

    func stop() {
        if isCountingDown {
            cancelCountdown()
            return
        }
        guard isRecording, !finishing else { return }
        if isBusy {
            pendingStop = true
            pendingStopInterrupted = false
            return
        }
        Task { @MainActor in await stopAndSave(interrupted: false) }
    }

    private func drainPendingStopIfNeeded() {
        guard pendingStop, isRecording, !finishing, !isBusy else { return }
        let interrupted = pendingStopInterrupted
        pendingStop = false
        pendingStopInterrupted = false
        Task { @MainActor in await stopAndSave(interrupted: interrupted) }
    }

    func togglePause() { isPaused ? resume() : pause() }

    func pause() {
        guard isRecording, !isPaused, !isBusy, !finishing else { return }
        isBusy = true
        Task { @MainActor in
            defer {
                isBusy = false
                drainPendingStopIfNeeded()
            }
            await stopSegment()
            await stopCameraSession()
            guard isRecording else { return }   // 等待期间已被 stop() 收尾,别写残留状态
            let segDur = max(Date().timeIntervalSince(startedAt), 0)
            segmentDurations.append(segDur)
            accumulated += segDur
            isPaused = true
            border?.setPaused(true)
            panel?.update(duration: accumulated, paused: true)
            setState(.paused)
        }
    }

    func resume() {
        guard isRecording, isPaused, !isBusy, !finishing else { return }
        isBusy = true
        Task { @MainActor in
            defer {
                isBusy = false
                drainPendingStopIfNeeded()
            }
            if let windowID, CGWindowGeometry.cocoaFrame(of: windowID) == nil {
                pendingStop = true
                pendingStopInterrupted = true
                return
            }
            let cfg = activeConfig ?? ConfigStore.shared.config.snap.record
            do {
                if !gifMode && cfg.camera.enabled && !cameraFailed {
                    await startCameraSegment(cfg)
                }
                try await startSegment()
                if let dest = finalURL { saveManifest(finalURL: dest, container: cfg.container) }
                guard isRecording else {
                    // 起段期间会话被异常收尾(如 didStopWithError):停掉刚起的孤儿段并删掉它的文件
                    try? await self.stream?.stopCapture()
                    if let orphan = segments.last {
                        try? FileManager.default.removeItem(at: orphan)
                    }
                    return
                }
                startedAt = Date()
                isPaused = false
                border?.setPaused(false)
                setState(.recording)
            } catch {
                NSSound.beep()
                pendingStop = true
                pendingStopInterrupted = true
            }
        }
    }

    func hidePanel() {
        BarTooltip.shared.hide()   // 面板按钮悬停提示是独立浮窗,不随面板收掉
        panel?.orderOut(nil)
    }

    /// 面板被用户隐藏(可经菜单「显示录制面板」找回)
    var hasHiddenPanel: Bool { panel != nil && panel?.isVisible == false }

    func showPanel() {
        panel?.orderFrontRegardless()
    }

    /// App 退出时同步收尾,保证 moov 写完
    func stopSynchronously() {
        guard isRecording else { return }
        if !isPaused {
            segmentDurations.append(max(Date().timeIntervalSince(startedAt), 0))
        }
        camera.stopSynchronously()
        clickRecorder.stop()
        let clicks = clickRecorder.clicks
        let cfg = activeConfig ?? ConfigStore.shared.config.snap.record
        stream?.stopCapture(completionHandler: nil)
        let deadline = Date().addingTimeInterval(3)
        while !segmentFinished, Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        let total = duration
        let fm = FileManager.default
        var saved: [(url: URL, dur: Double)] = []
        var allMoved = true
        if let dest = finalURL, fm.fileExists(atPath: dest.path) {
            saved.append((dest, segmentDurations.first ?? total))
        }
        // 暂停过的额外片段无法同步走合并,移到输出目录保留,不丢数据
        if let dest = finalURL {
            let dir = dest.deletingLastPathComponent()
            let stem = dest.deletingPathExtension().lastPathComponent
            for (i, seg) in segments.dropFirst().enumerated() where fm.fileExists(atPath: seg.path) {
                let target = RecordUtil.uniqueURL(in: dir, stem: "\(stem)-part\(i + 2)", ext: seg.pathExtension)
                if let moved = move(seg, to: target) {
                    let d = (i + 1) < segmentDurations.count ? segmentDurations[i + 1] : (total / Double(max(segments.count, 1)))
                    saved.append((moved, d))
                } else {
                    allMoved = false
                }
            }
        }
        // 先落盘 sidecar(含状态 ready),再登记历史,防止刚写入就被清理误杀
        if let first = saved.first?.url {
            var sidecar = RecordSidecar()
            sidecar.videoPath = first.path
            sidecar.duration = saved[0].dur
            sidecar.status = "ready"
            sidecar.updatedAt = Date().timeIntervalSince1970
            sidecar.clicks = clicks
            sidecar.markers = markers
            sidecar.micEnabled = gifMode ? false : cfg.microphone
            sidecar.systemAudioEnabled = gifMode ? false : cfg.systemAudio
            sidecar.camera = cameraOverlay
            RecordDataStore.save(sidecar, for: first)
        }
        if let dest = finalURL { RecordDataStore.unprotect(for: dest) }
        for item in saved { RecordHistory.shared.add(url: item.url, duration: item.dur) }
        isRecording = false
        isPaused = false
        activeConfig = nil
        hideUI()
        cameraPanel?.orderOut(nil)
        cameraPanel?.close()
        cameraPanel = nil
        stream = nil
        output = nil
        if allMoved { cleanupTemp() }
        setState(.idle)
    }

    // MARK: 内部

    private func saveManifest(finalURL: URL, container: String) {
        let m = RecordManifest(
            finalPath: finalURL.path,
            segments: segments.map(\.path),
            cameraSegments: cameraSegments.map(\.path),
            container: container,
            createdAt: Date().timeIntervalSince1970
        )
        RecordDataStore.saveManifest(m, for: finalURL)
    }

    /// 整屏/区域模式的过滤器:排除当前所有录屏工具窗口(已创建的,不论是否在屏)
    private func makeDisplayFilter() async -> SCContentFilter? {
        guard windowID == nil, let display = filterDisplay else { return nil }
        return SCContentFilter(display: display, excludingWindows: await CaptureChrome.excludedWindows())
    }

    private func refreshDisplayFilter() async {
        guard let f = await makeDisplayFilter() else { return }
        filter = f
        try? await stream?.updateContentFilter(f)
    }

    private func startSegment() async throws {
        // 每段(含暂停后继续)都按当下的工具窗口重建,期间新建的摄像头预览等也会被排除
        if let f = await makeDisplayFilter() { filter = f }
        guard let filter, let finalURL else { throw CocoaError(.fileNoSuchFile) }
        let cfg = activeConfig ?? ConfigStore.shared.config.snap.record
        let stream = SCStream(filter: filter, configuration: makeConfiguration(), delegate: self)
        let outCfg = SCRecordingOutputConfiguration()
        let url: URL
        if segments.isEmpty {
            url = finalURL
        } else {
            let dir = tempDir ?? finalURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            url = dir.appendingPathComponent("seg-\(segments.count + 1).\(cfg.container)")
        }
        outCfg.outputURL = url
        outCfg.videoCodecType = cfg.codec == "hevc" ? .hevc : .h264
        outCfg.outputFileType = cfg.container == "mp4" ? .mp4 : .mov
        let out = SCRecordingOutput(configuration: outCfg, delegate: self)
        try stream.addRecordingOutput(out)
        segmentFinished = false
        currentSegmentToken = callbackGate.begin()
        self.stream = stream
        self.output = out
        try await stream.startCapture()
        lastAppliedSize = videoPixelSize()
        segments.append(url)
    }

    private func makeConfiguration() -> SCStreamConfiguration {
        let cfg = activeConfig ?? ConfigStore.shared.config.snap.record
        let c = SCStreamConfiguration()
        let size = videoPixelSize()
        c.width = Int(size.width)
        c.height = Int(size.height)
        // 跟随窗口时用 desktopIndependentWindow,窗口位置由 SCK 自己跟,
        // 这时候不能再设 sourceRect(那是相对 display 的裁剪)
        if windowID == nil, let rect, let frame = screen?.frame {
            c.sourceRect = RecordUtil.sourceRect(global: rect, screenFrame: frame)
        }
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(cfg.fps))
        c.showsCursor = cfg.showsCursor
        c.capturesAudio = gifMode ? false : cfg.systemAudio
        c.excludesCurrentProcessAudio = true     // 不录 PopBar 自己的声音
        c.queueDepth = 5
        c.captureResolution = .best
        if !gifMode && cfg.microphone {
            c.captureMicrophone = true
            if let id = MicPermission.deviceID(matching: cfg.microphoneDevice) {
                c.microphoneCaptureDeviceID = id
            }
        }
        return c
    }

    private func stopSegment() async {
        guard let stream else { return }
        try? await stream.stopCapture()
        await waitFinish()
        self.stream = nil
        self.output = nil
    }

    private func stopAndSave(interrupted: Bool) async {
        guard isRecording, !finishing else { return }
        finishing = true
        setState(.finishing)
        defer {
            finishing = false
            setState(.idle)
        }
        if !isPaused {
            segmentDurations.append(max(Date().timeIntervalSince(startedAt), 0))
            await stopSegment()
        }
        RecordNotify.markCaptureEnded()
        let total = duration
        isRecording = false
        isPaused = false
        // 旁挂数据要在清空状态之前抓好
        clickRecorder.stop()
        let clicks = clickRecorder.clicks
        let marks = markers
        let area = recordArea
        let pixel = videoPixelSize()
        await stopCameraSession()
        let cam = cameraOverlay
        let camOffset: Double = {
            guard let cDate = cameraStartDate, let sDate = screenStartDate else { return 0 }
            return max(sDate.timeIntervalSince(cDate), 0)
        }()
        hideUI()

        let cfg = activeConfig ?? ConfigStore.shared.config.snap.record
        let urls = segments
        let camSegs = cameraSegments
        let dest = finalURL
        let temp = tempDir
        let wasGIF = gifMode
        let usedWindow = windowID
        let wasCamFailed = cameraFailed
        let wasInterrupted = interrupted || lastSegmentFailed
        segments = []
        cameraSegments = []
        finalURL = nil
        tempDir = nil
        stream = nil
        output = nil
        accumulated = 0
        segmentDurations = []
        cameraStartDate = nil
        screenStartDate = nil
        gifMode = false
        windowID = nil
        windowFrame = nil
        markers = []
        cameraOverlay = nil
        activeConfig = nil

        if let dest { RecordDataStore.markStatus("finishing", for: dest) }

        var result: URL?
        if let dest, !urls.isEmpty {
            if urls.count == 1 {
                if let moved = move(urls[0], to: dest), RecordUtil.fileSize(moved) >= 256 {
                    result = moved
                }
            } else {
                result = await Self.mergeSegments(urls, to: dest, container: cfg.container)
            }
        }

        guard let file = result else {
            // 合并或写盘失败时保留原始临时片段与保护标记,方便手动找回
            if let dest {
                RecordDataStore.markStatus("recovering", for: dest)
                RecordDataStore.unprotect(for: dest)
            }
            NSSound.beep()
            let fallbackTarget = temp ?? dest ?? URL(fileURLWithPath: NSHomeDirectory())
            RecordNotify.fallback(fallbackTarget,
                                  text: L10n.t("录屏合并或写入失败，原始片段已保留", "Couldn’t save recording. Original segments were kept."))
            return
        }

        // 成片确认无误后才清理临时目录与清单
        cleanup(temp)
        RecordDataStore.removeManifest(for: file)

        // 摄像头分段归位 / 合并
        var finalCam: CameraSidecar? = cam
        if !camSegs.isEmpty {
            let finalCamURL = RecordDataStore.cameraURL(for: file)
            var camOK = false
            if camSegs.count == 1 {
                if let moved = move(camSegs[0], to: finalCamURL), RecordUtil.fileSize(moved) >= 1024 {
                    camOK = true
                }
            } else {
                if await Self.mergeSegments(camSegs, to: finalCamURL, container: "mov", includeAudio: false) != nil,
                   RecordUtil.fileSize(finalCamURL) >= 1024 {
                    camOK = true
                    for s in camSegs where s.standardizedFileURL != finalCamURL.standardizedFileURL {
                        try? FileManager.default.removeItem(at: s)
                    }
                }
            }
            if !camOK { finalCam = nil }
        } else {
            finalCam = nil
        }

        if wasGIF {
            RecordDataStore.unprotect(for: file)
            await RecordExportController.shared.runAutomaticGIF(url: file, duration: total)
            return
        }

        var sidecar = RecordSidecar()
        sidecar.videoPath = file.path
        sidecar.duration = total
        sidecar.videoWidth = Int(pixel.width)
        sidecar.videoHeight = Int(pixel.height)
        sidecar.areaRect = area.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] }
        sidecar.windowID = usedWindow
        sidecar.micEnabled = cfg.microphone
        sidecar.systemAudioEnabled = cfg.systemAudio
        sidecar.status = "ready"
        sidecar.createdAt = Date().timeIntervalSince1970
        sidecar.updatedAt = sidecar.createdAt
        sidecar.cameraOffset = camOffset
        sidecar.clicks = clicks
        sidecar.markers = marks
        sidecar.camera = finalCam
        RecordDataStore.save(sidecar, for: file)
        RecordDataStore.unprotect(for: file)

        RecordHistory.shared.add(url: file, duration: total)
        if cfg.copyToClipboard { PasteboardGuard.write(urls: [file]) }
        if wasCamFailed {
            FloatingBarController.shared.showResult(
                L10n.t("摄像头不可用，本次只录了屏幕", "Camera unavailable; only the screen was recorded"))
        }
        // 开了自动导出就按当前导出参数直接出成品,不再单独发「已保存」通知
        if cfg.export.autoExport {
            var params = RecordExportParams()
            params.width = cfg.export.width
            params.quality = cfg.export.quality
            params.container = cfg.export.container
            params.systemVolume = cfg.export.systemVolume
            params.micVolume = cfg.export.micVolume
            params.burnClicks = cfg.click.enabled
            params.click = cfg.click
            params.watermark = cfg.watermark
            params.clicks = clicks
            params.micEnabled = sidecar.micEnabled
            params.systemAudioEnabled = sidecar.systemAudioEnabled
            params.cameraOffset = sidecar.cameraOffset
            params.copyToClipboard = cfg.export.copyToClipboard
            params.camera = finalCam
            params.cameraURL = finalCam == nil ? nil : RecordDataStore.cameraURL(for: file)
            await RecordExportController.shared.runAutomatic(url: file, params: params)
            return
        }
        RecordNotify.saved(file, duration: total, interrupted: wasInterrupted)
    }

    private func move(_ src: URL, to dest: URL) -> URL? {
        let fm = FileManager.default
        if src.standardizedFileURL == dest.standardizedFileURL {
            return fm.fileExists(atPath: src.path) ? dest : nil
        }
        return Self.atomicReplace(dest, with: src)
    }

    /// 原子替换目标文件:避免先删除原片导致移动失败时数据双失
    static func atomicReplace(_ dest: URL, with tmp: URL) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: tmp.path) else { return nil }
        if fm.fileExists(atPath: dest.path) {
            do {
                _ = try fm.replaceItemAt(dest, withItemAt: tmp, backupItemName: nil, options: .usingNewMetadataOnly)
                return dest
            } catch {
                let backup = dest.deletingLastPathComponent()
                    .appendingPathComponent(".\(dest.lastPathComponent).bak-\(UUID().uuidString)")
                do {
                    try fm.moveItem(at: dest, to: backup)
                } catch {
                    return nil
                }
                do {
                    try fm.moveItem(at: tmp, to: dest)
                    try? fm.removeItem(at: backup)
                    return dest
                } catch {
                    try? fm.moveItem(at: backup, to: dest)
                    return nil
                }
            }
        }
        do {
            try fm.moveItem(at: tmp, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    /// 分段录制(暂停过)→ 严格校验每段后再合并,任一段损坏或输出校验不通过即保留全部原片段返回 nil
    static func mergeSegments(_ urls: [URL], to dest: URL, container: String, includeAudio: Bool = true) async -> URL? {
        guard !urls.isEmpty else { return nil }
        let fm = FileManager.default
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        var audioTracks: [AVMutableCompositionTrack] = []
        var cursor = CMTime.zero
        for u in urls {
            guard fm.fileExists(atPath: u.path), RecordUtil.fileSize(u) > 0 else { return nil }
            let asset = AVURLAsset(url: u)
            guard let assetDur = try? await asset.load(.duration), assetDur.isValid, assetDur.seconds > 0.01,
                  let vTrack = try? await asset.loadTracks(withMediaType: .video).first,
                  let vRange = try? await vTrack.load(.timeRange) else {
                return nil
            }
            let segDur = vRange.duration.isValid && vRange.duration.seconds > 0.01
                ? CMTimeMinimum(assetDur, vRange.duration)
                : assetDur
            guard segDur.seconds > 0.01 else { return nil }
            let range = CMTimeRange(start: .zero, duration: segDur)
            do {
                try video.insertTimeRange(range, of: vTrack, at: cursor)
            } catch {
                return nil
            }
            if includeAudio {
                let audios = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
                for (i, a) in audios.enumerated() {
                    while audioTracks.count <= i {
                        if let track = composition.addMutableTrack(withMediaType: .audio,
                                                                   preferredTrackID: kCMPersistentTrackID_Invalid) {
                            audioTracks.append(track)
                        } else {
                            return nil
                        }
                    }
                    let aDur = ((try? await a.load(.timeRange))?.duration) ?? segDur
                    let insertDur = CMTimeMinimum(segDur, aDur)
                    if insertDur.seconds > 0.01 {
                        do {
                            try audioTracks[i].insertTimeRange(CMTimeRange(start: .zero, duration: insertDur), of: a, at: cursor)
                        } catch {
                            return nil
                        }
                    }
                }
            }
            cursor = cursor + segDur
        }
        guard cursor.seconds > 0 else { return nil }

        let fileType: AVFileType = container == "mp4" ? .mp4 : .mov
        let presets = AVAssetExportSession.allExportPresets()
        // 写到目标同一卷上的隐藏临时文件,保证后续原子替换同卷生效
        let tmp = dest.deletingLastPathComponent()
            .appendingPathComponent(".\(dest.lastPathComponent).merging-\(UUID().uuidString).\(container)")
        try? fm.removeItem(at: tmp)

        var exported = false
        if presets.contains(AVAssetExportPresetPassthrough),
           let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
           await runExport(exporter, to: tmp, as: fileType) {
            exported = true
        } else {
            try? fm.removeItem(at: tmp)
            if let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality),
               await runExport(exporter, to: tmp, as: fileType) {
                exported = true
            }
        }
        guard exported, fm.fileExists(atPath: tmp.path), RecordUtil.fileSize(tmp) > 0 else {
            try? fm.removeItem(at: tmp)
            return nil
        }
        // 校验合片可解码且时长完整后再替换目标
        let checkAsset = AVURLAsset(url: tmp)
        let checkDur = (try? await checkAsset.load(.duration))?.seconds ?? 0
        let checkVideo = try? await checkAsset.loadTracks(withMediaType: .video).first
        guard checkVideo != nil, checkDur >= max(0.05, cursor.seconds - 0.5) else {
            try? fm.removeItem(at: tmp)
            return nil
        }
        guard let replaced = atomicReplace(dest, with: tmp) else {
            try? fm.removeItem(at: tmp)
            return nil
        }
        return replaced
    }

    private static func runExport(_ exporter: AVAssetExportSession, to url: URL, as fileType: AVFileType) async -> Bool {
        do { try await exporter.export(to: url, as: fileType); return true } catch { return false }
    }

    // MARK: UI

    /// 只创建不显示:开录前就要存在,过滤器才能把它们排除
    private func prepareUI() {
        guard border == nil, panel == nil, let screen else { return }
        let r = recordArea ?? screen.frame
        border = RecordBorderWindow(rect: r)
        panel = RecordPanel(selection: r, screen: screen,
                            onPause: mainClosure { Self.shared.togglePause() },
                            onMarker: mainClosure { Self.shared.addMarker() },
                            onHide: mainClosure { Self.shared.hidePanel() },
                            onStop: mainClosure { Self.shared.stop() })
    }

    private func showUI() {
        prepareUI()
        guard let b = border, let p = panel else { return }
        update(0)
        p.setMarkerCount(markers.count)
        b.orderFrontRegardless()
        p.orderFrontRegardless()
    }

    private func hideUI() {
        timer?.invalidate()
        timer = nil
        BarTooltip.shared.hide()   // 按钮悬停提示是独立浮窗,不随面板收掉
        let old: [NSPanel?] = [panel, border]
        panel = nil
        border = nil
        old.forEach { $0?.orderOut(nil) }
        DispatchQueue.main.async { old.forEach { $0?.close() } }
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in Self.shared.tick() }
        }
    }

    private func update(_ d: TimeInterval) {
        panel?.update(duration: d, paused: isPaused)
    }

    private func tick() {
        guard isRecording, !isPaused else { return }
        followWindow()
        let d = duration
        update(d)
        NotificationCenter.default.post(name: Self.ticked, object: self,
                                        userInfo: ["duration": d])
        let cfg = activeConfig ?? ConfigStore.shared.config.snap.record
        var limit = cfg.maxDuration
        if gifMode { limit = limit > 0 ? min(limit, 30) : 30 }
        if limit > 0, d >= Double(limit) { stop() }
    }

    /// 跟随窗口:窗口动了就重设输出尺寸、红框、控制条与摄像头;窗口没了就按中断收尾
    private func followWindow() {
        guard let windowID else { return }
        guard let frame = CGWindowGeometry.cocoaFrame(of: windowID) else {
            // 窗口被关闭 / 最小化:CGS 里查不到了,保存已录部分
            if isBusy {
                pendingStop = true
                pendingStopInterrupted = true
            } else {
                Task { @MainActor in await stopAndSave(interrupted: true) }
            }
            return
        }
        windowFrame = frame
        border?.move(to: frame)
        panel?.move(to: frame)
        if let cp = cameraPanel, let cam = cameraOverlay {
            cp.move(to: RecordCameraLayout.cocoaFrame(area: frame, overlay: (cam.x, cam.y, cam.width, cam.height)))
        }
        let size = videoPixelSize()
        guard size != lastAppliedSize else { return }
        guard let targetStream = stream else { return }
        let targetSize = size
        let cfg = makeConfiguration()
        Task { @MainActor in
            if (try? await targetStream.updateConfiguration(cfg)) != nil {
                if self.stream === targetStream { self.lastAppliedSize = targetSize }
            }
        }
    }

    private func cleanupTemp() { cleanup(tempDir); tempDir = nil }

    private func cleanup(_ dir: URL?) {
        guard let dir else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: 目录与磁盘

    private static func outputDirectory() -> URL {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: (ConfigStore.shared.config.snap.saveDir as NSString).expandingTildeInPath,
                      isDirectory: true)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue, fm.isWritableFile(atPath: dir.path) {
            return dir
        }
        if (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil,
           fm.isWritableFile(atPath: dir.path) {
            return dir
        }
        Task { @MainActor in
            RecordNotify.fallback(URL(fileURLWithPath: NSHomeDirectory()),
                                  text: L10n.t("录屏保存目录不可用，已改存到桌面", "Recording folder unavailable; saving to Desktop instead"))
        }
        return fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    /// 剩余空间 < 500 MB 时提示,用户可继续
    private static func diskSpaceOK() async -> Bool {
        let dir = URL(fileURLWithPath: (ConfigStore.shared.config.snap.saveDir as NSString).expandingTildeInPath,
                      isDirectory: true)
        let values = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, free < 500 * 1024 * 1024 else { return true }
        return await MainActor.run {
            let a = NSAlert()
            a.messageText = L10n.t("磁盘空间不足", "Low Disk Space")
            a.informativeText = String(
                format: L10n.t("剩余约 %@，录制可能提前中断。", "Only about %@ of disk space is available. Recording may stop early."),
                RecordUtil.byteText(free))
            a.addButton(withTitle: L10n.t("继续", "Continue"))
            a.addButton(withTitle: L10n.t("取消", "Cancel"))
            NSApp.activateForUI()
            return a.runModal() == .alertFirstButtonReturn
        }
    }

    // MARK: 等待片段写完

    /// 可能同时有多个等待者(例如暂停未完成时又点了停止),所以按数组管理
    private func waitFinish() async {
        if segmentFinished { return }
        finishGeneration += 1
        let gen = finishGeneration
        let token = currentSegmentToken
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            finishWaits.append(c)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)   // 兜底:5s 后不再等
                // 只放行本代的等待者;新段已开等时,旧任务不得越权唤醒
                if Self.shared.finishGeneration == gen,
                   Self.shared.callbackGate.finish(token: token, outcome: .timedOut) {
                    Self.shared.signalFinish()
                }
            }
        }
    }

    private func signalFinish() {
        segmentFinished = true
        resumeFinishWaits()
    }

    private func resumeFinishWaits() {
        let waits = finishWaits
        finishWaits = []
        waits.forEach { $0.resume() }
    }

    // MARK: SCStreamDelegate / SCRecordingOutputDelegate

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {}

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard Self.shared.output === recordingOutput else { return }
            _ = Self.shared.callbackGate.finish(token: Self.shared.currentSegmentToken, outcome: .finished)
            Self.shared.signalFinish()
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in
            guard Self.shared.output === recordingOutput else { return }
            Self.shared.lastSegmentFailed = true
            _ = Self.shared.callbackGate.finish(token: Self.shared.currentSegmentToken, outcome: .failed)
            Self.shared.signalFinish()
            guard Self.shared.isRecording, !Self.shared.finishing else { return }
            if Self.shared.isBusy {
                Self.shared.pendingStop = true
                Self.shared.pendingStopInterrupted = true
            } else {
                await Self.shared.stopAndSave(interrupted: true)
            }
        }
    }

    /// 显示器拔出、权限被撤销等情况:保存已录部分并提示
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard Self.shared.stream === stream else { return }
            Self.shared.lastSegmentFailed = true
            _ = Self.shared.callbackGate.finish(token: Self.shared.currentSegmentToken, outcome: .streamError)
            Self.shared.signalFinish()
            guard Self.shared.isRecording, !Self.shared.finishing else { return }
            if Self.shared.isBusy {
                Self.shared.pendingStop = true
                Self.shared.pendingStopInterrupted = true
            } else {
                await Self.shared.stopAndSave(interrupted: true)
            }
        }
    }
}
