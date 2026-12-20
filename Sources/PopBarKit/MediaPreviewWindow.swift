import Cocoa
import SwiftUI
import AVKit
import PopBarCore
import PopBarPlatform
import PopBarDesign

// MARK: - 预览条目模型

enum MediaPreviewItem: Equatable, Identifiable {
    case screenshot(SnapHistory.Entry)
    case recording(RecordEntry)

    var id: String {
        switch self {
        case .screenshot(let e): return "snap:\(e.url.path)"
        case .recording(let e): return "rec:\(e.path)"
        }
    }

    var url: URL {
        switch self {
        case .screenshot(let e): return e.url
        case .recording(let e): return e.url
        }
    }

    var isScreenshot: Bool {
        if case .screenshot = self { return true }
        return false
    }

    var isGIF: Bool {
        guard case .recording(let e) = self else { return false }
        return e.isGIF || e.url.pathExtension.lowercased() == "gif"
    }

    var isVideo: Bool {
        !isScreenshot && !isGIF
    }

    var title: String {
        switch self {
        case .screenshot(let e):
            return SnapTile.dateText(e.date)
        case .recording(let e):
            return e.url.lastPathComponent
        }
    }

    var subtitle: String {
        switch self {
        case .screenshot(let e):
            let dim = "\(Int(e.pixelSize.width))×\(Int(e.pixelSize.height))"
            let bytes = RecordUtil.fileSize(e.url)
            if bytes > 0 {
                return "\(dim) · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
            }
            return dim
        case .recording(let e):
            let dur = RecordUtil.durationText(e.duration)
            let size = ByteCountFormatter.string(fromByteCount: e.bytes, countStyle: .file)
            let time = Date(timeIntervalSince1970: e.createdAt).formatted(date: .abbreviated, time: .shortened)
            return "\(dur) · \(size) · \(time)"
        }
    }
}

// MARK: - 预览状态

@MainActor
final class MediaPreviewState: ObservableObject {
    enum ZoomMode: Equatable {
        case fit
        case actual
    }

    @Published var items: [MediaPreviewItem] = []
    @Published var index: Int = 0
    @Published var zoomMode: ZoomMode = .fit
    @Published var copied: Bool = false

    var current: MediaPreviewItem? {
        guard items.indices.contains(index) else { return nil }
        return items[index]
    }

    var canStepPrevious: Bool { index > 0 }
    var canStepNext: Bool { index + 1 < items.count }

    var showingScreenshots: Bool {
        current?.isScreenshot == true
    }

    var showingRecordings: Bool {
        guard let c = current else { return false }
        return !c.isScreenshot
    }

    func set(items: [MediaPreviewItem], selectedIndex: Int) {
        self.items = items
        if items.isEmpty {
            index = 0
        } else {
            index = min(max(selectedIndex, 0), items.count - 1)
        }
        zoomMode = .fit
        copied = false
    }

    func step(_ delta: Int) {
        guard !items.isEmpty else { return }
        let next = min(max(index + delta, 0), items.count - 1)
        guard next != index else { return }
        index = next
        zoomMode = .fit
        copied = false
    }

    @discardableResult
    func removeItem(path: String) -> Bool {
        guard let removedIndex = items.firstIndex(where: { $0.url.path == path }) else {
            return !items.isEmpty
        }
        items.remove(at: removedIndex)
        if items.isEmpty {
            index = 0
            zoomMode = .fit
            copied = false
            return false
        }
        if removedIndex < index {
            index -= 1
        } else if index >= items.count {
            index = items.count - 1
        }
        zoomMode = .fit
        copied = false
        return true
    }
}

// MARK: - 快捷键窗口

private final class MediaPreviewNSWindow: NSWindow {
    var onStep: ((Int) -> Void)?
    var allowsArrowStep: (() -> Bool)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Esc
            close()
            return
        case 123: // ←
            if allowsArrowStep?() == true {
                onStep?(-1)
                return
            }
        case 124: // →
            if allowsArrowStep?() == true {
                onStep?(1)
                return
            }
        default:
            break
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

// MARK: - 窗口控制器

@MainActor
final class MediaPreviewWindow: NSObject, NSWindowDelegate {
    static let shared = MediaPreviewWindow()

    private var window: MediaPreviewNSWindow?
    private let state = MediaPreviewState()

