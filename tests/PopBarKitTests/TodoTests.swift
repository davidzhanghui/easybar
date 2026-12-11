import XCTest
@testable import PopBarKit

@MainActor
final class TodoTests: XCTestCase {
    private var savedTodoConfig: TodoConfig?
    private var tempDir: URL?

    override func setUp() {
        super.setUp()
        savedTodoConfig = ConfigStore.shared.config.todo
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("easybar-todo-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDir = dir
        ConfigStore.shared.config.todo.dir = dir.path
        ConfigStore.shared.config.todo.carryOver = true
    }

    override func tearDown() {
        if let saved = savedTodoConfig {
            ConfigStore.shared.config.todo = saved
        }
        if let dir = tempDir {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDir = nil
        savedTodoConfig = nil
        super.tearDown()
    }

    func testMarkdownRoundTripWithCreatedAtAndTagOrders() {
        let input = """
        # 2026-12-11

        - [ ] 第一条 <!--src:Safari--> <!--rid:R-1--> <!--at:1700000003000-->
        - [x] 第二条 <!--at:1700000002000--> <!--rid:R-2--> <!--src:Mail-->
        - [ ] 旧格式无时间戳 <!--src:Notes-->
        - [-] 已删除条目 <!--src:Chrome--> <!--at:1700000001000-->
        """

        let doc = TodoMarkdown.parse(input)
        XCTAssertEqual(doc.items.count, 3)
        XCTAssertEqual(doc.items[0].text, "第一条")
        XCTAssertEqual(doc.items[0].source, "Safari")
        XCTAssertEqual(doc.items[0].rid, "R-1")
        XCTAssertEqual(doc.items[0].createdAt, 1_700_000_003_000)

        XCTAssertEqual(doc.items[1].text, "第二条")
        XCTAssertEqual(doc.items[1].done, true)
        XCTAssertEqual(doc.items[1].source, "Mail")
        XCTAssertEqual(doc.items[1].rid, "R-2")
        XCTAssertEqual(doc.items[1].createdAt, 1_700_000_002_000)

        XCTAssertEqual(doc.items[2].text, "旧格式无时间戳")
        XCTAssertEqual(doc.items[2].source, "Notes")
        XCTAssertNil(doc.items[2].createdAt)

        XCTAssertEqual(doc.deleted.count, 1)
        XCTAssertEqual(doc.deleted[0].text, "已删除条目")
        XCTAssertEqual(doc.deleted[0].source, "Chrome")
        XCTAssertEqual(doc.deleted[0].createdAt, 1_700_000_001_000)

        let rendered = TodoMarkdown.render(day: "2026-12-11", doc: doc)
        let reparsed = TodoMarkdown.parse(rendered)
        XCTAssertEqual(reparsed.items.map(\.text), doc.items.map(\.text))
        XCTAssertEqual(reparsed.items.map(\.createdAt), doc.items.map(\.createdAt))
        XCTAssertEqual(reparsed.items.map(\.source), doc.items.map(\.source))
        XCTAssertEqual(reparsed.items.map(\.rid), doc.items.map(\.rid))
        XCTAssertEqual(reparsed.deleted.map(\.text), doc.deleted.map(\.text))
        XCTAssertEqual(reparsed.deleted.map(\.createdAt), doc.deleted.map(\.createdAt))
        XCTAssertEqual(reparsed.deleted.map(\.source), doc.deleted.map(\.source))
    }

    func testAddPlacesNewestFirstWithStrictlyIncreasingCreatedAt() {
        let store = TodoStore.shared
        store.reload()

        store.add("第一条")
        store.add("第二条")
        store.add("第三条")

        XCTAssertEqual(store.items.map(\.text), ["第三条", "第二条", "第一条"])
        let timestamps = store.items.compactMap(\.createdAt)
        XCTAssertEqual(timestamps.count, 3)
        XCTAssertGreaterThan(timestamps[0], timestamps[1])
        XCTAssertGreaterThan(timestamps[1], timestamps[2])

        store.reload()
        XCTAssertEqual(store.items.map(\.text), ["第三条", "第二条", "第一条"])
        XCTAssertEqual(store.items.compactMap(\.createdAt), timestamps)
    }

    func testCarryOverOrdersNewerDaysAndHigherTimestampsFirst() throws {
        let dir = try XCTUnwrap(tempDir)
        let older = dir.appendingPathComponent("2020-01-01.md")
        let newer = dir.appendingPathComponent("2020-01-02.md")

        try """
        # 2020-01-01

        - [ ] 旧日有时间戳早 <!--at:100-->
        - [ ] 旧日无时间戳
        """.write(to: older, atomically: true, encoding: .utf8)

        try """
        # 2020-01-02

        - [ ] 昨日有时间戳晚 <!--at:300-->
        - [ ] 昨日有时间戳中 <!--at:200-->
        """.write(to: newer, atomically: true, encoding: .utf8)

        let store = TodoStore.shared
        store.reload()

        XCTAssertEqual(
            store.items.map(\.text),
            ["昨日有时间戳晚", "昨日有时间戳中", "旧日有时间戳早", "旧日无时间戳"]
        )
    }

    func testRestoreDeletedAndReopenDonePreserveCreatedAtAndOrder() throws {
        let dir = try XCTUnwrap(tempDir)
        let today = TodoMarkdown.dayKey()
        let todayFile = dir.appendingPathComponent("\(today).md")
        try """
        # \(today)

        - [ ] 最新 <!--at:300-->
        - [ ] 中间 <!--at:200-->
        - [ ] 最早 <!--at:100-->
        """.write(to: todayFile, atomically: true, encoding: .utf8)

        let pastFile = dir.appendingPathComponent("2020-02-01.md")
        try """
        # 2020-02-01

        - [x] 往日已完成 <!--at:250-->
        """.write(to: pastFile, atomically: true, encoding: .utf8)

        let store = TodoStore.shared
        store.reload()

        let mid = try XCTUnwrap(store.items.first { $0.text == "中间" })
        store.remove(mid.id)
        XCTAssertEqual(store.items.map(\.text), ["最新", "最早"])

        let trashed = try XCTUnwrap(store.deleted.first { $0.text == "中间" })
        XCTAssertEqual(trashed.createdAt, 200)
        store.restoreDeleted(trashed, day: today)
        XCTAssertEqual(store.items.map(\.text), ["最新", "中间", "最早"])

        let pastDone = try XCTUnwrap(store.pastDoneGroups.first?.items.first)
        XCTAssertEqual(pastDone.createdAt, 250)
        store.reopenDone(pastDone, day: "2020-02-01")
        XCTAssertEqual(store.items.map(\.text), ["最新", "往日已完成", "中间", "最早"])
        XCTAssertEqual(store.items.first { $0.text == "往日已完成" }?.createdAt, 250)
    }

    func testReminderSyncInsertsImportedRemindersInDescendingCreatedAtOrder() {
        let existing = [
            TodoItem(text: "本地较新", createdAt: 400),
            TodoItem(text: "本地较早", createdAt: 150),
        ]
        let remote = [
            ReminderSnap(id: "r1", title: "远端较早", done: false, createdAt: 200),
            ReminderSnap(id: "r2", title: "远端最新", done: false, createdAt: 500),
            ReminderSnap(id: "r3", title: "远端已完成", done: true, createdAt: 600),
        ]

        let plan = ReminderSync.plan(items: existing, remote: remote, state: [:], deleted: [])
        XCTAssertEqual(plan.items.map(\.text), ["远端最新", "本地较新", "远端较早", "本地较早"])
        XCTAssertEqual(plan.items.map(\.createdAt), [500, 400, 200, 150])
        XCTAssertTrue(plan.changedLocal)
    }

    func testMoveUndonePersistsManualOrderAcrossReload() {
        let store = TodoStore.shared
        store.reload()
        store.add("一")
        store.add("二")
        store.add("三")
        XCTAssertEqual(store.undone.map(\.text), ["三", "二", "一"])

        // 手动把最后一条「一」拖到最前面
        store.moveUndone(from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(store.undone.map(\.text), ["一", "三", "二"])

        store.reload()
        XCTAssertEqual(store.undone.map(\.text), ["一", "三", "二"])
    }
}
