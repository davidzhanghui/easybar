import Cocoa
import UserNotifications
import PopBarCore
import PopBarPlatform
import PopBarDesign

/// 今日待办的数据层:一天一个 Markdown 文件,每次改动立即原子写盘;
/// 面板每次打开都会重读磁盘,所以在编辑器 / 网盘里改文件也算数。
@MainActor
final class TodoStore: ObservableObject {
    static let shared = TodoStore()
    static let changed = Notification.Name("PopBarTodoChanged")

    private struct HistoryFileStamp: Equatable, Sendable {
        let name: String
        let mtime: TimeInterval
        let size: Int64
    }

    private struct HistorySnapshot: Sendable {
        let directoryPath: String
        let day: String
        let stamps: [HistoryFileStamp]
        let doneGroups: [TodoDayGroup]
        let deletedGroups: [TodoDayGroup]
        let updatedCache: [String: (stamp: HistoryFileStamp, doc: TodoDoc)]
    }

    @Published private(set) var items: [TodoItem] = []
    @Published private(set) var deleted: [TodoItem] = []
    @Published private(set) var pastDoneGroups: [TodoDayGroup] = []
    @Published private(set) var pastDeletedGroups: [TodoDayGroup] = []

    /// 预计算的派生快照，避免 SwiftUI 渲染期重复 filter / reduce
    private(set) var undone: [TodoItem] = []
    private(set) var done: [TodoItem] = []
    private(set) var undoneCount: Int = 0
    private(set) var allDoneGroups: [TodoDayGroup] = []
    private(set) var allDeletedGroups: [TodoDayGroup] = []
    private(set) var allDoneCount: Int = 0
    private(set) var allDeletedCount: Int = 0

    private var extras: [String] = []
    private var lastCreatedAt: Int64 = 0
    private(set) var day = TodoMarkdown.dayKey()

    /// 历史文件指纹与按天解析缓存：切 Tab 或重新进入页面时若磁盘无变化直接零开销跳过
    private var historyDirectoryPath: String = ""
    private var historyDay: String = ""
    private var historyStamps: [HistoryFileStamp] = []
    private var dayDocCache: [String: (stamp: HistoryFileStamp, doc: TodoDoc)] = [:]
    private var historyReloadTask: Task<Void, Never>?

    private func nextCreatedAt() -> Int64 {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let maxExisting = (items + deleted).compactMap(\.createdAt).max() ?? 0
        let ts = max(now, max(lastCreatedAt, maxExisting) + 1)
        lastCreatedAt = ts
        return ts
    }

    private func rebuildDerived() {
        var u: [TodoItem] = []
        var d: [TodoItem] = []
        u.reserveCapacity(items.count)
        for it in items {
            if it.done { d.append(it) } else { u.append(it) }
        }
        undone = u
        done = d
        undoneCount = u.count

        var doneGroups: [TodoDayGroup] = []
        doneGroups.reserveCapacity(pastDoneGroups.count + (d.isEmpty ? 0 : 1))
        if !d.isEmpty { doneGroups.append(TodoDayGroup(day: day, items: d)) }
        doneGroups.append(contentsOf: pastDoneGroups)
        allDoneGroups = doneGroups
        allDoneCount = d.count + pastDoneGroups.reduce(0) { $0 + $1.items.count }

        var deletedGroups: [TodoDayGroup] = []
        deletedGroups.reserveCapacity(pastDeletedGroups.count + (deleted.isEmpty ? 0 : 1))
        if !deleted.isEmpty { deletedGroups.append(TodoDayGroup(day: day, items: deleted)) }
        deletedGroups.append(contentsOf: pastDeletedGroups)
        allDeletedGroups = deletedGroups
        allDeletedCount = deleted.count + pastDeletedGroups.reduce(0) { $0 + $1.items.count }
    }

    // MARK: - 位置

    /// 配置的目录;空则用 Application Support/EasyBar/todo
    static func directory(for config: TodoConfig = ConfigStore.shared.config.todo) -> URL {
        let raw = config.dir.trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { return PopBarConfig.directoryURL.appendingPathComponent("todo") }
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
    }

