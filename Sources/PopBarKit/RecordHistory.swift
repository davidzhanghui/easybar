import Cocoa
import QuickLookThumbnailing
import PopBarCore
import PopBarPlatform
import PopBarDesign

struct RecordEntry: Codable, Equatable {
    var path: String
    var createdAt: Double
    var duration: Double
    var bytes: Int64
    /// GIF 导出产物,也算一条录制记录
    var isGIF: Bool
    /// 导出成品的原始录屏路径;nil = 本身就是原始录屏(旧数据没有这个字段,解码为 nil)
    var source: String? = nil

    var url: URL { URL(fileURLWithPath: path) }
    var isExported: Bool { source != nil }
    /// 原始录屏仍在磁盘上时才返回
    var sourceURL: URL? {
        guard let source, FileManager.default.fileExists(atPath: source) else { return nil }
        return URL(fileURLWithPath: source)
    }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
    var isOffline: Bool { !exists }
}

/// 「最近录制」:只存路径元数据,缺失文件保留为离线状态以便外接盘重连或重新关联
@MainActor
final class RecordHistory {
    static let shared = RecordHistory()
    static let limit = 10
    static let didChange = Notification.Name("PopBarRecordHistoryChanged")

    private(set) var entries: [RecordEntry] = []

    static var fileURL: URL { PopBarConfig.directoryURL.appendingPathComponent("recordings.json") }

    private init() { load() }

