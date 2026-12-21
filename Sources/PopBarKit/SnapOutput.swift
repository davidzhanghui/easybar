import Cocoa
import PopBarCore
import PopBarPlatform
import PopBarDesign

enum SnapOutputError: LocalizedError {
    case invalidSelection
    case missingMosaic
    case renderFailed
    case encodeFailed

    var errorDescription: String? {
        switch self {
        case .invalidSelection:
            return L10n.t("截屏选区无效，无法裁剪输出", "Invalid selection; unable to crop screenshot")
        case .missingMosaic:
            return L10n.t("马赛克遮挡资源不可用，已阻止输出原图", "Unable to apply mosaic; output was blocked to protect your privacy")
        case .renderFailed:
            return L10n.t("截屏标注合成失败，请重试", "Couldn’t render screenshot annotations. Please try again.")
        case .encodeFailed:
            return L10n.t("图片编码失败", "Failed to encode image")
        }
    }
}

/// 截屏输出:合成(裁剪 + 后续标注渲染)→ 复制 / 保存 / OCR
enum SnapOutput {
    /// selection 为视图坐标(左下原点,点);标注坐标与选区同一空间
    static func compose(image: CGImage, scale: CGFloat, selection: CGRect, viewHeight: CGFloat,
                        annotations: [SnapAnnotation] = [], mosaicImage: CGImage? = nil) throws -> CGImage {
        guard scale.isFinite, scale > 0, viewHeight.isFinite, viewHeight > 0 else {
            throw SnapOutputError.invalidSelection
        }
        let px = SnapGeometry.pixelRect(selection, viewHeight: viewHeight, scale: scale)
        let imageRect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let clipped = px.intersection(imageRect)
        guard px.width >= 1, px.height >= 1,
              !clipped.isNull, clipped.width >= 1, clipped.height >= 1,
              px.minX >= -1, px.minY >= -1,
              px.maxX <= CGFloat(image.width) + 1, px.maxY <= CGFloat(image.height) + 1,
              let cropped = image.cropping(to: clipped) else {
            throw SnapOutputError.invalidSelection
        }
        guard !annotations.isEmpty else { return cropped }
        if annotations.contains(where: \.isMosaic), mosaicImage == nil {
            throw SnapOutputError.missingMosaic
        }
        return try render(cropped, scale: scale, selection: selection, viewHeight: viewHeight,
                          imageBounds: CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: viewHeight),
                          annotations: annotations, mosaicImage: mosaicImage)
    }

    private static func render(_ base: CGImage, scale: CGFloat, selection: CGRect, viewHeight: CGFloat,
                               imageBounds: CGRect, annotations: [SnapAnnotation], mosaicImage: CGImage?) throws -> CGImage {
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = base.colorSpace.flatMap {
            CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8,
                      bytesPerRow: 0, space: $0, bitmapInfo: info)
        } ?? CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8,
                       bytesPerRow: 0, space: sRGB, bitmapInfo: info)
        guard let ctx else { throw SnapOutputError.renderFailed }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -selection.minX, y: -selection.minY)
        for a in annotations { a.draw(in: ctx, mosaicImage: mosaicImage, imageBounds: imageBounds) }
        guard let out = ctx.makeImage() else { throw SnapOutputError.renderFailed }
        return out
    }

    @discardableResult
    static func copy(_ img: CGImage, scale: CGFloat) -> Data? {
        let rep = NSBitmapImageRep(cgImage: img)
        let nsImage = NSImage(cgImage: img, size: NSSize(width: CGFloat(img.width) / scale,
                                                         height: CGFloat(img.height) / scale))
        let item = NSPasteboardItem()
        let png = rep.representation(using: .png, properties: [:])
        if let png { item.setData(png, forType: .png) }
        if let tiff = nsImage.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        PasteboardGuard.write(items: [item], record: true)
        return png
    }

    static func saveImage(_ img: CGImage, to dir: URL, isJPG: Bool, now: Date = Date()) -> Result<(url: URL, data: Data), Error> {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stem = "EasyBar \(fmt.string(from: now))"
        let ext = isJPG ? "jpg" : "png"
        let rep = NSBitmapImageRep(cgImage: img)
        guard let data = isJPG ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
                               : rep.representation(using: .png, properties: [:]) else {
            return .failure(SnapOutputError.encodeFailed)
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 1...999 {
                let name = i == 1 ? "\(stem).\(ext)" : "\(stem)-\(i).\(ext)"
                let url = dir.appendingPathComponent(name)
                do {
                    try data.write(to: url, options: .withoutOverwriting)
                    return .success((url, data))
                } catch CocoaError.fileWriteFileExists {
                    continue
                } catch let err as POSIXError where err.code == .EEXIST {
                    continue
                } catch {
                    return .failure(error)
                }
            }
            return .failure(CocoaError(.fileWriteFileExists))
        } catch {
            return .failure(error)
        }
    }

    static func save(_ img: CGImage, scale: CGFloat = 2) {
        let cfg = ConfigStore.shared.config.snap
        let isJPG = cfg.format == .jpg
        let dir = URL(fileURLWithPath: (cfg.saveDir as NSString).expandingTildeInPath, isDirectory: true)
        switch saveImage(img, to: dir, isJPG: isJPG) {
        case let .success((url, _)):
            FloatingBarController.shared.showResult(
                L10n.t("已保存：", "Saved: ") + url.lastPathComponent,
                buttons: [(L10n.t("在 Finder 中显示", "Show in Finder"), {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                })])
        case let .failure(error):
            NSSound.beep()
            FloatingBarController.shared.showResult(
                L10n.t("保存失败：", "Couldn’t save image: ") + error.localizedDescription,
                buttons: [
                    (L10n.t("复制图片", "Copy Image"), { copy(img, scale: scale) }),
                    (L10n.t("另存为…", "Save As…"), { Task { @MainActor in saveAsPanel(img, isJPG: isJPG) } }),
                ])
        }
    }

    @MainActor
    private static func saveAsPanel(_ img: CGImage, isJPG: Bool) {
        let panel = NSSavePanel()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        panel.nameFieldStringValue = "EasyBar \(fmt.string(from: Date())).\(isJPG ? "jpg" : "png")"
        panel.allowedContentTypes = [isJPG ? .jpeg : .png]
        NSApp.activateForUI()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let rep = NSBitmapImageRep(cgImage: img)
        guard let data = isJPG ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
                               : rep.representation(using: .png, properties: [:]) else {
            NSSound.beep()
            return
        }
        do {
            try data.write(to: url)
            FloatingBarController.shared.showResult(
                L10n.t("已保存：", "Saved: ") + url.lastPathComponent,
                buttons: [(L10n.t("在 Finder 中显示", "Show in Finder"), {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                })])
        } catch {
            NSSound.beep()
            FloatingBarController.shared.showResult(L10n.t("保存失败：", "Couldn’t save image: ") + error.localizedDescription)
        }
    }

    static func ocr(_ img: CGImage) {
        TranslateTriggers.handleOCRImage(img)
    }
}
