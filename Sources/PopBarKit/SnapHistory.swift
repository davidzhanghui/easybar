import Cocoa
import ImageIO
import PopBarCore
import PopBarPlatform
import PopBarDesign

/// 截图历史:默认关闭;PNG 存在 Application Support/EasyBar/Snaps,文件名带 @Nx 记录缩放
enum SnapHistory {
    struct Entry: Equatable {
        let url: URL
        let date: Date
        let scale: CGFloat
        let pixelSize: CGSize
    }

    struct ClearResult {
        let trashedCount: Int
        let failedCount: Int
        let firstError: Error?
    }

    static let didChange = Notification.Name("PopBarSnapHistoryChanged")
    static var dir: URL { PopBarConfig.directoryURL.appendingPathComponent("Snaps", isDirectory: true) }

    private static let queue = DispatchQueue(label: "popbar.snap.history", qos: .utility)
    private static let genLock = NSLock()
    private static var generation: UInt64 = 0

    private static func currentGeneration() -> UInt64 {
        genLock.lock(); defer { genLock.unlock() }
        return generation
    }

    private static func bumpGeneration() -> UInt64 {
        genLock.lock(); defer { genLock.unlock() }
        generation &+= 1
        return generation
    }

    private static func makeFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return f
    }

    /// 按文件名(时间戳)倒序,返回超出 limit 的最旧文件
    static func toDelete(_ names: [String], limit: Int) -> [String] {
        let keep = min(max(limit, 1), 200)
        return Array(names.sorted(by: >).dropFirst(keep))
    }

    static func add(_ img: CGImage, scale: CGFloat, pngData: Data? = nil) {
        let cfg = ConfigStore.shared.config.snap.history
        guard cfg.enabled else { return }
        let stamp = makeFormatter().string(from: Date())
        let scaleInt = max(Int(scale.rounded()), 1)
        let dir = Self.dir
        let gen = currentGeneration()
        queue.async {
            guard currentGeneration() == gen else { return }
            let encoded = pngData ?? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
            guard let data = encoded, currentGeneration() == gen else { return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard currentGeneration() == gen else { return }
            for i in 1...99 {
                let name = i == 1 ? "\(stamp)@\(scaleInt)x.png" : "\(stamp)-\(i)@\(scaleInt)x.png"
                let url = dir.appendingPathComponent(name)
                do {
                    try data.write(to: url, options: .withoutOverwriting)
                    break
                } catch CocoaError.fileWriteFileExists {
                    continue
                } catch {
                    break
                }
            }
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".png") }
            for n in toDelete(names, limit: cfg.limit) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(n)) }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: didChange, object: nil)
            }
        }
    }

    /// 最新在前
    static func entries() -> [Entry] {
        let fmt = makeFormatter()
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".png") }.sorted(by: >)
        return names.compactMap { n in
            let prefix = String(n.prefix { $0 != "@" })
            let stamp = prefix.split(separator: "-").prefix(3).joined(separator: "-")
            guard let date = fmt.date(from: stamp) else { return nil }
            let scaleText = n.drop { $0 != "@" }.dropFirst().prefix { $0 != "x" }
            let url = dir.appendingPathComponent(n)
            var size = CGSize.zero
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let pw = props[kCGImagePropertyPixelWidth] as? CGFloat, let ph = props[kCGImagePropertyPixelHeight] as? CGFloat {
                size = CGSize(width: pw, height: ph)
            }
            return Entry(url: url, date: date, scale: CGFloat(Int(scaleText) ?? 2), pixelSize: size)
        }
    }

    static func entriesAsync(completion: @escaping @MainActor ([Entry]) -> Void) {
        queue.async {
            let list = entries()
            Task { @MainActor in completion(list) }
        }
    }

    static func trim(limit: Int) {
        let dir = Self.dir
        queue.async {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".png") }
            for n in toDelete(names, limit: limit) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(n)) }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: didChange, object: nil)
            }
        }
    }

    static func clear() {
        _ = bumpGeneration()
        let dir = Self.dir
        queue.async {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where n.hasSuffix(".png") {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(n))
            }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: didChange, object: nil)
            }
        }
    }

    /// 将历史目录中的所有截图移入废纸篓（可恢复），并递增代次阻止在途写入回写
    static func trashAll(completion: (@MainActor (ClearResult) -> Void)? = nil) {
        _ = bumpGeneration()
        let dir = Self.dir
        queue.async {
            let fm = FileManager.default
            let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".png") }
            var trashedCount = 0
            var failedCount = 0
            var firstError: Error?
            for n in names {
                let url = dir.appendingPathComponent(n)
                do {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                    trashedCount += 1
                } catch {
                    failedCount += 1
                    if firstError == nil { firstError = error }
                }
            }
            let result = ClearResult(trashedCount: trashedCount, failedCount: failedCount, firstError: firstError)
            Task { @MainActor in
                NotificationCenter.default.post(name: didChange, object: nil)
                completion?(result)
            }
        }
    }

    static func flush() {
        queue.sync {}
    }

    // MARK: - 菜单

    /// 开启且有记录时返回「截图历史」子菜单项
    static func menuItem() -> NSMenuItem? {
        let cfg = ConfigStore.shared.config.snap.history
        guard cfg.enabled else { return nil }
        let list = Array(entries().prefix(min(max(cfg.limit, 1), 200)))
        guard !list.isEmpty else { return nil }
        let sub = NSMenu()
        let cal = Calendar.current
        let timeFmt = DateFormatter()
        timeFmt.locale = L10n.locale
        for e in list {
            timeFmt.dateFormat = DateFormatter.dateFormat(
                fromTemplate: cal.isDateInToday(e.date) ? "j:mm:ss" : "MMM d, j:mm",
                options: 0,
                locale: L10n.locale
            )
            let item = NSMenuItem(title: "\(timeFmt.string(from: e.date)) · \(Int(e.pixelSize.width))×\(Int(e.pixelSize.height))",
                                  action: nil, keyEquivalent: "")
            item.image = thumbnail(e.url)
            let actions = NSMenu()
            for (title, sel) in [(L10n.t("复制", "Copy"), #selector(HistoryActions.copy(_:))),
                                 (L10n.t("贴图", "Pin to Screen"), #selector(HistoryActions.pin(_:))),
                                 (L10n.t("在 Finder 中显示", "Show in Finder"), #selector(HistoryActions.reveal(_:)))] {
                let a = NSMenuItem(title: title, action: sel, keyEquivalent: "")
                a.target = HistoryActions.shared
                a.representedObject = e
                actions.addItem(a)
            }
            item.submenu = actions
            sub.addItem(item)
        }
        sub.addItem(.separator())
        for (title, sel) in [(L10n.t("打开文件夹", "Open Folder"), #selector(HistoryActions.openFolder)),
                             (L10n.t("清空历史", "Clear History"), #selector(HistoryActions.clearAll))] {
            let a = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            a.target = HistoryActions.shared
            sub.addItem(a)
        }
        let root = NSMenuItem(title: L10n.t("截图历史", "Screenshot History"), action: nil, keyEquivalent: "")
        root.submenu = sub
        return root
    }

    private static func thumbnail(_ url: URL) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 64,
                  kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        let aspect = CGFloat(cg.width) / CGFloat(max(cg.height, 1))
        return NSImage(cgImage: cg, size: CGSize(width: 32 * aspect, height: 32))
    }

    final class HistoryActions: NSObject {
        static let shared = HistoryActions()

        private func entry(_ item: NSMenuItem) -> Entry? { item.representedObject as? Entry }

        private func load(_ e: Entry) -> CGImage? {
            NSImage(contentsOf: e.url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }

        @objc func copy(_ item: NSMenuItem) {
            guard let e = entry(item), let img = load(e) else { return }
            SnapOutput.copy(img, scale: e.scale)
        }

        @objc func pin(_ item: NSMenuItem) {
            guard let e = entry(item), let img = load(e) else { return }
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
            var size = CGSize(width: CGFloat(img.width) / e.scale, height: CGFloat(img.height) / e.scale)
            let fit = min(screen.frame.width * 0.8 / size.width, screen.frame.height * 0.8 / size.height, 1)
            size = CGSize(width: size.width * fit, height: size.height * fit)
            let f = screen.frame
            SnapPinWindow.show(image: img, scale: e.scale, frame: CGRect(
                x: f.midX - size.width / 2, y: f.midY - size.height / 2, width: size.width, height: size.height))
        }

        @objc func reveal(_ item: NSMenuItem) {
            guard let e = entry(item) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([e.url])
        }

        @objc func openFolder() {
            try? FileManager.default.createDirectory(at: SnapHistory.dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(SnapHistory.dir)
        }

        @objc func clearAll() {
            let a = NSAlert()
            a.messageText = L10n.t("清空截图历史？", "Clear Screenshot History?")
            a.informativeText = L10n.t("将删除历史目录中的所有截图，不可恢复。", "All screenshots in the history folder will be permanently deleted. This action cannot be undone.")
            a.addButton(withTitle: L10n.t("清空", "Clear History"))
            a.addButton(withTitle: L10n.t("取消", "Cancel"))
            NSApp.activateForUI()
            if a.runModal() == .alertFirstButtonReturn { SnapHistory.clear() }
        }
    }
}