    func add(url: URL, duration: Double, isGIF: Bool = false, source: URL? = nil) {
        let e = RecordEntry(path: url.path, createdAt: Date().timeIntervalSince1970,
                            duration: duration, bytes: RecordUtil.fileSize(url), isGIF: isGIF,
                            source: source?.path)
        entries.removeAll { $0.path == e.path }
        entries.insert(e, at: 0)
        prune()
        save()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// 导出成品 → 原始录屏(多次导出也追到最初那一份);不是导出成品返回 nil
    func originalURL(for url: URL) -> URL? {
        var path = url.path
        var seen: Set<String> = [path]
        while let src = entries.first(where: { $0.path == path })?.source, !seen.contains(src) {
            seen.insert(src)
            path = src
        }
        guard path != url.path, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// 仅移除历史记录(默认不删除磁盘上的旁挂数据)
    func remove(path: String, trashSidecar: Bool = false) {
        entries.removeAll { $0.path == path }
        save()
        if trashSidecar {
            _ = RecordDataStore.trash(for: URL(fileURLWithPath: path))
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    struct TrashAllResult {
        let removedCount: Int
        let trashedFileCount: Int
        let skippedProtectedCount: Int
        let failedCount: Int
        let firstError: Error?
    }

    /// 移入废纸篓成功后才移除历史与旁挂数据;废纸篓操作失败则保持记录与旁挂完整
    func trashEntry(path: String) throws {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        _ = RecordDataStore.trash(for: url)
        entries.removeAll { $0.path == path }
        save()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    nonisolated private static func trashEntriesOnDisk(_ snapshot: [RecordEntry])
        -> (removedPaths: Set<String>, trashedFileCount: Int, skippedProtectedCount: Int, failedCount: Int, firstError: Error?) {
        let fm = FileManager.default
        var removedPaths: Set<String> = []
        var trashedFileCount = 0
        var skippedProtectedCount = 0
        var failedCount = 0
        var firstError: Error?

        for entry in snapshot {
            if RecordDataStore.isProtected(key: RecordDataStore.key(for: entry.url)) {
                skippedProtectedCount += 1
                continue
            }
            if fm.fileExists(atPath: entry.path) {
                do {
                    try fm.trashItem(at: entry.url, resultingItemURL: nil)
                    trashedFileCount += 1
                } catch {
                    failedCount += 1
                    if firstError == nil { firstError = error }
                    continue
                }
            }
            _ = RecordDataStore.trash(for: entry.url)
            removedPaths.insert(entry.path)
        }
        return (removedPaths, trashedFileCount, skippedProtectedCount, failedCount, firstError)
    }

    /// 批量将当前记录对应的视频文件及旁挂目录移入废纸篓，跳过受保护的活跃录制会话
    func trashAllAsync() async -> TrashAllResult {
        let snapshot = entries
        guard !snapshot.isEmpty else {
            return TrashAllResult(removedCount: 0, trashedFileCount: 0, skippedProtectedCount: 0, failedCount: 0, firstError: nil)
        }
        let disk = await Task.detached(priority: .userInitiated) {
            Self.trashEntriesOnDisk(snapshot)
        }.value

        let beforeCount = entries.count
        if !disk.removedPaths.isEmpty {
            entries.removeAll { disk.removedPaths.contains($0.path) }
            if entries.count != beforeCount {
                save()
            }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
        return TrashAllResult(
            removedCount: max(0, beforeCount - entries.count),
            trashedFileCount: disk.trashedFileCount,
            skippedProtectedCount: disk.skippedProtectedCount,
            failedCount: disk.failedCount,
            firstError: disk.firstError
        )
    }

    /// 重新关联原片路径(含迁移 sidecar / camera.mov)
    @discardableResult
    func relink(path: String, to newURL: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: newURL.path) else { return false }
        guard let idx = entries.firstIndex(where: { $0.path == path }) else { return false }
        let oldURL = URL(fileURLWithPath: path)
        _ = RecordDataStore.relink(from: oldURL, to: newURL)
        entries[idx].path = newURL.path
        entries[idx].bytes = RecordUtil.fileSize(newURL)
        save()
        NotificationCenter.default.post(name: Self.didChange, object: self)
        return true
    }

    /// 默认只裁剪超出 limit 的历史条数并异步做带保护的旁挂整理,不把离线/外接盘条目直接删光
    func prune(removeMissing: Bool = false) {
        let before = entries
        if removeMissing {
            entries = entries.filter { $0.exists || RecordDataStore.isOnUnmountedVolume($0.path) }
        }
        if entries.count > Self.limit { entries = Array(entries.prefix(Self.limit)) }
        if entries != before { save() }
        RecordDataStore.pruneOrphansAsync(trackedPaths: Set(entries.map(\.path)))
    }

    func clear() {
        entries = []
        save()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: PopBarConfig.directoryURL, withIntermediateDirectories: true)
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    /// 从磁盘重新加载录屏历史（全局备份恢复后调用）
    func reload() {
        load()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// 损坏时静默重建
    private func load() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let list = try? JSONDecoder().decode([RecordEntry].self, from: data) else {
            entries = []
            return
        }
        entries = list
        prune()
    }

    // MARK: - 菜单

    func menuItem() -> NSMenuItem? {
        prune()
        guard !entries.isEmpty else { return nil }
        let sub = NSMenu()
        for e in entries {
            let item = NSMenuItem(title: title(e), action: nil, keyEquivalent: "")
            item.image = Self.placeholderIcon(e)
            item.representedObject = e.path
            let actions = NSMenu()
            for (title, sel, needsFile) in [
                (L10n.t("播放", "Play"), #selector(RecordMenuActions.open(_:)), true),
                (L10n.t("编辑并导出…", "Edit & Export…"), #selector(RecordMenuActions.exportVideo(_:)), true),
                (L10n.t("在 Finder 中显示", "Show in Finder"), #selector(RecordMenuActions.reveal(_:)), true),
                (L10n.t("复制路径", "Copy Path"), #selector(RecordMenuActions.copyPath(_:)), false),
                (L10n.t("复制文件", "Copy File"), #selector(RecordMenuActions.copyFile(_:)), true),
                (L10n.t("删除", "Move to Trash"), #selector(RecordMenuActions.trash(_:)), false),
            ] {
                let a = NSMenuItem(title: title, action: sel, keyEquivalent: "")
                a.target = RecordMenuActions.shared
                a.representedObject = e.path
                if needsFile && e.isOffline { a.isEnabled = false }
                actions.addItem(a)
            }
            item.submenu = actions
            sub.addItem(item)
            if !e.isOffline {
                Self.loadThumbnail(e.url) { image in
                    guard let image else { return }
                    item.image = image
                }
            }
        }
        sub.addItem(.separator())
        let clearItem = NSMenuItem(title: L10n.t("清空列表", "Clear List"),
                                   action: #selector(RecordMenuActions.clearList), keyEquivalent: "")
        clearItem.target = RecordMenuActions.shared
        sub.addItem(clearItem)
        let root = NSMenuItem(title: L10n.t("最近录制", "Recent Recordings"), action: nil, keyEquivalent: "")
        root.submenu = sub
        return root
    }

    private func title(_ e: RecordEntry) -> String {
        let name = e.url.lastPathComponent
        let dur = RecordUtil.durationText(e.duration)
        let base = "\(name) · \(dur) · \(RecordUtil.byteText(e.bytes))"
        return e.isOffline ? "\(base) · \(L10n.t("离线", "Offline"))" : base
    }

    private static func placeholderIcon(_ e: RecordEntry) -> NSImage? {
        let symbol = e.isGIF ? "photo" : "film"
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        img?.size = NSSize(width: 16, height: 16)
        return img
    }

    /// 缩略图异步补上,生成前显示符号图标
    private static func loadThumbnail(_ url: URL, done: @escaping (NSImage?) -> Void) {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 64, height: 64),
                                                   scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { thumb, _ in
            guard let cg = thumb?.cgImage else { return done(nil) }
            let aspect = CGFloat(cg.width) / CGFloat(max(cg.height, 1))
            let image = NSImage(cgImage: cg, size: CGSize(width: 32 * aspect, height: 32))
            DispatchQueue.main.async { done(image) }
        }
    }
}

final class RecordMenuActions: NSObject {
    static let shared = RecordMenuActions()

    private func url(_ item: NSMenuItem) -> URL? {
        guard let p = item.representedObject as? String else { return nil }
        return URL(fileURLWithPath: p)
    }

    @objc func open(_ item: NSMenuItem) {
        guard let u = url(item) else { return }
        NSWorkspace.shared.open(u)
    }

    @objc func reveal(_ item: NSMenuItem) {
        guard let u = url(item) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([u])
    }

    @objc func copyPath(_ item: NSMenuItem) {
        guard let p = item.representedObject as? String else { return }
        PasteboardGuard.write(p)
    }

    @objc func copyFile(_ item: NSMenuItem) {
        guard let u = url(item) else { return }
        PasteboardGuard.write(urls: [u])
    }

    /// 删除走废纸篓,失败时保留原记录和旁挂数据
    @objc func trash(_ item: NSMenuItem) {
        guard let u = url(item) else { return }
        Task { @MainActor in
            do {
                try RecordHistory.shared.trashEntry(path: u.path)
            } catch {
                NSSound.beep()
                FloatingBarController.shared.showResult(L10n.t("删除失败：", "Failed to move to Trash: ") + error.localizedDescription)
            }
        }
    }

    /// 统一导出面板:裁剪 / 压缩 / 涟漪 / 摄像头 / 水印(FR-36)
    @objc func exportVideo(_ item: NSMenuItem) {
        guard let u = url(item) else { return }
        Task { @MainActor in RecordExportController.shared.show(url: u) }
    }

    @objc func clearList() {
        Task { @MainActor in RecordHistory.shared.clear() }
    }
}
