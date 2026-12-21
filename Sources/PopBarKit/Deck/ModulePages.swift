import Cocoa
import SwiftUI
import QuickLookThumbnailing
import PopBarCore
import PopBarPlatform
import PopBarDesign

// 各模块在 Deck 里的页面。原来的面板视图（监控、清理、打印、电视、启动项、维护、待办）
// 保留业务逻辑，外壳统一换成 DSPageShell，配色经 PanelTheme / SysTheme 映射到设计令牌。

// MARK: - 今日

struct TodayPage: View {
    @ObservedObject var store = TodoStore.shared
    @ObservedObject var pomo = Pomodoro.shared

    var body: some View {
        DSPageShell(L10n.t("今日", "Today"),
                    subtitle: L10n.t("待办与番茄钟；钉住后常驻桌面", "To-dos and Pomodoro timer; pin to keep on your desktop"),
                    scrolls: false) {
            DSButton(L10n.t("钉在桌面", "Pin to Desktop"), icon: "pin") { TodayPinWindow.shared.pin() }
        } content: {
            TodoView(store: store, pomo: pomo)
                .frame(maxWidth: 620, maxHeight: .infinity, alignment: .top)
        }
    }
}

/// 今日页的钉住模式：从 Deck 弹出的独立小窗（复用今日页的视图），常驻、点别处不收起、记住位置
@MainActor
final class TodayPinWindow: NSObject, NSWindowDelegate {
    static let shared = TodayPinWindow()
    private var panel: KeyablePanel?
    private let frameKey = "PopBarTodayPinFrame"

    var isVisible: Bool { panel?.isVisible ?? false }
    var frame: CGRect { panel?.frame ?? .zero }

    func toggle() { isVisible ? unpin() : pin() }

    func pin() {
        setPinned(true)
        show(activate: true)
    }

    func unpin() {
        setPinned(false)
        close()
    }

    /// 启动时恢复：只露出来，不抢焦点
    func restorePinned() {
        guard ConfigStore.shared.config.todo.pinned, !isVisible else { return }
        show(activate: false)
    }

    func close() { panel?.orderOut(nil) }

    private func setPinned(_ on: Bool) {
        var c = ConfigStore.shared.config
        guard c.todo.pinned != on else { return }
        c.todo.pinned = on
        try? ConfigStore.shared.save(c)
    }

    private func show(activate: Bool) {
        let p = panel ?? make()
        panel = p
        if activate {
            NSApp.activateForUI()
            p.makeKeyAndOrderFront(nil)
        } else {
            p.orderFrontRegardless()
        }
    }

    private func make() -> KeyablePanel {
        let size = NSSize(width: 360, height: 560)
        let p = KeyablePanel(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.delegate = self
        let root = TodayPinView { [weak self] in self?.unpin() }
        let host = FirstMouseHostingView(rootView: root)
        host.wantsLayer = true
        host.layer?.cornerRadius = Theme.Radius.panel
        host.layer?.masksToBounds = true
        p.contentView = host
        if let saved = UserDefaults.standard.string(forKey: frameKey) {
            let r = NSRectFromString(saved)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(r) }) { p.setFrame(r, display: false) }
        } else if let vf = ScreenPlacement.screen(containing: NSEvent.mouseLocation)?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: vf.maxX - size.width - 24, y: vf.maxY - size.height - 24))
        }
        return p
    }

    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidResize(_ notification: Notification) { saveFrame() }
    private func saveFrame() {
        guard let f = panel?.frame else { return }
        UserDefaults.standard.set(NSStringFromRect(f), forKey: frameKey)
    }
}

struct TodayPinView: View {
    let onUnpin: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Icon("list-checks", size: 14, color: DS.accent)
                Text(L10n.t("今日", "Today")).font(DS.font(13, .semibold)).foregroundStyle(DS.text)
                Spacer()
                DSIconButton("pin-off", help: L10n.t("取消钉住", "Unpin"), size: 24, action: onUnpin)
            }
            TodoView(store: TodoStore.shared, pomo: Pomodoro.shared)
        }
        .padding(14)
        .background(DS.surface)
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel).strokeBorder(DS.border, lineWidth: 1))
        .tint(DS.accent)
    }
}

// MARK: - 剪贴板

struct ClipboardRecordingToggle: View {
    @Binding var isOn: Bool
    @State private var confirming = false

    var body: some View {
        DSToggle(isOn: Binding(get: { isOn }, set: { enabled in
            if enabled { isOn = true } else { confirming = true }
        }))
        .accessibilityLabel(L10n.t("记录剪贴板", "Record Clipboard"))
        .accessibilityValue(isOn ? L10n.t("开", "On") : L10n.t("关", "Off"))
        .alert(L10n.t("关闭并删除所有剪贴板记录？", "Turn off and delete clipboard history?"), isPresented: $confirming) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(L10n.t("关闭并删除", "Turn Off and Delete"), role: .destructive) { isOn = false }
        } message: {
            Text(L10n.t("包括置顶记录和保存到本机的历史，删除后无法恢复。",
                        "This also removes pinned items and saved history from this Mac. This cannot be undone."))
        }
    }
}

