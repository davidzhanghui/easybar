import Cocoa
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import PopBarCore
import PopBarPlatform
import PopBarDesign

// MARK: - 通用

struct GeneralSettings: View {
    @ObservedObject var state: DeckState
    @EnvironmentObject var e: ConfigEditor
    @ObservedObject private var backupManager = AppBackupManager.shared
    @State private var pendingRestore: PendingRestore?
    private let dataActionWidth: CGFloat = 116

    private struct PendingRestore {
        let url: URL
        let info: BackupCore.InspectResult
    }

    var body: some View {
        Group {
            DSGroup(L10n.t("外观", "Appearance")) {
            DSSettingRow(L10n.t("语言", "Language")) {
                DSSegmented(selection: e.bind(\.language), options: [
                    ("system", L10n.t("跟随系统", "System")), ("zh", "中文"), ("en", "English"),
                ])
            }
            DSDivider()
            DSSettingRow(L10n.t("外观", "Appearance")) {
                DSSegmented(selection: e.bind(\.appearance), options: [
                    (.system, L10n.t("跟随系统", "System")), (.light, L10n.t("浅色", "Light")), (.dark, L10n.t("深色", "Dark")),
                ])
            }
            DSDivider()
            DSSettingRow(L10n.t("彩色图标", "Colorful Icons"),
                         subtitle: L10n.t("Deck 侧栏，以及浮动条、截屏与录屏工具条的按钮按功能着色", "Tint icons in the Deck sidebar and the selection, screenshot, and recording bars by function")) {
                DSToggle(isOn: e.bind(\.colorIcons))
            }
        }
        DSGroup(L10n.t("行为", "Behavior")) {
            DSSettingRow(L10n.t("登录时启动", "Launch at Login")) { DSToggle(isOn: e.bind(\.launchAtLogin)) }
            DSDivider()
            DSSettingRow(L10n.t("暂停划词", "Pause Selection"),
                         subtitle: L10n.t("暂停后选中文字不再弹出浮动条，快捷键仍可用", "Selecting text no longer shows the bar; shortcuts still work")) {
                DSToggle(isOn: e.bind(\.selectionPaused))
            }
            DSDivider()
            DSSettingRow(L10n.t("点击菜单栏图标", "Menu Bar Click"),
                         subtitle: L10n.t("右键始终弹出菜单", "Right-click always shows the menu")) {
                DSMenuPicker(selection: e.bind(\.trayClick), options: [
                    (.menu, L10n.t("弹出菜单", "Show Menu")), (.deck, L10n.t("打开 Deck", "Open Deck")),
                    (.input, L10n.t("输入翻译", "Type to Translate")), (.clipboard, L10n.t("翻译剪贴板", "Translate Clipboard")),
                ])
            }
        }
        DSGroup(L10n.t("数据与备份", "Data & Backup")) {
            DSSettingRow(L10n.t("备份与恢复", "Backup & Restore"),
                         subtitle: L10n.t("备份全部配置及应用数据，用于换机或重装恢复。含 API Key，请妥善保管。",
                                          "Back up all settings and app data for migration or recovery. Includes API keys — store securely.")) {
                HStack(spacing: 8) {
                    DSButton(L10n.t("创建备份…", "Back Up…"), icon: "download", kind: .primary,
                             minWidth: dataActionWidth) { startBackup() }
                        .disabled(backupManager.busy)
                    DSButton(L10n.t("恢复备份…", "Restore…"), icon: "rotate-ccw",
                             minWidth: dataActionWidth) { chooseRestore() }
                        .disabled(backupManager.busy)
                }
            }
            if let message = backupManager.statusMessage {
                DSDivider()
                HStack(spacing: 10) {
                    DSChip(message,
                           tone: backupManager.statusTone,
                           icon: backupManager.statusTone == .danger ? "triangle-alert" : "circle-check")
                    Spacer()
                    if let savedURL = backupManager.lastBackupFileURL,
                       FileManager.default.fileExists(atPath: savedURL.path) {
                        DSButton(L10n.t("定位备份", "Show Backup"), icon: "folder-open", kind: .ghost,
                                 minWidth: dataActionWidth) {
                            NSWorkspace.shared.activateFileViewerSelecting([savedURL])
                        }
                        .help(L10n.t("在访达中显示备份文件", "Show the backup file in Finder"))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            DSDivider()
            DSSettingRow(L10n.t("数据目录", "Data Folder"), subtitle: PopBarConfig.directoryURL.path) {
                DSButton(L10n.t("打开目录", "Open Folder"), icon: "folder-open", minWidth: dataActionWidth) {
                    try? FileManager.default.createDirectory(at: PopBarConfig.directoryURL, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(PopBarConfig.directoryURL)
                }
                .help(L10n.t("在访达中打开数据目录", "Open the data folder in Finder"))
            }
            DSDivider()
            DSSettingRow(L10n.t("配置文件", "Config File"),
                         subtitle: L10n.t("可手动编辑，保存后自动生效；分享前请移除其中的 API Key。",
                                          "Changes reload on save. Remove your API keys before sharing.")) {
                DSButton(L10n.t("定位文件", "Show File"), icon: "file-text", minWidth: dataActionWidth) {
                    NSWorkspace.shared.activateFileViewerSelecting([PopBarConfig.fileURL])
                }
                .help(L10n.t("在访达中显示配置文件", "Show the configuration file in Finder"))
            }
        }
        DSGroup(L10n.t("其他", "More")) {
            DSSettingRow(L10n.t("欢迎与权限", "Welcome & Permissions"),
                         subtitle: L10n.t("辅助功能、输入监控等；也可从 Deck 侧栏底部进入",
                                          "Accessibility, Input Monitoring, and more; also in the Deck sidebar footer")) {
                DSButton(L10n.t("打开", "Open")) { state.page = .welcome }
            }
        }
        if let err = ConfigStore.shared.loadError {
            DSChip(err, tone: .danger, icon: "triangle-alert")
        }
        }
        .confirmationDialog(
            L10n.t("确认恢复备份？", "Restore this backup?"),
            isPresented: Binding(
                get: { pendingRestore != nil },
                set: { if !$0 { pendingRestore = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRestore
        ) { item in
            Button(L10n.t("恢复备份", "Restore"), role: .destructive) {
                e.cancelPendingSave()
                Task { await backupManager.restore(from: item.url) }
            }
        } message: { item in
            let dateText = formatBackupDate(item.info.manifest.createdAt)
            let ver = item.info.manifest.appVersion
            let count = item.info.manifest.fileCount
            Text(L10n.t(
                "备份时间：\(dateText)（EasyBar v\(ver)，共 \(count) 个文件）。当前数据会自动保留为 EasyBar.bak-<时间>，不会被直接删除。",
                "Backed up on \(dateText) (EasyBar v\(ver), \(L10n.plural(count, "file"))). Your current data will be saved as EasyBar.bak-<timestamp> before being replaced."
            ))
        }
    }

    private func startBackup() {
        e.saveNow()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = AppBackupManager.defaultBackupFilename()
        panel.allowedContentTypes = [UTType(filenameExtension: "gz") ?? .data]
        NSApp.activateForUI()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await backupManager.backup(to: url) }
    }

    private func chooseRestore() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "gz") ?? .data]
        NSApp.activateForUI()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let result = await backupManager.inspect(archiveURL: url)
            switch result {
            case .success(let info):
                pendingRestore = PendingRestore(url: url, info: info)
            case .failure(let error):
                backupManager.lastBackupFileURL = nil
                backupManager.statusTone = .danger
                backupManager.statusMessage = error.localizedDescription
            }
        }
    }

    private func formatBackupDate(_ isoString: String) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = parser.date(from: isoString) {
            return L10n.formatDate(date)
        }
        let fallback = ISO8601DateFormatter()
        fallback.formatOptions = [.withInternetDateTime]
        if let date = fallback.date(from: isoString) {
            return L10n.formatDate(date)
        }
        return isoString
    }
}

// MARK: - 划词

struct SelectionSettings: View {
    @EnvironmentObject var e: ConfigEditor

