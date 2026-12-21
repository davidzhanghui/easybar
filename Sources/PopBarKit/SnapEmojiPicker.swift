import Cocoa
import PopBarCore
import PopBarDesign

/// 原生彩色 Apple Color Emoji 目录与收藏/最近记录存取
enum SnapEmojiCatalog {
    static let maxRecent = 16
    private static let favoritesCustomizedKey = "snap.emoji.favoritesCustomized"

    static let defaultFavorites = ["👍", "👌", "😂", "❤️", "✅", "❌", "🔥", "⭐️"]

    /// 常用表情 + 手势与标注符号
    static let all: [String] = [
        // 表情
        "😀", "😃", "😄", "😁", "😆", "😅", "🤣", "😂",
        "🙂", "🙃", "😉", "😊", "😇", "🥰", "😍", "🤩",
        "😘", "😗", "😋", "😛", "😜", "🤪", "😝", "🤑",
        "🤗", "🤭", "🤫", "🤔", "🤐", "🤨", "😐", "😑",
        "😶", "😏", "😒", "🙄", "😬", "😌", "😔", "😪",
        "😴", "😷", "🤒", "🤕", "🤢", "🤮", "🤧", "🥵",
        "🥶", "🥴", "😵", "🤯", "🤠", "🥳", "😎", "🤓",
        "🧐", "😕", "😟", "🙁", "😮", "😯", "😲", "😳",
        "🥺", "😦", "😧", "😨", "😰", "😥", "😢", "😭",
        "😱", "😖", "😣", "😞", "😓", "😩", "😫", "😤",
        "😡", "😠", "🤬", "😈", "💀", "💩", "🤡", "👻",
        // 手势与人物符号
        "👍", "👎", "👌", "✌️", "🤞", "🤟", "🤘", "🤙",
        "👈", "👉", "👆", "👇", "☝️", "✋", "🤚", "🖐️",
        "🖖", "👋", "👏", "🙌", "👐", "🤲", "🤝", "🙏",
        "💪", "👀", "🧠", "❤️", "🧡", "💛", "💚", "💙",
        // 常用标注与标记
        "✅", "❌", "⭕️", "❗️", "❓", "‼️", "⁉️", "⚠️",
        "🚫", "💯", "🔥", "⚡️", "⭐️", "🌟", "✨", "💡",
        "📌", "📍", "🎯", "🚀", "🎉", "🏆", "🥇", "💎",
        "🔔", "📢", "💬", "💭", "📝", "🔍", "⏰", "🔒",
    ]

    static func recent() -> [String] {
        ConfigStore.shared.config.snap.recentEmojis
    }

    static func recordRecent(_ emoji: String) {
        var cfg = ConfigStore.shared.config
        var list = cfg.snap.recentEmojis.filter { $0 != emoji }
        list.insert(emoji, at: 0)
        if list.count > maxRecent { list = Array(list.prefix(maxRecent)) }
        cfg.snap.recentEmojis = list
        try? ConfigStore.shared.save(cfg)
    }

    static func favorites() -> [String] {
        let saved = ConfigStore.shared.config.snap.favoriteEmojis
        if saved.isEmpty && !UserDefaults.standard.bool(forKey: favoritesCustomizedKey) {
            return defaultFavorites
        }
        return saved
    }

    @discardableResult
    static func toggleFavorite(_ emoji: String) -> Bool {
        var list = favorites()
        let added: Bool
        if let idx = list.firstIndex(of: emoji) {
            list.remove(at: idx)
            added = false
        } else {
            list.insert(emoji, at: 0)
            added = true
        }
        UserDefaults.standard.set(true, forKey: favoritesCustomizedKey)
        var cfg = ConfigStore.shared.config
        cfg.snap.favoriteEmojis = list
        try? ConfigStore.shared.save(cfg)
        return added
    }
}

