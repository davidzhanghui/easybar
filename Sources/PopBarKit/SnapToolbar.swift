import Cocoa
import PopBarCore
import PopBarPlatform
import PopBarDesign

/// 工具条条目;阶段 C 的长截图按钮插在数组里 pin 之前即可
enum SnapToolbarItem {
    case button(id: String, symbol: String, tooltip: String, tint: NSColor, action: () -> Void)
    case separator
}

final class SnapToolbar: NSVisualEffectView {
    private var buttons: [String: BarButton] = [:]
    private var defaultTints: [String: NSColor] = [:]
    private var actions: [Int: () -> Void] = [:]

    init(items: [SnapToolbarItem]) {
        super.init(frame: .zero)
        material = .popover
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true

        var views: [NSView] = []
        var tag = 0
        for item in items {
            switch item {
            case let .button(id, symbol, tooltip, tint, action):
                let b = SnapBarButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
                        ?? NSImage(systemSymbolName: "arrow.down.to.line", accessibilityDescription: tooltip) ?? NSImage(),
                    target: self, action: #selector(dispatch(_:)))
                b.toolTip = tooltip
                let color = IconPalette.tint(symbol, fallback: tint)
                b.contentTintColor = color
                b.accentColor = color
                b.imageScaling = .scaleProportionallyDown
                b.isBordered = false
                b.tag = tag
                b.widthAnchor.constraint(equalToConstant: 28).isActive = true
                b.heightAnchor.constraint(equalToConstant: 26).isActive = true
                buttons[id] = b
                defaultTints[id] = color
                actions[tag] = action
                tag += 1
                views.append(b)
            case .separator:
                let sep = NSBox()
                sep.boxType = .separator
                sep.widthAnchor.constraint(equalToConstant: 1).isActive = true
                sep.heightAnchor.constraint(equalToConstant: 18).isActive = true
                views.append(sep)
            }
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        stack.frame = CGRect(origin: .zero, size: stack.fittingSize)
        addSubview(stack)
        setFrameSize(stack.frame.size)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func dispatch(_ sender: NSButton) { actions[sender.tag]?() }

    func buttonFrame(for id: String) -> CGRect? {
        guard let b = buttons[id] else { return nil }
        return convert(b.bounds, from: b)
    }

    func setSelected(_ id: String?) {
        for (k, b) in buttons {
            let active = k == id
            b.isHighlightedByKeyboard = active
            let tint = active ? SnapStyle.wechatGreen : (defaultTints[k] ?? Theme.text2)
            b.contentTintColor = tint
            b.accentColor = tint
        }
    }

    /// 切换按钮图标/提示(如 播放 ⇄ 暂停)
    func setSymbol(_ id: String, _ symbol: String, tooltip: String) {
        guard let b = buttons[id] else { return }
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) ?? b.image
        if let color = IconPalette.color(for: symbol) {
            b.contentTintColor = color
            defaultTints[id] = color
        }
        b.toolTip = tooltip
    }

    func setEnabled(_ id: String, _ on: Bool) {
        buttons[id]?.isEnabled = on
        buttons[id]?.alphaValue = on ? 1 : 0.35
    }

    func setTooltip(_ id: String, _ tooltip: String) {
        buttons[id]?.toolTip = tooltip
    }
}

/// 禁用时跳过悬停高亮,但保留自绘提示说明原因
private final class SnapBarButton: BarButton {
    override func mouseEntered(with event: NSEvent) {
        if isEnabled {
            super.mouseEntered(with: event)
        } else if let tip = toolTip, !tip.isEmpty {
            BarTooltip.shared.show(tip, above: self)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if isEnabled {
            super.mouseExited(with: event)
        } else {
            BarTooltip.shared.hide()
        }
    }
}

/// 微信风格样式浮窗:左侧 3 档大小(文字用 小/中/大,图形可选实心填充) + 右侧 6 个圆角方形色块
final class SnapStyleBar: NSView {
    private let tool: SnapTool
    private var sizeViews: [SnapChoiceView] = []
    private var filledView: SnapChoiceView?
    private var colorViews: [(hex: String, view: SnapChoiceView)] = []