    var body: some View {
        DSGroup(L10n.t("触发", "Trigger")) {
            DSSettingRow(L10n.t("触发方式", "Trigger"), subtitle: L10n.t("选中文字后怎样弹出浮动条", "How the bar appears after selecting text")) {
                DSSegmented(selection: e.bind(\.triggerMode), options: [
                    (.both, L10n.t("拖拽 + 双击", "Drag + Double-Click")), (.drag, L10n.t("仅拖拽", "Drag Only")),
                    (.doubleClick, L10n.t("仅双击", "Double-Click Only")),
                ])
            }
            DSDivider()
            DSSettingRow(L10n.t("延迟", "Delay"), subtitle: L10n.t("松开鼠标后等多久再取词", "Wait after releasing the mouse")) {
                DSNumberField(value: e.bind(\.selectionDelayMs), range: 0...1000, suffix: L10n.t("毫秒", "ms"))
            }
            DSDivider()
            DSSettingRow(L10n.t("最短字数", "Minimum Length"), subtitle: L10n.t("少于这么多字符时不弹出", "Ignore shorter selections")) {
                DSNumberField(value: e.bind(\.minChars), range: 1...50, suffix: L10n.t("个字符", "chars"))
            }
            DSDivider()
            DSSettingRow(L10n.t("剪贴板取词", "Clipboard Fallback"),
                         subtitle: L10n.t("读不到选区时模拟 ⌘C 兜底；剪贴板会被原样还原，并标记为临时写入",
                                          "Simulate ⌘C when the selection can't be read; the clipboard is restored and marked transient")) {
                DSToggle(isOn: e.bind(\.clipboardFallback))
            }
        }
        DSGroup(L10n.t("快捷键唤起", "Shortcut")) {
            DSSettingRow(L10n.t("唤起浮动条", "Show Bar"),
                         subtitle: L10n.t("键盘选中文字后按它弹出浮动条，←→ 切换、回车执行、Esc 关闭",
                                          "Press after selecting with the keyboard; ←→ to move, Return to run, Esc to close")) {
                DSKbd(KeyCombo.display(e.c.hotkeys.showBar))
            }
        }
    }
}

// MARK: - 浮动条

struct BarSettings: View {
    @EnvironmentObject var e: ConfigEditor