    func showScreenshot(_ entry: SnapHistory.Entry, in all: [SnapHistory.Entry]) {
        let list = all.isEmpty ? [entry] : all
        let idx = list.firstIndex(where: { $0.url.path == entry.url.path }) ?? 0
        state.set(items: list.map { .screenshot($0) }, selectedIndex: idx)
        present()
    }

    func showRecording(_ entry: RecordEntry, in all: [RecordEntry]) {
        guard !entry.isOffline else { return }
        let online = all.filter { !$0.isOffline }
        let list = online.isEmpty ? [entry] : online
        let idx = list.firstIndex(where: { $0.path == entry.path }) ?? 0
        state.set(items: list.map { .recording($0) }, selectedIndex: idx)
        present()
    }

    func close() {
        window?.close()
    }

    func closeIfShowingScreenshots() {
        if state.showingScreenshots {
            close()
        }
    }

    func closeIfShowingRecordings() {
        if state.showingRecordings {
            close()
        }
    }

    func handleItemRemoved(path: String) {
        guard !state.items.isEmpty else { return }
        if !state.removeItem(path: path) {
            close()
        } else {
            window?.title = state.current?.title ?? L10n.t("媒体预览", "Media Preview")
        }
    }

    private func present() {
        let w = window ?? makeWindow()
        window = w
        w.title = state.current?.title ?? L10n.t("媒体预览", "Media Preview")
        if !w.isVisible, let vf = ScreenPlacement.screen(containing: NSEvent.mouseLocation)?.visibleFrame {
            let size = NSSize(width: min(960, vf.width - 100), height: min(680, vf.height - 100))
            w.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2,
                              width: size.width, height: size.height), display: false)
        }
        NSApp.activateForUI()
        w.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> MediaPreviewNSWindow {
        let w = MediaPreviewNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 520, height: 380)
        w.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        w.delegate = self
        w.allowsArrowStep = { [weak self] in
            guard let item = self?.state.current else { return false }
            return !item.isVideo
        }
        w.onStep = { [weak self] delta in
            guard let self else { return }
            self.state.step(delta)
            self.window?.title = self.state.current?.title ?? L10n.t("媒体预览", "Media Preview")
        }
        w.contentView = NSHostingView(rootView: MediaPreviewContent(state: state, onTitleChange: { [weak self] title in
            self?.window?.title = title
        }, onEmpty: { [weak self] in
            self?.close()
        }))
        return w
    }

    func windowWillClose(_ notification: Notification) {
        // 清空内容立即卸载播放器并释放文件句柄，避免关闭后继续发声或占用文件
        state.set(items: [], selectedIndex: 0)
    }
}

// MARK: - 预览界面

