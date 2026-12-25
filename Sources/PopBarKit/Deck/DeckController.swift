import Cocoa
import SwiftUI
import PopBarCore
import PopBarPlatform
import PopBarDesign

/// Deck 的页面
enum DeckPage: Hashable {
    case welcome
    case module(String)
    case settings
}

/// 侧栏角标：只在数值真正变化时发布；revision 用于语言等配置变化时刷新侧栏文案
@MainActor
final class DeckBadges: ObservableObject {
    @Published private(set) var modules: [String: Int] = [:]
    @Published private(set) var hasUpdate = false
    @Published private(set) var revision = 0

    func refresh() {
        var m: [String: Int] = [:]
        for mod in ModuleRegistry.shared.enabled {
            if let b = mod.badge { m[mod.id] = b }
        }
        if m != modules { modules = m }
        let u = UpdateManager.shared.hasUpdate
        if u != hasUpdate { hasUpdate = u }
    }

    func bumpRevision() { revision &+= 1 }
}

/// Deck 的导航状态
@MainActor
final class DeckState: ObservableObject {
    @Published var page: DeckPage = .module("today") {
        didSet {
            if page != .settings { returnPage = page }
            if oldValue != page { DeckController.shared.pageChanged(from: oldValue, to: page) }
        }
    }
    /// 设置模式下侧栏「返回」回到的页面（最近一次停留的非设置页）
    var returnPage: DeckPage = .module("today")
    /// 从设置返回时去的页面
    var backPage: DeckPage {
        if case .module(let id) = returnPage, !ModuleRegistry.shared.isEnabled(id) {
            return ModuleRegistry.shared.enabled.first.map { .module($0.id) } ?? .welcome
        }
        return returnPage
    }
    @Published var settings: SettingsSection = .general
    /// 仅在语言、彩色图标或配置错误变化时递增，驱动右侧页面即时重绘（不随高频角标波动）
    @Published private(set) var uiRevision = 0

    func bumpUIRevision() { uiRevision &+= 1 }
}

/// Deck 主窗口：取代所有 ToolPanel 浮窗和两个设置窗口。
/// 普通 NSWindow（Esc 关闭）+ 透明标题栏；默认 980×660，最小 820×520，记住位置和大小。
@MainActor
final class DeckController: NSObject, NSWindowDelegate {
    static let shared = DeckController()
    private static let frameAutosaveName = "PopBarDeck"

    let state = DeckState()
    let badges = DeckBadges()
    private var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var lastUISignature: (String, Bool, String?) = (
        ConfigStore.shared.config.language,
        ConfigStore.shared.config.colorIcons,
        ConfigStore.shared.loadError
    )

    var isVisible: Bool { window?.isVisible ?? false }
    var windowNumber: Int { window?.windowNumber ?? 0 }
    var frame: CGRect { window?.frame ?? .zero }

    /// 指定页面当前是否正显示在前台（打印 / 电视的轮询据此决定是否继续）
    func isShowing(_ page: DeckPage) -> Bool { isVisible && state.page == page }
    func isShowing(module id: String) -> Bool { isShowing(.module(id)) }

    func show(page: DeckPage? = nil, settings: SettingsSection? = nil) {
        // 打开 Deck 主窗口时临时升格为常规应用，使其出现在 Dock 和 ⌘Tab 切换器中，方便切走后切回
        syncActivationPolicy(regular: true)
        if let settings { state.settings = settings }
        let w = window ?? makeWindow()
        window = w
        let wasVisible = w.isVisible
        if let page { state.page = resolve(page) } else { state.page = resolve(state.page) }
        if !wasVisible { moduleFor(state.page)?.pageDidAppear() }
        if w.isMiniaturized { w.deminiaturize(nil) }
        clampWindowToVisibleFrame(w, persist: true)
        // 菜单栏菜单的 action 在菜单收起的瞬间同步执行，此时激活刚切入前台的应用容易被系统吞掉，
        // 放到下一个 runloop 补一次，确保窗口可靠置顶。
        presentWindow(w)
        DispatchQueue.main.async { [weak self, weak w] in
            guard let self, let w else { return }
            self.clampWindowToVisibleFrame(w, persist: true)
            self.presentWindow(w)
            if !NSApp.isActive || !w.isKeyWindow {
                NSApp.activate(ignoringOtherApps: true)
                w.makeKeyAndOrderFront(nil) // popbar:no-activate 上一行已强制激活
            }
            if ProcessInfo.processInfo.environment["POPBAR_DEBUG"] != nil {
                NSLog("[Deck] show page=%@ active=%d key=%d visible=%d", String(describing: self.state.page),
                      NSApp.isActive ? 1 : 0, w.isKeyWindow ? 1 : 0, w.isVisible ? 1 : 0)
            }
        }
    }