    init(tool: SnapTool, style: SnapStyle, onSize: @escaping (Int) -> Void,
         onFilled: @escaping (Bool) -> Void, onColor: @escaping (NSColor) -> Void) {
        self.tool = tool
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 0.5
        shadow = NSShadow()
        shadow?.shadowOffset = CGSize(width: 0, height: -2)
        shadow?.shadowBlurRadius = 10
        shadow?.shadowColor = NSColor.black.withAlphaComponent(0.16)
        updateAppearanceColors()

        var views: [NSView] = []
        if tool == .text {
            let labels = [L10n.t("小", "S"), L10n.t("中", "M"), L10n.t("大", "L")]
            for (i, label) in labels.enumerated() {
                let v = SnapChoiceView(kind: .textSize(label)) { onSize(i) }
                sizeViews.append(v)
                views.append(v)
            }
        } else {
            for (i, d) in [5, 9, 13].enumerated() {
                let v = SnapChoiceView(kind: .dot(CGFloat(d))) {
                    onFilled(false)
                    onSize(i)
                }
                sizeViews.append(v)
                views.append(v)
            }
            if tool == .rect || tool == .ellipse {
                let fv = SnapChoiceView(kind: .filledShape(ellipse: tool == .ellipse)) { [weak self] in
                    guard let self else { return }
                    let next = !(self.filledView?.isChosen ?? false)
                    onFilled(next)
                }
                filledView = fv
                views.append(fv)
            }
        }
        if tool != .mosaic {
            let sep = NSView()
            sep.wantsLayer = true
            sep.layer?.backgroundColor = NSColor.separatorColor.cgColor
            sep.widthAnchor.constraint(equalToConstant: 1).isActive = true
            sep.heightAnchor.constraint(equalToConstant: 18).isActive = true
            views.append(sep)
            for hex in SnapStyle.palette {
                guard let c = SnapStyle.color(hex: hex) else { continue }
                let v = SnapChoiceView(kind: .swatch(c, isWhite: hex == "#FFFFFF")) { onColor(c) }
                colorViews.append((hex, v))
                views.append(v)
            }
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        stack.frame = CGRect(origin: .zero, size: stack.fittingSize)
        addSubview(stack)
        setFrameSize(stack.frame.size)
        refresh(style)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}

    private func updateAppearanceColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = (isDark ? NSColor(white: 0.16, alpha: 0.96) : NSColor(white: 1.0, alpha: 0.98)).cgColor
        layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.08)).cgColor
    }

    func refresh(_ style: SnapStyle) {
        let activeTier = min(max(style.tier, 0), 2)
        let supportsFill = tool == .rect || tool == .ellipse
        for (i, v) in sizeViews.enumerated() {
            v.isChosen = (!supportsFill || !style.filled) && i == activeTier
        }
        filledView?.isChosen = supportsFill && style.filled
        let hexNow = style.hex
        for (hex, v) in colorViews {
            v.isChosen = (hex == hexNow) || (hex == "#FA5151" && hexNow == "#FF3B30")
        }
    }
}

final class SnapChoiceView: NSView {
    enum Kind {
        case dot(CGFloat)
        case textSize(String)
        case filledShape(ellipse: Bool)
        case swatch(NSColor, isWhite: Bool)
    }
    private let kind: Kind
    private let onClick: () -> Void
    private var hovering = false
    var isChosen = false { didSet { needsDisplay = true } }

    init(kind: Kind, onClick: @escaping () -> Void) {
        self.kind = kind
        self.onClick = onClick
        let size: CGSize
        switch kind {
        case .swatch: size = CGSize(width: 26, height: 26)
        case .textSize: size = CGSize(width: 26, height: 24)
        case .dot, .filledShape: size = CGSize(width: 24, height: 24)
        }
        super.init(frame: CGRect(origin: .zero, size: size))
        widthAnchor.constraint(equalToConstant: size.width).isActive = true
        heightAnchor.constraint(equalToConstant: size.height).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick() }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let neutral = isDark ? NSColor(white: 0.68, alpha: 1) : NSColor(white: 0.60, alpha: 1)
        let active = SnapStyle.wechatGreen
        let c = CGPoint(x: bounds.midX, y: bounds.midY)

        switch kind {
        case let .dot(d):
            let r = CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
            (isChosen ? active : (hovering ? neutral.blended(withFraction: 0.25, of: Theme.text) ?? neutral : neutral)).setFill()
            NSBezierPath(ovalIn: r).fill()

        case let .textSize(label):
            if hovering && !isChosen {
                (isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.05)).setFill()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 14, weight: isChosen ? .semibold : .regular),
                .foregroundColor: isChosen ? active : neutral,
            ]
            let s = (label as NSString).size(withAttributes: attrs)
            (label as NSString).draw(at: CGPoint(x: c.x - s.width / 2, y: c.y - s.height / 2), withAttributes: attrs)

        case let .filledShape(ellipse):
            let color = isChosen ? active : neutral
            let outer = CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)
            let inner = outer.insetBy(dx: 3.5, dy: 3.5)
            color.setStroke()
            color.setFill()
            let outerPath = ellipse ? NSBezierPath(ovalIn: outer) : NSBezierPath(roundedRect: outer, xRadius: 2, yRadius: 2)
            outerPath.lineWidth = 1.6
            outerPath.stroke()
            let innerPath = ellipse ? NSBezierPath(ovalIn: inner) : NSBezierPath(rect: inner)
            innerPath.fill()

        case let .swatch(color, isWhite):
            if isChosen || hovering {
                let bg = isChosen
                    ? (isDark ? NSColor.white.withAlphaComponent(0.20) : NSColor.black.withAlphaComponent(0.10))
                    : (isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.05))
                bg.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
            }
            let r = CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)
            color.setFill()
            NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            if isWhite {
                (isDark ? NSColor.white.withAlphaComponent(0.35) : NSColor.black.withAlphaComponent(0.18)).setStroke()
                let border = NSBezierPath(roundedRect: r.insetBy(dx: 0.4, dy: 0.4), xRadius: 3, yRadius: 3)
                border.lineWidth = 0.75
                border.stroke()
            }
        }
    }
}