    private var directory: URL { Self.directory() }
    private func fileURL(_ day: String) -> URL { directory.appendingPathComponent("\(day).md") }

    // MARK: - 加载 / 顺延

    /// 跨天时切到新的一天;重读磁盘;今天的文件还不存在时把前几天没做完的顺延进来
    func reload() {
        day = TodoMarkdown.dayKey()
        let fm = FileManager.default
        let today = fileURL(day)
        if fm.fileExists(atPath: today.path) {
            apply(read(today))
        } else if ConfigStore.shared.config.todo.carryOver {
            carryOverIntoToday()
        } else {
            apply(TodoDoc())
        }
        reloadHistory()
    }

    /// 扫描往日 YYYY-MM-DD.md（最多 90 天，按日期倒序），汇总历史已完成与已删除（带文件 mtime/size 缓存与稳定 UUID 复用）
    func reloadHistory(limitDays: Int = 90) {
        historyReloadTask?.cancel()
        historyReloadTask = nil
        let dir = directory
        let currentDay = day
        let sameContext = (historyDirectoryPath == dir.path && historyDay == currentDay)
        let prevCache = (historyDirectoryPath == dir.path) ? dayDocCache : [:]
        let prevStamps = sameContext ? historyStamps : nil
        if let snap = Self.scanHistory(directory: dir, beforeDay: currentDay, limitDays: limitDays,
                                       previousStamps: prevStamps, previousCache: prevCache) {
            applyHistorySnapshot(snap)
        }
    }

    /// 异步刷新历史已完成/已删除（供 Tab 切换与界面显示调用，不阻塞主线程与切换动画）
    func reloadHistoryAsync(limitDays: Int = 90) {
        historyReloadTask?.cancel()
        let dir = directory
        let currentDay = day
        let sameContext = (historyDirectoryPath == dir.path && historyDay == currentDay)
        let prevCache = (historyDirectoryPath == dir.path) ? dayDocCache : [:]
        let prevStamps = sameContext ? historyStamps : nil
        historyReloadTask = Task.detached(priority: .userInitiated) {
            let snap = Self.scanHistory(directory: dir, beforeDay: currentDay, limitDays: limitDays,
                                        previousStamps: prevStamps, previousCache: prevCache)
            guard !Task.isCancelled, let snap else { return }
            await MainActor.run { [weak self] in
                guard let self, self.directory.path == snap.directoryPath, self.day == snap.day else { return }
                self.applyHistorySnapshot(snap)
            }
        }
    }

    nonisolated private static func scanHistory(
        directory: URL,
        beforeDay currentDay: String,
        limitDays: Int,
        previousStamps: [HistoryFileStamp]?,
        previousCache: [String: (stamp: HistoryFileStamp, doc: TodoDoc)]
    ) -> HistorySnapshot? {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { TodoMarkdown.isDayFile($0) && String($0.dropLast(3)) < currentDay }
            .sorted(by: >)
            .prefix(limitDays)

        var stamps: [HistoryFileStamp] = []
        stamps.reserveCapacity(names.count)
        for name in names {
            let path = directory.appendingPathComponent(name).path
            let attrs = try? fm.attributesOfItem(atPath: path)
            let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            stamps.append(HistoryFileStamp(name: name, mtime: mtime, size: size))
        }

        if let previousStamps, stamps == previousStamps {
            return nil
        }

        var updatedCache: [String: (stamp: HistoryFileStamp, doc: TodoDoc)] = [:]
        updatedCache.reserveCapacity(stamps.count)
        var doneGroups: [TodoDayGroup] = []
        var deletedGroups: [TodoDayGroup] = []

        for stamp in stamps {
            let dayStr = String(stamp.name.dropLast(3))
            let doc: TodoDoc
            if let cached = previousCache[dayStr], cached.stamp == stamp {
                doc = cached.doc
            } else {
                let url = directory.appendingPathComponent(stamp.name)
                doc = TodoMarkdown.parse((try? String(contentsOf: url, encoding: .utf8)) ?? "")
            }
            updatedCache[dayStr] = (stamp, doc)

            let doneItems = doc.items.filter { $0.done }
            if !doneItems.isEmpty {
                doneGroups.append(TodoDayGroup(day: dayStr, items: doneItems))
            }
            if !doc.deleted.isEmpty {
                deletedGroups.append(TodoDayGroup(day: dayStr, items: doc.deleted))
            }
        }

        return HistorySnapshot(
            directoryPath: directory.path,
            day: currentDay,
            stamps: stamps,
            doneGroups: doneGroups,
            deletedGroups: deletedGroups,
            updatedCache: updatedCache
        )
    }