/// 微信风格 Emoji 悬浮选择面板（直接作为 SnapOverlayView 子视图，不新建窗口）
final class SnapEmojiPicker: NSView {
    static let panelSize = CGSize(width: 336, height: 324)
    private static let tabBarHeight: CGFloat = 38
    private static let columns = 8
    private static let cellSize: CGFloat = 38

    private let onSelect: (String) -> Void
    private var selectedTab = 0   // 0: 全部, 1: 收藏
    private let scrollView = NSScrollView()
    private let docView = SnapEmojiDocView()
    private let divider = NSView()
    private let allTabButton: SnapEmojiTabButton
    private let favTabButton: SnapEmojiTabButton
    private let hintLabel = NSTextField(labelWithString: "")

    init(onSelect: @escaping (String) -> Void) {
        self.onSelect = onSelect
        allTabButton = SnapEmojiTabButton(symbol: "face.smiling", tooltip: L10n.t("所有表情", "All Emoji"))
        favTabButton = SnapEmojiTabButton(symbol: "heart", tooltip: L10n.t("收藏表情", "Favorites"))
        super.init(frame: CGRect(origin: .zero, size: Self.panelSize))
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.5
        shadow = NSShadow()
        shadow?.shadowOffset = CGSize(width: 0, height: -4)
        shadow?.shadowBlurRadius = 16
        shadow?.shadowColor = NSColor.black.withAlphaComponent(0.22)

        scrollView.frame = CGRect(x: 0, y: Self.tabBarHeight,
                                  width: Self.panelSize.width,
                                  height: Self.panelSize.height - Self.tabBarHeight)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = docView
        addSubview(scrollView)

        divider.frame = CGRect(x: 0, y: Self.tabBarHeight - 0.5, width: Self.panelSize.width, height: 0.5)
        divider.wantsLayer = true
        addSubview(divider)

        allTabButton.frame = CGRect(x: 10, y: 5, width: 32, height: 28)
        allTabButton.onClick = { [weak self] in self?.switchTab(0) }
        addSubview(allTabButton)

        favTabButton.frame = CGRect(x: 46, y: 5, width: 32, height: 28)
        favTabButton.onClick = { [weak self] in self?.switchTab(1) }
        addSubview(favTabButton)

        hintLabel.stringValue = L10n.t("右键收藏", "Right-click to star")
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.sizeToFit()
        hintLabel.frame = CGRect(x: Self.panelSize.width - hintLabel.frame.width - 12,
                                 y: (Self.tabBarHeight - hintLabel.frame.height) / 2,
                                 width: hintLabel.frame.width, height: hintLabel.frame.height)
        addSubview(hintLabel)

        updateAppearanceColors()
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}

