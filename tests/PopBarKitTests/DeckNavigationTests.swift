import XCTest
@testable import PopBarKit

final class DeckNavigationTests: XCTestCase {
    @MainActor
    func testKeyboardWrapSkipsEmptyCells() {
        XCTAssertEqual(MoreGridView.nextCell(from: 5, delta: 4, count: 6), 1)
        XCTAssertEqual(MoreGridView.nextCell(from: 1, delta: -4, count: 6), 5)
        XCTAssertEqual(MoreGridView.nextCell(from: 3, delta: 4, count: 6), 3)
        XCTAssertEqual(MoreGridView.nextCell(from: 0, delta: -1, count: 6), 5)
        XCTAssertNil(MoreGridView.nextCell(from: 0, delta: 1, count: 0))
    }

    func testQuickFindMatchesModuleIDGroupAndSummary() {
        let link = DeckDestination(page: .module("clipboard"), title: "剪贴板", group: "工作", summary: "历史记录", icon: "clipboard")
        XCTAssertEqual(link.rank(for: "剪贴"), 0)
        XCTAssertEqual(link.rank(for: "Clipboard 工作 历史"), 1)
        XCTAssertNil(link.rank(for: "工作 设备"))
    }
}