private struct MediaPreviewContent: View {
    @ObservedObject var state: MediaPreviewState
    let onTitleChange: (String) -> Void
    let onEmpty: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let item = state.current {
                toolbar(item)
                DSDivider(inset: 0)
                previewBody(item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(DS.bg)
            } else {
                placeholder(icon: "image", text: L10n.t("没有可预览的媒体", "Nothing to preview"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(DS.bg)
            }
        }
        .frame(minWidth: 520, minHeight: 380)
        .onChange(of: state.current?.id) { _, _ in
            if let title = state.current?.title {
                onTitleChange(title)
            }
        }
    }

    private func toolbar(_ item: MediaPreviewItem) -> some View {
        HStack(spacing: 10) {
            if state.items.count > 1 {
                HStack(spacing: 2) {
                    DSIconButton("chevron-left", help: L10n.t("上一项", "Previous"), size: 26) {
                        state.step(-1)
                    }
                    .disabled(!state.canStepPrevious)

                    Text("\(state.index + 1) / \(state.items.count)")
                        .font(DS.small.monospacedDigit())
                        .foregroundStyle(DS.muted)
                        .frame(minWidth: 38)

                    DSIconButton("chevron-right", help: L10n.t("下一项", "Next"), size: 26) {
                        state.step(1)
                    }
                    .disabled(!state.canStepNext)
                }
                Rectangle().fill(DS.border).frame(width: 1, height: 18)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(DS.font(13, .semibold))
                    .foregroundStyle(DS.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.subtitle)
                    .font(DS.small)
                    .foregroundStyle(DS.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            switch item {
            case .screenshot(let entry):
                screenshotActions(entry)
            case .recording(let entry):
                recordingActions(entry)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(DS.surface)
    }

    @ViewBuilder
    private func screenshotActions(_ entry: SnapHistory.Entry) -> some View {
        let exists = FileManager.default.fileExists(atPath: entry.url.path)
        HStack(spacing: 4) {
            DSButton(state.zoomMode == .fit ? "1:1" : L10n.t("适应窗口", "Fit"), kind: .ghost) {
                state.zoomMode = (state.zoomMode == .fit) ? .actual : .fit
            }
            .disabled(!exists)

            DSIconButton(state.copied ? "check" : "copy",
                         tint: state.copied ? DS.success : DS.text2,
                         help: state.copied ? L10n.t("已复制", "Copied") : L10n.t("复制", "Copy"),
                         size: 28) {
                guard let img = SnapPage.load(entry) else { return }
                SnapOutput.copy(img, scale: entry.scale)
                state.copied = true
                let currentID = state.current?.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    if state.current?.id == currentID { state.copied = false }
                }
            }
            .disabled(!exists)

            DSIconButton("pin", tint: DS.text2, help: L10n.t("贴图", "Pin"), size: 28) {
                if let img = SnapPage.load(entry) { SnapPage.pin(img, entry: entry) }
            }
            .disabled(!exists)

            DSIconButton("folder-open", tint: DS.text2, help: L10n.t("在访达中显示", "Reveal in Finder"), size: 28) {
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            }
            .disabled(!exists)

            DSIconButton("external-link", tint: DS.text2, help: L10n.t("用默认应用打开", "Open in Default App"), size: 28) {
                NSWorkspace.shared.open(entry.url)
            }
            .disabled(!exists)

            DSIconButton("trash-2", tint: DS.danger, help: L10n.t("移入废纸篓", "Move to Trash"), size: 28) {
                trashScreenshot(entry)
            }
        }
    }

    @ViewBuilder
    private func recordingActions(_ entry: RecordEntry) -> some View {
        let exists = FileManager.default.fileExists(atPath: entry.path)
        let exportSource: URL? = entry.isExported ? entry.sourceURL : (entry.isGIF ? nil : entry.url)
        HStack(spacing: 4) {
            if let src = exportSource, exists {
                DSIconButton("wand-sparkles",
                             tint: DS.text2,
                             help: entry.isExported ? L10n.t("从原始录屏重新导出…", "Re-export from the original…")
                                                    : L10n.t("编辑并导出…", "Edit & Export…"),
                             size: 28) {
                    RecordExportController.shared.show(url: src)
                }
            }

            DSIconButton("folder-open", tint: DS.text2, help: L10n.t("在访达中显示", "Reveal in Finder"), size: 28) {
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            }
            .disabled(!exists)

            DSIconButton("external-link", tint: DS.text2, help: L10n.t("用默认应用打开", "Open in Default App"), size: 28) {
                NSWorkspace.shared.open(entry.url)
            }
            .disabled(!exists)

            DSIconButton("trash-2", tint: DS.danger, help: L10n.t("移入废纸篓", "Move to Trash"), size: 28) {
                trashRecording(entry)
            }
        }
    }

    @ViewBuilder
    private func previewBody(_ item: MediaPreviewItem) -> some View {
        if !FileManager.default.fileExists(atPath: item.url.path) {
            placeholder(icon: "triangle-alert",
                        text: L10n.t("文件已不存在（可能已被移动或删除）", "The file no longer exists (moved or deleted)"))
        } else {
            switch item {
            case .screenshot(let entry):
                ScreenshotPreviewBody(entry: entry, zoomMode: $state.zoomMode)
                    .id(entry.url.path)
            case .recording(let entry):
                if item.isGIF {
                    AnimatedGIFPreviewView(url: entry.url)
                        .padding(16)
                        .id(entry.path)
                } else {
                    VideoPreviewPlayerView(url: entry.url)
                        .id(entry.path)
                }
            }
        }
    }

    private func placeholder(icon: String, text: String) -> some View {
        VStack(spacing: 10) {
            Icon(icon, size: 28, color: DS.muted)
            Text(text).font(DS.caption).foregroundStyle(DS.muted)
        }
    }

    private func trashScreenshot(_ entry: SnapHistory.Entry) {
        do {
            if FileManager.default.fileExists(atPath: entry.url.path) {
                try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
            }
            NotificationCenter.default.post(name: SnapHistory.didChange, object: nil)
            if !state.removeItem(path: entry.url.path) {
                onEmpty()
            }
        } catch {
            NSSound.beep()
            FloatingBarController.shared.showResult(L10n.t("移入废纸篓失败：", "Failed to move to Trash: ") + error.localizedDescription)
        }
    }

    private func trashRecording(_ entry: RecordEntry) {
        // 先保存快照并从当前视图移除以卸载 AVPlayer，释放文件句柄后再执行移入废纸篓
        let prevItems = state.items
        let prevIndex = state.index
        let hasRemaining = state.removeItem(path: entry.path)
        do {
            try RecordHistory.shared.trashEntry(path: entry.path)
            if !hasRemaining {
                onEmpty()
            }
        } catch {
            state.set(items: prevItems, selectedIndex: prevIndex)
            NSSound.beep()
            FloatingBarController.shared.showResult(L10n.t("移入废纸篓失败：", "Failed to move to Trash: ") + error.localizedDescription)
        }
    }
}

// MARK: - 截屏图片画布

private struct ScreenshotPreviewBody: View {
    let entry: SnapHistory.Entry
    @Binding var zoomMode: MediaPreviewState.ZoomMode
    @State private var image: NSImage?
    @State private var loadFailed = false

    private var pointSize: CGSize {
        if entry.pixelSize.width > 0 && entry.pixelSize.height > 0 {
            let scale = max(entry.scale, 1)
            return CGSize(width: entry.pixelSize.width / scale, height: entry.pixelSize.height / scale)
        }
        return image?.size ?? .zero
    }

    var body: some View {
        Group {
            if let image {
                if zoomMode == .fit {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { zoomMode = .actual }
                } else {
                    let sz = pointSize
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: image)
                            .resizable()
                            .frame(width: sz.width > 0 ? sz.width : image.size.width,
                                   height: sz.height > 0 ? sz.height : image.size.height)
                            .padding(16)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { zoomMode = .fit }
                    }
                }
            } else if loadFailed {
                VStack(spacing: 10) {
                    Icon("triangle-alert", size: 28, color: DS.muted)
                    Text(L10n.t("无法加载图片", "Failed to load image")).font(DS.caption).foregroundStyle(DS.muted)
                }
            } else {
                ProgressView().controlSize(.regular)
            }
        }
        .task(id: entry.url) {
            loadFailed = false
            let url = entry.url
            let loaded = await Task.detached(priority: .userInitiated) {
                NSImage(contentsOf: url)
            }.value
            if let loaded {
                image = loaded
            } else {
                loadFailed = true
            }
        }
    }
}

// MARK: - GIF 动图预览

private struct AnimatedGIFPreviewView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSImageView {
        let v = NSImageView()
        v.animates = true
        v.imageScaling = .scaleProportionallyDown
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        v.image = NSImage(contentsOf: url)
        return v
    }

    func updateNSView(_ v: NSImageView, context: Context) {
        if context.coordinator.currentURL != url {
            context.coordinator.currentURL = url
            v.image = NSImage(contentsOf: url)
        }
    }

    static func dismantleNSView(_ v: NSImageView, coordinator: Coordinator) {
        v.animates = false
        v.image = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(currentURL: url) }

    final class Coordinator {
        var currentURL: URL
        init(currentURL: URL) { self.currentURL = currentURL }
    }
}

// MARK: - 视频播放预览

private struct VideoPreviewPlayerView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        v.showsFullScreenToggleButton = true
        v.showsFrameSteppingButtons = true
        let player = AVPlayer(url: url)
        v.player = player
        player.play()
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        if context.coordinator.currentURL != url {
            context.coordinator.currentURL = url
            v.player?.pause()
            v.player?.replaceCurrentItem(with: nil)
            let player = AVPlayer(url: url)
            v.player = player
            player.play()
        }
    }

    static func dismantleNSView(_ v: AVPlayerView, coordinator: Coordinator) {
        v.player?.pause()
        v.player?.replaceCurrentItem(with: nil)
        v.player = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(currentURL: url) }

    final class Coordinator {
        var currentURL: URL
        init(currentURL: URL) { self.currentURL = currentURL }
    }
}
