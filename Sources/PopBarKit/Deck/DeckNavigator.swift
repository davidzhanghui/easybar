import SwiftUI
import PopBarCore
import PopBarDesign

struct DeckDestination: Identifiable {
    let page: DeckPage
    var section: SettingsSection?
    let title: String
    let group: String
    let summary: String
    let icon: String
    var shortcut: String?

    var id: String {
        switch page {
        case .module(let name): return "module." + name
        case .settings: return "settings." + (section?.rawValue ?? "")
        case .welcome: return "welcome"
        }
    }

    func rank(for query: String) -> Int? {
        let terms = query.split(whereSeparator: \.isWhitespace)
        let keywords = [title, group, summary, id].joined(separator: " ")
        guard terms.allSatisfy({ keywords.localizedStandardContains(String($0)) }) else { return nil }
        if terms.isEmpty { return 0 }
        return title.localizedStandardContains(query) ? 0 : 1
    }
}

struct DeckNavigator: View {
    @ObservedObject var state: DeckState
    @ObservedObject var registry: ModuleRegistry
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var cursor = 0
    @FocusState private var focused: Bool

    private var matches: [DeckDestination] {
        var options = registry.enabled.enumerated().map { index, m in
            DeckDestination(page: .module(m.id), title: m.title, group: m.group.title,
                            summary: m.summary, icon: m.icon, shortcut: index < 9 ? "⌘\(index + 1)" : nil)
        }
        options.append(DeckDestination(page: .welcome, title: L10n.t("欢迎与权限", "Welcome & Permissions"),
                                       group: "EasyBar", summary: L10n.t("上手指引与系统权限（辅助功能、输入监控等）", "Getting started and system permissions (Accessibility, Input Monitoring, etc.)"), icon: "shield-check"))
        options += SettingsSection.allCases.map { section in
            DeckDestination(page: .settings, section: section, title: section.title,
                            group: L10n.t("设置", "Settings"), summary: section.summary, icon: section.icon)
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return options.compactMap { option in option.rank(for: term).map { ($0, option) } }
            .sorted { $0.0 < $1.0 }.map(\.1)
    }

    private func open(_ destination: DeckDestination) {
        dismiss()
        if let section = destination.section { state.settings = section }
        state.page = destination.page
    }

    var body: some View {
        let results = matches
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Icon("search", size: 18, color: DS.accent)
                TextField(L10n.t("搜索模块和设置", "Find modules and settings"), text: $query)
                    .font(DS.font(16)).textFieldStyle(.plain).focused($focused)
                    .onSubmit { if results.indices.contains(cursor) { open(results[cursor]) } }
                    .onExitCommand { dismiss() }
                    .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                        guard !results.isEmpty else { return .handled }
                        cursor = (cursor + (key.key == .upArrow ? -1 : 1) + results.count) % results.count
                        return .handled
                    }
                if !query.isEmpty {
                    DSIconButton("x", help: L10n.t("清除搜索", "Clear Search"), size: 24) {
                        query = ""
                        focused = true
                    }
                }
                Button { dismiss() } label: { DSKbd("Esc") }.buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(18)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, target in
                            Button { open(target) } label: {
                                HStack(spacing: 12) {
                                    DSIconTile(target.icon, color: DS.accent, size: 28)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(target.title).font(DS.font(13, .semibold)).foregroundStyle(DS.text)
                                        Text(target.summary).lineLimit(1).font(DS.caption).foregroundStyle(DS.muted)
                                    }
                                    Spacer()
                                    Text(target.group).font(DS.caption).foregroundStyle(DS.muted)
                                    if let shortcut = target.shortcut { DSKbd(shortcut) }
                                }
                                .padding(.horizontal, 12).frame(height: 52)
                                .background(cursor == index ? DS.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 10))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).id(index)
                            .onHover { inside in if inside { cursor = index } }
                            .accessibilityAddTraits(cursor == index ? .isSelected : [])
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if results.isEmpty {
                        DSEmptyState(icon: "search", title: L10n.t("没有匹配结果", "No matches"),
                                     message: L10n.t("试试模块或设置名称，例如“剪贴板”或“快捷键”。", "Try a module or setting such as Clipboard or Shortcuts."),
                                     actionTitle: L10n.t("清除搜索", "Clear Search")) { query = ""; focused = true }
                    }
                }
                .onChange(of: cursor) { _, index in proxy.scrollTo(index) }
                .onChange(of: query) { _, _ in cursor = 0; proxy.scrollTo(0) }
                .onChange(of: registry.enabledIDs) { _, _ in cursor = 0; proxy.scrollTo(0) }
            }
            Divider()
            HStack {
                Text(L10n.t("\(results.count) 个结果", L10n.plural(results.count, "result")))
                Spacer()
                if results.isEmpty {
                    Text(L10n.t("Esc  关闭", "Esc  Close"))
                } else {
                    Text(L10n.t("↑ ↓  选择      ↩  打开", "↑ ↓  Select      ↩  Open"))
                }
            }
            .font(DS.caption).foregroundStyle(DS.muted).padding(.horizontal, 16).frame(height: 38)
        }
        .frame(width: 550, height: 440).background(DS.surface)
        .onAppear { focused = true }
    }
}