    private func applyHistorySnapshot(_ snap: HistorySnapshot) {
        historyDirectoryPath = snap.directoryPath
        historyDay = snap.day
        historyStamps = snap.stamps
        dayDocCache = snap.updatedCache

        let mergedDone = Self.mergeStableGroups(old: pastDoneGroups, new: snap.doneGroups)
        let mergedDeleted = Self.mergeStableGroups(old: pastDeletedGroups, new: snap.deletedGroups)
        let doneChanged = mergedDone != pastDoneGroups
        let deletedChanged = mergedDeleted != pastDeletedGroups
        if doneChanged { pastDoneGroups = mergedDone }
        if deletedChanged { pastDeletedGroups = mergedDeleted }
        if doneChanged || deletedChanged {
            rebuildDerived()
        }
    }

    /// 复用已有历史条目的 UUID，避免重新扫描磁盘时导致 SwiftUI 列表行整体销毁重建
    private static func mergeStableGroups(old: [TodoDayGroup], new: [TodoDayGroup]) -> [TodoDayGroup] {
        let oldByDay = Dictionary(uniqueKeysWithValues: old.map { ($0.day, $0.items) })
        return new.map { group in
            guard var pool = oldByDay[group.day], !pool.isEmpty else { return group }
            let mergedItems = group.items.map { item -> TodoItem in
                if let idx = pool.firstIndex(where: {
                    $0.text == item.text && $0.source == item.source && $0.done == item.done && $0.createdAt == item.createdAt
                }) ?? pool.firstIndex(where: { $0.text == item.text && $0.source == item.source }) {
                    let kept = pool.remove(at: idx)
                    var updated = item
                    updated.id = kept.id
                    return updated
                }
                return item
            }
            return TodoDayGroup(day: group.day, items: mergedItems)
        }
    }

    private func read(_ url: URL) -> TodoDoc {
        TodoMarkdown.parse((try? String(contentsOf: url, encoding: .utf8)) ?? "")
    }

    private func apply(_ doc: TodoDoc) {
        // 保留已有条目的 id,避免 SwiftUI 列表整体重建丢失编辑状态
        var pool = items
        let nextItems = doc.items.map { new in
            if let i = pool.firstIndex(where: { $0.text == new.text }) {
                var kept = pool.remove(at: i)
                kept.done = new.done
                kept.source = new.source
                kept.rid = new.rid
                kept.createdAt = new.createdAt
                return kept
            }
            return new
        }
        var delPool = deleted
        let nextDeleted = doc.deleted.map { new in
            if let i = delPool.firstIndex(where: { $0.text == new.text && $0.source == new.source }) {
                var kept = delPool.remove(at: i)
                kept.createdAt = new.createdAt
                return kept
            }
            return new
        }
        extras = doc.extras
        if nextItems != items { items = nextItems }
        if nextDeleted != deleted { deleted = nextDeleted }
        rebuildDerived()
    }

    private func carryOverIntoToday() {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { TodoMarkdown.isDayFile($0) && String($0.dropLast(3)) < day }
            .sorted(by: >)
            .prefix(30)       // 最多回看 30 天
        var carried: [TodoItem] = []
        var rewrites: [(URL, String)] = []
        for n in names {
            let url = directory.appendingPathComponent(n)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let r = TodoMarkdown.carry(from: text)
            if !r.carried.isEmpty { carried += r.carried; rewrites.append((url, r.rewritten)) }
        }
        carried = TodoOrder.sortDescending(carried)
        apply(TodoDoc(items: carried, extras: []))
        guard !carried.isEmpty else { return }
        // 先写今天,成功后再改旧文件,中途失败也不会丢任务
        if save() { for (url, text) in rewrites { try? text.write(to: url, atomically: true, encoding: .utf8) } }
    }

