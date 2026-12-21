import XCTest
@testable import PopBarCore

final class L10nTests: XCTestCase {
    private var previous: String = "system"

    override func setUp() {
        super.setUp()
        previous = L10n.preference
    }

    override func tearDown() {
        L10n.preference = previous
        super.tearDown()
    }

    func testLocaleAndSeparatorsSwitchWithLanguage() {
        L10n.preference = "zh"
        XCTAssertEqual(L10n.locale.identifier, "zh_CN")
        XCTAssertEqual(L10n.listSeparator, "、")
        XCTAssertEqual(L10n.semicolonSeparator, "；")
        XCTAssertEqual(L10n.colonSeparator, "：")

        L10n.preference = "en"
        XCTAssertEqual(L10n.locale.identifier, "en_US")
        XCTAssertEqual(L10n.listSeparator, ", ")
        XCTAssertEqual(L10n.semicolonSeparator, "; ")
        XCTAssertEqual(L10n.colonSeparator, ": ")
    }

    func testPluralization() {
        XCTAssertEqual(L10n.plural(0, "item"), "0 items")
        XCTAssertEqual(L10n.plural(1, "item"), "1 item")
        XCTAssertEqual(L10n.plural(2, "item"), "2 items")
        XCTAssertEqual(L10n.plural(1, "copy", "copies"), "1 copy")
        XCTAssertEqual(L10n.plural(3, "copy", "copies"), "3 copies")
    }

    func testFormatDateRespectsLanguageLocale() {
        let date = Date(timeIntervalSince1970: 1_760_000_000)
        L10n.preference = "en"
        let en = L10n.formatDate(date, date: .abbreviated, time: .shortened)
        XCTAssertFalse(en.isEmpty)
        XCTAssertFalse(en.contains("年"))
        XCTAssertFalse(en.contains("月"))

        L10n.preference = "zh"
        let zh = L10n.formatDate(date, date: .abbreviated, time: .shortened)
        XCTAssertFalse(zh.isEmpty)
        XCTAssertTrue(zh.contains("年") || zh.contains("月") || zh.contains("/"))
    }
}
