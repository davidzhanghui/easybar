import XCTest
import Cocoa
@preconcurrency import AVFoundation
import UserNotifications
@testable import PopBarKit

final class ScreenshotRecordingHardeningTests: XCTestCase {
    private var tempConfigDir: URL!

    override func setUp() {
        super.setUp()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("easybar-hardening-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempConfigDir = base
        setenv("EASYBAR_CONFIG_DIR", base.path, 1)
        _ = ConfigStore.shared.reload()
        MainActor.assumeIsolated { RecordHistory.shared.reload() }
    }

    override func tearDown() {
        RecordDataStore.clearUnprotectedOrphans()
        try? FileManager.default.removeItem(at: tempConfigDir)
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeSolidImage(width: Int, height: Int, rgb: (CGFloat, CGFloat, CGFloat)) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    private func makePeriodicPatternImage(width: Int, height: Int, offset: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let base = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            let v = UInt8(((y + offset) % 32) * 7)
            for x in 0..<width {
                let o = (y * width + x) * 4
                base[o] = v
                base[o + 1] = v
                base[o + 2] = v
                base[o + 3] = 255
            }
        }
        return ctx.makeImage()!
    }

    private func makeUniqueStripeImage(width: Int, height: Int, startRow: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let base = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            let row = startRow + y
            for x in 0..<width {
                let o = (y * width + x) * 4
                // 给每一行不同的高对比纹理确保非周期性
                let band = ((x / 12) + row) % 2 == 0 ? 220 : 30
                let mod = (row * 17 + x * 3) % 255
                base[o] = UInt8(band)
                base[o + 1] = UInt8(mod)
                base[o + 2] = UInt8((row * 29) % 255)
                base[o + 3] = 255
            }
        }
        return ctx.makeImage()!
    }