    // MARK: - 修改

    func add(_ text: String, source: String? = nil) {
        let t = TodoMarkdown.oneLine(text)
        guard !t.isEmpty else { return }
        reload()      // 先对齐磁盘与日期,再倒序插到最前
        let item = TodoItem(text: String(t.prefix(300)), source: source, createdAt: nextCreatedAt())
        items.insert(item, at: 0)
        rebuildDerived()
        save()
    }

    func toggle(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].done.toggle()
        rebuildDerived()
        save()
    }

    func rename(_ id: UUID, to text: String) {
        let t = TodoMarkdown.oneLine(text)
        guard let i = items.firstIndex(where: { $0.id == id }), !t.isEmpty else { return }
        items[i].text = t
        rebuildDerived()
        save()
    }

    /// 软删除：移入当日已删除列表（`- [-]`），同步通知提醒事项删除未完成提醒
    @discardableResult
    func remove(_ id: UUID) -> TodoItem? {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return nil }
        var removed = items.remove(at: idx)
        if let rid = removed.rid { RemindersSync.noteDeleted(rid) }
        removed.done = false
        removed.rid = nil
        deleted.insert(removed, at: 0)
        rebuildDerived()
        save()
        return removed
    }

    /// 清空今日已完成：移入当日已删除列表，避免误清空找不回
    func clearDone() {
        let finished = items.filter { $0.done }
        guard !finished.isEmpty else { return }
        let trashed = finished.map { TodoItem(id: $0.id, text: $0.text, done: false, source: $0.source, rid: nil, createdAt: $0.createdAt) }
        deleted.insert(contentsOf: trashed, at: 0)
        items.removeAll { $0.done }
        rebuildDerived()
        save()
    }

    // MARK: - 历史已完成 / 已删除管理

    /// 把某条已完成项重新打开为待办（今天直接取消勾选；往日则从旧文件移出并恢复到今日待办）
    func reopenDone(_ item: TodoItem, day targetDay: String) {
        if targetDay == day {
            toggle(item.id)
            return
        }
        var reopenedItem: TodoItem?
        guard mutatePastDay(targetDay, { doc in
            guard let i = doc.items.firstIndex(where: { $0.done && $0.text == item.text && $0.source == item.source }) else {
                return false
            }
            reopenedItem = doc.items.remove(at: i)
            return true
        }), let kept = reopenedItem else { return }
        reload()
        TodoOrder.insert(TodoItem(text: kept.text, done: false, source: kept.source, createdAt: kept.createdAt), into: &items)
        rebuildDerived()
        save()
        reloadHistory()
    }

    /// 把某条已完成项移入已删除（今天直接软删除；往日则在旧文件里移至 `- [-]`）
    func deleteDone(_ item: TodoItem, day targetDay: String) {
        if targetDay == day {
            remove(item.id)
            return
        }
        guard mutatePastDay(targetDay, { doc in
            guard let i = doc.items.firstIndex(where: { $0.done && $0.text == item.text && $0.source == item.source }) else {
                return false
            }
            let removed = doc.items.remove(at: i)
            doc.deleted.insert(TodoItem(text: removed.text, done: false, source: removed.source, rid: nil, createdAt: removed.createdAt), at: 0)
            return true
        }) else { return }
        reloadHistory()
    }

    /// 从「已删除」恢复到今日待办（支持指定恢复为已完成，用于撤销删除已完成项）
    func restoreDeleted(_ item: TodoItem, day targetDay: String, asDone: Bool = false) {
        if targetDay == day {
            if let i = deleted.firstIndex(where: { $0.id == item.id })
                ?? deleted.firstIndex(where: { $0.text == item.text && $0.source == item.source }) {
                let kept = deleted.remove(at: i)
                TodoOrder.insert(TodoItem(id: kept.id, text: kept.text, done: asDone, source: kept.source, createdAt: kept.createdAt), into: &items)
                rebuildDerived()
                save()
            }
            return
        }
        var restoredItem: TodoItem?
        guard mutatePastDay(targetDay, { doc in
            guard let i = doc.deleted.firstIndex(where: { $0.text == item.text && $0.source == item.source }) else {
                return false
            }
            restoredItem = doc.deleted.remove(at: i)
            return true
        }), let kept = restoredItem else { return }
        reload()
        TodoOrder.insert(TodoItem(text: kept.text, done: asDone, source: kept.source, createdAt: kept.createdAt), into: &items)
        rebuildDerived()
        save()
        reloadHistory()
    }

    /// 彻底删除回收站里的某一条（不可恢复）
    func purgeDeleted(_ item: TodoItem, day targetDay: String) {
        if targetDay == day {
            if let i = deleted.firstIndex(where: { $0.id == item.id })
                ?? deleted.firstIndex(where: { $0.text == item.text && $0.source == item.source }) {
                deleted.remove(at: i)
                rebuildDerived()
                save()
            }
            return
        }
        guard mutatePastDay(targetDay, { doc in
            guard let i = doc.deleted.firstIndex(where: { $0.text == item.text && $0.source == item.source }) else {
                return false
            }
            doc.deleted.remove(at: i)
            return true
        }) else { return }
        reloadHistory()
    }

    /// 清空全部已删除记录（包括今日与往日文件里的 `- [-]`）
    func emptyTrash() {
        if !deleted.isEmpty {
            deleted.removeAll()
            rebuildDerived()
            save()
        }
        let pastDays = pastDeletedGroups.map { $0.day }
        for d in pastDays {
            _ = mutatePastDay(d) { doc in
                guard !doc.deleted.isEmpty else { return false }
                doc.deleted.removeAll()
                return true
            }
        }
        reloadHistory()
    }

    /// 修改某个往日 Markdown 文件并原子写回
    private func mutatePastDay(_ targetDay: String, _ edit: (inout TodoDoc) -> Bool) -> Bool {
        let url = fileURL(targetDay)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        var doc = read(url)
        guard edit(&doc) else { return false }
        let text = TodoMarkdown.render(day: targetDay, doc: doc)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            dayDocCache.removeValue(forKey: targetDay)
            historyStamps.removeAll()
            return true
        } catch {
            NSLog("PopBar todo past-day save failed (\(targetDay)): \(error)")
            return false
        }
    }

    /// 拖拽排序只发生在「未完成」区;已完成保持在后
    func moveUndone(from: IndexSet, to: Int) {
        var u = undone
        u.move(fromOffsets: from, toOffset: to)
        items = u + done
        rebuildDerived()
        save()
    }

    /// 将拖拽中的未完成条目移动到目标条目所在位置
    func moveUndoneItem(_ draggedID: UUID, to targetID: UUID) {
        guard draggedID != targetID,
              let fromIndex = undone.firstIndex(where: { $0.id == draggedID }),
              let toIndex = undone.firstIndex(where: { $0.id == targetID })
        else { return }
        moveUndone(from: IndexSet(integer: fromIndex), to: toIndex > fromIndex ? toIndex + 1 : toIndex)
    }

    /// 同步层回写(导入 / 拉取 / 关联 rid):静默落盘,不再触发新一轮同步
    func syncUpdate(_ newItems: [TodoItem]) {
        items = newItems
        rebuildDerived()
        save(notify: false)
    }

    @discardableResult
    private func save(notify: Bool = true) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let text = TodoMarkdown.render(day: day, doc: TodoDoc(items: items, deleted: deleted, extras: extras))
            try text.write(to: fileURL(day), atomically: true, encoding: .utf8)
        } catch {
            NSLog("PopBar todo save failed: \(error)")
            return false
        }
        if notify { NotificationCenter.default.post(name: Self.changed, object: nil) }
        return true
    }
}

