import Foundation
import PopBarCore
import PopBarPlatform
import PopBarDesign

/// 今日待办的纯逻辑层:Markdown 读写 + 顺延。不碰 UI / 磁盘,方便单测。
/// 文件格式(一天一个 YYYY-MM-DD.md,普通 Markdown,放进网盘手机也能看):
///
///     # 2026-10-16
///
///     - [ ] 写周报 <!--src:Safari--> <!--rid:ABC-123-->
///     - [x] 回邮件
///     - [>] 昨天没做完、已顺延到今天的事
struct TodoItem: Equatable, Identifiable {
    var id = UUID()
    var text: String
    var done = false
    /// 从哪个 App 划词加入的(可空)
    var source: String? = nil
    /// 对应的提醒事项 id(开启「同步到提醒事项」后才有)
    var rid: String? = nil
    /// 创建时间(Unix 毫秒时间戳,可空以兼容旧格式文件)
    var createdAt: Int64? = nil
}

/// 解析结果:任务 + 已删除(`- [-]`) + 无法识别的行(用户手写的备注、已顺延的 `[>]` 行),
/// 重写文件时原样放在最后,避免丢用户自己加的内容
struct TodoDoc: Equatable {
    var items: [TodoItem] = []
    var deleted: [TodoItem] = []
    var extras: [String] = []
}

/// 归属某一天的任务分组(用于按日期倒序展示已完成 / 已删除历史)
struct TodoDayGroup: Equatable, Identifiable {
    var id: String { day }
    var day: String
    var items: [TodoItem]
}

enum TodoMarkdown {
    private static let srcSuffix = "-->"

    private enum MarkerKind { case undone, done, deleted }

