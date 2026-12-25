import Cocoa
import SwiftUI
import UniformTypeIdentifiers
import PopBarCore
import PopBarPlatform
import PopBarDesign

/// 菜单栏「今日待办」:番茄钟 + 今日待办 / 已完成历史 / 已删除回收站。
/// 外壳是 Deck 的今日页或钉住小窗;样式与系统监控 / 维护面板一致。
struct TodoView: View {
    enum Tab: Hashable { case todo, done, deleted }

    private struct UndoNotice: Identifiable {
        let id = UUID()
        let message: String
        let actionLabel: String
        let action: () -> Void
    }

    @ObservedObject var store: TodoStore
    let pomo: Pomodoro

    @State private var tab: Tab = .todo
    @State private var draft = ""
    @State private var query = ""
    @State private var editing: UUID?
    @State private var expanded: Set<UUID> = []
    @State private var showTodayDone = false
    @State private var confirmEmptyTrash = false
    @State private var confirmResetTask: DispatchWorkItem?
    @State private var undoNotice: UndoNotice?
    @State private var undoDismissTask: DispatchWorkItem?
    @State private var listWidth: CGFloat = 0
    @State private var draggingID: UUID?
    @FocusState private var addFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            PomodoroCardView(pomo: pomo, isCompact: PomodoroCardLayout.isCompact(width: listWidth))
            tabBar
            tabBody
        }
        .onGeometryChange(for: CGFloat.self) { floor($0.size.width) } action: { newWidth in
            if abs(newWidth - listWidth) >= 1 {
                listWidth = newWidth
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = undoNotice {
                undoBanner(notice)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: undoNotice?.id)
        .onAppear {
            store.reloadHistoryAsync()
            // 面板刚显示、窗口成为 key 之后再抢输入焦点
            if tab == .todo {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { addFocused = true }
            }
        }
        .onChange(of: tab) { _, next in
            if !query.isEmpty { query = "" }
            if !expanded.isEmpty { expanded.removeAll() }
            if confirmEmptyTrash { resetConfirmTrash() }
            if draggingID != nil { draggingID = nil }
            if next != .todo {
                // 异步比对磁盘指纹，不阻塞 Tab 切换动画与主线程
                store.reloadHistoryAsync()
            }
        }
    }

    // MARK: - 头部

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(TodoMarkdown.headerDateTitle(day: store.day))
                .font(.system(size: 15, weight: .semibold))
            Spacer()
            Text(headerSummary)
                .font(.system(size: 11)).foregroundStyle(SysTheme.secondary)
        }
        .padding(.horizontal, 4)
    }

    private var headerSummary: String {
        if store.done.isEmpty {
            return L10n.t("\(store.undoneCount) 项待办", "\(store.undoneCount) to do")
        }
        return L10n.t("\(store.undoneCount) 项待办 · 今日已完成 \(store.done.count)",
                      "\(store.undoneCount) to do · \(store.done.count) done today")
    }

    // MARK: - 视图切换栏

    private var tabBar: some View {
        HStack(spacing: 8) {
            DSSegmented(selection: $tab, options: [
                (.todo, tabLabel(L10n.t("待办", "To-Do"), count: store.undoneCount)),
                (.done, tabLabel(L10n.t("已完成", "Done"), count: store.allDoneCount)),
                (.deleted, tabLabel(L10n.t("已删除", "Deleted"), count: store.allDeletedCount)),
            ])
            Spacer(minLength: 0)
        }
    }

    private func tabLabel(_ title: String, count: Int) -> String {
        count > 0 ? "\(title) \(count)" : title
    }

    // MARK: - 主内容区

    @ViewBuilder
    private var tabBody: some View {
        switch tab {
        case .todo:
            addField
            todoList
        case .done:
            historyDoneView
        case .deleted:
            deletedTrashView
        }
    }

    // MARK: - 添加

    private var addField: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus.circle.fill").foregroundStyle(PanelTheme.brandColor)
            TextField(L10n.t("添加一件今天要做的事，回车确认", "Add a task for today (press Return)"), text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($addFocused)
                .onSubmit {
                    store.add(draft)
                    draft = ""
                    addFocused = true
                }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(CardBackground())
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(addFocused ? DS.accent : .clear, lineWidth: 1.5))
    }

    // MARK: - 「待办」列表 + 底部可折叠「今日已完成」

    @ViewBuilder
    private var todoList: some View {
        let undone = store.undone
        let done = store.done
        if undone.isEmpty && done.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "checklist").font(.system(size: 26)).foregroundStyle(SysTheme.tertiary)
                Text(L10n.t("今天还没有待办", "Nothing planned yet"))
                    .font(.system(size: 12)).foregroundStyle(SysTheme.secondary)
                Text(L10n.t("选中文字，点工具条上的「加入待办」也行", "Or select text anywhere and click “Add to To-Do” on the bar"))
                    .font(.system(size: 11)).foregroundStyle(SysTheme.tertiary)
                    .multilineTextAlignment(.center)
                if store.allDoneCount > 0 {
                    Button { tab = .done } label: {
                        Text(L10n.t("查看 \(store.allDoneCount) 条已完成历史", "View \(L10n.plural(store.allDoneCount, "completed item"))"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(DS.accent)
                            .padding(.top, 4)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let todayDoneExpanded = undone.isEmpty || showTodayDone
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if undone.isEmpty {
                        HStack(spacing: 8) {
                            Icon("circle-check", size: 15, color: DS.success)
                            Text(L10n.t("今天的待办已全部完成", "All caught up for today"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(DS.text2)
                            Spacer()
                        }
                        .padding(.horizontal, 10).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(DS.successSoft))
                        .padding(.top, 2)
                        .padding(.bottom, 6)
                    } else {
                        ForEach(undone) { item in
                            todoRow(item)
                                .onDrag {
                                    draggingID = item.id
                                    return NSItemProvider(object: item.id.uuidString as NSString)
                                }
                                .onDrop(
                                    of: [.text],
                                    delegate: TodoRowDropDelegate(
                                        targetID: item.id,
                                        draggingID: $draggingID,
                                        onMove: { fromID, toID in
                                            withAnimation(.easeInOut(duration: 0.14)) {
                                                store.moveUndoneItem(fromID, to: toID)
                                            }
                                        }
                                    )
                                )
                        }
                    }

                    if !done.isEmpty {
                        todayDoneHeader(doneCount: done.count, expanded: todayDoneExpanded)
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                        if todayDoneExpanded {
                            ForEach(done) { item in
                                todoRow(item)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func todayDoneHeader(doneCount: Int, expanded: Bool) -> some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { showTodayDone.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Icon(expanded ? "chevron-down" : "chevron-right", size: 12, color: DS.muted)
                    Text(L10n.t("今日已完成 \(doneCount)", "Completed Today (\(doneCount))"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DS.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Button { tab = .done } label: {
                Text(L10n.t("全部历史", "History"))
                    .font(.system(size: 11))
                    .foregroundStyle(DS.accent)
            }
            .buttonStyle(.plain)

            Text("·").font(.system(size: 11)).foregroundStyle(DS.faint)

            Button {
                let count = doneCount
                store.clearDone()
                showUndo(L10n.t("已将 \(count) 条移至「已删除」", "Moved \(L10n.plural(count, "item")) to Deleted"),
                         actionLabel: L10n.t("查看", "View")) {
                    tab = .deleted
                }
            } label: {
                Text(L10n.t("清空", "Clear"))
                    .font(.system(size: 11))
                    .foregroundStyle(DS.muted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DS.surface2.opacity(0.75)))
    }

    private func todoRow(_ item: TodoItem) -> some View {
        let truncated = TodoTextMetrics.isTruncated(
            text: item.text,
            source: item.source,
            containerWidth: listWidth,
            trailingButtons: 1
        )
        return TodoRow(
            item: item,
            editing: $editing,
            isEditing: editing == item.id,
            isExpanded: expanded.contains(item.id),
            isTruncated: truncated,
            onToggleExpand: { toggleExpand(item.id) },
            onToggle: { handleToggle(item) },
            onRename: { store.rename(item.id, to: $0) },
            onDelete: { handleDelete(item) }
        )
        .equatable()
    }

    // MARK: - 「已完成」跨天历史视图

    @ViewBuilder
    private var historyDoneView: some View {
        let allGroups = store.allDoneGroups
        let filtered = query.isEmpty ? allGroups : TodoMarkdown.filterGroups(allGroups, query: query)

        DSSearchField(L10n.t("搜索已完成的历史…", "Search completed…"), text: $query)

        if allGroups.isEmpty {
            historyEmpty(
                icon: "circle-check",
                title: L10n.t("还没有已完成的待办", "No completed items yet"),
                subtitle: L10n.t("勾选待办后会按日期归档在这里", "Checked items are archived here by day")
            )
        } else if filtered.isEmpty {
            searchEmpty
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, group in
                        Section {
                            ForEach(group.items) { item in
                                let truncated = TodoTextMetrics.isTruncated(
                                    text: item.text,
                                    source: item.source,
                                    containerWidth: listWidth,
                                    trailingButtons: 2
                                )
                                DoneHistoryRow(
                                    item: item,
                                    isExpanded: expanded.contains(item.id),
                                    isTruncated: truncated,
                                    onToggleExpand: { toggleExpand(item.id) },
                                    onReopen: {
                                        store.reopenDone(item, day: group.day)
                                        showUndo(L10n.t("已恢复到今日待办", "Restored to today’s to-dos"),
                                                 actionLabel: L10n.t("查看", "View")) {
                                            tab = .todo
                                        }
                                    },
                                    onDelete: {
                                        let targetDay = group.day
                                        store.deleteDone(item, day: targetDay)
                                        showUndo(L10n.t("已移至「已删除」", "Moved to Deleted")) {
                                            store.restoreDeleted(item, day: targetDay, asDone: true)
                                        }
                                    }
                                )
                                .equatable()
                            }
                        } header: {
                            daySectionHeader(group.day, count: group.items.count)
                                .padding(.top, idx == 0 ? 2 : 12)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - 「已删除」回收站视图

    @ViewBuilder
    private var deletedTrashView: some View {
        let allGroups = store.allDeletedGroups
        let filtered = query.isEmpty ? allGroups : TodoMarkdown.filterGroups(allGroups, query: query)

        HStack(spacing: 8) {
            DSSearchField(L10n.t("搜索已删除的待办…", "Search deleted…"), text: $query)
            if !allGroups.isEmpty {
                Button {
                    if confirmEmptyTrash {
                        resetConfirmTrash()
                        store.emptyTrash()
                    } else {
                        armConfirmTrash()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Icon("trash-2", size: 12, color: confirmEmptyTrash ? DS.onAccent : DS.danger)
                        Text(confirmEmptyTrash ? L10n.t("确认清空？", "Confirm?") : L10n.t("清空", "Empty"))
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(confirmEmptyTrash ? DS.onAccent : DS.danger)
                    .padding(.horizontal, 9)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            .fill(confirmEmptyTrash ? DS.danger : DS.dangerSoft)
                    )
                }
                .buttonStyle(DSPressStyle())
                .fixedSize()
            }
        }

        if allGroups.isEmpty {
            historyEmpty(
                icon: "trash-2",
                title: L10n.t("没有已删除的待办", "No deleted items"),
                subtitle: L10n.t("删除的待办会暂存在这里，随时可以恢复", "Deleted items stay here so you can restore them anytime")
            )
        } else if filtered.isEmpty {
            searchEmpty
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, group in
                        Section {
                            ForEach(group.items) { item in
                                let truncated = TodoTextMetrics.isTruncated(
                                    text: item.text,
                                    source: item.source,
                                    containerWidth: listWidth,
                                    trailingButtons: 2
                                )
                                DeletedHistoryRow(
                                    item: item,
                                    isExpanded: expanded.contains(item.id),
                                    isTruncated: truncated,
                                    onToggleExpand: { toggleExpand(item.id) },
                                    onRestore: {
                                        expanded.remove(item.id)
                                        store.restoreDeleted(item, day: group.day)
                                        showUndo(L10n.t("已恢复到今日待办", "Restored to today’s to-dos"),
                                                 actionLabel: L10n.t("查看", "View")) {
                                            tab = .todo
                                        }
                                    },
                                    onPurge: {
                                        expanded.remove(item.id)
                                        store.purgeDeleted(item, day: group.day)
                                    }
                                )
                                .equatable()
                            }
                        } header: {
                            daySectionHeader(group.day, count: group.items.count)
                                .padding(.top, idx == 0 ? 2 : 12)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func daySectionHeader(_ day: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(TodoMarkdown.dayDisplayTitle(day, today: store.day))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(DS.muted)
            Spacer()
            Text(L10n.t("\(count) 项", "\(count)"))
                .font(.system(size: 10.5))
                .foregroundStyle(DS.faint)
        }
        .padding(.horizontal, 6).padding(.bottom, 2)
    }

    private func historyEmpty(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            Icon(icon, size: 22, color: DS.faint)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DS.surface2))
                .padding(.bottom, 2)
            Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.text2)
            Text(subtitle).font(.system(size: 11)).foregroundStyle(DS.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var searchEmpty: some View {
        VStack(spacing: 6) {
            Icon("search", size: 20, color: DS.faint)
            Text(L10n.t("没有找到匹配的记录", "No matching items"))
                .font(.system(size: 12)).foregroundStyle(DS.muted)
            Button { query = "" } label: {
                Text(L10n.t("清空搜索", "Clear Search"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(DS.accent)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 交互辅助（撤销提示 / 二次确认）

    private func toggleExpand(_ id: UUID) {
        withAnimation(.easeInOut(duration: 0.16)) {
            if expanded.contains(id) {
                expanded.remove(id)
            } else {
                expanded.insert(id)
            }
        }
    }

    private func handleToggle(_ item: TodoItem) {
        let wasDone = item.done
        store.toggle(item.id)
        if !wasDone {
            showUndo(L10n.t("已完成，可在「已完成」查看", "Marked as done — view in Done")) {
                store.toggle(item.id)
            }
        }
    }

    private func handleDelete(_ item: TodoItem) {
        let wasDone = item.done
        let targetDay = store.day
        expanded.remove(item.id)
        guard let trashed = store.remove(item.id) else { return }
        showUndo(L10n.t("已移至「已删除」", "Moved to Deleted")) {
            store.restoreDeleted(trashed, day: targetDay, asDone: wasDone)
        }
    }

    private func showUndo(_ message: String, actionLabel: String = L10n.t("撤销", "Undo"), action: @escaping () -> Void) {
        undoDismissTask?.cancel()
        undoNotice = UndoNotice(message: message, actionLabel: actionLabel, action: action)
        let work = DispatchWorkItem { undoNotice = nil }
        undoDismissTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.6, execute: work)
    }

    private func undoBanner(_ notice: UndoNotice) -> some View {
        HStack(spacing: 10) {
            Text(notice.message)
                .font(.system(size: 11.5))
                .foregroundStyle(DS.text)
                .lineLimit(1)
            Button {
                undoDismissTask?.cancel()
                undoNotice = nil
                notice.action()
            } label: {
                Text(notice.actionLabel)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(DS.accent)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(
            Capsule()
                .fill(DS.surface)
                .shadow(color: DS.shadow.opacity(0.45), radius: 8, y: 3)
        )
        .overlay(Capsule().strokeBorder(DS.borderStrong, lineWidth: 1))
    }

    private func armConfirmTrash() {
        confirmResetTask?.cancel()
        confirmEmptyTrash = true
        let work = DispatchWorkItem { confirmEmptyTrash = false }
        confirmResetTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    private func resetConfirmTrash() {
        confirmResetTask?.cancel()
        confirmResetTask = nil
        confirmEmptyTrash = false
    }
}

// MARK: - 独立番茄钟卡片（隔离每秒 tick，不触发下方待办列表重绘）

enum PomodoroCardLayout {
    static let compactBreakpoint: CGFloat = 460
    static func isCompact(width: CGFloat) -> Bool {
        width < compactBreakpoint
    }
}

private struct PomodoroCardView: View {
    @ObservedObject var pomo: Pomodoro
    let isCompact: Bool

    var body: some View {
        HStack(spacing: 14) {
            timerDial
            if isCompact {
                VStack(alignment: .leading, spacing: 8) {
                    timerStatus
                    timerControls
                }
            } else {
                HStack(spacing: 16) {
                    timerStatus.fixedSize()
                    Spacer(minLength: 8)
                    timerControls.fixedSize()
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardBackground())
    }

    private var timerDial: some View {
        ZStack {
            Circle().stroke(SysTheme.track, lineWidth: 5)
            Circle().trim(from: 0, to: pomo.progress)
                .stroke(pomo.phase == .focus ? PanelTheme.brandColor : SysTheme.mem,
                        style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.25), value: pomo.progress)
            Text(PomodoroMath.format(pomo.remaining))
                .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
        }
        .frame(width: 66, height: 66)
    }

    private var timerStatus: some View {
        HStack(spacing: 6) {
            Text(pomo.phase == .focus ? L10n.t("专注", "Focus") : L10n.t("休息", "Break"))
                .font(.system(size: 13, weight: .semibold))
            Text(L10n.t("今天 \(pomo.todayCount) 轮", "\(pomo.todayCount) today"))
                .font(.system(size: 11)).foregroundStyle(SysTheme.secondary)
        }
    }

    private var timerControls: some View {
        HStack(spacing: 8) {
            pill(pomo.running ? L10n.t("暂停", "Pause") : (pomo.started ? L10n.t("继续", "Resume") : L10n.t("开始", "Start")),
                 symbol: pomo.running ? "pause.fill" : "play.fill", prominent: true) { pomo.toggle() }
            pill(L10n.t("重置", "Reset"), symbol: "arrow.counterclockwise") { pomo.reset() }
                .disabled(!pomo.started)
            pill(pomo.phase == .focus ? L10n.t("去休息", "Break") : L10n.t("去专注", "Focus"),
                 symbol: "forward.end.fill") { pomo.switchPhase() }
        }
    }

    private func pill(_ title: String, symbol: String, prominent: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9, weight: .bold))
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .foregroundStyle(prominent ? DS.onAccent : DS.text)
            .background(Capsule().fill(prominent ? DS.accent : SysTheme.track))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 文本宽度缓存（替代每行双 Text + 双 onGeometryChange，彻底消除滚动布局反馈循环）

@MainActor
private enum TodoTextMetrics {
    private static let bodyAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13)]
    private static let sourceAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10)]
    private static let bodyCache: NSCache<NSString, NSNumber> = {
        let c = NSCache<NSString, NSNumber>()
        c.countLimit = 1024
        return c
    }()
    private static let sourceCache: NSCache<NSString, NSNumber> = {
        let c = NSCache<NSString, NSNumber>()
        c.countLimit = 256
        return c
    }()

    static func bodyWidth(_ text: String) -> CGFloat {
        let key = text as NSString
        if let cached = bodyCache.object(forKey: key) {
            return CGFloat(cached.doubleValue)
        }
        let width = ceil(key.size(withAttributes: bodyAttrs).width)
        bodyCache.setObject(NSNumber(value: Double(width)), forKey: key)
        return width
    }

    static func sourcePillWidth(_ source: String?) -> CGFloat {
        guard let source, !source.isEmpty else { return 0 }
        let key = source as NSString
        let textWidth: CGFloat
        if let cached = sourceCache.object(forKey: key) {
            textWidth = CGFloat(cached.doubleValue)
        } else {
            textWidth = ceil(key.size(withAttributes: sourceAttrs).width)
            sourceCache.setObject(NSNumber(value: Double(textWidth)), forKey: key)
        }
        // horizontal padding 5 * 2 + spacing 6
        return textWidth + 16
    }

    static func isTruncated(text: String, source: String?, containerWidth: CGFloat, trailingButtons: Int) -> Bool {
        guard containerWidth > 120 else { return false }
        // 行左右内边距 16 + 左侧图标(16)与间距(9) + 右侧按钮区与间距 + 展开小箭头预留(16)
        let trailingReserved: CGFloat = trailingButtons == 1 ? (18 + 9) : (22 * 2 + 6 + 9)
        let reserved: CGFloat = 16 + 25 + trailingReserved + sourcePillWidth(source) + 16
        let available = containerWidth - reserved
        guard available > 20 else { return true }
        return bodyWidth(text) > available
    }
}

// MARK: - 拖拽排序委托

private struct TodoRowDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggingID: UUID?
    let onMove: (UUID, UUID) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragged = draggingID, dragged != targetID else { return }
        onMove(dragged, targetID)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }
}

// MARK: - 行组件

private struct ExpandableTodoText: View, Equatable {
    let text: String
    let source: String?
    let strikethrough: Bool
    let textColor: Color
    let isExpanded: Bool
    let isTruncated: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text
            && lhs.source == rhs.source
            && lhs.strikethrough == rhs.strikethrough
            && lhs.isExpanded == rhs.isExpanded
            && lhs.isTruncated == rhs.isTruncated
    }

    var body: some View {
        if isExpanded {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .top, spacing: 6) {
                    Text(text)
                        .font(.system(size: 13))
                        .strikethrough(strikethrough)
                        .foregroundStyle(textColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.up")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(SysTheme.secondary)
                        .padding(.top, 4)
                }
                if let s = source, !s.isEmpty {
                    Text(L10n.t("来自 \(s)", "From \(s)"))
                        .font(.system(size: 10))
                        .foregroundStyle(SysTheme.tertiary)
                }
            }
        } else {
            HStack(alignment: .center, spacing: 6) {
                Text(text)
                    .font(.system(size: 13))
                    .strikethrough(strikethrough)
                    .foregroundStyle(textColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let s = source, !s.isEmpty {
                    Text(s)
                        .font(.system(size: 10))
                        .foregroundStyle(SysTheme.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(SysTheme.track.opacity(0.75)))
                        .lineLimit(1)
                        .fixedSize()
                }
                if isTruncated {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(SysTheme.tertiary.opacity(0.65))
                }
            }
        }
    }
}

private struct TodoRow: View, Equatable {
    let item: TodoItem
    @Binding var editing: UUID?
    let isEditing: Bool
    let isExpanded: Bool
    let isTruncated: Bool
    let onToggleExpand: () -> Void
    let onToggle: () -> Void
    let onRename: (String) -> Void
    let onDelete: () -> Void
    @State private var text = ""
    @State private var hover = false
    @FocusState private var editFocused: Bool

    static func == (lhs: TodoRow, rhs: TodoRow) -> Bool {
        lhs.item == rhs.item
            && lhs.isEditing == rhs.isEditing
            && lhs.isExpanded == rhs.isExpanded
            && lhs.isTruncated == rhs.isTruncated
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Button(action: onToggle) {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(item.done ? PanelTheme.brandColor : SysTheme.tertiary)
                    .frame(height: 18)
            }
            .buttonStyle(.plain)

            if isEditing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($editFocused)
                    .onSubmit { commit() }
                    .onExitCommand { editing = nil }
                    .onAppear {
                        text = item.text
                        editFocused = true
                    }
            } else {
                ExpandableTodoText(
                    text: item.text,
                    source: item.source,
                    strikethrough: item.done,
                    textColor: item.done ? SysTheme.secondary : Color.primary,
                    isExpanded: isExpanded,
                    isTruncated: isTruncated
                )
                .equatable()
                .frame(minHeight: 18)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { editing = item.id }
                .onTapGesture(count: 1) {
                    if isExpanded || isTruncated { onToggleExpand() }
                }
            }

            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(SysTheme.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hover ? 1 : 0)
            .help(L10n.t("移至已删除", "Move to Deleted"))
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(hover ? SysTheme.track : (isExpanded ? SysTheme.track.opacity(0.55) : Color.clear))
        )
        .overlay {
            if isExpanded {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(DS.border.opacity(0.7), lineWidth: 1)
            }
        }
        .onHover { hover = $0 }
        .contextMenu {
            if isExpanded || isTruncated {
                Button(isExpanded ? L10n.t("收起", "Collapse") : L10n.t("展开", "Expand"), action: onToggleExpand)
            }
            Button(L10n.t("编辑", "Edit")) { editing = item.id }
            Button(L10n.t("复制", "Copy")) { PasteboardGuard.write(item.text) }
            Divider()
            Button(L10n.t("删除", "Delete"), role: .destructive, action: onDelete)
        }
    }

    private func commit() {
        onRename(text)
        editing = nil
    }
}

private struct DoneHistoryRow: View, Equatable {
    let item: TodoItem
    let isExpanded: Bool
    let isTruncated: Bool
    let onToggleExpand: () -> Void
    let onReopen: () -> Void
    let onDelete: () -> Void
    @State private var hover = false

    static func == (lhs: DoneHistoryRow, rhs: DoneHistoryRow) -> Bool {
        lhs.item == rhs.item
            && lhs.isExpanded == rhs.isExpanded
            && lhs.isTruncated == rhs.isTruncated
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Button(action: onReopen) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(PanelTheme.brandColor.opacity(0.85))
                    .frame(height: 18)
            }
            .buttonStyle(.plain)
            .help(L10n.t("恢复到待办", "Restore to To-Do"))

            ExpandableTodoText(
                text: item.text,
                source: item.source,
                strikethrough: true,
                textColor: SysTheme.secondary,
                isExpanded: isExpanded,
                isTruncated: isTruncated
            )
            .equatable()
            .frame(minHeight: 18)
            .contentShape(Rectangle())
            .onTapGesture {
                if isExpanded || isTruncated { onToggleExpand() }
            }

            HStack(spacing: 6) {
                Button(action: onReopen) {
                    Icon("rotate-ccw", size: 13, color: DS.muted)
                        .frame(width: 22, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("恢复到待办", "Restore to To-Do"))

                Button(action: onDelete) {
                    Icon("trash-2", size: 13, color: DS.muted)
                        .frame(width: 22, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("移至已删除", "Move to Deleted"))
            }
            .opacity(hover ? 1 : 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(hover ? SysTheme.track : (isExpanded ? SysTheme.track.opacity(0.55) : Color.clear))
        )
        .overlay {
            if isExpanded {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(DS.border.opacity(0.7), lineWidth: 1)
            }
        }
        .onHover { hover = $0 }
        .contextMenu {
            if isExpanded || isTruncated {
                Button(isExpanded ? L10n.t("收起", "Collapse") : L10n.t("展开", "Expand"), action: onToggleExpand)
            }
            Button(L10n.t("恢复到待办", "Restore to To-Do"), action: onReopen)
            Button(L10n.t("复制", "Copy")) { PasteboardGuard.write(item.text) }
            Divider()
            Button(L10n.t("移至已删除", "Move to Deleted"), role: .destructive, action: onDelete)
        }
    }
}

private struct DeletedHistoryRow: View, Equatable {
    let item: TodoItem
    let isExpanded: Bool
    let isTruncated: Bool
    let onToggleExpand: () -> Void
    let onRestore: () -> Void
    let onPurge: () -> Void
    @State private var hover = false

    static func == (lhs: DeletedHistoryRow, rhs: DeletedHistoryRow) -> Bool {
        lhs.item == rhs.item
            && lhs.isExpanded == rhs.isExpanded
            && lhs.isTruncated == rhs.isTruncated
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Icon("trash-2", size: 13, color: DS.faint)
                .frame(width: 16, height: 18)

            ExpandableTodoText(
                text: item.text,
                source: item.source,
                strikethrough: true,
                textColor: DS.muted,
                isExpanded: isExpanded,
                isTruncated: isTruncated
            )
            .equatable()
            .frame(minHeight: 18)
            .contentShape(Rectangle())
            .onTapGesture {
                if isExpanded || isTruncated { onToggleExpand() }
            }

            HStack(spacing: 6) {
                Button(action: onRestore) {
                    Icon("rotate-ccw", size: 13, color: DS.accent)
                        .frame(width: 22, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("恢复到今日待办", "Restore to Today"))

                Button(action: onPurge) {
                    Icon("x", size: 13, color: DS.danger)
                        .frame(width: 22, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("彻底删除", "Delete Permanently"))
            }
            .opacity(hover ? 1 : 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(hover ? SysTheme.track : (isExpanded ? SysTheme.track.opacity(0.55) : Color.clear))
        )
        .overlay {
            if isExpanded {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(DS.border.opacity(0.7), lineWidth: 1)
            }
        }
        .onHover { hover = $0 }
        .contextMenu {
            if isExpanded || isTruncated {
                Button(isExpanded ? L10n.t("收起", "Collapse") : L10n.t("展开", "Expand"), action: onToggleExpand)
            }
            Button(L10n.t("恢复到今日待办", "Restore to Today"), action: onRestore)
            Button(L10n.t("复制", "Copy")) { PasteboardGuard.write(item.text) }
            Divider()
            Button(L10n.t("彻底删除", "Delete Permanently"), role: .destructive, action: onPurge)
        }
    }
}
