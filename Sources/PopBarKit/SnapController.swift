import Cocoa
import PopBarCore
import PopBarPlatform
import PopBarDesign

enum SnapAction { case copy, save, ocr, pin, record }

/// 进入选区的意图:截屏(默认)或录屏(工具条高亮录制、回车直接开录)
enum SnapMode { case snap, record }

/// 截屏会话:冻结所有屏幕 → 每屏一个覆盖窗口 → 完成/取消后统一销毁
final class SnapController {
    static let shared = SnapController()
    private(set) var isActive = false
    private(set) var isScrolling = false
    /// 选区确认时的默认动作:录屏模式下是 .record
    private(set) var mode: SnapMode = .snap
    var defaultAction: SnapAction { mode == .record ? .record : .copy }
    private var scrollSession: SnapScrollSession?
    private var scrollBorder: SnapScrollBorderWindow?
    private var scrollPanel: SnapScrollPanel?
    private var completingScroll = false
    private var overlays: [SnapOverlayWindow] = []
    private var previousApp: NSRunningApplication?

    private init() {}

    func start(mode: SnapMode = .snap) {
        guard !isActive, ScreenPermission.ensure() else { return }
        self.mode = mode
        isActive = true
        FloatingBarController.shared.hide()
        let windows = MainActor.assumeIsolated { SnapCapture.windows() }   // 热键/菜单回调都在主线程
        Task { @MainActor in
            do {
                let shots = try await SnapCapture.captureAll()
                guard self.isActive, !shots.isEmpty else { return self.cancel() }
                self.show(shots, windowRects: windows)
            } catch {
                self.cancel()
                NSSound.beep()
            }
        }
    }

    private func show(_ shots: [SnapDisplayShot], windowRects: [(rect: CGRect, id: CGWindowID)]) {
        overlays = shots.map { SnapOverlayWindow(shot: $0, windowRects: windowRects) }
        overlays.forEach { $0.overlayView.prepare() }
        let mouse = NSEvent.mouseLocation
        let key = overlays.first { $0.frame.contains(mouse) } ?? overlays[0]
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == getpid() ? nil : front
        // 不再 activate 整个 App:覆盖窗口是 nonactivatingPanel,可直接成为 key;
        // 激活会让原前台 App 变灰、菜单栏切换,和冻结图出现叠在一起造成整屏闪动。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for o in overlays where o !== key { o.orderFrontRegardless() }
        key.makeKeyAndOrderFront(nil)   // popbar:no-activate（v2.5.1：激活会让整屏闪动）
        CATransaction.commit()
        key.overlayView.didShow()
    }

    func cancel() {
        teardown()
        restorePreviousApp()
    }

    private func restorePreviousApp() {
        defer { previousApp = nil }
        guard let app = previousApp else { return }
        NSApp.yieldActivation(to: app)
        app.activate()
    }

    /// 合成图 → 销毁覆盖窗口 → 执行动作
    func complete(from view: SnapOverlayView, action: SnapAction) {
        view.commitText()
        if action == .record { return beginRecord(from: view) }
        guard let sel = view.selection else { return }
        let shot = view.shot
        let img: CGImage
        do {
            img = try SnapOutput.compose(image: shot.image, scale: shot.scale, selection: sel,
                                         viewHeight: view.bounds.height, annotations: view.annotationItems,
                                         mosaicImage: view.exportMosaic)
        } catch {
            NSSound.beep()
            FloatingBarController.shared.showResult(error.localizedDescription)
            return
        }
        let globalRect = sel.offsetBy(dx: shot.screen.frame.minX, dy: shot.screen.frame.minY)
        teardown()
        var cachedPNG: Data?
        switch action {
        case .copy:
            cachedPNG = SnapOutput.copy(img, scale: shot.scale)
            restorePreviousApp()
        case .save:
            SnapOutput.save(img, scale: shot.scale)
            restorePreviousApp()
        case .ocr:
            previousApp = nil
            SnapOutput.ocr(img)
        case .pin:
            SnapPinWindow.show(image: img, scale: shot.scale, frame: globalRect)
            restorePreviousApp()
        case .record:
            break       // 已在函数开头处理
        }
        SnapHistory.add(img, scale: shot.scale, pngData: cachedPNG)
    }

    // MARK: - 录屏