    /// 设置页里可排序的常用按钮（模块关闭的不列）
    private var catalog: [(id: String, title: String, icon: String)] { BuiltinActions.catalog }

    private var ordered: [ToolbarItem] { BuiltinActions.materializedItems(e.c.toolbar.items) }

    var body: some View {
        DSGroup(L10n.t("基本", "Basics")) {
            DSSettingRow(L10n.t("智能胶囊", "Smart Capsule"),
                         subtitle: L10n.t("识别到链接、算式、颜色、路径等内容时，在最左侧给出一键操作", "One-click action for links, math, colors, paths, and more")) {
                DSToggle(isOn: e.bind(\.toolbar.smartCapsule))
            }
            DSDivider()
            DSSettingRow(L10n.t("搜索引擎", "Search Engine")) {
                DSSegmented(selection: e.bind(\.toolbar.searchEngine), options: SearchEngine.allCases.map { ($0, $0.title) })
            }
            DSDivider()
            DSSettingRow(L10n.t("常用按钮数量", "Primary Buttons"), subtitle: L10n.t("其余放进「更多」面板", "Remaining buttons appear in the More panel")) {
                DSNumberField(value: e.bind(\.toolbar.maxVisible), range: 1...8)
            }
            DSDivider()
            DSSettingRow(L10n.t("排序", "Order")) {
                DSSegmented(selection: e.bind(\.toolbar.order), options: [
                    (.manual, L10n.t("按下面的顺序", "As Listed")), (.perApp, L10n.t("每个 App 常用的靠前", "Most Used per App")),
                ])
            }
        }
        DSGroup(L10n.t("按钮排序与显隐", "Buttons")) {
            let items = ordered
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                if i > 0 { DSDivider() }
                let meta = catalog.first { $0.id == item.id }
                HStack(spacing: 12) {
                    DSCheckbox(isOn: Binding(get: { item.visible }, set: { v in
                        var list = items
                        list[i].visible = v
                        e.update { $0.toolbar.items = list }
                    }))
                    Icon(meta?.icon ?? "circle", size: 15)
                    Text(meta?.title ?? item.id).font(DS.body).foregroundStyle(DS.text)
                    Spacer()
                    Text(item.visible ? L10n.t("常用", "Primary") : L10n.t("更多", "More")).font(DS.small).foregroundStyle(DS.faint)
                    DSIconButton("chevron-up", size: 24) { move(items, i, -1) }.disabled(i == 0)
                    DSIconButton("chevron-down", size: 24) { move(items, i, 1) }.disabled(i == items.count - 1)
                }
                .padding(.horizontal, 16).frame(height: 44)
            }
            DSDivider()
            HStack {
                Spacer()
                DSButton(L10n.t("恢复默认", "Reset"), kind: .ghost) { e.update { $0.toolbar.items = [] } }
            }
            .padding(10)
        }
        SpeakSettings()
    }

