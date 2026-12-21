import Cocoa
import PopBarCore
import PopBarPlatform
import PopBarDesign

final class SnapOverlayWindow: NSPanel {
    let overlayView: SnapOverlayView

    init(shot: SnapDisplayShot, windowRects: [(rect: CGRect, id: CGWindowID)]) {
        overlayView = SnapOverlayView(shot: shot, windowRects: windowRects)
        super.init(contentRect: shot.screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        CaptureChrome.mark(self)   // 截屏/录屏工具界面,不进画面
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none   // 默认的窗口出现/关闭缩放动画在全屏覆盖窗口上就是"整屏缩放抖一下"
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        setFrame(shot.screen.frame, display: false)
        contentView = overlayView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 刘海屏/菜单栏下 AppKit 会把窗口往下挤、缩小以避开刘海,冻结图就会和真实画面错位(整屏抖一下)。
    /// 覆盖窗口必须严格等于屏幕 frame,不做任何约束。
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class SnapTextView: NSTextView {
    var onEscape: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() } else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods.contains(.command), let ch = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch ch {
        case "c": copy(nil)
        case "x": cut(nil)
        case "v": paste(nil)
        case "a": selectAll(nil)
        case "z": if mods.contains(.shift) { undoManager?.redo() } else { undoManager?.undo() }
        default: return false
        }
        return true
    }
}

final class SnapOverlayView: NSView, NSTextViewDelegate {
    let shot: SnapDisplayShot
    private let windowRects: [CGRect]          // 本屏局部坐标,前→后
    private var windowIDs: [CGWindowID] = []   // 与 windowRects 一一对应
    private var windowIsCrossScreen: [Bool] = []
    private(set) var selection: CGRect?
    private(set) var selectedWindowID: CGWindowID?
    private var hoverRect: CGRect?
    private var hoverWindowIndex: Int?
    private var mouse = CGPoint.zero
    private var mouseInside = false

    private enum Drag {
        case none
        case new(CGPoint)
        case move(CGPoint)
        case resize(SnapHandle, CGRect)
        case draw(SnapTool, CGPoint)
        case moveAnnotation(index: Int, start: CGPoint, original: SnapAnnotation, snapshot: [SnapAnnotation])
        case resizeAnnotation(index: Int, handle: SnapAnnotationHandle, original: SnapAnnotation, snapshot: [SnapAnnotation])
    }
    private var drag = Drag.none
    private var didDrag = false
    private var colorCopied = false
    private var toolbar: SnapToolbar?
    private var styleBar: SnapStyleBar?
    private var styleBarTool: SnapTool?
    private var emojiPicker: SnapEmojiPicker?
    private var emojiInsertCount = 0

    private var currentTool: SnapTool?
    private var history = SnapCanvasHistory()
    private var inProgress: SnapAnnotation?
    private var selectedIndex: Int?
    private var strokePoints: [CGPoint] = []
    private var style: SnapStyle
    private var textView: SnapTextView?
    private var textOrigin = CGPoint.zero
    private var textEditingStyle: SnapStyle?
    private var editingTextIndex: Int?
    private lazy var mosaicImage: CGImage? = SnapMosaic.make(shot.image, scale: shot.scale)

    private static let accent = NSColor(srgbRed: 0x1A / 255, green: 0xAD / 255, blue: 0x19 / 255, alpha: 1)
    private static let handleSize: CGFloat = 7

    init(shot: SnapDisplayShot, windowRects: [(rect: CGRect, id: CGWindowID)]) {
        self.shot = shot
        let cfg = ConfigStore.shared.config.snap
        let tier = Int(cfg.lastWidth)
        style = SnapStyle(color: SnapStyle.color(hex: cfg.lastColor) ?? .systemRed,
                          tier: (0...2).contains(tier) ? tier : 1)
        let origin = shot.screen.frame.origin
        let local = CGRect(origin: .zero, size: shot.screen.frame.size)
        var rects: [CGRect] = []
        var ids: [CGWindowID] = []
        var cross: [Bool] = []
        for w in windowRects {
            let r = w.rect.offsetBy(dx: -origin.x, dy: -origin.y).intersection(local)
            guard !r.isNull, !r.isEmpty else { continue }
            rects.append(r)
            ids.append(w.id)
            cross.append(!shot.screen.frame.contains(w.rect))
        }
        self.windowRects = rects
        windowIDs = ids
        windowIsCrossScreen = cross
        super.init(frame: local)
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var isIdleSelected: Bool {
        if case .none = drag { return selection != nil }
        return false
    }

    private var isLocked: Bool { currentTool != nil || !history.items.isEmpty }

    var annotationItems: [SnapAnnotation] { history.items }
    var exportMosaic: CGImage? { history.items.contains { $0.isMosaic } ? mosaicImage : nil }

    private var liveMosaic: CGImage? {
        currentTool == .mosaic || history.items.contains { $0.isMosaic } ? mosaicImage : nil
    }

    /// 窗口显示前先算好悬停状态,避免首帧先画全屏变暗
    func prepare() {
        if let w = window {
            mouse = convert(w.mouseLocationOutsideOfEventStream, from: nil)
            mouseInside = bounds.contains(mouse)
        }
        updateHover()
    }

    func didShow() {
        window?.makeFirstResponder(self)
    }

    func clear() {
        removeTextView()
        editingTextIndex = nil
        textEditingStyle = nil
        currentTool = nil
        history.reset()
        inProgress = nil
        selectedIndex = nil
        emojiInsertCount = 0
        selection = nil
        selectedWindowID = nil
        hoverRect = nil
        hoverWindowIndex = nil
        mouseInside = false
        drag = .none
        hideToolbar()
        needsDisplay = true
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        ctx.draw(shot.image, in: bounds)

        let hole = selection ?? hoverRect
        let dim = NSBezierPath(rect: bounds)
        if let hole { dim.append(NSBezierPath(rect: hole)) }
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.4).setFill()
        dim.fill()

        if let sel = selection, !(history.items.isEmpty && inProgress == nil) {
            ctx.saveGState()
            ctx.clip(to: sel)
            let mosaic = liveMosaic
            for (i, a) in history.items.enumerated() where i != editingTextIndex {
                a.draw(in: ctx, mosaicImage: mosaic, imageBounds: bounds)
            }
            inProgress?.draw(in: ctx, mosaicImage: mosaic, imageBounds: bounds)
            ctx.restoreGState()
        }

        if let hole {
            Self.accent.setStroke()
            let border = NSBezierPath(rect: hole)
            border.lineWidth = 2
            border.stroke()
        }
        if let tv = textView {
            drawDashedBox(tv.frame.insetBy(dx: -4, dy: -3))
        } else if let idx = selectedIndex, history.items.indices.contains(idx) {
            drawSelectionOverlay(for: history.items[idx])
        }
        if let sel = selection {
            if !isLocked { drawHandles(sel) }
            drawSizeLabel(sel)
        } else if let h = hoverRect {
            drawSizeLabel(h)
        }
        if showsMagnifier {
            let s = SnapMagnifier.sample(shot.image, scale: shot.scale, viewHeight: bounds.height, at: mouse)
            SnapMagnifier.draw(s, mouse: mouse, bounds: bounds, copied: colorCopied)
        }
    }

