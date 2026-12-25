import Cocoa
import CoreImage
import PopBarCore
import PopBarPlatform
import PopBarDesign

enum SnapTool: CaseIterable {
    case rect, ellipse, emoji, arrow, pen, mosaic, text, number

    var id: String { String(describing: self) }
}

struct SnapStyle {
    var color: NSColor
    var tier: Int   // 0/1/2
    var filled: Bool
    var fontSizeOverride: CGFloat?
    var numberDiameterOverride: CGFloat?

    static let palette = ["#10AEFF", "#87D020", "#FFC300", "#4A4A4A", "#FFFFFF", "#FA5151"]
    static let wechatGreen = NSColor(srgbRed: 0x07 / 255, green: 0xC1 / 255, blue: 0x60 / 255, alpha: 1)

    init(color: NSColor, tier: Int, filled: Bool = false,
         fontSizeOverride: CGFloat? = nil, numberDiameterOverride: CGFloat? = nil) {
        self.color = color
        self.tier = tier
        self.filled = filled
        self.fontSizeOverride = fontSizeOverride
        self.numberDiameterOverride = numberDiameterOverride
    }

    private var t: Int { min(max(tier, 0), 2) }
    var lineWidth: CGFloat { [2, 4, 6][t] }
    var fontSize: CGFloat { [14, 18, 24][t] }
    var effectiveFontSize: CGFloat { fontSizeOverride ?? fontSize }
    var numberDiameter: CGFloat { [20, 24, 30][t] }
    var effectiveNumberDiameter: CGFloat { numberDiameterOverride ?? numberDiameter }
    var brushWidth: CGFloat { [12, 20, 30][t] }

    var isLightColor: Bool {
        let c = color.usingColorSpace(.sRGB) ?? color
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.72
    }

    static func color(hex: String) -> NSColor? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = Int(s, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    var hex: String {
        let c = color.usingColorSpace(.sRGB) ?? color
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }

    var textAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: effectiveFontSize, weight: .medium), .foregroundColor: color]
    }
}

struct SnapUndoStack<T> {
    private(set) var items: [T] = []
    private var redoItems: [T] = []

    var canUndo: Bool { !items.isEmpty }
    var canRedo: Bool { !redoItems.isEmpty }

    mutating func push(_ item: T) {
        items.append(item)
        redoItems.removeAll()
    }

    mutating func undo() {
        if let last = items.popLast() { redoItems.append(last) }
    }

    mutating func redo() {
        if let last = redoItems.popLast() { items.append(last) }
    }
}

/// 快照式画布历史,支持新增、移动、缩放、改色、二次编辑、删除的完整撤销/重做
struct SnapCanvasHistory {
    private static let limit = 100
    private(set) var items: [SnapAnnotation] = []
    private var undoStack: [[SnapAnnotation]] = []
    private var redoStack: [[SnapAnnotation]] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func commit(_ newItems: [SnapAnnotation]) {
        pushUndo(items)
        items = newItems
        redoStack.removeAll()
    }

    mutating func commit(from before: [SnapAnnotation], to after: [SnapAnnotation]) {
        pushUndo(before)
        items = after
        redoStack.removeAll()
    }

    mutating func replaceLive(_ newItems: [SnapAnnotation]) {
        items = newItems
    }

    @discardableResult
    mutating func undo() -> Bool {
        guard let prev = undoStack.popLast() else { return false }
        redoStack.append(items)
        items = prev
        return true
    }

    @discardableResult
    mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(items)
        items = next
        return true
    }

    mutating func reset() {
        items.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
    }

    private mutating func pushUndo(_ snapshot: [SnapAnnotation]) {
        undoStack.append(snapshot)
        if undoStack.count > Self.limit {
            undoStack.removeFirst(undoStack.count - Self.limit)
        }
    }
}

enum SnapAnnotationHandle: Equatable {
    case rect(SnapHandle)
    case arrowStart
    case arrowEnd
}