    private func move(_ items: [ToolbarItem], _ i: Int, _ d: Int) {
        var list = items
        let j = i + d
        guard list.indices.contains(j) else { return }
        list.swapAt(i, j)
        e.update { $0.toolbar.items = list }
    }
}

struct SpeakSettings: View {
    @EnvironmentObject var e: ConfigEditor
    private let synth = AVSpeechSynthesizer()

    private var voices: [(String, String)] {
        [("", L10n.t("自动（跟随文字语言）", "Auto (Match Text Language)"))] + AVSpeechSynthesisVoice.speechVoices()
            .sorted { ($0.language, $0.name) < ($1.language, $1.name) }
            .map { ($0.identifier, "\($0.name) · \($0.language)") }
    }

    var body: some View {
        DSGroup(L10n.t("朗读", "Speech")) {
            DSSettingRow(L10n.t("朗读声音", "Voice"), subtitle: L10n.t("浮动条与翻译面板共用", "Shared by the bar and translation panel")) {
                HStack(spacing: 8) {
                    DSMenuPicker(selection: e.bind(\.speak.voice), options: voices, width: 220)
                    DSButton(L10n.t("试听", "Preview"), icon: "volume-2", kind: .ghost) {
                        let u = AVSpeechUtterance(string: L10n.t("你好，这是轻吧（EasyBar）的朗读声音。", "Hello, this is EasyBar speaking."))
                        SpeakVoice.apply(u, fallbackLanguage: L10n.isEnglish ? "en-US" : "zh-CN")
                        synth.stopSpeaking(at: .immediate)
                        synth.speak(u)
                    }
                }
            }
            DSDivider()
            DSSettingRow(L10n.t("语速", "Rate"), subtitle: L10n.t("1.0 为系统默认", "1.0 is the system default")) {
                DSSlider(value: e.bind(\.speak.rate), range: 0.4...2.0) { String(format: "%.1f×", $0) }
            }
        }
    }
}

// MARK: - 隐私

struct PrivacySettings: View {
    @EnvironmentObject var e: ConfigEditor

    private let kinds: [(String, String)] = [
        ("phone", L10n.t("手机号", "Phone Number")), ("idcard", L10n.t("身份证号", "ID Card")), ("bankcard", L10n.t("银行卡号", "Bank Card")),
        ("email", L10n.t("邮箱", "Email")), ("apikey", "API Key"), ("privatekey", L10n.t("私钥", "Private Key")),
        ("internalip", L10n.t("内网 IP", "Internal IP")),
    ]