// MARK: - 番茄钟

/// 番茄钟:基于结束时间戳计时(休眠 / 卡顿不漂移),只在运行时才有 1s Timer,空闲 CPU ≈ 0。
@MainActor
final class Pomodoro: ObservableObject {
    static let shared = Pomodoro()
    static let ticked = Notification.Name("PopBarPomodoroTicked")

    enum Phase { case focus, rest }

    @Published private(set) var phase: Phase = .focus
    @Published private(set) var running = false
    @Published private(set) var remaining: Int
    @Published private(set) var todayCount: Int = 0

    private var endDate: Date?
    private var timer: Timer?
    private static let countsKey = "PopBarPomodoroCounts"

    private init() {
        remaining = ConfigStore.shared.config.todo.focusMinutes * 60
        todayCount = Self.counts()[TodoMarkdown.dayKey()] ?? 0
    }

    /// 本阶段的总秒数
    var total: Int {
        let c = ConfigStore.shared.config.todo
        return (phase == .focus ? c.focusMinutes : c.breakMinutes) * 60
    }

    /// 已开始(运行中或暂停中)
    var started: Bool { running || remaining != total }

    var progress: Double { total == 0 ? 0 : 1 - Double(remaining) / Double(total) }

    func start() {
        guard !running else { return }
        if remaining <= 0 { remaining = total }
        endDate = Date().addingTimeInterval(TimeInterval(remaining))
        running = true
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        timer = t
        post()
    }