    static func parse(_ text: String) -> TodoDoc {
        var doc = TodoDoc()
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .newlines)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("# ") && doc.items.isEmpty && doc.deleted.isEmpty && doc.extras.isEmpty { continue }
            if let (kind, body) = taskBody(trimmed) {
                let (rawText, tags) = splitTags(body)
                let t = rawText.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { continue }
                let createdAt = tags["at"].flatMap(Int64.init)
                switch kind {
                case .undone:
                    doc.items.append(TodoItem(text: t, done: false, source: tags["src"], rid: tags["rid"], createdAt: createdAt))
                case .done:
                    doc.items.append(TodoItem(text: t, done: true, source: tags["src"], rid: tags["rid"], createdAt: createdAt))
                case .deleted:
                    doc.deleted.append(TodoItem(text: t, done: false, source: tags["src"], rid: nil, createdAt: createdAt))
                }
            } else {
                doc.extras.append(line)
            }
        }
        return doc
    }

    static func render(day: String, doc: TodoDoc) -> String {
        var out = "# \(day)\n\n"
        for it in doc.items {
            out += "- [\(it.done ? "x" : " ")] \(oneLine(it.text))"
            if let s = it.source, !s.isEmpty { out += " \(tag("src", s))" }
            if let r = it.rid, !r.isEmpty { out += " \(tag("rid", r))" }
            if let at = it.createdAt { out += " \(tag("at", String(at)))" }
            out += "\n"
        }
        for it in doc.deleted {
            out += "- [-] \(oneLine(it.text))"
            if let s = it.source, !s.isEmpty { out += " \(tag("src", s))" }
            if let at = it.createdAt { out += " \(tag("at", String(at)))" }
            out += "\n"
        }
        if !doc.extras.isEmpty { out += "\n" + doc.extras.joined(separator: "\n") + "\n" }
        return out
    }

    /// 任务文本不能含换行(一行一条)
    static func oneLine(_ s: String) -> String {
        s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func taskBody(_ line: String) -> (MarkerKind, String)? {
        let markers: [(String, MarkerKind)] = [
            ("- [ ] ", .undone),
            ("- [x] ", .done),
            ("- [X] ", .done),
            ("- [-] ", .deleted),
        ]
        for (marker, kind) in markers where line.hasPrefix(marker) {
            return (kind, String(line.dropFirst(marker.count)))
        }
        return nil
    }

    private static func tag(_ key: String, _ value: String) -> String {
        "<!--\(key):\(value.replacingOccurrences(of: "-->", with: ""))-->"
    }

    /// 剥掉行尾的 `<!--key:value-->` 标记(可有多个,顺序不限),返回正文与标记表
    private static func splitTags(_ body: String) -> (String, [String: String]) {
        var rest = body.trimmingCharacters(in: .whitespaces)
        var tags: [String: String] = [:]
        while rest.hasSuffix(srcSuffix), let r = rest.range(of: "<!--", options: .backwards) {
            let inner = rest[r.upperBound..<rest.index(rest.endIndex, offsetBy: -srcSuffix.count)]
            guard let colon = inner.firstIndex(of: ":") else { break }
            let key = String(inner[..<colon])
            guard key == "src" || key == "rid" || key == "at" else { break }
            let value = String(inner[inner.index(after: colon)...])
            if !value.isEmpty, tags[key] == nil { tags[key] = value }
            rest = String(rest[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return (rest, tags)
    }

    /// 顺延:把旧文件里未完成的 `- [ ]` 取出,并在旧文件里改写为 `- [>]`(防止重复顺延)
    static func carry(from oldText: String) -> (carried: [TodoItem], rewritten: String) {
        let carried = parse(oldText).items.filter { !$0.done }
        guard !carried.isEmpty else { return ([], oldText) }
        let lines = oldText.components(separatedBy: "\n").map { line -> String in
            let lead = line.prefix { $0 == " " || $0 == "\t" }
            let rest = line.dropFirst(lead.count)
            return rest.hasPrefix("- [ ] ") ? lead + "- [>] " + rest.dropFirst(6) : line
        }
        return (carried, lines.joined(separator: "\n"))
    }

    static func dayKey(_ date: Date = Date()) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    static func isDayFile(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard bytes.count == 13,
              bytes[4] == 45, bytes[7] == 45,               // '-'
              bytes[10] == 46, bytes[11] == 109, bytes[12] == 100 // ".md"
        else { return false }
        for idx in [0, 1, 2, 3, 5, 6, 8, 9] {
            let b = bytes[idx]
            if b < 48 || b > 57 { return false }
        }
        return true
    }

    private struct DayTitleCacheKey: Hashable {
        let day: String
        let today: String
        let isEnglish: Bool
    }

    private static let dateFormatLock = NSLock()
    nonisolated(unsafe) private static var dayTitleCache: [DayTitleCacheKey: String] = [:]
    nonisolated(unsafe) private static var mdFormatters: [Bool: DateFormatter] = [:]
    nonisolated(unsafe) private static var sameYearFormatters: [Bool: DateFormatter] = [:]
    nonisolated(unsafe) private static var crossYearFormatters: [Bool: DateFormatter] = [:]

    private static func parseDayComponents(_ key: String) -> DateComponents? {
        let bytes = Array(key.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil }
        func digit(_ i: Int) -> Int? {
            let b = bytes[i]
            guard b >= 48 && b <= 57 else { return nil }
            return Int(b - 48)
        }
        guard let y0 = digit(0), let y1 = digit(1), let y2 = digit(2), let y3 = digit(3),
              let m0 = digit(5), let m1 = digit(6),
              let d0 = digit(8), let d1 = digit(9)
        else { return nil }
        let y = y0 * 1000 + y1 * 100 + y2 * 10 + y3
        let m = m0 * 10 + m1
        let d = d0 * 10 + d1
        guard (1...12).contains(m), (1...31).contains(d) else { return nil }
        return DateComponents(year: y, month: m, day: d)
    }

    /// 把 YYYY-MM-DD 格式化为分组标题：今天 / 昨天 / 同年 M月d日 EEEE / 跨年 yyyy年M月d日
    static func dayDisplayTitle(_ key: String, today: String = dayKey(), isEnglish: Bool = L10n.isEnglish) -> String {
        let cacheKey = DayTitleCacheKey(day: key, today: today, isEnglish: isEnglish)
        dateFormatLock.lock()
        if let cached = dayTitleCache[cacheKey] {
            dateFormatLock.unlock()
            return cached
        }
        dateFormatLock.unlock()

        let cal = Calendar.current
        guard let dateComps = parseDayComponents(key),
              let todayComps = parseDayComponents(today),
              let date = cal.date(from: dateComps),
              let todayDate = cal.date(from: todayComps)
        else { return key }

        let result: String
        dateFormatLock.lock()
        let mdFormatter: DateFormatter
        if let existing = mdFormatters[isEnglish] {
            mdFormatter = existing
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: isEnglish ? "en_US" : "zh_CN")
            f.setLocalizedDateFormatFromTemplate("MMMd")
            mdFormatters[isEnglish] = f
            mdFormatter = f
        }
        let mdText = mdFormatter.string(from: date)

        if key == today {
            result = isEnglish ? "Today · \(mdText)" : "今天 · \(mdText)"
        } else if let yesterday = cal.date(byAdding: .day, value: -1, to: todayDate),
                  cal.isDate(date, inSameDayAs: yesterday) {
            result = isEnglish ? "Yesterday · \(mdText)" : "昨天 · \(mdText)"
        } else {
            let sameYear = dateComps.year == todayComps.year
            let formatter: DateFormatter
            if sameYear {
                if let existing = sameYearFormatters[isEnglish] {
                    formatter = existing
                } else {
                    let f = DateFormatter()
                    f.locale = Locale(identifier: isEnglish ? "en_US" : "zh_CN")
                    f.setLocalizedDateFormatFromTemplate("MMMdEEEE")
                    sameYearFormatters[isEnglish] = f
                    formatter = f
                }
            } else {
                if let existing = crossYearFormatters[isEnglish] {
                    formatter = existing
                } else {
                    let f = DateFormatter()
                    f.locale = Locale(identifier: isEnglish ? "en_US" : "zh_CN")
                    f.setLocalizedDateFormatFromTemplate("yMMMd")
                    crossYearFormatters[isEnglish] = f
                    formatter = f
                }
            }
            result = formatter.string(from: date)
        }

        if dayTitleCache.count > 512 { dayTitleCache.removeAll(keepingCapacity: true) }
        dayTitleCache[cacheKey] = result
        dateFormatLock.unlock()
        return result
    }

    /// 头部当日标题（如 "12月24日 星期四" / "Thu, Dec 24"），按日期与语言缓存
    static func headerDateTitle(day: String = dayKey(), isEnglish: Bool = L10n.isEnglish) -> String {
        let cal = Calendar.current
        guard let comps = parseDayComponents(day), let date = cal.date(from: comps) else { return day }
        dateFormatLock.lock()
        defer { dateFormatLock.unlock() }
        let formatter: DateFormatter
        if let existing = sameYearFormatters[isEnglish] {
            formatter = existing
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: isEnglish ? "en_US" : "zh_CN")
            f.setLocalizedDateFormatFromTemplate("MMMdEEEE")
            sameYearFormatters[isEnglish] = f
            formatter = f
        }
        return formatter.string(from: date)
    }

    /// 按关键词过滤日期分组（匹配任务正文或来源 App，忽略大小写；空关键词原样返回）
    static func filterGroups(_ groups: [TodoDayGroup], query: String) -> [TodoDayGroup] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return groups }
        return groups.compactMap { g in
            let matched = g.items.filter {
                $0.text.localizedCaseInsensitiveContains(q)
                    || ($0.source?.localizedCaseInsensitiveContains(q) ?? false)
            }
            return matched.isEmpty ? nil : TodoDayGroup(day: g.day, items: matched)
        }
    }
}