    var body: some View {
        DSGroup(L10n.t("敏感内容守卫", "Sensitive Content")) {
            DSSettingRow(L10n.t("发给 AI 之前", "Before Sending to AI"),
                         subtitle: L10n.t("检测到手机号、密钥等内容时的处理方式", "What to do when phone numbers, keys, etc. are found")) {
                DSSegmented(selection: e.bind(\.privacy.guardMode), options: [
                    (.ask, L10n.t("询问", "Ask")), (.mask, L10n.t("自动脱敏", "Auto-Mask")), (.off, L10n.t("关闭", "Off")),
                ])
            }
            DSDivider()
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.t("检测这些类型", "Detect")).font(DS.font(13, .medium)).foregroundStyle(DS.text)
                FlowRow(spacing: 14) {
                    ForEach(kinds, id: \.0) { k in
                        HStack(spacing: 6) {
                            DSCheckbox(isOn: Binding(get: { e.c.privacy.types.contains(k.0) }, set: { on in
                                e.update { c in
                                    if on { if !c.privacy.types.contains(k.0) { c.privacy.types.append(k.0) } }
                                    else { c.privacy.types.removeAll { $0 == k.0 } }
                                }
                            }))
                            Text(k.1).font(DS.body).foregroundStyle(DS.text2)
                        }
                    }
                }
            }
            .padding(16)
        }
        DSGroup(L10n.t("剪贴板记录", "Clipboard History")) {
            DSSettingRow(L10n.t("记录剪贴板", "Record Clipboard"),
                         subtitle: L10n.t("密码管理器复制的内容会自动跳过", "Items copied from password managers are skipped automatically")) {
                ClipboardRecordingToggle(isOn: e.bind(\.clipboardHistory.enabled))
            }
            DSDivider()
            DSSettingRow(L10n.t("保留条数", "History Limit"), subtitle: L10n.t("最多 10 条，含置顶", "Up to 10 items, including pinned")) {
                DSNumberField(value: e.bind(\.clipboardHistory.limit), range: 1...10)
            }
            DSDivider()
            DSSettingRow(L10n.t("重启后保留", "Keep After Restart"),
                         subtitle: L10n.t("默认只在内存里；开启后图片以文件保存在本机", "Stored in memory only by default; when enabled, images are saved locally")) {
                DSToggle(isOn: e.bind(\.clipboardHistory.persist))
            }
            DSDivider()
            DSSettingRow(L10n.t("记录图片", "Images")) { DSToggle(isOn: e.bind(\.clipboardHistory.images)) }
            DSDivider()
            DSSettingRow(L10n.t("记录文件", "Files")) { DSToggle(isOn: e.bind(\.clipboardHistory.files)) }
        }
        DSGroup(L10n.t("使用统计", "Usage Stats")) {
            DSSettingRow(L10n.t("记录动作次数", "Count Actions"),
                         subtitle: L10n.t("只记次数，不记文字内容；用于按 App 排序按钮", "Counts only, never text; used to order buttons per app")) {
                HStack(spacing: 8) {
                    DSButton(L10n.t("清除", "Clear"), kind: .ghost) { UsageStats.shared.clear() }
                    DSToggle(isOn: e.bind(\.usage.enabled))
                }
            }
        }
    }
}

/// 简单的流式换行布局
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, width: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing
            rowH = max(rowH, s.height)
            width = max(width, x - spacing)
        }
        return CGSize(width: min(width, maxW), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}

// MARK: - 模块

struct ModuleSettings: View {
    @EnvironmentObject var e: ConfigEditor
    private let cols = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        LazyVGrid(columns: cols, spacing: 12) {
            ForEach(ModuleRegistry.shared.all, id: \.id) { m in
                let on = e.c.isModuleEnabled(m.id)
                HStack(alignment: .top, spacing: 12) {
                    DSIconTile(m.icon, color: on ? (DeckTint.module(m.id) ?? DS.accent) : DS.muted, size: 34,
                               filled: on && IconPalette.enabled)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(m.title).font(DS.font(13, .medium)).foregroundStyle(DS.text)
                            if ConfigMigration.moduleDefaults[m.id] == true { DSChip(L10n.t("默认", "Default")) }
                        }
                        Text(m.summary).font(DS.caption).foregroundStyle(DS.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    DSToggle(isOn: Binding(get: { on }, set: { v in e.update { $0.modules[m.id] = v } }))
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
                .dsCardBackground()
                .animation(.easeOut(duration: 0.15), value: on)
            }
        }
    }
}

// MARK: - 待办

struct TodaySettings: View {
    @EnvironmentObject var e: ConfigEditor