enum ClipboardScope: CaseIterable {
    case all, pinned, text, link, image, files

    var title: String {
        switch self {
        case .all: L10n.t("全部", "All")
        case .pinned: L10n.t("置顶", "Pinned")
        case .text: L10n.t("文字", "Text")
        case .link: L10n.t("链接", "Links")
        case .image: L10n.t("图片", "Images")
        case .files: L10n.t("文件", "Files")
        }
    }

    func matches(_ item: ClipboardHistory.Item, query: String) -> Bool {
        switch (self, item.payload) {
        case (.all, _), (.image, .image), (.files, .files): break
        case (.pinned, _) where item.pinned: break
        case (.text, .text(let s)) where !ClipboardItemText.isURL(s): break
        case (.link, .text(let s)) where ClipboardItemText.isURL(s): break
        default: return false
        }
        if query.isEmpty || ClipboardItemText.title(item).localizedCaseInsensitiveContains(query) { return true }
        if case .files(let urls) = item.payload {
            return urls.contains { $0.lastPathComponent.localizedCaseInsensitiveContains(query) }
        }
        return false
    }
}

struct ClipboardPage: View {
    @State private var config = ConfigStore.shared.config.clipboardHistory
    @State private var items: [ClipboardHistory.Item] = ClipboardHistory.shared.items
    @State private var query = ""
    @State private var scope = ClipboardScope.all
    @State private var confirmClear = false
    private let changed = NotificationCenter.default.publisher(for: .init("PopBarClipboardHistoryChanged"))
    private let configChanged = NotificationCenter.default.publisher(for: ConfigStore.didChange)

    private var filtered: [ClipboardHistory.Item] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { scope.matches($0, query: term) }
    }

    private var recording: Binding<Bool> {
        Binding(get: { config.enabled }, set: { v in
            var c = ConfigStore.shared.config
            c.clipboardHistory.enabled = v
            try? ConfigStore.shared.save(c)
        })
    }

    var body: some View {
        let results = filtered
        DSPageShell(L10n.t("剪贴板", "Clipboard"),
                    subtitle: L10n.t("最近 \(config.limit) 条；⌥⌘V 打开速选面板", "Last \(config.limit) items; ⌥⌘V opens the picker")) {
            if config.enabled && items.contains(where: { !$0.pinned }) {
                DSButton(L10n.t("清空", "Clear"), icon: "trash-2", kind: .ghost) { confirmClear = true }
            }
            // 记录开关收进页头：列表才是这一页的主角
            HStack(spacing: 8) {
                Text(config.enabled ? L10n.t("记录中", "Recording") : L10n.t("已关闭", "Off"))
                    .font(DS.font(12.5, .medium)).foregroundStyle(config.enabled ? DS.text2 : DS.muted)
                ClipboardRecordingToggle(isOn: recording)
            }
            .padding(.leading, 12).padding(.trailing, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous).fill(DS.surface))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous).strokeBorder(DS.borderStrong, lineWidth: 1))
            .help(L10n.t("密码管理器复制的内容和临时写入会自动跳过", "Items from password managers and temporary clipboard entries are skipped automatically"))
        } pinned: {
            if config.enabled && !items.isEmpty {
                DSSearchField(L10n.t("搜索内容或文件名", "Search contents or filenames"), text: $query)
                    .help(L10n.t("搜索 (⌘F)", "Find (⌘F)"))
                HStack {
                    DSSegmented(selection: $scope, options: ClipboardScope.allCases.map { ($0, $0.title) })
                        .fixedSize()
                    Spacer(minLength: 2)
                    Text("\(results.count) / \(items.count)")
                        .font(DS.small.monospacedDigit()).foregroundStyle(DS.muted)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
        } content: {
            if !config.enabled {
                DSEmptyState(icon: "clipboard", title: L10n.t("剪贴板记录已关闭", "Clipboard history is off"),
                             message: L10n.t("开启后，复制过的文字、图片和文件会出现在这里。密码管理器复制的内容和临时写入会自动跳过。",
                                             "When on, copied text, images, and files show up here. Items from password managers and temporary clipboard entries are skipped automatically."),
                             actionTitle: L10n.t("开始记录", "Start Recording")) { recording.wrappedValue = true }
                    .dsCardBackground()
            } else if items.isEmpty {
                DSEmptyState(icon: "clipboard", title: L10n.t("还没有记录", "Nothing yet"),
                             message: L10n.t("复制一段文字试试。", "Copy something to get started."))
                    .dsCardBackground()
            } else {
                if results.isEmpty {
                    DSEmptyState(icon: "search", title: L10n.t("没有匹配的记录", "No matches"),
                                 message: L10n.t("换个关键词或查看全部类型。", "Try another keyword or view all types."),
                                 actionTitle: L10n.t("显示全部", "Show All")) {
                        scope = .all
                        query = ""
                    }
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { i, item in
                            if i > 0 { DSDivider(inset: 14) }
                            ClipboardRow(item: item)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    .dsCardBackground()
                    Text(L10n.t("点击一行即可复制；密码管理器复制的内容和临时写入会自动跳过。",
                                "Click a row to copy. Items from password managers and temporary clipboard entries are skipped automatically."))
                        .font(DS.font(11.5)).foregroundStyle(DS.faint).padding(.horizontal, 4)
                }
            }
        }
        .alert(L10n.t("清空所有未置顶记录？", "Clear all unpinned items?"), isPresented: $confirmClear) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(L10n.t("清空", "Clear"), role: .destructive) {
                ClipboardHistory.shared.clear()
                scope = .all
                query = ""
            }
        } message: {
            Text(L10n.t("包括当前筛选之外的记录。置顶记录会保留。", "This includes items outside your current filter. Pinned items will be kept."))
        }
        .onReceive(changed) { _ in items = ClipboardHistory.shared.items }
        .onReceive(configChanged) { _ in
            config = ConfigStore.shared.config.clipboardHistory
            if !config.enabled {
                query = ""
                scope = .all
            }
            items = ClipboardHistory.shared.items
        }
    }
}

