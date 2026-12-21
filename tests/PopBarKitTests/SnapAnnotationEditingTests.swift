import XCTest
import Cocoa
@testable import PopBarKit

final class SnapAnnotationEditingTests: XCTestCase {
    private func makeSolidImage(width: Int, height: Int, rgb: (CGFloat, CGFloat, CGFloat)) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    private func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        var buf = [UInt8](repeating: 0, count: img.width * img.height * 4)
        let ctx = CGContext(data: &buf, width: img.width, height: img.height, bitsPerComponent: 8,
                            bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        let o = (y * img.width + x) * 4
        return (Int(buf[o]), Int(buf[o + 1]), Int(buf[o + 2]), Int(buf[o + 3]))
    }

    func testCanvasHistoryCommitUndoRedoAndLiveDrag() {
        var h = SnapCanvasHistory()
        let red = SnapStyle(color: SnapStyle.color(hex: "#FA5151")!, tier: 1)
        let r1 = SnapAnnotation.rect(CGRect(x: 10, y: 10, width: 40, height: 30), red)
        let r2 = SnapAnnotation.rect(CGRect(x: 60, y: 10, width: 40, height: 30), red)

        XCTAssertFalse(h.canUndo)
        XCTAssertFalse(h.canRedo)

        h.commit([r1])
        XCTAssertEqual(h.items.count, 1)
        XCTAssertTrue(h.canUndo)

        // 模拟拖拽实时预览 + 松手提交
        let snapshot = h.items
        let moved = r1.moved(by: CGVector(dx: 20, dy: 15), in: CGRect(x: 0, y: 0, width: 200, height: 200))
        h.replaceLive([moved])
        XCTAssertEqual(h.items[0].boundingBox.origin, CGPoint(x: 30, y: 25))
        h.commit(from: snapshot, to: h.items)

        // 撤销拖拽回到原位
        XCTAssertTrue(h.undo())
        XCTAssertEqual(h.items[0].boundingBox.origin, CGPoint(x: 10, y: 10))
        XCTAssertTrue(h.canRedo)

        // 重做拖拽回到新位置
        XCTAssertTrue(h.redo())
        XCTAssertEqual(h.items[0].boundingBox.origin, CGPoint(x: 30, y: 25))

        // 撤销后新提交应截断 redo 分支
        XCTAssertTrue(h.undo())
        h.commit([r1, r2])
        XCTAssertFalse(h.canRedo)
        XCTAssertEqual(h.items.count, 2)
    }

    func testHitTestAndHandlesAcrossAnnotationTypes() {
        let strokeStyle = SnapStyle(color: .red, tier: 1, filled: false)
        let filledStyle = SnapStyle(color: .red, tier: 1, filled: true)

        let strokeRect = SnapAnnotation.rect(CGRect(x: 20, y: 20, width: 100, height: 80), strokeStyle)
        XCTAssertTrue(strokeRect.hitTest(CGPoint(x: 20, y: 60)))
        XCTAssertFalse(strokeRect.hitTest(CGPoint(x: 70, y: 60)))
        XCTAssertEqual(strokeRect.hitHandle(CGPoint(x: 120, y: 100)), .rect(.topRight))

        let filledRect = SnapAnnotation.rect(CGRect(x: 20, y: 20, width: 100, height: 80), filledStyle)
        XCTAssertTrue(filledRect.hitTest(CGPoint(x: 70, y: 60)))

        let strokeEllipse = SnapAnnotation.ellipse(CGRect(x: 20, y: 20, width: 100, height: 80), strokeStyle)
        XCTAssertTrue(strokeEllipse.hitTest(CGPoint(x: 70, y: 100)))
        XCTAssertFalse(strokeEllipse.hitTest(CGPoint(x: 70, y: 60)))

        let filledEllipse = SnapAnnotation.ellipse(CGRect(x: 20, y: 20, width: 100, height: 80), filledStyle)
        XCTAssertTrue(filledEllipse.hitTest(CGPoint(x: 70, y: 60)))

        let arrow = SnapAnnotation.arrow(CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 10), strokeStyle)
        XCTAssertTrue(arrow.hitTest(CGPoint(x: 60, y: 13)))
        XCTAssertFalse(arrow.hitTest(CGPoint(x: 60, y: 40)))
        XCTAssertEqual(arrow.hitHandle(CGPoint(x: 10, y: 10)), .arrowStart)
        XCTAssertEqual(arrow.hitHandle(CGPoint(x: 110, y: 10)), .arrowEnd)

