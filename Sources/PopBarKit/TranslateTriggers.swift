import Cocoa
import Vision
import PopBarCore
import PopBarPlatform
import PopBarDesign

/// 菜单栏入口:截图翻译 / 输入翻译 / 剪贴板翻译
enum TranslateTriggers {

    /// 截图翻译:系统 screencapture 选区截图 → Vision OCR → 翻译面板
    /// 需要「屏幕录制」权限;SCScreenshotManager 没有交互选区 API,统一走 screencapture -i
    static func screenshot() {
        guard ScreenPermission.ensure() else { return }
        captureInteractively()
    }

    /// 输入翻译:弹出翻译面板,原文区可编辑
    static func input() {
        TranslationPanelController.shared.showInput()
    }

    /// 剪贴板翻译:文本直接翻,图片先 OCR 再翻
    static func clipboard() {
        let pb = NSPasteboard.general
        if let text = pb.string(forType: .string),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            TranslationPanelController.shared.show(text: text)
            return
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pb.data(forType: type),
               let cg = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                handleOCRImage(cg)
                return
            }
        }
        NSSound.beep()
    }

    /// OCR 结果统一路由(截图翻译、截屏 OCR 共用):并行识别文字与二维码,避免相互覆盖且提供失败/空结果反馈
    static func handleOCRImage(_ image: CGImage) {
        let group = DispatchGroup()
        var textRes: Result<String?, Error> = .success(nil)
        var codeRes: Result<[String], Error> = .success([])

        group.enter()
        TextOCR.recognizeResult(image) { res in
            textRes = res
            group.leave()
        }
        group.enter()
        TextOCR.detectBarcodeResult(image) { res in
            codeRes = res
            group.leave()
        }

        group.notify(queue: .main) {
            let rawText = (try? textRes.get()) ?? nil
            let cleanText = rawText.flatMap {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
            }
            let barcodes = (try? codeRes.get()) ?? []

            if let text = cleanText, let firstCode = barcodes.first {
                switch ConfigStore.shared.config.ocr.after {
                case .panel:
                    TranslationPanelController.shared.show(text: text)
                    showBarcodeBar(firstCode)
                case .bar:
                    let preview = firstCode.count > 24 ? String(firstCode.prefix(24)) + "…" : firstCode
                    FloatingBarController.shared.showResult(
                        L10n.t("已识别文字与二维码：", "Found text and QR code: ") + preview,
                        buttons: [
                            (L10n.t("复制文字", "Copy Text"), { PasteboardGuard.write(text) }),
                            (L10n.t("打开翻译", "Translate"), { TranslationPanelController.shared.show(text: text) }),
                            (L10n.t("复制二维码", "Copy QR"), { PasteboardGuard.write(firstCode) }),
                            (L10n.t("打开二维码", "Open QR"), { openBarcode(firstCode) }),
                        ])
                }
                return
            }

            if let text = cleanText {
                switch ConfigStore.shared.config.ocr.after {
                case .bar:
                    var ctx = SourceContext(text: text, origin: .ocr)
                    ctx.bounds = nil
                    FloatingBarController.shared.show(ctx: ctx)
                case .panel:
                    TranslationPanelController.shared.show(text: text)
                }
                return
            }

            if let firstCode = barcodes.first {
                showBarcodeBar(firstCode)
                return
            }

            let err: Error? = {
                if case .failure(let e) = textRes { return e }
                if case .failure(let e) = codeRes { return e }
                return nil
            }()
            NSSound.beep()
            if let err {
                FloatingBarController.shared.showResult(
                    L10n.t("识别失败：", "Recognition failed: ") + err.localizedDescription,
                    buttons: [
                        (L10n.t("重试", "Retry"), { handleOCRImage(image) }),
                        (L10n.t("复制图片", "Copy Image"), { SnapOutput.copy(image, scale: 2) }),
                    ])
            } else {
                FloatingBarController.shared.showResult(
                    L10n.t("未识别到文字或二维码", "No text or QR code found"),
                    buttons: [
                        (L10n.t("复制图片", "Copy Image"), { SnapOutput.copy(image, scale: 2) }),
                    ])
            }
        }
    }

    // MARK: - 私有

    private static func openBarcode(_ payload: String) {
        var s = payload
        if !s.contains("://") { s = "https://" + s }
        if let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }

    /// #19 识别截图里的二维码:命中则弹出可点击的结果条
    private static func showBarcodeBar(_ first: String) {
        FloatingBarController.shared.showResult(
            L10n.t("二维码：", "QR Code: ") + first,
            buttons: [
                (L10n.t("复制", "Copy"), { PasteboardGuard.write(first) }),
                (L10n.t("打开", "Open"), { openBarcode(first) }),
            ])
    }

    /// 调系统自带的交互选区截图(十字光标,Esc 取消),写到临时文件再读回
    private static func captureInteractively() {
        let path = NSTemporaryDirectory() + "popbar-shot-\(UUID().uuidString).png"
        // 交互式截图要等用户框选，超时放宽到 5 分钟；在后台等，不阻塞主线程
        DispatchQueue.global(qos: .userInitiated).async {
            let o = Shell.run("/usr/sbin/screencapture", ["-x", "-i", path], timeout: 300)   // 静音 + 交互选区
            DispatchQueue.main.async {
                defer { try? FileManager.default.removeItem(atPath: path) }
                guard o.ok,
                      let cg = NSImage(contentsOfFile: path)?
                        .cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    return   // 用户取消
                }
                handleOCRImage(cg)
            }
        }
    }
}

/// Vision 离线 OCR,中英双语,不需要任何权限和网络
enum TextOCR {
    static func recognize(_ image: CGImage, completion: @escaping (String?) -> Void) {
        recognizeResult(image) { res in
            completion((try? res.get()) ?? nil)
        }
    }

    static func recognizeResult(_ image: CGImage, completion: @escaping (Result<String?, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var completed = false
            let request = VNRecognizeTextRequest { req, error in
                completed = true
                if let error {
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }
                let lines = (req.results as? [VNRecognizedTextObservation])?
                    .compactMap { $0.topCandidates(1).first?.string } ?? []
                DispatchQueue.main.async {
                    completion(.success(lines.isEmpty ? nil : lines.joined(separator: "\n")))
                }
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = true
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            } catch {
                if !completed { DispatchQueue.main.async { completion(.failure(error)) } }
            }
        }
    }

    /// #19 二维码识别;返回全部 payload(空数组 = 无)
    static func detectBarcode(_ image: CGImage, completion: @escaping ([String]) -> Void) {
        detectBarcodeResult(image) { res in
            completion((try? res.get()) ?? [])
        }
    }

    static func detectBarcodeResult(_ image: CGImage, completion: @escaping (Result<[String], Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var completed = false
            let request = VNDetectBarcodesRequest { req, error in
                completed = true
                if let error {
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }
                let payloads = (req.results as? [VNBarcodeObservation])?
                    .compactMap { $0.payloadStringValue } ?? []
                DispatchQueue.main.async { completion(.success(payloads)) }
            }
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            } catch {
                if !completed { DispatchQueue.main.async { completion(.failure(error)) } }
            }
        }
    }
}