/// 待办条目的创建时间倒序插入与稳定排序辅助
enum TodoOrder {
    /// 按创建时间倒序插入到目标列表中（无时间戳默认插到最前）
    static func insert(_ item: TodoItem, into items: inout [TodoItem]) {
        guard let ts = item.createdAt else {
            items.insert(item, at: 0)
            return
        }
        if let idx = items.firstIndex(where: { ($0.createdAt ?? Int64.min) <= ts }) {
            items.insert(item, at: idx)
        } else {
            items.append(item)
        }
    }

    /// 按创建时间倒序稳定排序（无时间戳视为最小值，同值或均无时间戳保留原有相对顺序）
    static func sortDescending(_ items: [TodoItem]) -> [TodoItem] {
        items.enumerated()
            .sorted { lhs, rhs in
                let lt = lhs.element.createdAt ?? Int64.min
                let rt = rhs.element.createdAt ?? Int64.min
                if lt != rt { return lt > rt }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

/// 番茄钟的纯函数部分
enum PomodoroMath {
    /// 剩余秒数 → "25:00"
    static func format(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// 由结束时间换算当前剩余整秒（保留 50ms 容差，避免 1s Timer 提前 0.5ms 触发时首秒卡住两秒）
    static func remainingSeconds(until endDate: Date, now: Date = Date()) -> Int {
        let delta = endDate.timeIntervalSince(now)
        if delta <= 0.05 { return 0 }
        return Int((delta - 0.05).rounded(.up))
    }
}

// MARK: - 提醒事项同步的对账规则(纯逻辑)

/// 提醒事项里一条的快照
struct ReminderSnap: Equatable {
    var id: String
    var title: String
    var done: Bool
    var createdAt: Int64? = nil
}

/// 上次同步成功时两边一致的状态;用来判断「这次是谁改了」
struct ReminderMark: Codable, Equatable {
    var title: String
    var done: Bool
}

struct ReminderUpdate: Equatable {
    var rid: String
    var title: String
    var done: Bool
}

struct ReminderPlan {
    /// 对账后的本地列表(顺序保持,新导入的追加在后)
    var items: [TodoItem] = []
    /// 需要在提醒事项里新建的本地条目
    var creates: [UUID] = []
    var updates: [ReminderUpdate] = []
    var deletes: [String] = []
    var state: [String: ReminderMark] = [:]
    /// 本地列表相对输入有变化(拉取了改动 / 导入 / 删除 / 清除失效的 rid)
    var changedLocal = false
}

enum ReminderSync {
    /// 两边都没变 → 无动作;只有一边改 → 以改的一边为准;两边都改 → 本地优先。
    /// - 提醒事项里被删了(曾同步过)→ 本地也删;没同步过的 rid(别的电脑写进文件的)→ 清掉重新建
    /// - 提醒事项里新增的未完成项 → 导入为本地待办
    /// - 本地删掉的(deleted)→ 删对应的未完成提醒;已完成的提醒保留
    static func plan(items: [TodoItem], remote: [ReminderSnap],
                     state: [String: ReminderMark], deleted: Set<String>) -> ReminderPlan {
        let byID = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = ReminderPlan(state: state)
        var localRids = Set<String>()

        for var it in items {
            guard let rid = it.rid else {
                if !it.done { out.creates.append(it.id) }
                out.items.append(it)
                continue
            }
            localRids.insert(rid)
            guard let r = byID[rid] else {
                out.changedLocal = true
                if state[rid] != nil {            // 在提醒事项里被删除
                    out.state[rid] = nil
                    continue
                }
                it.rid = nil                       // 陌生 rid:重新建
                if !it.done { out.creates.append(it.id) }
                out.items.append(it)
                continue
            }
            var title = it.text
            var done = it.done
            if let last = state[rid] {
                if it.text == last.title, r.title != last.title { title = r.title }
                if it.done == last.done, r.done != last.done { done = r.done }
            }
            if title != it.text || done != it.done {
                it.text = title
                it.done = done
                out.changedLocal = true
            }
            if title != r.title || done != r.done {
                out.updates.append(ReminderUpdate(rid: rid, title: title, done: done))
            }
            out.state[rid] = ReminderMark(title: title, done: done)
            out.items.append(it)
        }

        var imported: [TodoItem] = []
        for r in remote where !r.done && !localRids.contains(r.id) && state[r.id] == nil && !deleted.contains(r.id) {
            let t = TodoMarkdown.oneLine(r.title)
            guard !t.isEmpty else { continue }
            imported.append(TodoItem(text: t, rid: r.id, createdAt: r.createdAt))
            out.state[r.id] = ReminderMark(title: t, done: false)
            out.changedLocal = true
        }
        if !imported.isEmpty {
            imported = TodoOrder.sortDescending(imported)
            for it in imported.reversed() {
                TodoOrder.insert(it, into: &out.items)
            }
        }

        for rid in deleted {
            if let r = byID[rid], !r.done { out.deletes.append(rid) }
            out.state[rid] = nil
        }
        return out
    }
}
