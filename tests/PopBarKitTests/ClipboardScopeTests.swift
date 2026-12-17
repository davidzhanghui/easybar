import XCTest
@testable import PopBarKit

final class ClipboardScopeTests: XCTestCase {
    func testLinkAndTextAreDistinctAndCanBePinned() {
        let item = ClipboardHistory.Item(id: UUID(), payload: .text("https://example.org/Read"),
                                         time: Date(), pinned: true, thumbnail: nil)
        XCTAssertTrue(ClipboardScope.link.matches(item, query: "read"))
        XCTAssertTrue(ClipboardScope.pinned.matches(item, query: "example"))
        XCTAssertFalse(ClipboardScope.text.matches(item, query: ""))
        XCTAssertFalse(ClipboardScope.pinned.matches(item, query: "missing"))
    }

    func testSearchChecksEachFilenameWithoutExposingParentPath() {
        let files = ["/folder/First.txt", "/folder/Second.txt"].map { URL(fileURLWithPath: $0) }
        let item = ClipboardHistory.Item(id: UUID(), payload: .files(files),
                                         time: Date(), pinned: false, thumbnail: nil)
        XCTAssertTrue(ClipboardScope.files.matches(item, query: "second"))
        XCTAssertFalse(ClipboardScope.all.matches(item, query: "folder"))
        XCTAssertFalse(ClipboardScope.pinned.matches(item, query: "First"))
    }
}