    private func updateAppearanceColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = (isDark ? NSColor(white: 0.16, alpha: 0.97) : NSColor(white: 1.0, alpha: 0.98)).cgColor
        layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.08)).cgColor
        divider.layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.08)).cgColor
        hintLabel.textColor = isDark ? NSColor(white: 0.58, alpha: 1) : NSColor(white: 0.55, alpha: 1)
    }

    private func switchTab(_ tab: Int) {
        selectedTab = tab
        reload()
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func reload() {
        allTabButton.isSelected = selectedTab == 0
        favTabButton.isSelected = selectedTab == 1
        docView.subviews.forEach { $0.removeFromSuperview() }

        let favorites = Set(SnapEmojiCatalog.favorites())
        let padX: CGFloat = 16
        var y: CGFloat = 12
        let width = Self.panelSize.width

        func addHeader(_ text: String) {
            let label = NSTextField(labelWithString: text)
            label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            label.textColor = isDark ? NSColor(white: 0.65, alpha: 1) : NSColor(white: 0.50, alpha: 1)
            label.frame = CGRect(x: padX, y: y, width: width - padX * 2, height: 18)
            docView.addSubview(label)
            y += 24
        }

        func addGrid(_ list: [String]) {
            let s = Self.cellSize
            for (i, emoji) in list.enumerated() {
                let col = i % Self.columns
                let row = i / Self.columns
                let cell = SnapEmojiCell(emoji: emoji, isFavorite: favorites.contains(emoji),
                                         onClick: { [weak self] in self?.onSelect(emoji) },
                                         onToggleFavorite: { [weak self] in
                                             SnapEmojiCatalog.toggleFavorite(emoji)
                                             self?.reload()
                                         })
                cell.frame = CGRect(x: padX + CGFloat(col) * s, y: y + CGFloat(row) * s, width: s, height: s)
                docView.addSubview(cell)
            }
            let rows = (list.count + Self.columns - 1) / Self.columns
            y += CGFloat(rows) * s + 10
        }

        if selectedTab == 0 {
            let recent = SnapEmojiCatalog.recent()
            if !recent.isEmpty {
                addHeader(L10n.t("最近使用", "Recent"))
                addGrid(Array(recent.prefix(SnapEmojiCatalog.maxRecent)))
            }
            addHeader(L10n.t("所有表情", "All Emoji"))
            addGrid(SnapEmojiCatalog.all)
        } else {
            let favList = SnapEmojiCatalog.favorites()
            addHeader(L10n.t("收藏表情", "Favorites"))
            if favList.isEmpty {
                let empty = NSTextField(labelWithString: L10n.t("右键任意表情可加入收藏", "Right-click any emoji to favorite"))
                empty.font = NSFont.systemFont(ofSize: 12)
                empty.alignment = .center
                let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                empty.textColor = isDark ? NSColor(white: 0.58, alpha: 1) : NSColor(white: 0.55, alpha: 1)
                empty.frame = CGRect(x: padX, y: y + 72, width: width - padX * 2, height: 22)
                docView.addSubview(empty)
                y += 160
            } else {
                addGrid(favList)
            }
        }

        let minH = scrollView.contentSize.height
        docView.frame = CGRect(x: 0, y: 0, width: width, height: max(y, minH))
    }
}

private final class SnapEmojiDocView: NSView {
    override var isFlipped: Bool { true }
}

private final class SnapEmojiCell: NSView {
    private let emoji: String
    private let isFavorite: Bool
    private let onClick: () -> Void
    private let onToggleFavorite: () -> Void
    private var hovering = false

    init(emoji: String, isFavorite: Bool, onClick: @escaping () -> Void, onToggleFavorite: @escaping () -> Void) {
        self.emoji = emoji
        self.isFavorite = isFavorite
        self.onClick = onClick
        self.onToggleFavorite = onToggleFavorite
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick() }
    override func rightMouseDown(with event: NSEvent) { onToggleFavorite() }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if hovering {
            (isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.06)).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 6, yRadius: 6).fill()
        }
        let font = NSFont(name: "AppleColorEmoji", size: 24) ?? NSFont.systemFont(ofSize: 24)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let size = (emoji as NSString).size(withAttributes: attrs)
        (emoji as NSString).draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                                 withAttributes: attrs)
        if isFavorite {
            let dot = CGRect(x: bounds.maxX - 8, y: bounds.maxY - 8, width: 4, height: 4)
            SnapStyle.wechatGreen.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }
}

private final class SnapEmojiTabButton: NSView {
    private let symbol: String
    private var hovering = false
    var onClick: (() -> Void)?
    var isSelected = false { didSet { needsDisplay = true } }

    init(symbol: String, tooltip: String) {
        self.symbol = symbol
        super.init(frame: .zero)
        toolTip = tooltip
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if isSelected || hovering {
            let bg = isSelected
                ? (isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.08))
                : (isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.04))
            bg.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        guard let img = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip) else { return }
        let color = isSelected ? SnapStyle.wechatGreen : (isDark ? NSColor(white: 0.72, alpha: 1) : NSColor(white: 0.42, alpha: 1))
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        let tinted = img.withSymbolConfiguration(config) ?? img
        let target = CGSize(width: 18, height: 18)
        let r = CGRect(x: bounds.midX - target.width / 2, y: bounds.midY - target.height / 2,
                       width: target.width, height: target.height)
        tinted.draw(in: r)
    }
}