    private func presentWindow(_ w: NSWindow) {
        NSApp.activateForUI()
        w.makeKeyAndOrderFront(nil)
    }

    /// 动态切换应用激活策略：Deck 打开（含最小化）期间显示在 Dock 与 ⌘Tab；关闭后切回纯菜单栏常驻。
    private func syncActivationPolicy(regular: Bool) {
        if regular {
            if NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let deckAlive = (self.window?.isVisible ?? false) || (self.window?.isMiniaturized ?? false)
                if !deckAlive, NSApp.activationPolicy() != .accessory {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }

    /// 快捷键 ⌃⌥D：打开或关闭
    func toggle() {
        if isVisible && (window?.isKeyWindow ?? false) { close() } else { show() }
    }

    /// 打印 / 电视等快捷键：正显示这一页就关，否则切过去
    func toggle(page: DeckPage) {
        if isShowing(page) && (window?.isKeyWindow ?? false) { close() } else { show(page: page) }
    }

    func close() { window?.performClose(nil) }

    /// 关闭的模块不显示：落到第一个开启的模块或设置
    private func resolve(_ page: DeckPage) -> DeckPage {
        if case .module(let id) = page, !ModuleRegistry.shared.isEnabled(id) {
            return ModuleRegistry.shared.enabled.first.map { .module($0.id) } ?? .settings
        }
        return page
    }

    /// 模块被关闭时，若正停在它的页面就切走
    func modulesChanged() {
        let fixed = resolve(state.page)
        if fixed != state.page { state.page = fixed }
        badges.refresh()
    }

    private func moduleFor(_ page: DeckPage) -> PopBarModule? {
        if case .module(let id) = page { return ModuleRegistry.shared.module(id) }
        return nil
    }

    /// 页面生命周期：离开监控页停采样、离开打印页停刷新
    fileprivate func pageChanged(from old: DeckPage, to new: DeckPage) {
        guard isVisible else { return }
        moduleFor(old)?.pageDidDisappear()
        moduleFor(new)?.pageDidAppear()
    }

    func windowWillClose(_ notification: Notification) {
        moduleFor(state.page)?.pageDidDisappear()
        syncActivationPolicy(regular: false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard let w = notification.object as? NSWindow else { return }
        clampWindowToVisibleFrame(w, persist: true)
    }

    /// 确保主窗口完整落在所在屏幕的 visibleFrame 内（避开程序坞与菜单栏）。
    /// 当恢复的历史 frame 来自大屏或屏幕/程序坞参数变化导致越界时，自动收敛并持久化。
    private func clampWindowToVisibleFrame(_ w: NSWindow, persist: Bool) {
        guard !w.styleMask.contains(.fullScreen), !w.isMiniaturized else { return }
        let fitted = ScreenPlacement.fitWindow(w.frame, minSize: w.minSize, fallbackScreen: w.screen)
        guard fitted != w.frame else { return }
        w.setFrame(fitted, display: w.isVisible)
        if persist {
            w.saveFrame(usingName: Self.frameAutosaveName)
        }
    }

    private func makeWindow() -> NSWindow {
        let w = EscClosableWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 660),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = false
        w.minSize = NSSize(width: 820, height: 520)
        w.isReleasedWhenClosed = false
        w.backgroundColor = Theme.bg
        w.title = L10n.t("EasyBar · 轻吧", "EasyBar")
        w.delegate = self
        badges.refresh()
        let host = NSHostingView(rootView: DeckRootView(state: state, registry: ModuleRegistry.shared, badges: badges))
        // 最小尺寸由 NSWindow.minSize 控制，禁用 SwiftUI 自动把窗口撑出屏幕可见区（例如被程序坞遮挡）
        host.sizingOptions = []
        w.contentView = host
        w.center()
        w.setFrameAutosaveName(Self.frameAutosaveName)
        clampWindowToVisibleFrame(w, persist: true)
        // 侧栏角标（待办数、剪贴板条数、新版本提醒）随数据变化刷新
        let nc = NotificationCenter.default
        for name in [TodoStore.changed, Notification.Name("PopBarClipboardHistoryChanged"), UpdateManager.stateChanged, AgentManagerModel.stateChanged, SkillManagerModel.stateChanged] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.badges.refresh() }
            })
        }
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let w = self.window, w.isVisible else { return }
                self.clampWindowToVisibleFrame(w, persist: true)
            }
        })
        observers.append(nc.addObserver(forName: ConfigStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.window?.title = L10n.t("EasyBar · 轻吧", "EasyBar")
                guard let self else { return }
                self.badges.refresh()
                let sig = (ConfigStore.shared.config.language,
                           ConfigStore.shared.config.colorIcons,
                           ConfigStore.shared.loadError)
                if sig != self.lastUISignature {
                    self.lastUISignature = sig
                    self.badges.bumpRevision()
                    self.state.bumpUIRevision()
                }
            }
        })
        return w
    }
}