    /// 选区确认后:销毁覆盖层 → 恢复前台 App → 启动 RecordSession。
    /// 选区等于整屏时录整屏(rect = nil)
    func beginRecord(from view: SnapOverlayView, gif: Bool = false) {
        let recordEnabled = MainActor.assumeIsolated { ModuleRegistry.shared.isEnabled("record") }
        guard recordEnabled else { return }
        view.commitText()
        guard let sel = view.selection else { return }
        // 有标注时不直接开录(工具条已禁用按钮,这里挡键盘 Return 路径)
        guard view.annotationItems.isEmpty else {
            NSSound.beep()
            FloatingBarController.shared.showResult(L10n.t("请先清除标注再录屏", "Clear annotations before recording"))
            return
        }
        let screen = view.shot.screen
        let full = sel.equalTo(view.bounds)
        let rect: CGRect? = full ? nil : sel.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        // 只有主动点选单屏窗口且开启窗口跟随才按窗口录,手动画框/跨屏窗口不反推
        let follow = ConfigStore.shared.config.snap.record.windowFollow ? view.selectedWindowID : nil
        teardown()
        restorePreviousApp()
        if !full { RecordRectMemory.saveLocal(sel, screen: screen) }
        Task { @MainActor in
            do {
                try await RecordSession.shared.start(screen: screen, rect: rect, gif: gif,
                                                     windowID: follow)
            } catch {
                NSSound.beep()
                // 麦克风权限被拒时 denyAlert 已引导过,不再重复弹提示
                if (error as NSError).code != NSFileReadNoPermissionError {
                    let msg = (error as? LocalizedError)?.errorDescription ?? L10n.t("录屏启动失败", "Failed to start recording")
                    FloatingBarController.shared.showResult(msg)
                }
            }
        }
    }

    // MARK: - 长截图

    func beginScroll(from view: SnapOverlayView) {
        view.commitText()
        guard let sel = view.selection, view.annotationItems.isEmpty else { return }
        let screen = view.shot.screen
        let rect = sel.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        teardown(keepActive: true)
        restorePreviousApp()
        isScrolling = true
        completingScroll = false

        let session = SnapScrollSession(screen: screen, rect: rect)
        let panel = SnapScrollPanel(selection: rect, screen: screen, onAuto: { [weak session] in
            session?.toggleAuto()
        }) { [weak self] action in
            if let action { self?.completeScroll(action) } else { self?.cancelScroll() }
        }
        panel.setReady(false)
        let border = SnapScrollBorderWindow(rect: rect)
        session.onUpdate = { [weak panel] preview, status in
            panel?.update(preview: preview, status: status)
        }
        session.onAutoChange = { [weak panel] on in panel?.setAutoScrolling(on) }
        session.onReady = { [weak panel] in panel?.setReady(true) }
        scrollSession = session
        scrollPanel = panel
        scrollBorder = border
        border.orderFrontRegardless()
        panel.orderFrontRegardless()
        Task { @MainActor in
            do { try await session.start() } catch {
                self.cancelScroll()
                NSSound.beep()
            }
        }
    }

    func cancelScroll() {
        guard isScrolling else { return }
        completingScroll = false
        endScroll()
    }

    func completeScroll(_ action: SnapAction) {
        guard isScrolling, !completingScroll, let session = scrollSession else { return }
        completingScroll = true
        scrollPanel?.setReady(false)
        Task { @MainActor in
            let img = await session.finishAndGetImage()
            let scale = session.scale
            self.endScroll()
            self.completingScroll = false
            guard let img else { return NSSound.beep() }
            var cachedPNG: Data?
            switch action {
            case .save: SnapOutput.save(img, scale: scale)
            case .ocr: SnapOutput.ocr(img)
            default: cachedPNG = SnapOutput.copy(img, scale: scale)
            }
            SnapHistory.add(img, scale: scale, pngData: cachedPNG)
        }
    }

    private func endScroll() {
        BarTooltip.shared.hide()
        scrollSession?.stop()
        scrollSession = nil
        scrollPanel?.orderOut(nil)
        scrollBorder?.orderOut(nil)
        let old: [NSWindow?] = [scrollPanel, scrollBorder]
        DispatchQueue.main.async { old.forEach { $0?.close() } }
        scrollPanel = nil
        scrollBorder = nil
        isScrolling = false
        isActive = false
        previousApp = nil
    }

    /// 选区只能在一个屏幕上:某屏开始拖选时,清掉其他屏的选区/悬停
    func claim(_ view: SnapOverlayView) {
        for o in overlays where o.overlayView !== view { o.overlayView.clear() }
    }

    var selectionView: SnapOverlayView? {
        overlays.map { $0.overlayView }.first { $0.selection != nil }
    }

    private func teardown(keepActive: Bool = false) {
        BarTooltip.shared.hide()
        let old = overlays
        overlays = []
        mode = .snap
        isActive = keepActive
        old.forEach { $0.orderOut(nil) }
        DispatchQueue.main.async { old.forEach { $0.close() } }
    }
}