/// 所有坐标为覆盖视图局部坐标(左下原点,点),与选区同一空间
enum SnapAnnotation {
    case rect(CGRect, SnapStyle)
    case ellipse(CGRect, SnapStyle)
    case arrow(CGPoint, CGPoint, SnapStyle)
    case pen([CGPoint], SnapStyle)
    case text(String, CGPoint, SnapStyle)
    case mosaic([CGPoint], SnapStyle)
    case number(Int, CGPoint, SnapStyle)
    case emoji(String, CGRect)

    var isMosaic: Bool { if case .mosaic = self { return true } else { return false } }
    var isNumber: Bool { if case .number = self { return true } else { return false } }

    var numberValue: Int? {
        if case let .number(n, _, _) = self { return n }
        return nil
    }

    var tool: SnapTool {
        switch self {
        case .rect: return .rect
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .pen: return .pen
        case .text: return .text
        case .mosaic: return .mosaic
        case .number: return .number
        case .emoji: return .emoji
        }
    }

    var style: SnapStyle? {
        switch self {
        case let .rect(_, s), let .ellipse(_, s), let .arrow(_, _, s),
             let .pen(_, s), let .text(_, _, s), let .mosaic(_, s), let .number(_, _, s):
            return s
        case .emoji:
            return nil
        }
    }

    var textContent: (text: String, origin: CGPoint, style: SnapStyle)? {
        if case let .text(str, p, s) = self { return (str, p, s) }
        return nil
    }