    private func makeVideo(url: URL, size: CGSize, fps: Int32 = 30,
                           colorAtFrame: (Int) -> (UInt8, UInt8, UInt8), frameCount: Int) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let w = Int(size.width), h = Int(size.height)
        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            let buf = pb!
            let rgb = colorAtFrame(i)
            CVPixelBufferLockBaseAddress(buf, [])
            if let base = CVPixelBufferGetBaseAddress(buf) {
                let bpr = CVPixelBufferGetBytesPerRow(buf)
                for y in 0..<h {
                    let row = base.advanced(by: y * bpr).assumingMemoryBound(to: UInt8.self)
                    for x in 0..<w {
                        row[x * 4 + 0] = rgb.2
                        row[x * 4 + 1] = rgb.1
                        row[x * 4 + 2] = rgb.0
                        row[x * 4 + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            XCTAssertTrue(adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }

    private func samplePixel(url: URL, at seconds: Double) async -> (Int, Int, Int)? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        guard let cg = try? await gen.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image else {
            return nil
        }
        var buf = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        guard let ctx = CGContext(data: &buf, width: cg.width, height: cg.height, bitsPerComponent: 8,
                                  bytesPerRow: cg.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let o = ((cg.height / 2) * cg.width + (cg.width / 2)) * 4
        return (Int(buf[o]), Int(buf[o + 1]), Int(buf[o + 2]))
    }

    // MARK: - 01 / N1 / N2 / N3: 旁挂生命周期与离线恢复

    func testPruneOrphansProtectsActiveSessionAndCrashGracePeriod() throws {
        let fm = FileManager.default
        let video1 = tempConfigDir.appendingPathComponent("active.mov")
        RecordDataStore.beginSession(for: video1)
        let cam1 = RecordDataStore.cameraURL(for: video1)
        try Data("cam".utf8).write(to: cam1)

        // 活跃录制会话在宽限期 0 下也绝不能被清理
        RecordDataStore.pruneOrphans(now: Date().addingTimeInterval(999_999), gracePeriod: 0)
        XCTAssertTrue(fm.fileExists(atPath: cam1.path))
        RecordDataStore.unprotect(for: video1)

        // N1: 模拟崩溃遗留（未保护、无 sidecar 但刚创建的 camera.mov），7 天宽限期内保留并可扫描恢复
        let crashVideo = tempConfigDir.appendingPathComponent("crashed.mov")
        let crashDir = RecordDataStore.directory(for: crashVideo)
        try fm.createDirectory(at: crashDir, withIntermediateDirectories: true)
        let crashCam = crashDir.appendingPathComponent("camera-seg-1.mov")
        try Data("camera-data".utf8).write(to: crashCam)

        RecordDataStore.pruneOrphans(now: Date(), gracePeriod: 3600)
        XCTAssertTrue(fm.fileExists(atPath: crashCam.path))
        let recoverable = RecordDataStore.recoverableSessions()
        XCTAssertTrue(recoverable.contains { $0.directory.standardizedFileURL == crashDir.standardizedFileURL && $0.hasCamera })

        // 超过宽限期后才被清理
        RecordDataStore.pruneOrphans(now: Date().addingTimeInterval(7200), gracePeriod: 3600)
        XCTAssertFalse(fm.fileExists(atPath: crashCam.path))
    }

    func testPruneOrphansPreservesUnmountedVolumeAndRespectsUntrackedBudget() throws {
        let fm = FileManager.default
        let offlineVideo = URL(fileURLWithPath: "/Volumes/EasyBarMissingDisk-\(UUID().uuidString)/rec.mov")
        var offSidecar = RecordSidecar()
        offSidecar.videoPath = offlineVideo.path
        offSidecar.status = "ready"
        RecordDataStore.save(offSidecar, for: offlineVideo)
        try Data("offline-cam".utf8).write(to: RecordDataStore.cameraURL(for: offlineVideo))

        // N2: 即使宽限期设为 0，未挂载外接盘的旁挂目录也不得误删
        RecordDataStore.pruneOrphans(now: Date().addingTimeInterval(999_999), gracePeriod: 0)
        XCTAssertTrue(fm.fileExists(atPath: RecordDataStore.cameraURL(for: offlineVideo).path))

        // N3: 历史外 ready 目录超预算按最旧优先回收
        let oldVid = tempConfigDir.appendingPathComponent("old.mov")
        let newVid = tempConfigDir.appendingPathComponent("new.mov")
        try Data("v".utf8).write(to: oldVid)
        try Data("v".utf8).write(to: newVid)
        var sOld = RecordSidecar(); sOld.videoPath = oldVid.path; sOld.updatedAt = 100
        var sNew = RecordSidecar(); sNew.videoPath = newVid.path; sNew.updatedAt = 200
        RecordDataStore.save(sOld, for: oldVid)
        RecordDataStore.save(sNew, for: newVid)
        try Data(repeating: 1, count: 2048).write(to: RecordDataStore.cameraURL(for: oldVid))
        try Data(repeating: 2, count: 2048).write(to: RecordDataStore.cameraURL(for: newVid))

        RecordDataStore.pruneOrphans(now: Date(), gracePeriod: 3600, maxUntrackedBytes: 2500, trackedPaths: [tempConfigDir.appendingPathComponent("other.mov").path])
        XCTAssertFalse(fm.fileExists(atPath: RecordDataStore.directory(for: oldVid).path))
        XCTAssertTrue(fm.fileExists(atPath: RecordDataStore.directory(for: newVid).path))
    }

    @MainActor
    func testRecordHistoryOfflineRelinkAndAtomicTrash() throws {
        let fm = FileManager.default
        let h = RecordHistory.shared
        h.clear()

        let orig = tempConfigDir.appendingPathComponent("moved.mov")
        let relinked = tempConfigDir.appendingPathComponent("relocated.mov")
        try Data("video".utf8).write(to: orig)
        var sc = RecordSidecar()
        sc.videoPath = orig.path
        RecordDataStore.save(sc, for: orig)
        try Data("cam".utf8).write(to: RecordDataStore.cameraURL(for: orig))

        h.add(url: orig, duration: 5.0)
        try fm.moveItem(at: orig, to: relinked)

        // 默认 prune 不丢弃离线条目
        h.prune()
        XCTAssertEqual(h.entries.count, 1)
        XCTAssertTrue(h.entries[0].isOffline)

        // 重新关联把记录与旁挂目录迁到新路径
        XCTAssertTrue(h.relink(path: orig.path, to: relinked))
        XCTAssertEqual(h.entries[0].path, relinked.path)
        XCTAssertFalse(h.entries[0].isOffline)
        XCTAssertTrue(fm.fileExists(atPath: RecordDataStore.cameraURL(for: relinked).path))

        // 15: trashEntry 成功删除才移除记录与旁挂
        try h.trashEntry(path: relinked.path)
        XCTAssertTrue(h.entries.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: relinked.path))
        XCTAssertFalse(fm.fileExists(atPath: RecordDataStore.directory(for: relinked).path))
    }

    // MARK: - 03 / N5 / 23 / 25: 截屏隐私与历史并发

    func testSnapOutputComposeRejectsInvalidSelectionAndMissingMosaic() {
        let img = makeSolidImage(width: 160, height: 240, rgb: (1, 0, 0))

        XCTAssertThrowsError(try SnapOutput.compose(
            image: img, scale: 1, selection: CGRect(x: 300, y: 300, width: 5, height: 5), viewHeight: 240)) { err in
            XCTAssertEqual(err as? SnapOutputError, .invalidSelection)
        }

        let style = SnapStyle(color: .red, tier: 1)
        XCTAssertThrowsError(try SnapOutput.compose(
            image: img, scale: 1, selection: CGRect(x: 0, y: 0, width: 160, height: 240), viewHeight: 240,
            annotations: [.mosaic([CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 50)], style)],
            mosaicImage: nil)) { err in
            XCTAssertEqual(err as? SnapOutputError, .missingMosaic)
        }
    }

    func testSnapOutputSameSecondSaveDoesNotOverwrite() {
        let img1 = makeSolidImage(width: 20, height: 20, rgb: (1, 0, 0))
        let img2 = makeSolidImage(width: 20, height: 20, rgb: (0, 1, 0))
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let dir = tempConfigDir.appendingPathComponent("snaps-out", isDirectory: true)

        let r1 = SnapOutput.saveImage(img1, to: dir, isJPG: false, now: now)
        let r2 = SnapOutput.saveImage(img2, to: dir, isJPG: false, now: now)
        guard case .success(let out1) = r1, case .success(let out2) = r2 else {
            return XCTFail("Expected both saves to succeed")
        }
        XCTAssertNotEqual(out1.url, out2.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out1.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: out2.url.path))
    }

    func testSnapHistoryClearPreventsZombieWrite() {
        var cfg = ConfigStore.shared.config
        cfg.snap.history.enabled = true
        try? ConfigStore.shared.save(cfg)

        let img = makeSolidImage(width: 120, height: 120, rgb: (0.2, 0.4, 0.8))
        SnapHistory.add(img, scale: 2)
        SnapHistory.clear()
        SnapHistory.flush()
        XCTAssertTrue(SnapHistory.entries().isEmpty)
    }

    func testSnapHistoryTrashAllMovesToTrashAndPreventsZombieWrite() {
        var cfg = ConfigStore.shared.config
        cfg.snap.history.enabled = true
        try? ConfigStore.shared.save(cfg)

        let img = makeSolidImage(width: 100, height: 100, rgb: (0.1, 0.6, 0.3))
        SnapHistory.add(img, scale: 2)
        SnapHistory.flush()
        XCTAssertEqual(SnapHistory.entries().count, 1)

        // 再发起一次异步写入并立即 trashAll，验证在途写入被拦截
        SnapHistory.add(img, scale: 2)
        let exp = expectation(description: "trashAll completion")
        var result: SnapHistory.ClearResult?
        SnapHistory.trashAll { r in
            result = r
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)
        XCTAssertEqual(result?.trashedCount, 1)
        XCTAssertEqual(result?.failedCount, 0)
        XCTAssertTrue(SnapHistory.entries().isEmpty)
    }

    @MainActor
    func testRecordHistoryTrashAllRemovesFilesSidecarsAndSkipsProtected() async throws {
        let fm = FileManager.default
        let h = RecordHistory.shared
        h.clear()

        let normalVid = tempConfigDir.appendingPathComponent("normal.mov")
        let offlineVid = tempConfigDir.appendingPathComponent("offline.mov")
        let activeVid = tempConfigDir.appendingPathComponent("active-rec.mov")

        try Data("normal-data".utf8).write(to: normalVid)
        try Data("active-data".utf8).write(to: activeVid)

        for v in [normalVid, offlineVid, activeVid] {
            var sc = RecordSidecar()
            sc.videoPath = v.path
            RecordDataStore.save(sc, for: v)
            try Data("cam".utf8).write(to: RecordDataStore.cameraURL(for: v))
        }

        h.add(url: normalVid, duration: 3.0)
        h.add(url: offlineVid, duration: 2.0)
        h.add(url: activeVid, duration: 1.0)
        RecordDataStore.protect(for: activeVid)
        defer { RecordDataStore.unprotect(for: activeVid) }

        let result = await h.trashAllAsync()
        XCTAssertEqual(result.removedCount, 2)
        XCTAssertEqual(result.trashedFileCount, 1)
        XCTAssertEqual(result.skippedProtectedCount, 1)
        XCTAssertEqual(result.failedCount, 0)

        XCTAssertFalse(fm.fileExists(atPath: normalVid.path))
        XCTAssertFalse(fm.fileExists(atPath: RecordDataStore.directory(for: normalVid).path))
        XCTAssertFalse(fm.fileExists(atPath: RecordDataStore.directory(for: offlineVid).path))
        XCTAssertTrue(fm.fileExists(atPath: activeVid.path))
        XCTAssertTrue(fm.fileExists(atPath: RecordDataStore.directory(for: activeVid).path))
        XCTAssertEqual(h.entries.map(\.path), [activeVid.path])
    }

    @MainActor
    func testMediaPreviewStateNavigationAndRemoval() {
        let state = MediaPreviewState()
        let snap1 = SnapHistory.Entry(url: URL(fileURLWithPath: "/tmp/s1.png"), date: Date(timeIntervalSince1970: 10), scale: 2, pixelSize: CGSize(width: 200, height: 100))
        let snap2 = SnapHistory.Entry(url: URL(fileURLWithPath: "/tmp/s2.png"), date: Date(timeIntervalSince1970: 20), scale: 2, pixelSize: CGSize(width: 400, height: 200))
        let video = RecordEntry(path: "/tmp/v1.mov", createdAt: 30, duration: 12, bytes: 1024, isGIF: false)
        let gif = RecordEntry(path: "/tmp/g1.gif", createdAt: 40, duration: 4, bytes: 512, isGIF: false)

        let items: [MediaPreviewItem] = [.screenshot(snap1), .screenshot(snap2), .recording(video), .recording(gif)]
        XCTAssertTrue(items[0].isScreenshot)
        XCTAssertTrue(items[2].isVideo)
        XCTAssertTrue(items[3].isGIF)

        state.set(items: items, selectedIndex: 0)
        XCTAssertFalse(state.canStepPrevious)
        XCTAssertTrue(state.canStepNext)
        state.zoomMode = .actual
        state.step(-1)
        XCTAssertEqual(state.index, 0)
        XCTAssertEqual(state.zoomMode, .actual)

        state.step(1)
        XCTAssertEqual(state.index, 1)
        XCTAssertEqual(state.zoomMode, .fit)
        XCTAssertEqual(state.current, .screenshot(snap2))

        XCTAssertTrue(state.removeItem(path: "/tmp/s1.png"))
        XCTAssertEqual(state.index, 0)
        XCTAssertEqual(state.current, .screenshot(snap2))

        XCTAssertTrue(state.removeItem(path: "/tmp/s2.png"))
        XCTAssertEqual(state.index, 0)
        XCTAssertEqual(state.current, .recording(video))

        XCTAssertTrue(state.removeItem(path: "/tmp/v1.mov"))
        XCTAssertFalse(state.removeItem(path: "/tmp/g1.gif"))
        XCTAssertTrue(state.items.isEmpty)
    }

    // MARK: - 04 / 06 / 07 / 11 / 12: 录屏合并、回调隔离、音轨与相机对齐

    func testMergeSegmentsSuccessAndFailurePreservation() async throws {
        let seg1 = tempConfigDir.appendingPathComponent("seg1.mov")
        let seg2 = tempConfigDir.appendingPathComponent("seg2.mov")
        let dest = tempConfigDir.appendingPathComponent("merged.mov")

        try await makeVideo(url: seg1, size: CGSize(width: 64, height: 64), fps: 10, colorAtFrame: { _ in (220, 20, 20) }, frameCount: 10)
        try await makeVideo(url: seg2, size: CGSize(width: 64, height: 64), fps: 10, colorAtFrame: { _ in (20, 220, 20) }, frameCount: 10)

        let ok = await RecordSession.mergeSegments([seg1, seg2], to: dest, container: "mov", includeAudio: false)
        XCTAssertNotNil(ok)
        let dur = ((try? await AVURLAsset(url: dest).load(.duration)) ?? .zero).seconds
        XCTAssertGreaterThan(dur, 1.5)

        // 注入损坏的第二段：merge 必须返回 nil 且保留 dest 原件与 seg1
        let corrupt = tempConfigDir.appendingPathComponent("corrupt.mov")
        try Data("not-a-video".utf8).write(to: corrupt)
        let fail = await RecordSession.mergeSegments([seg1, corrupt], to: dest, container: "mov", includeAudio: false)
        XCTAssertNil(fail)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: seg1.path))
    }

    @MainActor
    func testAtomicReplaceKeepsDestOnMissingTemp() throws {
        let dest = tempConfigDir.appendingPathComponent("existing.mov")
        try Data("keep-me".utf8).write(to: dest)
        let missingTmp = tempConfigDir.appendingPathComponent("missing.mov")
        XCTAssertNil(RecordSession.atomicReplace(dest, with: missingTmp))
        XCTAssertEqual(try Data(contentsOf: dest), Data("keep-me".utf8))
    }

    func testSegmentCallbackGateRejectsStaleTokens() {
        var gate = SegmentCallbackGate()
        let t1 = gate.begin()
        XCTAssertTrue(gate.finish(token: t1, outcome: .timedOut))
        XCTAssertFalse(gate.finish(token: t1, outcome: .finished))

        let t2 = gate.begin()
        XCTAssertFalse(gate.finish(token: t1, outcome: .finished))
        XCTAssertTrue(gate.finish(token: t2, outcome: .finished))
    }

    func testExportCameraTrimmedOffsetAndLowQualityOriginalSize() async throws {
        let main = tempConfigDir.appendingPathComponent("main.mov")
        let cam = tempConfigDir.appendingPathComponent("cam.mov")
        let out = tempConfigDir.appendingPathComponent("trimmed-pip.mp4")

        try await makeVideo(url: main, size: CGSize(width: 160, height: 120), fps: 10,
                            colorAtFrame: { _ in (20, 20, 30) }, frameCount: 20)
        // 摄像头前 1 秒红色，后 1 秒绿色
        try await makeVideo(url: cam, size: CGSize(width: 80, height: 60), fps: 10,
                            colorAtFrame: { $0 < 10 ? (230, 20, 20) : (20, 230, 20) }, frameCount: 20)

        var p = RecordExportParams()
        p.start = 1.0
        p.end = 2.0
        p.width = 0
        p.quality = "low"
        p.container = "mp4"
        p.camera = CameraSidecar(file: "cam.mov", x: 0.05, y: 0.05, width: 0.9, height: 0.9, mirror: false)
        p.cameraURL = cam
        p.cameraOffset = 0

        _ = try await RecordExport.export(source: main, params: p, to: out, progress: { _ in }, isCancelled: { false })
        let px = await samplePixel(url: out, at: 0.5)
        XCTAssertNotNil(px)
        if let px {
            XCTAssertGreaterThan(px.1, px.0 + 60, "裁剪后应读取摄像头第 1s 之后的绿色部分，实测 RGB=\(px)")
        }
    }

    func testVolumePlanAndLegacySidecarDecoding() throws {
        XCTAssertEqual(RecordExportUtil.volumePlan(trackCount: 1, micEnabled: true, system: 0, mic: 1, systemAudioEnabled: false), [1])
        XCTAssertEqual(RecordExportUtil.volumePlan(trackCount: 1, micEnabled: true, system: 0, mic: 1, systemAudioEnabled: true), [0])
        XCTAssertEqual(RecordExportUtil.volumePlan(trackCount: 2, micEnabled: true, system: 0.3, mic: 1.4, systemAudioEnabled: true), [0.3, 1.4])

        let legacy = #"{"version":1,"videoPath":"/tmp/a.mov","micEnabled":true}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(RecordSidecar.self, from: legacy)
        XCTAssertNil(decoded.systemAudioEnabled)
        XCTAssertEqual(decoded.status, "ready")
        XCTAssertEqual(decoded.cameraOffset, 0)
    }

    // MARK: - 08 / 10 / 16 / 17 / 24: 数值校验、通知路由、摄像头缩放、局部选区

    func testRangeValidationAndNonFiniteSafety() {
        XCTAssertEqual(RecordUtil.durationText(.infinity), "00:00")
        XCTAssertEqual(RecordUtil.durationText(.nan), "00:00")
        XCTAssertEqual(RecordUtil.evenPixel(.infinity), 2)
        let gp = RecordGIF.plan(duration: .infinity, size: CGSize(width: 100, height: 100), fps: 10, width: 0)
        XCTAssertGreaterThan(gp.frames, 0)

        guard case .valid = RecordExportUtil.validateRange(startText: "1", endText: "4", duration: 10) else {
            return XCTFail("expected valid range")
        }
        if case .invalid = RecordExportUtil.validateRange(startText: "0", endText: "inf", duration: 10) {} else { XCTFail("should reject inf") }
        if case .invalid = RecordExportUtil.validateRange(startText: "0", endText: "nan", duration: 10) {} else { XCTFail("should reject nan") }
        if case .invalid = RecordExportUtil.validateRange(startText: "0", endText: "1e100", duration: 10) {} else { XCTFail("should reject 1e100") }
        if case .invalid = RecordExportUtil.validateRange(startText: "2", endText: "99", duration: 10) {} else { XCTFail("should reject > duration") }
        if case .invalid = RecordExportUtil.validateRange(startText: "6", endText: "2", duration: 10) {} else { XCTFail("should reject reversed") }
    }

    func testGIFAutoRespectsOriginalWidthAndCameraFitsSmallArea() {
        var cfg = ConfigStore.shared.config
        cfg.snap.record.gif.width = 0
        try? ConfigStore.shared.save(cfg)
        XCTAssertEqual(GIFParams.auto.width, 0)

        let ov = RecordCameraLayout.overlay(panelSize: CGSize(width: 160, height: 120),
                                            area: CGSize(width: 80, height: 60), position: "topLeft")
        XCTAssertLessThanOrEqual(ov.x + ov.w, 1.0001)
        XCTAssertLessThanOrEqual(ov.y + ov.h, 1.0001)
        XCTAssertGreaterThanOrEqual(ov.x, 0)
        XCTAssertGreaterThanOrEqual(ov.y, 0)
        XCTAssertEqual((ov.w * 80) / (ov.h * 60), 160.0 / 120.0, accuracy: 0.05)
    }

    func testNotificationRoutingAndLocalRectMemory() {
        XCTAssertEqual(NotificationRouter.routeAction(UNNotificationDismissActionIdentifier), .ignore)
        XCTAssertEqual(NotificationRouter.routeAction("unknown.action"), .ignore)
        XCTAssertEqual(NotificationRouter.routeAction(UNNotificationDefaultActionIdentifier), .reveal)
        XCTAssertEqual(NotificationRouter.routeAction(RecordNotify.playActionID), .play)
        XCTAssertEqual(NotificationRouter.routeAction(RecordNotify.exportActionID), .export)

        let enc = RecordRectMemory.encodeLocal(CGRect(x: 10, y: 20, width: 300, height: 200))
        XCTAssertEqual(RecordRectMemory.decodeLocal(enc, screenFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080)),
                       CGRect(x: 10, y: 20, width: 300, height: 200))
        // 旧版全局坐标迁移到本地
        XCTAssertEqual(RecordRectMemory.decodeLocal("1930,20,300,200", screenFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080)),
                       CGRect(x: 10, y: 20, width: 300, height: 200))
    }

    // MARK: - 19 / 20: 长截图周期性误匹配与上限边界

    func testStitcherRejectsPeriodicAmbiguityAndStopsAtExactLimit() {
        let f0 = makePeriodicPatternImage(width: 160, height: 240, offset: 0)
        let f1 = makePeriodicPatternImage(width: 160, height: 240, offset: 40)
        var stitcher = SnapStitcher(first: f0, maxHeight: 20000, ignoreRight: 0)!
        XCTAssertEqual(stitcher.add(f1), .ambiguous)

        let u0 = makeUniqueStripeImage(width: 160, height: 240, startRow: 0)
        let u1 = makeUniqueStripeImage(width: 160, height: 240, startRow: 8)
        var limited = SnapStitcher(first: u0, maxHeight: 248, ignoreRight: 0)!
        XCTAssertEqual(limited.add(u1), .limitReached)
        XCTAssertEqual(limited.height, 248)
    }
}