    var body: some View {
        DSGroup(L10n.t("存储", "Storage")) {
            DSSettingRow(L10n.t("存放位置", "Folder"),
                         subtitle: e.c.todo.dir.isEmpty ? L10n.t("默认（Application Support）；一天一个 Markdown 文件", "Default (Application Support); one Markdown file per day")
                                                        : e.c.todo.dir) {
                HStack(spacing: 8) {
                    if !e.c.todo.dir.isEmpty { DSButton(L10n.t("恢复默认", "Reset"), kind: .ghost) { e.update { $0.todo.dir = "" } } }
                    DSButton(L10n.t("选择…", "Choose…")) {
                        if let p = FilePick.directory(start: TodoStore.directory().path) { e.update { $0.todo.dir = p } }
                    }
                }
            }
            DSDivider()
            DSSettingRow(L10n.t("未完成顺延", "Carry Over"), subtitle: L10n.t("昨天没做完的自动带到今天", "Unfinished items move to today")) {
                DSToggle(isOn: e.bind(\.todo.carryOver))
            }
        }
        DSGroup(L10n.t("系统同步", "Sync")) {
            DSSettingRow(L10n.t("同步到提醒事项", "Sync with Reminders"),
                         subtitle: L10n.t("与「提醒事项」里的 EasyBar 列表双向同步；首次开启会请求授权", "Two-way sync with the EasyBar list in Reminders; requests permission when first enabled")) {
                DSToggle(isOn: Binding(get: { e.c.todo.syncReminders }, set: { v in
                    Task { @MainActor in
                        if v, !(await SystemStore.requestAccess(.reminder)) { SystemStore.showDenied(.reminder); return }
                        e.update { $0.todo.syncReminders = v }
                    }
                }))
            }
            DSDivider()
            DSSettingRow(L10n.t("专注写入日历", "Log Focus to Calendar"),
                         subtitle: L10n.t("每完成一轮专注，在日历的 EasyBar 日历里记一个时间块", "Logs each completed focus session as an event in the EasyBar calendar")) {
                DSToggle(isOn: Binding(get: { e.c.todo.syncCalendar }, set: { v in
                    Task { @MainActor in
                        if v, !(await SystemStore.requestAccess(.event)) { SystemStore.showDenied(.event); return }
                        e.update { $0.todo.syncCalendar = v }
                    }
                }))
            }
        }
        DSGroup(L10n.t("番茄钟", "Pomodoro")) {
            DSSettingRow(L10n.t("专注时长", "Focus")) { DSNumberField(value: e.bind(\.todo.focusMinutes), range: 1...180, suffix: L10n.t("分钟", "min")) }
            DSDivider()
            DSSettingRow(L10n.t("休息时长", "Break")) { DSNumberField(value: e.bind(\.todo.breakMinutes), range: 1...60, suffix: L10n.t("分钟", "min")) }
            DSDivider()
            DSSettingRow(L10n.t("结束提醒", "Session Alerts"), subtitle: L10n.t("专注 / 休息结束时发系统通知", "Send a notification when a focus or break session ends")) {
                DSToggle(isOn: e.bind(\.todo.notify))
            }
        }
    }
}

// MARK: - 关于