// MARK: - 根视图

/// 侧栏图标的语义色（跟随「彩色图标」开关；关闭时返回 nil，回落到单色线性图标）
@MainActor
enum DeckTint {
    private static let modules: [String: NSColor] = [
        "today": IconPalette.green, "clipboard": IconPalette.blue, "agent": IconPalette.indigo, "skills": IconPalette.teal,
        "snap": IconPalette.purple, "record": IconPalette.red,
        "monitor": IconPalette.teal, "vps": IconPalette.blue,
        "startup": IconPalette.orange, "maintenance": IconPalette.slate, "maccheck": IconPalette.amber,
        "print": IconPalette.indigo, "tv": IconPalette.pink,
    ]

    static func module(_ id: String) -> Color? {
        guard IconPalette.enabled else { return nil }
        return Color(nsColor: modules[id] ?? IconPalette.slate)
    }

    static func fixed(_ c: NSColor) -> Color? {
        IconPalette.enabled ? Color(nsColor: c) : nil
    }

    static func settings(_ s: SettingsSection) -> Color? {
        guard IconPalette.enabled else { return nil }
        let c: NSColor
        switch s {
        case .general: c = IconPalette.slate
        case .modules: c = IconPalette.indigo
        case .hotkeys: c = IconPalette.amber
        case .privacy: c = IconPalette.green
        case .selection: c = IconPalette.blue
        case .bar: c = IconPalette.orange
        case .apps: c = IconPalette.sky
        case .extensions: c = IconPalette.teal
        case .ai: c = IconPalette.purple
        case .media: c = IconPalette.red
        case .today: c = IconPalette.green
        case .about: c = IconPalette.slate
        }
        return Color(nsColor: c)
    }
}

struct DeckRootView: View {
    @ObservedObject var state: DeckState
    @ObservedObject var registry: ModuleRegistry
    let badges: DeckBadges
    @AppStorage("deck.sidebarWidth") private var sidebarWidthStorage = 220.0

    @AppStorage("deck.collapsed") private var collapsed = false
    @State private var searching = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sidebarWidth: Binding<CGFloat> {
        Binding(get: { CGFloat(sidebarWidthStorage) },
                set: { sidebarWidthStorage = Double($0.rounded()) })
    }