enum ClipboardItemText {
    static func title(_ item: ClipboardHistory.Item) -> String {
        switch item.payload {
        case .text(let s): return s.replacingOccurrences(of: "\n", with: " ")
        case .image(_, let size, _, _): return L10n.t("图片 \(Int(size.width))×\(Int(size.height))", "Image \(Int(size.width))×\(Int(size.height))")
        case .files(let urls):
            return urls.count == 1 ? urls[0].lastPathComponent : L10n.t("\(urls.count) 个文件", "\(urls.count) files")
        }
    }

    static func icon(_ item: ClipboardHistory.Item) -> String {
        switch item.payload {
        case .text(let s): return isURL(s) ? "link" : "type"
        case .image: return "image"
        case .files: return "file"
        }
    }

    /// 图标块的颜色：链接、文字、图片、文件各一种
    static func tint(_ item: ClipboardHistory.Item) -> Color {
        guard IconPalette.enabled else { return DS.muted }
        switch item.payload {
        case .text(let s): return Color(nsColor: isURL(s) ? IconPalette.sky : IconPalette.blue)
        case .image: return Color(nsColor: IconPalette.pink)
        case .files: return Color(nsColor: IconPalette.amber)
        }
    }

    static func isURL(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.contains(" ") && (t.hasPrefix("http://") || t.hasPrefix("https://"))
    }

    /// 文本正好是一个十六进制色值（#RGB / #RRGGBB / #RRGGBBAA）时，行首直接画出这个颜色
    static func swatch(_ item: ClipboardHistory.Item) -> Color? {
        guard case .text(let s) = item.payload else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("#") else { return nil }
        var hex = String(t.dropFirst())
        guard [3, 6, 8].contains(hex.count), hex.allSatisfy(\.isHexDigit) else { return nil }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard let v = UInt64(hex, radix: 16) else { return nil }
        let rgb = hex.count == 8 ? v >> 8 : v
        let alpha = hex.count == 8 ? Double(v & 0xFF) / 255 : 1
        return Color(.sRGB, red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255,
                     blue: Double(rgb & 0xFF) / 255, opacity: alpha)
    }

    static func time(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: L10n.isEnglish ? "en_US" : "zh_CN")
        f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }
}

struct ClipboardRow: View {
    let item: ClipboardHistory.Item
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        HStack(spacing: 12) {
            leading
            VStack(alignment: .leading, spacing: 2) {
                Text(ClipboardItemText.title(item)).font(DS.body).foregroundStyle(DS.text).lineLimit(1)
                Text(ClipboardItemText.time(item.time)).font(DS.small).foregroundStyle(DS.faint)
            }
            Spacer(minLength: 8)
            if copied {
                DSChip(L10n.t("已复制", "Copied"), tone: .success, icon: "check").transition(.opacity.combined(with: .scale(scale: 0.9)))
            } else if hovering {
                HStack(spacing: 2) {
                    DSIconButton("copy", help: L10n.t("复制", "Copy"), size: 26) { copy() }
                    DSIconButton(item.pinned ? "pin-off" : "pin", tint: item.pinned ? DS.accent : nil,
                                 help: item.pinned ? L10n.t("取消置顶", "Unpin") : L10n.t("置顶", "Pin"), size: 26) {
                        ClipboardHistory.shared.togglePin(item)
                    }
                    DSIconButton("trash-2", help: L10n.t("删除", "Delete"), size: 26) { ClipboardHistory.shared.remove(item) }
                }
                .transition(.opacity)
            } else if item.pinned {
                Icon("pin", size: 13, color: DS.accent).frame(width: 26, height: 26)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 54)
        .contentShape(Rectangle())
        .background(hovering ? DS.hover : .clear)
        .animation(.easeOut(duration: 0.1), value: hovering)
        .animation(.easeOut(duration: 0.15), value: copied)
        .onHover { hovering = $0 }
        .onTapGesture { copy() }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { copy() }
        .contextMenu {
            Button(L10n.t("复制", "Copy")) { copy() }
            Button(item.pinned ? L10n.t("取消置顶", "Unpin") : L10n.t("置顶", "Pin")) {
                ClipboardHistory.shared.togglePin(item)
            }
            Divider()
            Button(L10n.t("删除", "Delete"), role: .destructive) { ClipboardHistory.shared.remove(item) }
        }
    }