    private func drawDashedBox(_ r: CGRect) {
        let dash = NSBezierPath(rect: r)
        dash.setLineDash([4, 3], count: 2, phase: 0)
        dash.lineWidth = 1
        NSColor(white: 0.45, alpha: 0.95).setStroke()
        dash.stroke()
    }

    private func drawSelectionOverlay(for ann: SnapAnnotation) {
        if case let .arrow(a, b, _) = ann {
            drawCircleHandle(at: a)
            drawCircleHandle(at: b)
            return
        }
        let r = ann.selectionBox
        drawDashedBox(r)
        let pts = [
            CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
            CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY),
            CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY),
        ]
        for p in pts { drawCircleHandle(at: p) }
    }

    private func drawCircleHandle(at p: CGPoint) {
        let d: CGFloat = 7
        let r = CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: r).fill()
        NSColor(white: 0.42, alpha: 1).setStroke()
        let ring = NSBezierPath(ovalIn: r)
        ring.lineWidth = 1.2
        ring.stroke()
    }

    private var showsMagnifier: Bool {
        guard ConfigStore.shared.config.snap.showMagnifier, mouseInside else { return false }
        switch drag {
        case .none: return selection == nil
        case .new, .resize: return true
        case .move, .draw, .moveAnnotation, .resizeAnnotation: return false
        }
    }

    private func drawHandles(_ r: CGRect) {
        let s = Self.handleSize
        for p in [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                  CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY),
                  CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)] {
            let h = CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
            NSColor.white.setFill()
            h.fill()
            Self.accent.setStroke()
            let b = NSBezierPath(rect: h)
            b.lineWidth = 1
            b.stroke()
        }
    }

    private func drawSizeLabel(_ r: CGRect) {
        let isRecord = SnapController.shared.mode == .record
        let cfg = ConfigStore.shared.config.snap.record
        let pxSize = isRecord
            ? RecordUtil.outputPixelSize(area: r, recordScale: cfg.scale)
            : CGSize(width: (r.width * shot.scale).rounded(), height: (r.height * shot.scale).rounded())
        let w = Int(pxSize.width)
        let h = Int(pxSize.height)
        var text = "\(w) × \(h)"
        // 录屏模式追加体积预估:录之前就知道会录出多大
        if isRecord {
            let perSecond = RecordUtil.estimatedBytesPerSecond(width: w, height: h,
                                                             fps: cfg.fps, codec: cfg.codec)
            text += " · ≈ " + RecordUtil.byteText(Int64((perSecond * 60).rounded())) + L10n.t("/分", "/min")
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = text.size(withAttributes: attrs)
        let box = CGSize(width: size.width + 12, height: size.height + 4)
        var y = r.maxY + 6
        if y + box.height > bounds.maxY { y = r.maxY - box.height - 6 }
        let rect = CGRect(x: min(max(r.minX, 0), bounds.maxX - box.width), y: y, width: box.width, height: box.height)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
        text.draw(at: CGPoint(x: rect.minX + 6, y: rect.minY + 2), withAttributes: attrs)
    }

    // MARK: - 鼠标

    private func updateHover() {
        hoverWindowIndex = selection == nil && mouseInside
            ? SnapGeometry.windowIndex(at: mouse, in: windowRects) : nil
        hoverRect = hoverWindowIndex.map { windowRects[$0] }
    }

    private func updateCursor() {
        guard mouseInside else { return }
        if let sel = selection {
            switch drag {
            case .move, .moveAnnotation: NSCursor.closedHand.set(); return
            case let .resize(h, _): Self.cursor(for: h).set(); return
            case let .resizeAnnotation(_, h, _, _): Self.cursor(for: h).set(); return
            default: break
            }
            if let t = toolbar, t.frame.contains(mouse) { NSCursor.arrow.set(); return }
            if let b = styleBar, b.frame.contains(mouse) { NSCursor.arrow.set(); return }
            if let e = emojiPicker, e.frame.contains(mouse) { NSCursor.arrow.set(); return }
            if let idx = selectedIndex, history.items.indices.contains(idx) {
                if let h = history.items[idx].hitHandle(mouse) {
                    Self.cursor(for: h).set()
                    return
                }
                if history.items[idx].hitTest(mouse) {
                    NSCursor.openHand.set()
                    return
                }
            }
            if currentTool != .pen && currentTool != .mosaic, hitAnnotationIndex(at: mouse) != nil {
                NSCursor.openHand.set()
                return
            }
            if let tool = currentTool, tool != .emoji {
                if sel.contains(mouse) { (tool == .text ? NSCursor.iBeam : NSCursor.crosshair).set() }
                else { NSCursor.arrow.set() }
                return
            }
            if isLocked { NSCursor.arrow.set(); return }
            if let h = SnapGeometry.hitHandle(mouse, rect: sel) { Self.cursor(for: h).set() }
            else { NSCursor.arrow.set() }
        } else {
            NSCursor.crosshair.set()
        }
    }

    private static func cursor(for h: SnapAnnotationHandle) -> NSCursor {
        switch h {
        case .arrowStart, .arrowEnd: return .crosshair
        case let .rect(sh): return cursor(for: sh)
        }
    }

    private static func cursor(for h: SnapHandle) -> NSCursor {
        switch h {
        case .top, .bottom: return .resizeUpDown
        case .left, .right: return .resizeLeftRight
        case .topLeft, .bottomRight, .topRight, .bottomLeft: return .crosshair
        case .inside: return .openHand
        }
    }

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        mouseInside = true
        mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        mouseInside = false
        updateHover()
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        mouse = convert(event.locationInWindow, from: nil)
        mouseInside = bounds.contains(mouse)
        let oldHover = hoverRect
        updateHover()
        updateCursor()
        if selection == nil || showsMagnifier || hoverRect != oldHover {
            needsDisplay = true
        }
    }

    private func hitAnnotationIndex(at p: CGPoint) -> Int? {
        for idx in history.items.indices.reversed() {
            if idx == editingTextIndex { continue }
            if history.items[idx].hitTest(p) { return idx }
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        mouse = convert(event.locationInWindow, from: nil)
        didDrag = false
        if emojiPicker != nil {
            closeEmojiPicker()
        }
        if let tv = textView {
            if tv.frame.contains(mouse) { return }
            commitText()
        }
        if let sel = selection {
            // 1. 优先命中当前选中标注的控制柄
            if let idx = selectedIndex, history.items.indices.contains(idx),
               let h = history.items[idx].hitHandle(mouse) {
                drag = .resizeAnnotation(index: idx, handle: h, original: history.items[idx], snapshot: history.items)
                updateCursor()
                return
            }
            // 2. 命中已有标注：双击文字进入二次编辑，否则选中并拖动
            let hitIdx: Int?
            if currentTool == .pen || currentTool == .mosaic {
                if let idx = selectedIndex, history.items.indices.contains(idx),
                   history.items[idx].hitTest(mouse) {
                    hitIdx = idx
                } else {
                    hitIdx = nil
                }
            } else {
                hitIdx = hitAnnotationIndex(at: mouse)
            }
            if let idx = hitIdx {
                if event.clickCount >= 2, case .text = history.items[idx] {
                    beginEditText(atIndex: idx)
                    return
                }
                selectedIndex = idx
                drag = .moveAnnotation(index: idx, start: mouse, original: history.items[idx], snapshot: history.items)
                syncFloatingAccessory()
                updateCursor()
                needsDisplay = true
                return
            }
            // 3. 空白处 + 绘画工具：取消选中并开始新标注
            if let tool = currentTool, tool != .emoji {
                if selectedIndex != nil {
                    selectedIndex = nil
                    syncFloatingAccessory()
                }
                if sel.contains(mouse) {
                    beginAnnotation(tool, at: clamp(mouse, to: sel), in: sel)
                }
                needsDisplay = true
                return
            }
            // 4. 空白处 + 无工具
            if selectedIndex != nil {
                selectedIndex = nil
                syncFloatingAccessory()
                needsDisplay = true
                return
            }
            if isLocked {
                if sel.contains(mouse), event.clickCount >= 2 {
                    SnapController.shared.complete(from: self, action: SnapController.shared.defaultAction)
                }
                return
            }
            guard let h = SnapGeometry.hitHandle(mouse, rect: sel) else { return }
            if h == .inside {
                if event.clickCount >= 2 { SnapController.shared.complete(from: self, action: SnapController.shared.defaultAction); return }
                drag = .move(mouse)
            } else {
                drag = .resize(h, sel)
            }
            hideToolbar()
        } else {
            SnapController.shared.claim(self)
            drag = .new(mouse)
        }
        updateCursor()
    }

    override func mouseDragged(with event: NSEvent) {
        mouse = convert(event.locationInWindow, from: nil)
        switch drag {
        case let .new(anchor):
            if !didDrag, hypot(mouse.x - anchor.x, mouse.y - anchor.y) > 3 { didDrag = true }
            if didDrag {
                selectedWindowID = nil
                selection = SnapGeometry.rectFrom(anchor, mouse, bounds: bounds)
            }
        case let .move(last):
            selectedWindowID = nil
            if let sel = selection {
                selection = SnapGeometry.move(sel, by: CGVector(dx: mouse.x - last.x, dy: mouse.y - last.y), bounds: bounds)
            }
            drag = .move(mouse)
        case let .resize(h, base):
            selectedWindowID = nil
            selection = SnapGeometry.resize(base, handle: h, to: mouse, bounds: bounds)
        case let .draw(tool, start):
            guard let sel = selection else { return }
            updateAnnotation(tool, start: start, to: clamp(mouse, to: sel), shift: event.modifierFlags.contains(.shift))
        case let .moveAnnotation(index, start, original, _):
            guard let sel = selection, history.items.indices.contains(index) else { return }
            let dx = mouse.x - start.x, dy = mouse.y - start.y
            if !didDrag, hypot(dx, dy) > 1 { didDrag = true }
            var items = history.items
            items[index] = original.moved(by: CGVector(dx: dx, dy: dy), in: sel)
            history.replaceLive(items)
        case let .resizeAnnotation(index, handle, original, _):
            guard let sel = selection, history.items.indices.contains(index) else { return }
            didDrag = true
            var items = history.items
            items[index] = original.resized(handle: handle, to: mouse, in: sel, shift: event.modifierFlags.contains(.shift))
            history.replaceLive(items)
        case .none:
            return
        }
        hoverRect = nil
        updateCursor()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        mouse = convert(event.locationInWindow, from: nil)
        if case .new = drag {
            if !didDrag {
                if let idx = hoverWindowIndex, idx < windowRects.count {
                    selection = windowRects[idx]
                    selectedWindowID = windowIsCrossScreen[idx] ? nil : windowIDs[idx]
                } else {
                    selection = bounds
                    selectedWindowID = nil
                }
            } else {
                selectedWindowID = nil
            }
        }
        if case .none = drag { return }
        if case let .draw(tool, _) = drag {
            finishAnnotation(tool)
            drag = .none
            syncFloatingAccessory()
            refreshToolbarState()
            needsDisplay = true
            return
        }
        if case let .moveAnnotation(_, _, _, snapshot) = drag {
            if didDrag { history.commit(from: snapshot, to: history.items) }
            drag = .none
            refreshToolbarState()
            updateCursor()
            needsDisplay = true
            return
        }
        if case let .resizeAnnotation(_, _, _, snapshot) = drag {
            if didDrag { history.commit(from: snapshot, to: history.items) }
            drag = .none
            syncFloatingAccessory()
            refreshToolbarState()
            updateCursor()
            needsDisplay = true
            return
        }
        drag = .none
        if let s = selection, s.width < 1 || s.height < 1 {
            selection = nil
            selectedWindowID = nil
        }
        hoverRect = nil
        hoverWindowIndex = nil
        updateHover()
        showToolbar()
        updateCursor()
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        if emojiPicker != nil {
            closeEmojiPicker()
            return
        }
        if selectedIndex != nil {
            selectedIndex = nil
            syncFloatingAccessory()
            updateCursor()
            needsDisplay = true
            return
        }
        if currentTool != nil {
            selectTool(nil)
            return
        }
        if !history.items.isEmpty { return }
        if selection != nil {
            selection = nil
            selectedWindowID = nil
            drag = .none
            hideToolbar()
            mouse = convert(event.locationInWindow, from: nil)
            updateHover()
            updateCursor()
            needsDisplay = true
        } else {
            SnapController.shared.cancel()
        }
    }

    // MARK: - 键盘

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if textView != nil { return super.performKeyEquivalent(with: event) }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods.contains(.command), let ch = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch ch {
        case "c" where mods == .command: target().commit(.copy)
        case "s" where mods == .command: target().commit(.save)
        case "z" where mods == .command: target().undo()
        case "z" where mods == [.command, .shift]: target().redo()
        default: return false
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 53:
            if emojiPicker != nil {
                closeEmojiPicker()
            } else if selectedIndex != nil {
                selectedIndex = nil
                syncFloatingAccessory()
                updateCursor()
                needsDisplay = true
            } else {
                SnapController.shared.cancel()
            }
        case 51, 117:
            target().deleteSelectedAnnotation()
        case 36, 76: target().commit(SnapController.shared.defaultAction)
        case 15 where mods.isEmpty && SnapController.shared.mode == .record:
            restoreLastRecordRect()     // R:恢复上次录屏选区(仅录屏模式)
        case 123, 124, 125, 126:
            let step: CGFloat = mods.contains(.shift) ? 10 : 1
            let d: CGVector
            switch event.keyCode {
            case 123: d = CGVector(dx: -step, dy: 0)
            case 124: d = CGVector(dx: step, dy: 0)
            case 125: d = CGVector(dx: 0, dy: -step)
            default:  d = CGVector(dx: 0, dy: step)
            }
            target().nudge(d)
        case 8 where mods.isEmpty: copyColor()
        default: super.keyDown(with: event)
        }
    }

    private func deleteSelectedAnnotation() {
        guard textView == nil, let idx = selectedIndex, history.items.indices.contains(idx) else { return }
        var items = history.items
        items.remove(at: idx)
        history.commit(items)
        selectedIndex = nil
        syncFloatingAccessory()
        annotationsChanged()
    }

    private func target() -> SnapOverlayView { SnapController.shared.selectionView ?? self }

    private func commit(_ action: SnapAction) {
        guard selection != nil else { return }
        SnapController.shared.complete(from: self, action: action)
    }

    /// R 键:回到上次在这块屏幕上录过的区域(M2 FR-16)
    private func restoreLastRecordRect() {
        guard !isLocked, let local = RecordRectMemory.localRect(for: shot.screen) else { return }
        let clamped = local.intersection(bounds)
        guard !clamped.isNull, clamped.width >= 2, clamped.height >= 2 else { return }
        SnapController.shared.claim(self)
        selection = clamped
        selectedWindowID = nil
        hoverRect = nil
        hoverWindowIndex = nil
        showToolbar()
        needsDisplay = true
    }

    private func nudge(_ d: CGVector) {
        guard let sel = selection else { return }
        if textView == nil, let idx = selectedIndex, history.items.indices.contains(idx) {
            var items = history.items
            items[idx] = items[idx].moved(by: d, in: sel)
            history.commit(items)
            annotationsChanged()
            return
        }
        guard isIdleSelected, !isLocked else { return }
        selectedWindowID = nil
        selection = SnapGeometry.move(sel, by: d, bounds: bounds)
        layoutToolbar()
        needsDisplay = true
    }

    private func copyColor() {
        guard mouseInside else { return }
        let s = SnapMagnifier.sample(shot.image, scale: shot.scale, viewHeight: bounds.height, at: mouse)
        PasteboardGuard.write(s.hex)
        colorCopied = true
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.colorCopied = false
            self?.needsDisplay = true
        }
    }

    // MARK: - 工具条

    private func toolbarItems() -> [SnapToolbarItem] {
        let c = SnapController.shared
        let recordEnabled = MainActor.assumeIsolated { ModuleRegistry.shared.isEnabled("record") }
        func act(_ a: SnapAction) -> () -> Void { { [weak self] in self.map { c.complete(from: $0, action: a) } } }
        // 录屏模式:不提供标注/长截图/贴图等截屏动作,只留「录制 + 录 GIF + 取消」
        if c.mode == .record {
            return [
                .button(id: "record", symbol: "record.circle",
                        tooltip: L10n.t("录屏（⌥ 直接录 GIF）", "Record (⌥-click for GIF)"), tint: Theme.danger,
                        action: { [weak self] in
                            guard let self else { return }
                            let gif = NSApp.currentEvent?.modifierFlags.contains(.option) ?? false
                            c.beginRecord(from: self, gif: gif)
                        }),
                .button(id: "gif", symbol: "film.stack",
                        tooltip: L10n.t("直接录 GIF", "Record GIF"), tint: Theme.text2,
                        action: { [weak self] in
                            guard let self else { return }
                            c.beginRecord(from: self, gif: true)
                        }),
                .separator,
                .button(id: "cancel", symbol: "xmark", tooltip: L10n.t("取消", "Cancel"), tint: Theme.danger,
                        action: { c.cancel() }),
            ]
        }
        let toolInfo: [SnapTool: (String, String, NSColor)] = [
            .rect: ("rectangle", L10n.t("矩形", "Rectangle"), Theme.text2),
            .ellipse: ("circle", L10n.t("椭圆", "Ellipse"), Theme.text2),
            .emoji: ("face.smiling", L10n.t("表情", "Emoji"), Theme.text2),
            .arrow: ("arrow.up.right", L10n.t("箭头", "Arrow"), Theme.text2),
            .pen: ("scribble", L10n.t("画笔", "Pen"), Theme.text2),
            .mosaic: ("checkerboard.rectangle", L10n.t("马赛克", "Mosaic"), Theme.text2),
            .text: ("textformat", L10n.t("文字", "Text"), Theme.text2),
            .number: ("1.circle", L10n.t("序号", "Step Number"), Theme.text2),
        ]
        var items: [SnapToolbarItem] = SnapTool.allCases.map { tool in
            let (symbol, tip, tint) = toolInfo[tool]!
            return .button(id: tool.id, symbol: symbol, tooltip: tip, tint: tint,
                           action: { [weak self] in
                               guard let self else { return }
                               self.selectTool(self.currentTool == tool ? nil : tool)
                           })
        }
        items += [
            .separator,
            .button(id: "undo", symbol: "arrow.uturn.backward", tooltip: L10n.t("撤销", "Undo"), tint: Theme.muted,
                    action: { [weak self] in self?.undo() }),
            .button(id: "redo", symbol: "arrow.uturn.forward", tooltip: L10n.t("重做", "Redo"), tint: Theme.muted,
                    action: { [weak self] in self?.redo() }),
            .separator,
            .button(id: "scroll", symbol: "arrow.up.and.down.text.horizontal",
                    tooltip: L10n.t("长截图", "Scrolling Capture"), tint: Theme.text2,
                    action: { [weak self] in self.map { c.beginScroll(from: $0) } }),
        ]
        if recordEnabled {
            items.append(
                // 录屏:⌥+点击 = 直接录成 GIF
                .button(id: "record", symbol: "record.circle",
                        tooltip: L10n.t("录屏（⌥ 直接录 GIF）", "Record (⌥-click for GIF)"), tint: Theme.danger,
                        action: { [weak self] in
                            guard let self else { return }
                            let gif = NSApp.currentEvent?.modifierFlags.contains(.option) ?? false
                            c.beginRecord(from: self, gif: gif)
                        })
            )
        }
        items += [
            .button(id: "pin", symbol: "pin", tooltip: L10n.t("贴图", "Pin to Screen"), tint: Theme.text2, action: act(.pin)),
            .button(id: "ocr", symbol: "text.viewfinder", tooltip: L10n.t("文字识别", "Recognize Text"), tint: Theme.text2, action: act(.ocr)),
            .button(id: "save", symbol: "square.and.arrow.down", tooltip: L10n.t("保存", "Save"), tint: Theme.text2, action: act(.save)),
            .separator,
            .button(id: "cancel", symbol: "xmark", tooltip: L10n.t("取消", "Cancel"), tint: Theme.danger,
                    action: { c.cancel() }),
            .button(id: "done", symbol: "checkmark", tooltip: L10n.t("完成并复制", "Done & Copy"), tint: Self.accent,
                    action: act(.copy)),
        ]
        return items
    }

    private func showToolbar() {
        guard selection != nil else { return hideToolbar() }
        if toolbar == nil {
            let t = SnapToolbar(items: toolbarItems())
            addSubview(t)
            toolbar = t
            refreshToolbarState()
        }
        layoutToolbar()
    }

    private func hideToolbar() {
        BarTooltip.shared.hide()
        toolbar?.removeFromSuperview()
        toolbar = nil
        styleBar?.removeFromSuperview()
        styleBar = nil
        styleBarTool = nil
        emojiPicker?.removeFromSuperview()
        emojiPicker = nil
    }

    private func layoutToolbar() {
        guard let t = toolbar, let sel = selection else { return }
        let size = t.frame.size
        let gap: CGFloat = 8
        var x = min(max(sel.maxX - size.width, 0), bounds.maxX - size.width)
        var y = sel.minY - gap - size.height
        if y < bounds.minY {
            y = sel.maxY + gap
            if y + size.height > bounds.maxY {
                x = max(sel.maxX - size.width - gap, 0)
                y = sel.minY + gap
            }
        }
        t.setFrameOrigin(CGPoint(x: x, y: y))
        layoutFloatingAccessory()
    }

    private func layoutFloatingAccessory() {
        guard let t = toolbar, let sel = selection else { return }
        if let picker = emojiPicker {
            let ps = picker.frame.size
            let anchorRect = t.buttonFrame(for: SnapTool.emoji.id) ?? CGRect(x: 0, y: 0, width: 28, height: 26)
            let anchorX = t.frame.minX + anchorRect.minX
            let px = min(max(anchorX, 0), max(0, bounds.maxX - ps.width))
            var py = t.frame.maxY + 8
            if py + ps.height > bounds.maxY {
                py = t.frame.minY - 8 - ps.height
            }
            py = min(max(py, 0), max(0, bounds.maxY - ps.height))
            picker.setFrameOrigin(CGPoint(x: px, y: py))
        }
        guard let bar = styleBar else { return }
        let bs = bar.frame.size
        let anchorTool = styleBarTool ?? currentTool
        let anchorRect = anchorTool.flatMap { t.buttonFrame(for: $0.id) }
        let rawX = anchorRect.map { t.frame.minX + $0.minX } ?? (t.frame.maxX - bs.width)
        let bx = min(max(rawX, 0), max(0, bounds.maxX - bs.width))
        var by = t.frame.minY < sel.minY ? t.frame.minY - 6 - bs.height : t.frame.maxY + 6
        if by < 0 { by = t.frame.maxY + 6 }
        if by + bs.height > bounds.maxY { by = t.frame.minY - 6 - bs.height }
        by = min(max(by, 0), max(0, bounds.maxY - bs.height))
        bar.setFrameOrigin(CGPoint(x: bx, y: by))
    }

    private func refreshToolbarState() {
        toolbar?.setSelected(currentTool?.id)
        toolbar?.setEnabled("undo", history.canUndo)
        toolbar?.setEnabled("redo", history.canRedo)
        /// 长截图与录屏都要求:无标注工具在手上、无标注内容、选区够大
        let hasAnn = currentTool != nil || !history.items.isEmpty
        let plain = !hasAnn && selectionIsRecordable
        toolbar?.setEnabled("scroll", plain)
        toolbar?.setEnabled("record", plain)
        toolbar?.setTooltip("scroll", hasAnn
            ? L10n.t("请先清除标注再长截图", "Clear annotations before scrolling capture")
            : L10n.t("长截图", "Scrolling Capture"))
        toolbar?.setTooltip("record", hasAnn
            ? L10n.t("请先清除标注再录屏", "Clear annotations before recording")
            : L10n.t("录屏（⌥ 直接录 GIF）", "Record (⌥-click for GIF)"))
    }

    /// 选区至少 2×2 pt,否则录制/长截图按钮禁用
    private var selectionIsRecordable: Bool {
        guard let sel = selection else { return false }
        return sel.width >= 2 && sel.height >= 2
    }

    /// 选区正好等于某个窗口时,返回它的 windowID —— 用来做「跟随窗口录制」
    func windowID(matching selection: CGRect) -> CGWindowID? {
        for (i, r) in windowRects.enumerated()
        where SnapGeometry.matchesWindow(selection, window: r) {
            return i < windowIDs.count ? windowIDs[i] : nil
        }
        return nil
    }

    private func undo() {
        commitText()
        guard history.undo() else { return }
        if let idx = selectedIndex, !history.items.indices.contains(idx) {
            selectedIndex = nil
        }
        syncFloatingAccessory()
        annotationsChanged()
    }

    private func redo() {
        commitText()
        guard history.redo() else { return }
        if let idx = selectedIndex, !history.items.indices.contains(idx) {
            selectedIndex = nil
        }
        syncFloatingAccessory()
        annotationsChanged()
    }

    private func annotationsChanged() {
        refreshToolbarState()
        updateCursor()
        needsDisplay = true
    }

    private func closeEmojiPicker() {
        guard emojiPicker != nil else { return }
        emojiPicker?.removeFromSuperview()
        emojiPicker = nil
        if currentTool == .emoji { currentTool = nil }
        syncFloatingAccessory()
        refreshToolbarState()
        updateCursor()
        needsDisplay = true
    }

    private func selectTool(_ tool: SnapTool?) {
        commitText()
        if tool == .emoji {
            if emojiPicker != nil {
                closeEmojiPicker()
                return
            }
            selectedIndex = nil
            currentTool = .emoji
            styleBar?.removeFromSuperview()
            styleBar = nil
            styleBarTool = nil
            let picker = SnapEmojiPicker { [weak self] emoji in self?.insertEmoji(emoji) }
            addSubview(picker)
            emojiPicker = picker
            layoutFloatingAccessory()
            refreshToolbarState()
            updateCursor()
            needsDisplay = true
            return
        }
        emojiPicker?.removeFromSuperview()
        emojiPicker = nil
        selectedIndex = nil
        currentTool = tool
        syncFloatingAccessory()
        refreshToolbarState()
        updateCursor()
        needsDisplay = true
    }

    private func syncFloatingAccessory() {
        guard toolbar != nil, emojiPicker == nil else {
            layoutFloatingAccessory()
            return
        }
        let target: (tool: SnapTool, style: SnapStyle)?
        if let idx = selectedIndex, history.items.indices.contains(idx),
           let s = history.items[idx].style {
            target = (history.items[idx].tool, s)
        } else if let tool = currentTool, tool != .emoji {
            target = (tool, style)
        } else {
            target = nil
        }
        guard let target else {
            styleBar?.removeFromSuperview()
            styleBar = nil
            styleBarTool = nil
            return
        }
        if let bar = styleBar, styleBarTool == target.tool {
            bar.refresh(target.style)
        } else {
            styleBar?.removeFromSuperview()
            let bar = SnapStyleBar(
                tool: target.tool,
                style: target.style,
                onSize: { [weak self] in self?.setStyle(tier: $0) },
                onFilled: { [weak self] in self?.setStyle(filled: $0) },
                onColor: { [weak self] in self?.setStyle(color: $0) }
            )
            addSubview(bar)
            styleBar = bar
            styleBarTool = target.tool
        }
        layoutFloatingAccessory()
    }

    private func setStyle(tier: Int? = nil, filled: Bool? = nil, color: NSColor? = nil) {
        if let tier {
            style.tier = tier
            style.fontSizeOverride = nil
            style.numberDiameterOverride = nil
        }
        if let filled { style.filled = filled }
        if let color { style.color = color }

        if let tv = textView {
            var ns = textEditingStyle ?? style
            if let tier {
                ns.tier = tier
                ns.fontSizeOverride = nil
            }
            if let color { ns.color = color }
            textEditingStyle = ns
            tv.font = NSFont.systemFont(ofSize: ns.effectiveFontSize, weight: .medium)
            tv.textColor = ns.color
            tv.insertionPointColor = ns.color
            resizeTextView()
            styleBar?.refresh(ns)
        } else if let idx = selectedIndex, history.items.indices.contains(idx), history.items[idx].style != nil {
            var items = history.items
            items[idx] = items[idx].applyingStyle { s in
                if let tier {
                    s.tier = tier
                    s.fontSizeOverride = nil
                    s.numberDiameterOverride = nil
                }
                if let filled, items[idx].tool == .rect || items[idx].tool == .ellipse {
                    s.filled = filled
                }
                if let color { s.color = color }
            }
            history.commit(items)
            if let updated = history.items[idx].style {
                styleBar?.refresh(updated)
            }
            refreshToolbarState()
            needsDisplay = true
        } else {
            styleBar?.refresh(style)
        }

        var c = ConfigStore.shared.config
        c.snap.lastColor = style.hex
        c.snap.lastWidth = Double(style.tier)
        try? ConfigStore.shared.save(c)
    }

    private func insertEmoji(_ emoji: String) {
        guard let sel = selection else { return }
        SnapEmojiCatalog.recordRecent(emoji)
        let side: CGFloat = min(48, max(min(sel.width, sel.height) * 0.6, 20))
        let offset = CGFloat(emojiInsertCount % 5) * 16 - 32
        emojiInsertCount += 1
        let raw = CGRect(x: sel.midX - side / 2 + offset, y: sel.midY - side / 2 - offset, width: side, height: side)
        let rect = SnapGeometry.move(raw, by: .zero, bounds: sel)
        var items = history.items
        items.append(.emoji(emoji, rect))
        history.commit(items)
        selectedIndex = items.count - 1
        closeEmojiPicker()
        refreshToolbarState()
        updateCursor()
        needsDisplay = true
    }

    // MARK: - 标注

    private func clamp(_ p: CGPoint, to r: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY))
    }

    private func beginAnnotation(_ tool: SnapTool, at p: CGPoint, in sel: CGRect) {
        switch tool {
        case .number:
            let n = (history.items.compactMap(\.numberValue).max() ?? 0) + 1
            var items = history.items
            items.append(.number(n, p, style))
            history.commit(items)
            selectedIndex = items.count - 1
            syncFloatingAccessory()
            refreshToolbarState()
            needsDisplay = true
        case .text:
            beginText(at: p)
        case .pen, .mosaic:
            strokePoints = [p]
            inProgress = tool == .pen ? .pen(strokePoints, style) : .mosaic(strokePoints, style)
            drag = .draw(tool, p)
            needsDisplay = true
        case .rect, .ellipse, .arrow:
            drag = .draw(tool, p)
        case .emoji:
            break
        }
    }

    private func updateAnnotation(_ tool: SnapTool, start: CGPoint, to p: CGPoint, shift: Bool) {
        if !didDrag, hypot(p.x - start.x, p.y - start.y) > 3 { didDrag = true }
        switch tool {
        case .rect, .ellipse:
            guard didDrag else { return }
            let end = shift ? clamp(SnapGeometry.constrainSquare(from: start, to: p), to: selection ?? bounds) : p
            let r = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            inProgress = tool == .rect ? .rect(r, style) : .ellipse(r, style)
        case .arrow:
            guard didDrag else { return }
            inProgress = .arrow(start, shift ? clamp(SnapGeometry.snapAngle(from: start, to: p), to: selection ?? bounds) : p, style)
        case .pen:
            strokePoints.append(p)
            inProgress = .pen(strokePoints, style)
        case .mosaic:
            strokePoints.append(p)
            inProgress = .mosaic(strokePoints, style)
        case .text, .number, .emoji:
            break
        }
        needsDisplay = true
    }

    private func finishAnnotation(_ tool: SnapTool) {
        defer { inProgress = nil; strokePoints = [] }
        guard let a = inProgress else { return }
        switch tool {
        case .rect, .ellipse, .arrow:
            if didDrag {
                var items = history.items
                items.append(a)
                history.commit(items)
                selectedIndex = items.count - 1
            }
        case .pen, .mosaic:
            var items = history.items
            items.append(a)
            history.commit(items)
            selectedIndex = nil
        default:
            var items = history.items
            items.append(a)
            history.commit(items)
            selectedIndex = items.count - 1
        }
    }

    // MARK: - 文字

    private func beginText(at p: CGPoint, initialText: String = "", textStyle: SnapStyle? = nil, editingIndex: Int? = nil) {
        let s = textStyle ?? style
        let tv = SnapTextView(frame: .zero)
        tv.drawsBackground = false
        tv.isRichText = false
        tv.allowsUndo = true
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = CGSize(width: 100000, height: 100000)
        tv.isHorizontallyResizable = true
        tv.isVerticallyResizable = true
        tv.font = NSFont.systemFont(ofSize: s.effectiveFontSize, weight: .medium)
        tv.textColor = s.color
        tv.insertionPointColor = s.color
        tv.string = initialText
        tv.delegate = self
        tv.onEscape = { [weak self] in self?.commitText() }
        textOrigin = p
        textEditingStyle = s
        editingTextIndex = editingIndex
        addSubview(tv)
        textView = tv
        resizeTextView()
        window?.makeFirstResponder(tv)
        if editingIndex != nil {
            tv.selectAll(nil)
        }
        needsDisplay = true
    }

    private func beginEditText(atIndex idx: Int) {
        guard history.items.indices.contains(idx), let content = history.items[idx].textContent else { return }
        selectedIndex = idx
        beginText(at: content.origin, initialText: content.text, textStyle: content.style, editingIndex: idx)
        syncFloatingAccessory()
    }

    func textDidChange(_ notification: Notification) {
        resizeTextView()
        needsDisplay = true
    }

    private func resizeTextView() {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        let lineHeight = NSString("A").size(withAttributes: [.font: tv.font ?? NSFont.systemFont(ofSize: 14)]).height
        let w = max(used.width + 4, 20), h = max(used.height, lineHeight)
        tv.frame = CGRect(x: textOrigin.x, y: textOrigin.y - h, width: w, height: h)
    }

    func commitText() {
        guard let tv = textView else { return }
        let str = tv.string
        let trimmedEmpty = str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let textStyle = textEditingStyle ?? style
        let editIdx = editingTextIndex
        let origin = textOrigin
        editingTextIndex = nil
        textEditingStyle = nil
        removeTextView()

        if let idx = editIdx, history.items.indices.contains(idx) {
            var items = history.items
            if trimmedEmpty {
                items.remove(at: idx)
                history.commit(items)
                selectedIndex = nil
            } else {
                let prev = items[idx].textContent
                let newAnn = SnapAnnotation.text(str, origin, textStyle)
                let changed = prev?.text != str
                    || prev?.origin != origin
                    || prev?.style.hex != textStyle.hex
                    || prev?.style.tier != textStyle.tier
                    || prev?.style.effectiveFontSize != textStyle.effectiveFontSize
                if changed {
                    items[idx] = newAnn
                    history.commit(items)
                }
                selectedIndex = idx
            }
        } else if !trimmedEmpty {
            var items = history.items
            items.append(.text(str, origin, textStyle))
            history.commit(items)
            selectedIndex = items.count - 1
        }
        syncFloatingAccessory()
        refreshToolbarState()
        needsDisplay = true
    }

    private func removeTextView() {
        guard let tv = textView else { return }
        textView = nil
        tv.delegate = nil
        tv.removeFromSuperview()
        window?.makeFirstResponder(self)
    }
}