    var body: some View {
        let _ = state.uiRevision
        HStack(spacing: 0) {
            DeckSidebar(state: state, registry: registry, badges: badges, collapsed: $collapsed, searching: $searching)
                .frame(width: collapsed ? 86 : sidebarWidth.wrappedValue)
                // 分隔条骑在侧栏和内容的交界上（命中区 7pt，不占布局宽度）
                .overlay(alignment: .trailing) {
                    if collapsed {
                        Rectangle().fill(DS.border).frame(width: 1)
                    } else {
                        DSColumnResize(width: sidebarWidth, range: 180...300, defaultWidth: 220).offset(x: 3)
                    }
                }
                .zIndex(1)
            ZStack {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(state.page)
                    .transition(.opacity)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: state.page)
        }
        .background(DS.bg)
        .background { shortcuts }
        .sheet(isPresented: $searching) {
            DeckNavigator(state: state, registry: registry)
        }
        .tint(DS.accent)
        .ignoresSafeArea()
    }

    /// 键盘导航：⌘1…⌘9 切到第 N 个模块，⌘, 打开设置（设置里再按一次返回）
    private var shortcuts: some View {
        Group {
            Button("") { searching = true }.keyboardShortcut("k", modifiers: .command)
            Button("") { collapsed.toggle() }.keyboardShortcut("s", modifiers: [.command, .control])
            ForEach(Array(registry.enabled.prefix(9).enumerated()), id: \.offset) { i, m in
                Button("") { state.page = .module(m.id) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Button("") {
                state.page = state.page == .settings ? state.backPage : .settings
            }
            .keyboardShortcut(",", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        switch state.page {
        case .welcome:
            WelcomePage(state: state)
        case .settings:
            SettingsPage(state: state)
        case .module(let id):
            if let m = registry.module(id), registry.isEnabled(id) {
                m.page()
            } else {
                SettingsPage(state: state)
            }
        }
    }
}

struct DeckSidebar: View {
    @ObservedObject var state: DeckState
    @ObservedObject var registry: ModuleRegistry
    @ObservedObject var badges: DeckBadges

    /// 两栏布局：进入设置后，侧栏整体切换成设置的分组导航，「返回」回到之前的页面
    private var inSettings: Bool { state.page == .settings }

    @State private var compact = true
    @Binding var collapsed: Bool
    @Binding var searching: Bool

    var body: some View {
        let _ = badges.revision
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: compact ? 30 : 44)   // 红绿灯
            HStack(spacing: 4) {
                if !collapsed {
                    if inSettings { settingsHeader } else { brand }
                    Spacer(minLength: 0)
                } else if inSettings {
                    DSIconButton("chevron-left", help: L10n.t("返回", "Back")) { state.page = state.backPage }
                }
                Button { collapsed.toggle() } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(DS.muted)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(DSPressStyle())
                .help(L10n.t("切换侧栏（⌃⌘S）", "Toggle Sidebar (⌃⌘S)"))
                .accessibilityLabel(L10n.t("切换侧栏", "Toggle Sidebar"))
            }
            .frame(maxWidth: .infinity, minHeight: 36)
            .padding(.horizontal, collapsed ? 6 : 12)
            Button { searching = true } label: {
                HStack(spacing: 8) {
                    Icon("search", size: 14, color: DS.muted)
                    if !collapsed {
                        Text(L10n.t("快速跳转", "Quick Find")).font(DS.caption).foregroundStyle(DS.muted)
                        Spacer(minLength: 0)
                        DSKbd("⌘K")
                    }
                }
                .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 31)
                .background(DS.surface, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(DS.border))
                .contentShape(Rectangle())
            }
            .buttonStyle(DSPressStyle())
            .accessibilityLabel(L10n.t("快速跳转", "Quick Find"))
            .help(L10n.t("搜索模块和设置（⌘K）", "Find modules and settings (⌘K)"))
            .padding(.horizontal, 10).padding(.vertical, compact ? 9 : 14)
            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        if inSettings { settingsNav } else { moduleNav }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                }
                .onChange(of: state.page, initial: true) { _, page in
                    if case .module(let id) = page { proxy.scrollTo(id) }
                }
                .onChange(of: state.settings, initial: true) { _, section in
                    if inSettings { proxy.scrollTo(section) }
                }
            }
            .id(inSettings)
            .transition(.opacity)
            Spacer(minLength: 0)
            Rectangle().fill(DS.borderStrong.opacity(0.6)).frame(height: 1).padding(.horizontal, 14)
            VStack(spacing: 2) {
                if inSettings {
                    SidebarRow(icon: SettingsSection.about.icon, title: SettingsSection.about.title,
                               tint: DeckTint.settings(.about),
                               badge: badges.hasUpdate ? 1 : nil,
                               badgeAlert: badges.hasUpdate,
                               selected: state.settings == .about) { state.settings = .about }
                } else {
                    // 欢迎与权限：侧栏常驻入口；缺辅助功能/输入监控时用角标提醒
                    SidebarRow(icon: missingCriticalPermissions > 0 ? "shield-alert" : "shield-check",
                               title: L10n.t("欢迎与权限", "Welcome & Permissions"),
                               tint: DeckTint.fixed(missingCriticalPermissions > 0 ? IconPalette.red : IconPalette.green),
                               badge: missingCriticalPermissions > 0 ? missingCriticalPermissions : nil,
                               badgeAlert: true,
                               selected: state.page == .welcome) { state.page = .welcome }
                    SidebarRow(icon: "settings", title: L10n.t("设置", "Settings"),
                               tint: DeckTint.fixed(IconPalette.slate),
                               badge: badges.hasUpdate ? 1 : nil,
                               badgeAlert: badges.hasUpdate,
                               hint: "⌘,",
                               selected: false) { state.page = .settings }
                }
            }
            .padding(10)
        }
        .background(DS.sidebar)
        .environment(\.deckCollapsed, collapsed)
        .environment(\.controlSize, compact ? .small : .regular)
        .onGeometryChange(for: Bool.self) { $0.size.height < 765 } action: { compact = $0 }
        .animation(.easeOut(duration: 0.16), value: inSettings)
    }

    private var moduleNav: some View {
        // 快捷键序号按「已开启模块」的顺序数，和 DeckRootView.shortcuts 一致
        let order = Dictionary(uniqueKeysWithValues: registry.enabled.prefix(9).enumerated().map { ($1.id, $0 + 1) })
        return VStack(alignment: .leading, spacing: compact ? 6 : 18) {
            ForEach(DeckGroup.allCases, id: \.self) { g in
                let mods = registry.enabled.filter { $0.group == g }
                if !mods.isEmpty {
                    SidebarSection(title: g.title) {
                        ForEach(mods, id: \.id) { m in
                            SidebarRow(icon: m.icon, title: m.title, tint: DeckTint.module(m.id), badge: badges.modules[m.id],
                                       hint: order[m.id].map { "⌘\($0)" },
                                       selected: state.page == .module(m.id)) {
                                state.page = .module(m.id)
                            }
                            .id(m.id)
                        }
                    }
                }
            }
        }
    }

    private var settingsNav: some View {
        VStack(alignment: .leading, spacing: compact ? 9 : 18) {
            ForEach(SettingsGroup.allCases, id: \.self) { g in
                SidebarSection(title: g.title) {
                    ForEach(g.sections) { s in
                        SidebarRow(icon: s.icon, title: s.title, tint: DeckTint.settings(s),
                                   selected: state.settings == s) {
                            state.settings = s
                        }
                        .id(s)
                    }
                }
            }
        }
    }

    /// 设置模式的侧栏页头：返回按钮 + 「设置」
    private var settingsHeader: some View {
        SidebarBackButton(title: L10n.t("设置", "Settings")) { state.page = state.backPage }
    }

    /// 划词必备权限缺失数（辅助功能、输入监控）
    private var missingCriticalPermissions: Int {
        [PermissionKind.accessibility, .inputMonitoring]
            .filter { PermissionCheck.granted($0) == false }
            .count
    }

    private var brand: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                .resizable().frame(width: 34, height: 34)
                .shadow(color: DS.shadow.opacity(0.5), radius: 2, y: 1)
            VStack(alignment: .leading, spacing: 1) {
                Text("EasyBar").font(DS.font(15, .bold)).foregroundStyle(DS.text)
                Text(L10n.t("轻吧工具箱", "Toolbox")).font(DS.small).foregroundStyle(DS.muted)
            }
        }
    }
}