    var boundingBox: CGRect {
        switch self {
        case let .rect(r, _), let .ellipse(r, _), let .emoji(_, r):
            return r.standardized
        case let .arrow(a, b, _):
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                          width: abs(b.x - a.x), height: abs(b.y - a.y))
        case let .pen(pts, _), let .mosaic(pts, _):
            return Self.pointsBounds(pts)
        case let .text(str, p, s):
            let size = Self.textSize(str, s)
            return CGRect(x: p.x, y: p.y - size.height, width: size.width, height: size.height)
        case let .number(_, c, s):
            let d = s.effectiveNumberDiameter
            return CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
        }
    }

    var selectionBox: CGRect {
        let box = boundingBox
        switch self {
        case let .pen(_, s):
            let pad = max(s.lineWidth / 2, 4)
            return box.insetBy(dx: -pad, dy: -pad)
        case let .mosaic(_, s):
            let pad = max(s.brushWidth / 2, 4)
            return box.insetBy(dx: -pad, dy: -pad)
        default:
            let dx = box.width < 8 ? (8 - box.width) / 2 : 0
            let dy = box.height < 8 ? (8 - box.height) / 2 : 0
            return box.insetBy(dx: -dx, dy: -dy)
        }
    }

    func hitHandle(_ p: CGPoint, tolerance: CGFloat = 7) -> SnapAnnotationHandle? {
        if case let .arrow(a, b, _) = self {
            if hypot(p.x - a.x, p.y - a.y) <= tolerance { return .arrowStart }
            if hypot(p.x - b.x, p.y - b.y) <= tolerance { return .arrowEnd }
            return nil
        }
        guard let h = SnapGeometry.hitHandle(p, rect: selectionBox, tolerance: tolerance), h != .inside else {
            return nil
        }
        return .rect(h)
    }

    func hitTest(_ p: CGPoint, tolerance: CGFloat = 8) -> Bool {
        switch self {
        case let .rect(r, s):
            let std = r.standardized
            let pad = max(s.lineWidth / 2 + 4, tolerance)
            let outer = std.insetBy(dx: -pad, dy: -pad)
            guard outer.contains(p) else { return false }
            if s.filled { return true }
            if std.width <= pad * 2 || std.height <= pad * 2 { return true }
            return !std.insetBy(dx: pad, dy: pad).contains(p)
        case let .ellipse(r, s):
            let std = r.standardized
            let rx = std.width / 2, ry = std.height / 2
            guard rx > 0.5, ry > 0.5 else {
                return std.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
            }
            let pad = max(s.lineWidth / 2 + 4, tolerance)
            let dx = p.x - std.midX, dy = p.y - std.midY
            let ox = rx + pad, oy = ry + pad
            let normOuter = (dx * dx) / (ox * ox) + (dy * dy) / (oy * oy)
            guard normOuter <= 1 else { return false }
            if s.filled { return true }
            let ix = rx - pad, iy = ry - pad
            if ix <= 0 || iy <= 0 { return true }
            let normInner = (dx * dx) / (ix * ix) + (dy * dy) / (iy * iy)
            return normInner >= 1
        case let .arrow(a, b, s):
            return Self.distanceFromPoint(p, toSegmentFrom: a, to: b) <= max(s.lineWidth / 2 + 4, tolerance)
        case let .pen(pts, s):
            return Self.hitPolyline(p, pts: pts, threshold: max(s.lineWidth / 2 + 4, tolerance))
        case let .mosaic(pts, s):
            return Self.hitPolyline(p, pts: pts, threshold: max(s.brushWidth / 2 + 4, tolerance))
        case .text, .number, .emoji:
            return boundingBox.insetBy(dx: -4, dy: -4).contains(p)
        }
    }

    func moved(by d: CGVector, in bounds: CGRect) -> SnapAnnotation {
        let box = boundingBox
        let movedBox = SnapGeometry.move(box, by: d, bounds: bounds)
        let dx = movedBox.minX - box.minX
        let dy = movedBox.minY - box.minY
        switch self {
        case let .rect(r, s): return .rect(r.offsetBy(dx: dx, dy: dy), s)
        case let .ellipse(r, s): return .ellipse(r.offsetBy(dx: dx, dy: dy), s)
        case let .arrow(a, b, s):
            return .arrow(CGPoint(x: a.x + dx, y: a.y + dy), CGPoint(x: b.x + dx, y: b.y + dy), s)
        case let .pen(pts, s): return .pen(pts.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }, s)
        case let .text(str, p, s): return .text(str, CGPoint(x: p.x + dx, y: p.y + dy), s)
        case let .mosaic(pts, s): return .mosaic(pts.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }, s)
        case let .number(n, c, s): return .number(n, CGPoint(x: c.x + dx, y: c.y + dy), s)
        case let .emoji(str, r): return .emoji(str, r.offsetBy(dx: dx, dy: dy))
        }
    }

    func resized(handle: SnapAnnotationHandle, to p: CGPoint, in bounds: CGRect, shift: Bool) -> SnapAnnotation {
        switch (self, handle) {
        case let (.arrow(_, b, s), .arrowStart):
            let raw = shift ? SnapGeometry.snapAngle(from: b, to: p) : p
            return .arrow(Self.clampPoint(raw, to: bounds), b, s)
        case let (.arrow(a, _, s), .arrowEnd):
            let raw = shift ? SnapGeometry.snapAngle(from: a, to: p) : p
            return .arrow(a, Self.clampPoint(raw, to: bounds), s)
        case let (.rect(r, s), .rect(h)):
            let nr = Self.resizedShapeRect(r, handle: h, to: p, bounds: bounds, shift: shift, minSize: 4)
            return .rect(nr, s)
        case let (.ellipse(r, s), .rect(h)):
            let nr = Self.resizedShapeRect(r, handle: h, to: p, bounds: bounds, shift: shift, minSize: 4)
            return .ellipse(nr, s)
        case let (.emoji(str, r), .rect(h)):
            let nr = Self.resizedSquareRect(r, handle: h, to: p, bounds: bounds, minSize: 16)
            return .emoji(str, nr)
        case let (.text(str, origin, s), .rect(h)):
            let oldBox = boundingBox
            let anchor = Self.anchorPoint(of: oldBox, oppositeTo: h)
            var nr = SnapGeometry.resize(oldBox, handle: h, to: p, bounds: bounds)
            nr = Self.enforceMinSize(nr, old: oldBox, handle: h, bounds: bounds, minSize: 8)
            let ratio: CGFloat
            switch h {
            case .left, .right:
                ratio = nr.width / max(oldBox.width, 1)
            default:
                ratio = nr.height / max(oldBox.height, 1)
            }
            var ns = s
            ns.fontSizeOverride = min(max(s.effectiveFontSize * ratio, 10), 144)
            let newSize = Self.textSize(str, ns)
            let newX: CGFloat
            switch h {
            case .topLeft, .left, .bottomLeft: newX = anchor.x - newSize.width
            case .topRight, .right, .bottomRight: newX = anchor.x
            default: newX = origin.x
            }
            let newTop: CGFloat
            switch h {
            case .bottomLeft, .bottom, .bottomRight: newTop = anchor.y
            case .topLeft, .top, .topRight: newTop = anchor.y + newSize.height
            default: newTop = origin.y
            }
            let clampedX = min(max(newX, bounds.minX), max(bounds.minX, bounds.maxX - newSize.width))
            let clampedTop = min(max(newTop, min(bounds.maxY, bounds.minY + newSize.height)), bounds.maxY)
            return .text(str, CGPoint(x: clampedX, y: clampedTop), ns)
        case let (.number(n, _, s), .rect(h)):
            let oldBox = boundingBox
            let nr = Self.resizedSquareRect(oldBox, handle: h, to: p, bounds: bounds, minSize: 16)
            let d = min(max(max(nr.width, nr.height), 16), 96)
            var ns = s
            ns.numberDiameterOverride = d
            let cx = min(max(nr.midX, bounds.minX + d / 2), max(bounds.minX + d / 2, bounds.maxX - d / 2))
            let cy = min(max(nr.midY, bounds.minY + d / 2), max(bounds.minY + d / 2, bounds.maxY - d / 2))
            return .number(n, CGPoint(x: cx, y: cy), ns)
        case let (.pen(pts, s), .rect(h)):
            return .pen(Self.scalePoints(pts, from: boundingBox, handle: h, to: p, bounds: bounds, minSize: 8), s)
        case let (.mosaic(pts, s), .rect(h)):
            return .mosaic(Self.scalePoints(pts, from: boundingBox, handle: h, to: p, bounds: bounds, minSize: 8), s)
        default:
            return self
        }
    }

    func applyingStyle(_ update: (inout SnapStyle) -> Void) -> SnapAnnotation {
        switch self {
        case let .rect(r, s): var s = s; update(&s); return .rect(r, s)
        case let .ellipse(r, s): var s = s; update(&s); return .ellipse(r, s)
        case let .arrow(a, b, s): var s = s; update(&s); return .arrow(a, b, s)
        case let .pen(pts, s): var s = s; update(&s); return .pen(pts, s)
        case let .text(str, p, s): var s = s; update(&s); return .text(str, p, s)
        case let .mosaic(pts, s): var s = s; update(&s); return .mosaic(pts, s)
        case let .number(n, c, s): var s = s; update(&s); return .number(n, c, s)
        case .emoji: return self
        }
    }

    func draw(in ctx: CGContext, mosaicImage: CGImage?, imageBounds: CGRect) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        switch self {
        case let .rect(r, s):
            if s.filled {
                ctx.setFillColor(s.color.cgColor)
                ctx.fill(r)
            } else {
                ctx.setStrokeColor(s.color.cgColor)
                ctx.setLineWidth(s.lineWidth)
                ctx.stroke(r)
            }
        case let .ellipse(r, s):
            if s.filled {
                ctx.setFillColor(s.color.cgColor)
                ctx.fillEllipse(in: r)
            } else {
                ctx.setStrokeColor(s.color.cgColor)
                ctx.setLineWidth(s.lineWidth)
                ctx.strokeEllipse(in: r)
            }
        case let .arrow(a, b, s):
            Self.drawArrow(ctx, a, b, s)
        case let .pen(pts, s):
            guard !pts.isEmpty else { return }
            if pts.count == 1 {
                ctx.setFillColor(s.color.cgColor)
                let w = s.lineWidth
                ctx.fillEllipse(in: CGRect(x: pts[0].x - w / 2, y: pts[0].y - w / 2, width: w, height: w))
                return
            }
            ctx.setStrokeColor(s.color.cgColor)
            ctx.setLineWidth(s.lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(Self.smoothPath(pts))
            ctx.strokePath()
        case let .text(str, p, s):
            let size = Self.textSize(str, s)
            Self.withGraphics(ctx) {
                (str as NSString).draw(with: CGRect(x: p.x, y: p.y - size.height, width: size.width, height: size.height),
                                       options: [.usesLineFragmentOrigin], attributes: s.textAttributes)
            }
        case let .mosaic(pts, s):
            guard let first = pts.first else { return }
            let path = CGMutablePath()
            path.move(to: first)
            if pts.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.01, y: first.y)) }
            pts.dropFirst().forEach { path.addLine(to: $0) }
            ctx.addPath(path)
            ctx.setLineWidth(s.brushWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            if let img = mosaicImage {
                ctx.draw(img, in: imageBounds)
            } else {
                // 纵深防御:即使纹理缺失也不暴露底图
                ctx.setFillColor(NSColor(white: 0.12, alpha: 1).cgColor)
                ctx.fill(imageBounds)
            }
        case let .number(n, c, s):
            let d = s.effectiveNumberDiameter
            ctx.setFillColor(s.color.cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: d * 0.55, weight: .bold),
                .foregroundColor: s.isLightColor ? NSColor.black : NSColor.white,
            ]
            let str = "\(n)"
            let size = str.size(withAttributes: attrs)
            Self.withGraphics(ctx) {
                str.draw(at: CGPoint(x: c.x - size.width / 2, y: c.y - size.height / 2), withAttributes: attrs)
            }
        case let .emoji(str, r):
            let std = r.standardized
            let side = min(std.width, std.height)
            let fontSize = max(side * 0.82, 8)
            let font = NSFont(name: "AppleColorEmoji", size: fontSize) ?? NSFont.systemFont(ofSize: fontSize)
            let attrs: [NSAttributedString.Key: Any] = [.font: font]
            let size = (str as NSString).size(withAttributes: attrs)
            Self.withGraphics(ctx) {
                (str as NSString).draw(at: CGPoint(x: std.midX - size.width / 2, y: std.midY - size.height / 2),
                                       withAttributes: attrs)
            }
        }
    }

    static func textSize(_ str: String, _ style: SnapStyle) -> CGSize {
        let r = (str as NSString).boundingRect(with: CGSize(width: 100000, height: 100000),
                                               options: [.usesLineFragmentOrigin], attributes: style.textAttributes)
        return CGSize(width: ceil(r.width) + 1, height: ceil(r.height))
    }

    private static func pointsBounds(_ pts: [CGPoint]) -> CGRect {
        guard let first = pts.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in pts.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegmentFrom a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 0.0001 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq, 0), 1)
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private static func hitPolyline(_ p: CGPoint, pts: [CGPoint], threshold: CGFloat) -> Bool {
        guard let first = pts.first else { return false }
        if pts.count == 1 { return hypot(p.x - first.x, p.y - first.y) <= threshold }
        for i in 1..<pts.count {
            if distanceFromPoint(p, toSegmentFrom: pts[i - 1], to: pts[i]) <= threshold { return true }
        }
        return false
    }

    private static func clampPoint(_ p: CGPoint, to bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, bounds.minX), bounds.maxX), y: min(max(p.y, bounds.minY), bounds.maxY))
    }

    private static func anchorPoint(of r: CGRect, oppositeTo h: SnapHandle) -> CGPoint {
        switch h {
        case .topLeft: return CGPoint(x: r.maxX, y: r.minY)
        case .top: return CGPoint(x: r.midX, y: r.minY)
        case .topRight: return CGPoint(x: r.minX, y: r.minY)
        case .right: return CGPoint(x: r.minX, y: r.midY)
        case .bottomRight: return CGPoint(x: r.minX, y: r.maxY)
        case .bottom: return CGPoint(x: r.midX, y: r.maxY)
        case .bottomLeft: return CGPoint(x: r.maxX, y: r.maxY)
        case .left: return CGPoint(x: r.maxX, y: r.midY)
        case .inside: return CGPoint(x: r.midX, y: r.midY)
        }
    }

    private static func enforceMinSize(_ nr: CGRect, old: CGRect, handle: SnapHandle, bounds: CGRect, minSize: CGFloat) -> CGRect {
        let anchor = anchorPoint(of: old, oppositeTo: handle)
        var minX = nr.minX, maxX = nr.maxX, minY = nr.minY, maxY = nr.maxY
        if maxX - minX < minSize {
            switch handle {
            case .topLeft, .left, .bottomLeft: minX = anchor.x - minSize; maxX = anchor.x
            case .topRight, .right, .bottomRight: minX = anchor.x; maxX = anchor.x + minSize
            default: minX = old.midX - minSize / 2; maxX = old.midX + minSize / 2
            }
        }
        if maxY - minY < minSize {
            switch handle {
            case .topLeft, .top, .topRight: minY = anchor.y; maxY = anchor.y + minSize
            case .bottomLeft, .bottom, .bottomRight: minY = anchor.y - minSize; maxY = anchor.y
            default: minY = old.midY - minSize / 2; maxY = old.midY + minSize / 2
            }
        }
        return SnapGeometry.move(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY), by: .zero, bounds: bounds)
    }

    private static func resizedShapeRect(_ r: CGRect, handle: SnapHandle, to p: CGPoint,
                                         bounds: CGRect, shift: Bool, minSize: CGFloat) -> CGRect {
        let std = r.standardized
        var target = p
        if shift && (handle == .topLeft || handle == .topRight || handle == .bottomRight || handle == .bottomLeft) {
            let anchor = anchorPoint(of: std, oppositeTo: handle)
            target = SnapGeometry.constrainSquare(from: anchor, to: p)
        }
        let nr = SnapGeometry.resize(std, handle: handle, to: target, bounds: bounds)
        return enforceMinSize(nr, old: std, handle: handle, bounds: bounds, minSize: minSize)
    }

    private static func resizedSquareRect(_ r: CGRect, handle: SnapHandle, to p: CGPoint,
                                          bounds: CGRect, minSize: CGFloat) -> CGRect {
        let std = r.standardized
        let anchor = anchorPoint(of: std, oppositeTo: handle)
        let nr = SnapGeometry.resize(std, handle: handle, to: p, bounds: bounds)
        var side = max(max(nr.width, nr.height), minSize)
        switch handle {
        case .topLeft:
            side = min(side, anchor.x - bounds.minX, bounds.maxY - anchor.y)
            side = max(side, min(minSize, bounds.width, bounds.height))
            return CGRect(x: anchor.x - side, y: anchor.y, width: side, height: side)
        case .topRight:
            side = min(side, bounds.maxX - anchor.x, bounds.maxY - anchor.y)
            side = max(side, min(minSize, bounds.width, bounds.height))
            return CGRect(x: anchor.x, y: anchor.y, width: side, height: side)
        case .bottomRight:
            side = min(side, bounds.maxX - anchor.x, anchor.y - bounds.minY)
            side = max(side, min(minSize, bounds.width, bounds.height))
            return CGRect(x: anchor.x, y: anchor.y - side, width: side, height: side)
        case .bottomLeft:
            side = min(side, anchor.x - bounds.minX, anchor.y - bounds.minY)
            side = max(side, min(minSize, bounds.width, bounds.height))
            return CGRect(x: anchor.x - side, y: anchor.y - side, width: side, height: side)
        case .top:
            side = min(side, bounds.maxY - anchor.y, bounds.width)
            return SnapGeometry.move(CGRect(x: anchor.x - side / 2, y: anchor.y, width: side, height: side), by: .zero, bounds: bounds)
        case .bottom:
            side = min(side, anchor.y - bounds.minY, bounds.width)
            return SnapGeometry.move(CGRect(x: anchor.x - side / 2, y: anchor.y - side, width: side, height: side), by: .zero, bounds: bounds)
        case .left:
            side = min(side, anchor.x - bounds.minX, bounds.height)
            return SnapGeometry.move(CGRect(x: anchor.x - side, y: anchor.y - side / 2, width: side, height: side), by: .zero, bounds: bounds)
        case .right:
            side = min(side, bounds.maxX - anchor.x, bounds.height)
            return SnapGeometry.move(CGRect(x: anchor.x, y: anchor.y - side / 2, width: side, height: side), by: .zero, bounds: bounds)
        case .inside:
            return std
        }
    }

    private static func scalePoints(_ pts: [CGPoint], from oldBox: CGRect, handle: SnapHandle,
                                    to p: CGPoint, bounds: CGRect, minSize: CGFloat) -> [CGPoint] {
        var nr = SnapGeometry.resize(oldBox, handle: handle, to: p, bounds: bounds)
        nr = enforceMinSize(nr, old: oldBox, handle: handle, bounds: bounds, minSize: minSize)
        return pts.map { pt in
            let nx = oldBox.width > 0.5 ? nr.minX + (pt.x - oldBox.minX) / oldBox.width * nr.width : nr.midX
            let ny = oldBox.height > 0.5 ? nr.minY + (pt.y - oldBox.minY) / oldBox.height * nr.height : nr.midY
            return CGPoint(x: nx, y: ny)
        }
    }

    private static func withGraphics(_ ctx: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawArrow(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint, _ s: SnapStyle) {
        let len = hypot(b.x - a.x, b.y - a.y)
        guard len > 0 else { return }
        let head = min(s.lineWidth * 4 + 6, len)
        let ux = (b.x - a.x) / len, uy = (b.y - a.y) / len
        let base = CGPoint(x: b.x - ux * head, y: b.y - uy * head)
        let half = head * tan(.pi / 6)
        ctx.setStrokeColor(s.color.cgColor)
        ctx.setFillColor(s.color.cgColor)
        ctx.setLineWidth(s.lineWidth)
        ctx.setLineCap(.butt)
        ctx.move(to: a)
        ctx.addLine(to: base)
        ctx.strokePath()
        ctx.move(to: b)
        ctx.addLine(to: CGPoint(x: base.x - uy * half, y: base.y + ux * half))
        ctx.addLine(to: CGPoint(x: base.x + uy * half, y: base.y - ux * half))
        ctx.closePath()
        ctx.fillPath()
    }

    private static func smoothPath(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.move(to: pts[0])
        for i in 1..<pts.count {
            let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
            path.addQuadCurve(to: mid, control: pts[i - 1])
        }
        path.addLine(to: pts[pts.count - 1])
        return path
    }
}

enum SnapMosaic {
    /// 整图像素化,马赛克笔刷从中取像素
    static func make(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let ci = CIImage(cgImage: image)
        guard let f = CIFilter(name: "CIPixellate") else { return nil }
        f.setValue(ci.clampedToExtent(), forKey: kCIInputImageKey)
        f.setValue(10 * scale, forKey: kCIInputScaleKey)
        f.setValue(CIVector(x: ci.extent.midX, y: ci.extent.midY), forKey: kCIInputCenterKey)
        guard let out = f.outputImage?.cropped(to: ci.extent) else { return nil }
        return CIContext().createCGImage(out, from: ci.extent)
    }
}