    func pause() {
        guard running else { return }
        if let end = endDate {
            remaining = PomodoroMath.remainingSeconds(until: end)
        }
        stopTimer()
        post()
    }

    func toggle() { running ? pause() : start() }

    /// 放弃当前阶段,回到本阶段的满时长
    func reset() {
        stopTimer()
        remaining = total
        post()
    }

    /// 跳到另一个阶段(专注 ↔ 休息),不计入完成数；进入休息时自动开始倒计时
    func switchPhase() {
        stopTimer()
        phase = phase == .focus ? .rest : .focus
        remaining = total
        if phase == .rest {
            start()
        } else {
            post()
        }
    }

    /// 配置里改了时长:没开始计时就同步显示
    func applyConfig() {
        if !started { remaining = total }
    }

    /// 跨天时同步当日已完成轮数
    func refreshTodayCount() {
        let count = Self.counts()[TodoMarkdown.dayKey()] ?? 0
        if count != todayCount { todayCount = count }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        endDate = nil
        running = false
    }

    private func tick() {
        guard let end = endDate else { return }
        let next = PomodoroMath.remainingSeconds(until: end)
        guard next != remaining else { return }
        remaining = next
        if remaining == 0 { finish() } else { post() }
    }

    private func finish() {
        stopTimer()
        let finishedFocus = phase == .focus
        if finishedFocus { CalendarLog.logFocus(minutes: total / 60, endedAt: Date()) }
        if finishedFocus {
            var m = Self.counts()
            let key = TodoMarkdown.dayKey()
            m[key, default: 0] += 1
            // 只留最近一年
            if m.count > 400 { for k in m.keys.sorted().dropLast(366) { m[k] = nil } }
            UserDefaults.standard.set(m, forKey: Self.countsKey)
            todayCount = m[key] ?? 0
        }
        phase = finishedFocus ? .rest : .focus
        remaining = total
        NSSound(named: "Glass")?.play()
        if ConfigStore.shared.config.todo.notify { notifyFinished(focus: finishedFocus) }
        if finishedFocus {
            // 专注结束后自动开始休息倒计时
            start()
        } else {
            post()
        }
    }

    private func notifyFinished(focus: Bool) {
        let c = ConfigStore.shared.config.todo
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let content = UNMutableNotificationContent()
        content.title = focus ? L10n.t("专注结束", "Focus Complete")
                              : L10n.t("休息结束", "Break Over")
        content.body = focus ? L10n.t("休息 \(c.breakMinutes) 分钟，今天已专注 \(todayCount) 轮",
                                      "Take a \(c.breakMinutes)-minute break — \(L10n.plural(todayCount, "session")) completed today")
                             : L10n.t("准备好开始下一轮专注了吗？", "Ready for your next focus session?")
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private func post() { NotificationCenter.default.post(name: Self.ticked, object: nil) }

    private static func counts() -> [String: Int] {
        (UserDefaults.standard.dictionary(forKey: countsKey) as? [String: Int]) ?? [:]
    }
}