    @ViewBuilder private var leading: some View {
        if let thumb = item.thumbnail {
            Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill)
                .frame(width: 30, height: 30).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.border, lineWidth: 1))
        } else if let swatch = ClipboardItemText.swatch(item) {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(swatch)
                .frame(width: 30, height: 30)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.black.opacity(0.1), lineWidth: 1))
        } else {
            DSIconTile(ClipboardItemText.icon(item), color: ClipboardItemText.tint(item), size: 30)
        }
    }

    /// 写回剪贴板，并在行尾亮 1.2 秒「已复制」
    private func copy() {
        ClipboardHistory.shared.writeBack(item)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}

// MARK: - 截屏

struct SnapPage: View {
    @State private var entries: [SnapHistory.Entry] = []
    @State private var historyOn = ConfigStore.shared.config.snap.history.enabled
    @State private var confirmClear = false
    @State private var isCleaning = false
    private let snapChanged = NotificationCenter.default.publisher(for: SnapHistory.didChange)
    private let cols = [GridItem(.adaptive(minimum: 190), spacing: 14)]

    var body: some View {
        DSPageShell(L10n.t("截屏", "Screenshot"),
                    subtitle: L10n.t("快捷键 \(KeyCombo.display(ConfigStore.shared.config.hotkeys.snap))；框选后可标注、贴图、长截屏",
                                     "Shortcut \(KeyCombo.display(ConfigStore.shared.config.hotkeys.snap)); annotate, pin, or take a scrolling capture after selecting")) {
            if historyOn && !entries.isEmpty {
                DSButton(L10n.t("一键清理", "Clear All"), icon: "trash-2", kind: .ghost) {
                    confirmClear = true
                }
                .disabled(isCleaning)
            }
            DSButton(L10n.t("刷新", "Refresh"), icon: "refresh-cw", kind: .ghost) { reload() }
            DSButton(L10n.t("设置", "Settings"), icon: "settings", kind: .ghost) { AppRouter.openSettings(.media) }
            DSButton(L10n.t("截屏", "Capture"), icon: "scan", kind: .primary) {
                DeckController.shared.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { AppRouter.snap() }
            }
        } content: {
            if !historyOn {
                DSEmptyState(icon: "image", title: L10n.t("截图历史未开启", "Screenshot history is off"),
                             message: L10n.t("开启后最近的截图会保存在本机，在这里浏览、复制或重新贴图。",
                                             "When on, recent captures are kept locally so you can browse, copy or pin them again."),
                             actionTitle: L10n.t("开启截图历史", "Turn On History")) {
                    var c = ConfigStore.shared.config
                    c.snap.history.enabled = true
                    try? ConfigStore.shared.save(c)
                    historyOn = true
                }
                .dsCardBackground()
            } else if entries.isEmpty {
                DSEmptyState(icon: "image", title: L10n.t("还没有截图", "No screenshots yet"),
                             message: L10n.t("按 \(KeyCombo.display(ConfigStore.shared.config.hotkeys.snap)) 截一张试试。",
                                             "Press \(KeyCombo.display(ConfigStore.shared.config.hotkeys.snap)) to take a screenshot."))
                    .dsCardBackground()
            } else {
                LazyVGrid(columns: cols, spacing: 14) {
                    ForEach(entries, id: \.url) { e in
                        SnapTile(entry: e, onPreview: {
                            MediaPreviewWindow.shared.showScreenshot(e, in: entries)
                        }, onChange: {
                            reload()
                        })
                    }
                }
            }
        }
        .alert(L10n.t("一键清理所有截图？", "Clear all screenshots?"), isPresented: $confirmClear) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(L10n.t("移入废纸篓", "Move to Trash"), role: .destructive) { cleanAll() }
        } message: {
            Text(L10n.t("将把当前 \(entries.count) 张历史截图移入废纸篓，需要时可在废纸篓中恢复。",
                        entries.count == 1
                            ? "Moves 1 screenshot to the Trash. You can restore it from the Trash if needed."
                            : "Moves \(entries.count) screenshots to the Trash. You can restore them from the Trash if needed."))
        }
        .onAppear(perform: reload)
        .onReceive(snapChanged) { _ in reload() }
    }

    private func cleanAll() {
        MediaPreviewWindow.shared.closeIfShowingScreenshots()
        isCleaning = true
        SnapHistory.trashAll { result in
            isCleaning = false
            reload()
            if result.failedCount > 0 {
                NSSound.beep()
                let detail = result.firstError?.localizedDescription ?? ""
                FloatingBarController.shared.showResult(
                    L10n.t("已移入废纸篓 \(result.trashedCount) 张，\(result.failedCount) 张失败：",
                           "Moved \(result.trashedCount) to Trash, \(result.failedCount) failed: ") + detail
                )
            }
        }
    }

    static func load(_ e: SnapHistory.Entry) -> CGImage? {
        NSImage(contentsOf: e.url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// 贴到鼠标所在屏幕中央，最大占屏幕 80%
    static func pin(_ img: CGImage, entry e: SnapHistory.Entry) {
        guard let screen = ScreenPlacement.screen(containing: NSEvent.mouseLocation) else { return }
        var size = CGSize(width: CGFloat(img.width) / e.scale, height: CGFloat(img.height) / e.scale)
        let fit = min(screen.frame.width * 0.8 / size.width, screen.frame.height * 0.8 / size.height, 1)
        size = CGSize(width: size.width * fit, height: size.height * fit)
        let f = screen.frame
        SnapPinWindow.show(image: img, scale: e.scale, frame: CGRect(
            x: f.midX - size.width / 2, y: f.midY - size.height / 2, width: size.width, height: size.height))
    }

    private func reload() {
        historyOn = ConfigStore.shared.config.snap.history.enabled
        SnapHistory.entriesAsync { list in
            entries = list
        }
    }
}

struct SnapTile: View {
    let entry: SnapHistory.Entry
    let onPreview: () -> Void
    let onChange: () -> Void
    @State private var hovering = false
    @State private var thumb: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                DS.surface2
                if let thumb {
                    Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit).padding(8)
                        .shadow(color: DS.shadow.opacity(0.5), radius: 3, y: 1)
                        .transition(.opacity)
                }
                if hovering {
                    HStack(spacing: 2) {
                        DSIconButton("copy", tint: DS.text, help: L10n.t("复制", "Copy"), size: 26) {
                            if let img = SnapPage.load(entry) { SnapOutput.copy(img, scale: entry.scale) }
                        }
                        DSIconButton("pin", tint: DS.text, help: L10n.t("贴图", "Pin to Screen"), size: 26) {
                            if let img = SnapPage.load(entry) { SnapPage.pin(img, entry: entry) }
                        }
                        DSIconButton("folder-open", tint: DS.text, help: L10n.t("在访达中显示", "Show in Finder"), size: 26) {
                            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                        }
                        DSIconButton("trash-2", tint: DS.danger, help: L10n.t("移入废纸篓", "Move to Trash"), size: 26) {
                            trashTile()
                        }
                    }
                    .padding(3)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(DS.surface)
                        .shadow(color: DS.shadow, radius: 6, y: 2))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DS.border, lineWidth: 1))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(8)
                    .transition(.opacity.combined(with: .offset(y: 4)))
                }
            }
            .frame(height: 124)
            Rectangle().fill(DS.border).frame(height: 1)
            HStack(spacing: 6) {
                Text(SnapTile.dateText(entry.date))
                    .font(DS.small).foregroundStyle(DS.text2).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(Int(entry.pixelSize.width))×\(Int(entry.pixelSize.height))")
                    .font(DS.small).monospacedDigit().foregroundStyle(DS.faint).lineLimit(1).layoutPriority(1)
            }
            .padding(.horizontal, 10).frame(height: 32)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .dsCardBackground()
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        // 单击弹窗预览
        .onTapGesture { onPreview() }
        .contextMenu {
            Button(L10n.t("预览", "Preview")) { onPreview() }
            Button(L10n.t("用默认应用打开", "Open with Default App")) {
                NSWorkspace.shared.open(entry.url)
            }
            Divider()
            Button(L10n.t("复制", "Copy")) {
                if let img = SnapPage.load(entry) { SnapOutput.copy(img, scale: entry.scale) }
            }
            Button(L10n.t("贴图", "Pin to Screen")) {
                if let img = SnapPage.load(entry) { SnapPage.pin(img, entry: entry) }
            }
            Button(L10n.t("在访达中显示", "Show in Finder")) {
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            }
            Divider()
            Button(L10n.t("移入废纸篓", "Move to Trash"), role: .destructive) {
                trashTile()
            }
        }
        .help(L10n.t("点击预览", "Click to preview"))
        .task(id: entry.url) {
            let url = entry.url
            let cg = await Task.detached(priority: .userInitiated) { SnapTile.downsample(url, maxPixel: 520) }.value
            if let cg { withAnimation(.easeOut(duration: 0.15)) { thumb = NSImage(cgImage: cg, size: .zero) } }
        }
    }

    private func trashTile() {
        do {
            if FileManager.default.fileExists(atPath: entry.url.path) {
                try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
            }
            MediaPreviewWindow.shared.handleItemRemoved(path: entry.url.path)
            onChange()
        } catch {
            NSSound.beep()
            FloatingBarController.shared.showResult(L10n.t("移入废纸篓失败：", "Failed to move to Trash: ") + error.localizedDescription)
        }
    }

    /// 今年的截图不带年份，窄卡片里也放得下
    static func dateText(_ d: Date) -> String {
        let sameYear = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year)
        let style: Date.FormatStyle = sameYear ? .dateTime.month().day().hour().minute()
                                               : .dateTime.year().month().day().hour().minute()
        return d.formatted(style.locale(Locale(identifier: L10n.isEnglish ? "en_US" : "zh_CN")))
    }

    /// 只解码缩略图大小（原图常是整屏 Retina 截图，每次重绘都全尺寸解码会卡）
    nonisolated static func downsample(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

// MARK: - 录屏

struct RecordPage: View {
    @State private var entries: [RecordEntry] = RecordHistory.shared.entries
    @State private var sessionState: RecordState = RecordSession.shared.state
    @State private var confirmClear = false
    @State private var isCleaning = false
    private let changed = NotificationCenter.default.publisher(for: RecordHistory.didChange)
    private let stateChanged = NotificationCenter.default.publisher(for: RecordSession.stateChanged)

    private var recordButtonTitle: String {
        switch sessionState {
        case .recording: return L10n.t("停止录制", "Stop")
        case .paused: return L10n.t("停止录制（已暂停）", "Stop (Paused)")
        case .countingDown: return L10n.t("取消倒计时", "Cancel Countdown")
        case .starting, .finishing: return L10n.t("正在保存…", "Saving…")
        case .idle: return L10n.t("开始录屏", "Record")
        }
    }

    private var onlineEntries: [RecordEntry] { entries.filter { !$0.isOffline } }
    private var onlineTotalBytes: Int64 { onlineEntries.reduce(0) { $0 + $1.bytes } }

    var body: some View {
        DSPageShell(L10n.t("录屏", "Recording"),
                    subtitle: L10n.t("快捷键 \(KeyCombo.display(ConfigStore.shared.config.hotkeys.record))；录制中再按一次停止",
                                     "Shortcut \(KeyCombo.display(ConfigStore.shared.config.hotkeys.record)); press again to stop")) {
            if !entries.isEmpty {
                DSButton(L10n.t("一键清理", "Clear All"), icon: "trash-2", kind: .ghost) {
                    confirmClear = true
                }
                .disabled(isCleaning)
            }
            DSButton(L10n.t("刷新", "Refresh"), icon: "refresh-cw", kind: .ghost) { reload() }
            DSButton(L10n.t("设置", "Settings"), icon: "settings", kind: .ghost) { AppRouter.openSettings(.media) }
            DSButton(recordButtonTitle,
                     icon: "circle-dot", kind: .primary) {
                if sessionState == .idle {
                    DeckController.shared.close()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { AppRouter.recordToggle() }
                } else {
                    AppRouter.recordToggle()
                }
            }
            .disabled(sessionState == .starting || sessionState == .finishing)
        } content: {
            if entries.isEmpty {
                DSEmptyState(icon: "video", title: L10n.t("还没有录制", "No recordings yet"),
                             message: L10n.t("最近 \(RecordHistory.limit) 次录制会列在这里。", "Your last \(RecordHistory.limit) recordings show up here."))
                    .dsCardBackground()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.path) { i, e in
                        if i > 0 { DSDivider(inset: 14) }
                        RecordRow(entry: e) {
                            MediaPreviewWindow.shared.showRecording(e, in: entries)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .dsCardBackground()
            }
        }
        .alert(L10n.t("一键清理录屏记录？", "Clear all recordings?"), isPresented: $confirmClear) {
            if !onlineEntries.isEmpty {
                Button(L10n.t("移入废纸篓并清空", "Move to Trash & Clear"), role: .destructive) {
                    cleanAll(trashFiles: true)
                }
                Button(L10n.t("仅清空列表", "Clear List Only")) {
                    cleanAll(trashFiles: false)
                }
            } else {
                Button(L10n.t("清空列表", "Clear List"), role: .destructive) {
                    cleanAll(trashFiles: true)
                }
            }
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            if !onlineEntries.isEmpty {
                let sizeText = ByteCountFormatter.string(fromByteCount: onlineTotalBytes, countStyle: .file)
                Text(L10n.t("共 \(entries.count) 条记录（含 \(onlineEntries.count) 个磁盘文件，约 \(sizeText)）。可将其连同旁挂数据移入废纸篓（支持恢复），或仅清空列表保留视频文件。",
                            "\(L10n.plural(entries.count, "recording")) (\(L10n.plural(onlineEntries.count, "file")) on disk, about \(sizeText)). Move the files and related data to the Trash (recoverable), or clear the list while keeping the video files."))
            } else {
                Text(L10n.t("共 \(entries.count) 条离线记录，清空后将移除列表记录及对应旁挂缓存。",
                            "\(L10n.plural(entries.count, "offline recording")). Clearing removes the list entries and their cached data."))
            }
        }
        .onAppear(perform: reload)
        .onReceive(changed) { _ in entries = RecordHistory.shared.entries }
        .onReceive(stateChanged) { _ in sessionState = RecordSession.shared.state }
    }

    private func cleanAll(trashFiles: Bool) {
        MediaPreviewWindow.shared.closeIfShowingRecordings()
        guard trashFiles else {
            RecordHistory.shared.clear()
            return
        }
        isCleaning = true
        Task { @MainActor in
            let result = await RecordHistory.shared.trashAllAsync()
            isCleaning = false
            if result.failedCount > 0 || result.skippedProtectedCount > 0 {
                var parts: [String] = []
                parts.append(L10n.t("已清理 \(result.removedCount) 条", "Cleared \(result.removedCount)"))
                if result.skippedProtectedCount > 0 {
                    parts.append(L10n.t("跳过 \(result.skippedProtectedCount) 条录制中会话", "skipped \(L10n.plural(result.skippedProtectedCount, "active recording"))"))
                }
                if result.failedCount > 0 {
                    parts.append(L10n.t("\(result.failedCount) 条失败", "\(result.failedCount) failed"))
                }
                let sep = L10n.isEnglish ? ", " : "，"
                var msg = parts.joined(separator: sep)
                if let err = result.firstError {
                    msg += L10n.t("：", ": ") + err.localizedDescription
                }
                if result.failedCount > 0 { NSSound.beep() }
                FloatingBarController.shared.showResult(msg)
            }
        }
    }

    /// 刷新时不删除离线或未完成会话的旁挂数据
    private func reload() {
        sessionState = RecordSession.shared.state
        RecordHistory.shared.prune()
        entries = RecordHistory.shared.entries
    }
}

struct RecordRow: View {
    let entry: RecordEntry
    let onPreview: () -> Void
    @State private var thumb: NSImage?
    @State private var hovering = false

    private var sourceName: String {
        entry.source.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
    }
    /// 原始录屏:视频本身;导出成品:仍在磁盘上的原始文件;录制时直接出的 GIF 没有源
    private var exportSource: URL? {
        if entry.isExported { return entry.sourceURL }
        return entry.isGIF ? nil : entry.url
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(DS.surface2)
                if let thumb { Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill) }
                else { Icon(entry.isGIF ? "image" : "film", size: 15) }
            }
            .frame(width: 64, height: 40).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(DS.border, lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.url.lastPathComponent).font(DS.body).foregroundStyle(DS.text).lineLimit(1)
                    if entry.isExported {
                        DSChip(L10n.t("已导出", "Exported"), tone: .accent)
                            .help(L10n.t("由 \(sourceName) 导出", "Exported from \(sourceName)"))
                    }
                    if entry.isOffline {
                        DSChip(L10n.t("离线", "Offline"), tone: .warning)
                    }
                }
                Text("\(RecordUtil.durationText(entry.duration)) · \(ByteCountFormatter.string(fromByteCount: entry.bytes, countStyle: .file)) · "
                     + L10n.formatDate(Date(timeIntervalSince1970: entry.createdAt)))
                    .font(DS.small).foregroundStyle(DS.faint)
            }
            Spacer()
            if hovering {
                if entry.isOffline {
                    DSButton(L10n.t("重新关联…", "Relink…"), kind: .ghost) { relinkFile() }
                    DSIconButton("x", tint: DS.muted, help: L10n.t("移除记录", "Remove Entry"), size: 26) {
                        RecordHistory.shared.remove(path: entry.path)
                    }
                } else {
                    DSIconButton("play", help: L10n.t("预览播放", "Preview"), size: 26) { onPreview() }
                    // 导出永远从原始录屏出发:导出成品点这里会打开它的原始文件;原始文件已删就不给入口
                    if let src = exportSource {
                        DSIconButton("wand-sparkles",
                                     help: entry.isExported ? L10n.t("从原始录屏重新导出…", "Re-export from Original…")
                                                            : L10n.t("编辑并导出…", "Edit & Export…"),
                                     size: 26) { RecordExportController.shared.show(url: src) }
                    }
                    DSIconButton("folder-open", help: L10n.t("在访达中显示", "Show in Finder"), size: 26) {
                        NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                    }
                    DSIconButton("trash-2", tint: DS.danger, help: L10n.t("移入废纸篓", "Move to Trash"), size: 26) {
                        trashFile()
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 62)
        .contentShape(Rectangle())
        .background(hovering ? DS.hover : .clear)
        .animation(.easeOut(duration: 0.1), value: hovering)
        .onHover { hovering = $0 }
        .onTapGesture { if !entry.isOffline { onPreview() } }
        .help(entry.isOffline ? L10n.t("文件已离线", "File is offline") : L10n.t("点击预览", "Click to preview"))
        .contextMenu {
            if entry.isOffline {
                Button(L10n.t("重新关联文件…", "Relink File…")) { relinkFile() }
                Button(L10n.t("移除记录", "Remove Entry")) { RecordHistory.shared.remove(path: entry.path) }
            } else {
                Button(L10n.t("预览", "Preview")) { onPreview() }
                Button(L10n.t("用默认应用打开", "Open with Default App")) { NSWorkspace.shared.open(entry.url) }
                Divider()
                if let src = exportSource {
                    Button(entry.isExported ? L10n.t("从原始录屏重新导出…", "Re-export from Original…")
                                            : L10n.t("编辑并导出…", "Edit & Export…")) {
                        RecordExportController.shared.show(url: src)
                    }
                }
                Button(L10n.t("在访达中显示", "Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                }
                Divider()
                Button(L10n.t("移入废纸篓", "Move to Trash"), role: .destructive) { trashFile() }
            }
        }
        .task(id: entry.path) {
            guard !entry.isOffline else { thumb = nil; return }
            let req = QLThumbnailGenerator.Request(fileAt: entry.url, size: CGSize(width: 112, height: 68),
                                                   scale: 2, representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) {
                thumb = rep.nsImage
            }
        }
    }

    private func trashFile() {
        MediaPreviewWindow.shared.handleItemRemoved(path: entry.path)
        do {
            try RecordHistory.shared.trashEntry(path: entry.path)
        } catch {
            NSSound.beep()
            FloatingBarController.shared.showResult(L10n.t("移入废纸篓失败：", "Failed to move to Trash: ") + error.localizedDescription)
        }
    }

    private func relinkFile() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowsMultipleSelection = false
        NSApp.activateForUI()
        if p.runModal() == .OK, let u = p.url {
            _ = RecordHistory.shared.relink(path: entry.path, to: u)
        }
    }
}

// MARK: - 系统

struct MonitorPage: View {
    @ObservedObject var model: SystemMonitorModel
    var body: some View {
        DSPageShell(L10n.t("监控", "Monitor"), subtitle: L10n.t("CPU、内存、进程；只在这一页打开时采样", "CPU, memory, and processes; sampled only while this page is open"),
                    scrolls: false) {
            SystemMonitorView(vm: model, onClose: { model.closeDetail() })
        }
    }
}

struct StartupPage: View {
    @ObservedObject var model: StartupViewModel
    var body: some View {
        DSPageShell(L10n.t("启动项", "Startup"), subtitle: L10n.t("登录项与后台服务（按应用归属与系统设置对齐）；登录项与传统服务可直接开关，系统受保护项可一键直达系统设置。", "Login items and background services grouped like System Settings; toggle login items and launch services directly, or jump to System Settings for protected items."),
                    scrolls: false) {
            DSButton(L10n.t("添加登录项", "Add Login Item"), icon: "plus", kind: .secondary) {
                model.pickAndAddLoginItem()
            }
            DSButton(L10n.t("系统设置", "System Settings"), icon: "external-link", kind: .ghost) {
                model.openSystemLoginItemsSettings()
            }
            DSButton(L10n.t("刷新", "Refresh"), icon: "refresh-cw", kind: .ghost) {
                model.load(forceBTM: true)
            }
            .disabled(model.isLoading)
        } content: {
            StartupView(vm: model)
        }
    }
}

struct MaintenancePage: View {
    @ObservedObject var model: MaintenanceViewModel
    var body: some View {
        DSPageShell(L10n.t("维护", "Maintenance"), subtitle: L10n.t("只做有实际效果的维护；需要管理员权限的会弹出密码框", "Only tasks that actually help; admin tasks ask for your password"),
                    scrolls: false) {
            DSButton(L10n.t("刷新", "Refresh"), icon: "refresh-cw", kind: .ghost) {
                model.load()
            }
            .disabled(model.isRefreshing)
        } content: {
            MaintenanceView(vm: model)
        }
    }
}

// MARK: - 设备

struct PrintPage: View {
    var body: some View {
        DSPageShell(L10n.t("打印", "Print"), subtitle: L10n.t("打印机、作业、批量打印与统计", "Printers, jobs, batch printing, and stats"), scrolls: false) {
            PrintView(center: PrintCenter.shared)
        }
    }
}

struct TVPage: View {
    var body: some View {
        DSPageShell(L10n.t("电视", "TV"), subtitle: L10n.t("通过 ADB 遥控局域网里的安卓电视", "Control Android TVs on your local network over ADB"), scrolls: false) {
            TVView(model: TVModel.shared)
        }
    }
}

/// 面板不在前台时，第一次点击也直接生效（否则点一下只是把窗口激活，要点两次）
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