struct AboutSettings: View {
    @EnvironmentObject var e: ConfigEditor
    @ObservedObject private var updater = UpdateManager.shared

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "\(v) (\(b))"
    }

    var body: some View {
        DSCard {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage ?? NSImage()).resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(L10n.t("轻吧 · EasyBar", "EasyBar")).font(DS.font(18, .semibold)).foregroundStyle(DS.text)
                        versionBadge
                    }
                    Text(L10n.t("划词即用的 macOS 工具条", "A selection toolbar for macOS")).font(DS.caption).foregroundStyle(DS.muted)
                    Text(L10n.t("版本 ", "Version ") + version + " · \(UpdateManager.currentArch)")
                        .font(DS.small).foregroundStyle(DS.faint)
                }
                Spacer()
            }
        }
        DSGroup(L10n.t("软件更新", "Software Update")) {
            DSSettingRow(L10n.t("自动检查并预下载更新", "Check & Download Automatically"),
                         subtitle: L10n.t("每 6 小时在后台检查一次，发现新版本后静默下载并校验", "Checks every 6 hours and silently downloads and verifies updates in the background")) {
                DSToggle(isOn: Binding(
                    get: { e.c.update.autoCheck },
                    set: { v in
                        e.update {
                            $0.update.autoCheck = v
                            if !v { $0.update.autoInstall = false }
                        }
                    }
                ))
            }
            DSDivider()
            DSSettingRow(L10n.t("以后自动下载并安装更新", "Automatically Install Updates on Quit"),
                         subtitle: L10n.t("开启后下载完成不弹窗打扰，退出应用时静默安装；关闭则就绪后弹窗询问", "Installs silently on quit without prompting; when off, prompts once ready")) {
                DSToggle(isOn: Binding(
                    get: { e.c.update.autoInstall },
                    set: { v in
                        e.update {
                            $0.update.autoInstall = v
                            if v { $0.update.autoCheck = true }
                        }
                    }
                ))
            }
            if let failure = updater.lastInstallFailure {
                DSDivider()
                DSSettingRow(L10n.t("上次安装提示", "Previous Install Notice"), subtitle: failure, subtitleTone: .danger) {
                    DSButton(L10n.t("知道了", "Dismiss"), kind: .ghost) { updater.dismissInstallFailure() }
                }
            }
            DSDivider()
            updateStatusRow
            if let rel = activeReleaseForNotes {
                DSDivider()
                releaseDetailBlock(rel)
            }
        }
        DSGroup {
            DSSettingRow(L10n.t("配置目录", "Config Folder"), subtitle: PopBarConfig.directoryURL.path) {
                DSButton(L10n.t("打开", "Open")) { NSWorkspace.shared.open(PopBarConfig.directoryURL) }
            }
            DSDivider()
            DSSettingRow(L10n.t("项目主页", "Homepage"), subtitle: "github.com/davidzhanghui/easybar") {
                DSButton(L10n.t("访问", "Visit"), icon: "external-link", kind: .ghost) {
                    if let u = URL(string: "https://github.com/davidzhanghui/easybar") { NSWorkspace.shared.open(u) }
                }
            }
        }
    }

    @ViewBuilder private var versionBadge: some View {
        switch updater.state {
        case .ready(let rel, _):
            DSChip(L10n.t("v\(rel.version) 已就绪", "v\(rel.version) ready"), tone: .accent, icon: "sparkles")
        case .available(let rel), .downloading(let rel, _, _, _), .preparing(let rel, _), .installing(let rel, _), .manualInstall(let rel, _, _):
            DSChip("v\(rel.version)", tone: .accent, icon: "sparkles")
        case .upToDate:
            DSChip(L10n.t("已是最新", "Up to date"), tone: .success, icon: "circle-check")
        default:
            if let rel = updater.availableRelease {
                DSChip("v\(rel.version)", tone: .accent, icon: "sparkles")
            }
        }
    }

    private var activeReleaseForNotes: UpdateRelease? {
        switch updater.state {
        case .available(let r), .downloading(let r, _, _, _), .preparing(let r, _), .ready(let r, _), .installing(let r, _), .manualInstall(let r, _, _):
            return r
        case .failed(_, let r):
            return r
        default:
            return nil
        }
    }

    @ViewBuilder private var updateStatusRow: some View {
        switch updater.state {
        case .idle:
            let sub = updater.lastCheckedAt.map {
                L10n.t("上次检查：", "Last checked: ") + Self.formatDate($0)
            } ?? L10n.t("从 GitHub Releases 检查最新正式版", "Check GitHub Releases for the latest stable version")
            DSSettingRow(L10n.t("检查更新", "Check for Updates"), subtitle: sub) {
                DSButton(L10n.t("立即检查", "Check Now"), icon: "refresh-cw") { updater.checkManually() }
            }
        case .checking:
            DSSettingRow(L10n.t("正在检查更新…", "Checking for updates…"),
                         subtitle: L10n.t("正在连接 GitHub Releases", "Connecting to GitHub Releases")) {
                ProgressView().controlSize(.small)
            }
        case .upToDate(let date):
            DSSettingRow(L10n.t("当前已是最新版本", "You're up to date"),
                         subtitle: L10n.t("检查时间：", "Last checked: ") + Self.formatDate(date)) {
                DSButton(L10n.t("重新检查", "Check Again"), icon: "refresh-cw") { updater.checkManually() }
            }
        case .available(let rel):
            let sub = rel.publishedAt.map {
                L10n.t("发布于 ", "Released ") + Self.formatDate($0) + L10n.t("，一键下载并自动覆盖重启", " — download, install, and relaunch in one click")
            } ?? L10n.t("一键下载安装包，自动覆盖安装并重启", "Download, install, and relaunch automatically")
            DSSettingRow(L10n.t("发现新版本 v\(rel.version)", "Version \(rel.version) Available"), subtitle: sub) {
                HStack(spacing: 8) {
                    DSButton(L10n.t("跳过", "Skip"), kind: .ghost) { updater.skipAvailableVersion() }
                    DSButton(L10n.t("立即更新并重启", "Update & Relaunch"), icon: "download", kind: .primary) {
                        updater.downloadAndInstall(rel)
                    }
                }
            }
        case .downloading(let rel, let progress, let received, let total):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.t("正在下载 EasyBar v\(rel.version)…", "Downloading EasyBar v\(rel.version)…"))
                            .font(DS.font(13, .medium)).foregroundStyle(DS.text)
                        Text(Self.formatTransfer(received: received, total: total, progress: progress))
                            .font(DS.font(11.5).monospacedDigit()).foregroundStyle(DS.muted)
                    }
                    Spacer()
                    DSButton(L10n.t("取消", "Cancel"), kind: .ghost) { updater.cancelDownload() }
                }
                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(DS.accent)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        case .preparing(let rel, let stage):
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("正在校验并准备 EasyBar v\(rel.version)", "Preparing EasyBar v\(rel.version)…"))
                        .font(DS.font(13, .medium)).foregroundStyle(DS.text)
                    Text(stage).font(DS.font(11.5)).foregroundStyle(DS.muted)
                }
                Spacer()
                ProgressView().controlSize(.small)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        case .ready(let rel, _):
            let sub = updater.installOnQuitArmed
                ? L10n.t("已下载并通过签名校验，将在退出 EasyBar 时自动安装", "Downloaded and verified — scheduled to install when you quit EasyBar")
                : L10n.t("已下载并通过签名校验，可立即安装重启或退出时安装", "Downloaded and verified — ready to install now or on quit")
            DSSettingRow(L10n.t("新版本 v\(rel.version) 已就绪", "Version \(rel.version) Is Ready"), subtitle: sub) {
                HStack(spacing: 8) {
                    DSButton(L10n.t("跳过", "Skip"), kind: .ghost) { updater.skipAvailableVersion() }
                    DSButton(
                        updater.installOnQuitArmed
                            ? L10n.t("已安排退出安装", "Scheduled on Quit")
                            : L10n.t("退出时安装", "Install on Quit"),
                        kind: .secondary
                    ) {
                        updater.armInstallOnQuit()
                    }
                    DSButton(L10n.t("安装并重启", "Install & Relaunch"), icon: "download", kind: .primary) {
                        updater.installReadyUpdate(relaunch: true)
                    }
                }
            }
        case .installing(let rel, let stage):
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("正在安装 EasyBar v\(rel.version)", "Installing EasyBar v\(rel.version)…"))
                        .font(DS.font(13, .medium)).foregroundStyle(DS.text)
                    Text(stage).font(DS.font(11.5)).foregroundStyle(DS.muted)
                }
                Spacer()
                ProgressView().controlSize(.small)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        case .manualInstall(let rel, let packageURL, let reason):
            DSSettingRow(L10n.t("需要手动拖入安装", "Manual Install Required"), subtitle: reason) {
                HStack(spacing: 8) {
                    DSButton(L10n.t("在访达中显示", "Show in Finder"), icon: "folder-open", kind: .primary) {
                        NSWorkspace.shared.activateFileViewerSelecting([packageURL])
                    }
                    DSButton(L10n.t("发布页", "Release Page"), icon: "external-link", kind: .ghost) {
                        updater.openReleasePage(rel)
                    }
                }
            }
        case .failed(let message, let rel):
            DSSettingRow(L10n.t("更新失败", "Update Failed"), subtitle: message, subtitleTone: .danger) {
                HStack(spacing: 8) {
                    DSButton(L10n.t("发布页", "Release Page"), icon: "external-link", kind: .ghost) {
                        updater.openReleasePage(rel)
                    }
                    if let rel {
                        DSButton(L10n.t("重试更新", "Retry"), icon: "refresh-cw", kind: .primary) {
                            updater.downloadAndInstall(rel)
                        }
                    } else {
                        DSButton(L10n.t("重试", "Retry"), icon: "refresh-cw") { updater.checkManually() }
                    }
                }
            }
        }
    }

    @ViewBuilder private func releaseDetailBlock(_ rel: UpdateRelease) -> some View {
        let notes = rel.changelogText
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.t("更新内容", "Release Notes")).font(DS.font(12, .semibold)).foregroundStyle(DS.muted)
                Spacer()
                DSButton(L10n.t("查看完整发布页", "View on GitHub"), icon: "external-link", kind: .ghost) {
                    updater.openReleasePage(rel)
                }
            }
            if !notes.isEmpty {
                ScrollView {
                    Text(notes)
                        .font(DS.font(12))
                        .foregroundStyle(DS.text2)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous).fill(DS.surface2))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous).strokeBorder(DS.border, lineWidth: 1))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private static func formatDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = L10n.locale
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: date)
    }

    private static func formatTransfer(received: Int64, total: Int64, progress: Double) -> String {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        let r = fmt.string(fromByteCount: received)
        if total > 0 {
            let t = fmt.string(fromByteCount: total)
            return "\(r) / \(t) (\(Int((progress * 100).rounded()))%)"
        }
        return r
    }
}