/// 侧栏里的一组：小标题 + 若干行
private extension EnvironmentValues {
    @Entry var deckCollapsed = false
}

struct SidebarSection<Content: View>: View {
    @Environment(\.deckCollapsed) private var collapsed
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if collapsed {
                Rectangle().fill(DS.borderStrong).frame(height: 1).padding(.horizontal, 10)
            } else {
                Text(title)
                .font(DS.font(11, .semibold))
                .foregroundStyle(DS.faint)
                .kerning(0.4)
                .padding(.horizontal, 10).padding(.bottom, 2)
            }
            content
        }
    }
}

/// 设置模式侧栏顶部的返回按钮
struct SidebarBackButton: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Icon("chevron-left", size: 15, color: hovering ? DS.text : DS.muted)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? DS.active : DS.hover))
                Text(title).font(DS.font(15, .bold)).foregroundStyle(DS.text)
            }
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.1), value: hovering)
        }
        .buttonStyle(DSPressStyle())
        .onHover { hovering = $0 }
        .accessibilityLabel(L10n.t("返回", "Back"))
        .help(L10n.t("返回（⌘,）", "Back (⌘,)"))
    }
}

struct SidebarRow: View {
    @Environment(\.deckCollapsed) private var collapsed
    @Environment(\.controlSize) private var controlSize
    let icon: String
    let title: String
    /// 展开时用线性图标，折叠时保留彩色图标块
    var tint: Color? = nil
    var badge: Int? = nil
    /// 角标是否是「需要处理」的提醒（缺权限）：用强调色
    var badgeAlert = false
    /// 悬停时显示的快捷键提示（⌘1、⌘,）
    var hint: String? = nil
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if collapsed, !selected, let tint {
                    DSIconTile(icon, color: tint, size: 22, filled: true)
                } else {
                    Icon(icon, size: 16, color: selected ? DS.onAccent : (tint ?? DS.muted)).frame(width: 22, height: 22)
                }
                if !collapsed {
                    Text(title).font(DS.font(13, selected ? .semibold : .regular))
                        .foregroundStyle(selected ? DS.onAccent : DS.text2).lineLimit(1)
                    Spacer(minLength: 4)
                    if hovering, let hint {
                        Text(hint).font(DS.font(11, .medium)).foregroundStyle(selected ? DS.onAccent : DS.muted)
                            .transition(.opacity)
                    } else if let badge {
                        Text("\(badge)").font(DS.font(11, .medium)).monospacedDigit()
                            .foregroundStyle(selected ? DS.onAccent : (badgeAlert ? DS.danger : DS.muted))
                            .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 18)
                            .background(Capsule().fill(selected ? DS.onAccent.opacity(0.17) : (badgeAlert ? DS.dangerSoft : DS.hover)))
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topTrailing) {
                if collapsed, let badge, badge > 0 {
                    Text("\(badge)").font(DS.font(10, .bold)).foregroundStyle(DS.onAccent)
                        .padding(.horizontal, 4).background(DS.accent, in: Capsule()).offset(x: 6, y: -3)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: collapsed ? 36 : (controlSize == .small ? 28 : 34))
            .background(selected ? DS.accent : (hovering ? DS.hover : .clear),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.1), value: hovering)
        }
        .buttonStyle(DSPressStyle(scale: 0.98))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(title)
        .accessibilityValue(badge.map { String($0) } ?? "")
        .help([title, hint].compactMap { $0 }.joined(separator: "  "))
        .onHover { hovering = $0 }
    }
}