        let pen = SnapAnnotation.pen([CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 50), CGPoint(x: 90, y: 10)], strokeStyle)
        XCTAssertTrue(pen.hitTest(CGPoint(x: 30, y: 30)))
        XCTAssertFalse(pen.hitTest(CGPoint(x: 50, y: 10)))

        let text = SnapAnnotation.text("Hello", CGPoint(x: 40, y: 120), strokeStyle)
        XCTAssertTrue(text.hitTest(text.boundingBox.origin))

        let number = SnapAnnotation.number(1, CGPoint(x: 100, y: 100), strokeStyle)
        XCTAssertTrue(number.hitTest(CGPoint(x: 100, y: 100)))

        let emoji = SnapAnnotation.emoji("👍", CGRect(x: 50, y: 50, width: 48, height: 48))
        XCTAssertTrue(emoji.hitTest(CGPoint(x: 74, y: 74)))
        XCTAssertFalse(emoji.hitTest(CGPoint(x: 10, y: 10)))
    }

    func testMoveResizeAndApplyStyle() {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 300)
        let style = SnapStyle(color: SnapStyle.color(hex: "#10AEFF")!, tier: 1)

        // 移动边界夹紧且不变形
        let rect = SnapAnnotation.rect(CGRect(x: 240, y: 240, width: 40, height: 30), style)
        let movedRect = rect.moved(by: CGVector(dx: 100, dy: 100), in: bounds)
        XCTAssertEqual(movedRect.boundingBox, CGRect(x: 260, y: 270, width: 40, height: 30))

        // 箭头端点拖拽
        let arrow = SnapAnnotation.arrow(CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 20), style)
        let resizedArrow = arrow.resized(handle: .arrowEnd, to: CGPoint(x: 120, y: 60), in: bounds, shift: false)
        if case let .arrow(a, b, _) = resizedArrow {
            XCTAssertEqual(a, CGPoint(x: 20, y: 20))
            XCTAssertEqual(b, CGPoint(x: 120, y: 60))
        } else {
            XCTFail("Expected arrow")
        }

        // Emoji 等比正方形缩放
        let emoji = SnapAnnotation.emoji("😀", CGRect(x: 50, y: 50, width: 48, height: 48))
        let resizedEmoji = emoji.resized(handle: .rect(.topRight), to: CGPoint(x: 150, y: 110), in: bounds, shift: false)
        let eb = resizedEmoji.boundingBox
        XCTAssertEqual(eb.width, eb.height, accuracy: 0.01)
        XCTAssertEqual(eb.width, 100, accuracy: 0.01)

        // 文字字号随缩放变化
        let text = SnapAnnotation.text("Test", CGPoint(x: 40, y: 120), style)
        let oldH = text.boundingBox.height
        let resizedText = text.resized(handle: .rect(.bottomRight), to: CGPoint(x: 120, y: 120 - oldH * 2), in: bounds, shift: false)
        XCTAssertGreaterThan(resizedText.style?.effectiveFontSize ?? 0, style.effectiveFontSize)

        // 序号直径随缩放变化
        let num = SnapAnnotation.number(2, CGPoint(x: 100, y: 100), style)
        let resizedNum = num.resized(handle: .rect(.topRight), to: CGPoint(x: 140, y: 140), in: bounds, shift: false)
        XCTAssertGreaterThan(resizedNum.style?.effectiveNumberDiameter ?? 0, style.effectiveNumberDiameter)

        // 画笔缩放
        let pen = SnapAnnotation.pen([CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 50)], style)
        let resizedPen = pen.resized(handle: .rect(.topRight), to: CGPoint(x: 90, y: 90), in: bounds, shift: false)
        XCTAssertEqual(resizedPen.boundingBox.width, 80, accuracy: 0.5)
        XCTAssertEqual(resizedPen.boundingBox.height, 80, accuracy: 0.5)

        // 实时改样式
        let green = SnapStyle.color(hex: "#87D020")!
        let restyled = rect.applyingStyle { s in
            s.color = green
            s.filled = true
        }
        XCTAssertEqual(restyled.style?.hex, "#87D020")
        XCTAssertEqual(restyled.style?.filled, true)
    }

    func testSnapOutputComposesFilledRectAndEmoji() throws {
        let base = makeSolidImage(width: 200, height: 200, rgb: (1, 1, 1))
        let sel = CGRect(x: 0, y: 0, width: 200, height: 200)
        let fillStyle = SnapStyle(color: SnapStyle.color(hex: "#FA5151")!, tier: 1, filled: true)

        let withFill = try SnapOutput.compose(
            image: base, scale: 1, selection: sel, viewHeight: 200,
            annotations: [.rect(CGRect(x: 40, y: 40, width: 80, height: 80), fillStyle)]
        )
        let centerPx = pixel(withFill, 80, 120)
        XCTAssertGreaterThan(centerPx.0, 200)
        XCTAssertLessThan(centerPx.1, 120)

        let withEmoji = try SnapOutput.compose(
            image: base, scale: 1, selection: sel, viewHeight: 200,
            annotations: [.emoji("👍", CGRect(x: 60, y: 60, width: 80, height: 80))]
        )
        var nonWhiteFound = false
        for y in 60..<140 {
            for x in 60..<140 {
                let p = pixel(withEmoji, x, y)
                if p.0 < 245 || p.1 < 245 || p.2 < 245 {
                    nonWhiteFound = true
                    break
                }
            }
            if nonWhiteFound { break }
        }
        XCTAssertTrue(nonWhiteFound, "Emoji 渲染后应在目标区域产生非白像素")
    }

    func testSnapConfigEmojiFieldsBackwardCompatibleAndRoundTrip() throws {
        let legacyJSON = ##"{"saveDir":"~/Desktop","lastColor":"#FF3B30","lastWidth":1}"##.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(SnapConfig.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.recentEmojis, [])
        XCTAssertEqual(decodedLegacy.favoriteEmojis, [])

        var cfg = decodedLegacy
        cfg.recentEmojis = ["👍", "😂"]
        cfg.favoriteEmojis = ["❤️", "🔥"]
        let encoded = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(SnapConfig.self, from: encoded)
        XCTAssertEqual(decoded.recentEmojis, ["👍", "😂"])
        XCTAssertEqual(decoded.favoriteEmojis, ["❤️", "🔥"])
    }
}
