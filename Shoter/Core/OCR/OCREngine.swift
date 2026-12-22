import AppKit
import Foundation
import Vision

/// 一次 OCR 的结果：识别出的文字与条码/二维码内容分开返回，
/// 由调用方决定是复制文字、还是优先处理条码链接。
struct OCRResult {
    var text: String
    var barcodes: [String]
}

/// 本地离线 OCR：Vision 文字识别 + 条码/二维码检测。
/// 不联网、不上传，全部在设备上完成。
enum OCREngine {

    /// 识别图片中的文字（可选同时检测条码）。
    /// - Parameters:
    ///   - image: 待识别图片（任意 NSImage，内部稳妥转 CGImage）。
    ///   - languages: 识别语言，如 ["zh-Hans", "en-US"]；为空时用默认中英。
    ///     不被当前系统支持的语言会被过滤，避免整个请求失败。
    ///   - keepLineBreaks: true 时各行用换行拼接，false 时用空格拼接成一段。
    ///   - detectBarcodes: 是否同时跑 VNDetectBarcodesRequest。
    /// - Returns: 识别失败或无内容时返回空 text / 空 barcodes，不抛错。
    static func recognize(image: NSImage,
                          languages: [String],
                          keepLineBreaks: Bool,
                          detectBarcodes: Bool) async -> OCRResult {
        guard let cgImage = cgImage(from: image) else {
            return OCRResult(text: "", barcodes: [])
        }
        // Vision 的 perform 是同步阻塞调用，放到后台队列，避免卡 UI。
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = performRecognition(cgImage: cgImage,
                                                languages: languages,
                                                keepLineBreaks: keepLineBreaks,
                                                detectBarcodes: detectBarcodes)
                continuation.resume(returning: result)
            }
        }
    }

    // MARK: - Vision 执行

    private static func performRecognition(cgImage: CGImage,
                                           languages: [String],
                                           keepLineBreaks: Bool,
                                           detectBarcodes: Bool) -> OCRResult {
        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel = .accurate
        textRequest.usesLanguageCorrection = true
        textRequest.automaticallyDetectsLanguage = false
        textRequest.recognitionLanguages = sanitizedLanguages(languages, for: textRequest)
        // 不设 minimumTextHeight 过滤，小字号截图文字也要识别（默认 1/32 已足够宽松）。

        var requests: [VNRequest] = [textRequest]
        let barcodeRequest = VNDetectBarcodesRequest()
        if detectBarcodes {
            // 不限定 symbologies，使用系统默认支持的全部类型（QR/EAN/Code128 等）。
            requests.append(barcodeRequest)
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform(requests)
        } catch {
            NSLog("Shoter: OCR failed: \(error)")
            return OCRResult(text: "", barcodes: [])
        }

        let lines = orderedLines(from: textRequest.results ?? [])
        let separator = keepLineBreaks ? "\n" : " "
        let text = lines.joined(separator: separator)

        var barcodes: [String] = []
        if detectBarcodes {
            for observation in barcodeRequest.results ?? [] {
                guard let payload = observation.payloadStringValue?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                      !payload.isEmpty,
                      !barcodes.contains(payload) else { continue }
                barcodes.append(payload)
            }
        }
        return OCRResult(text: text, barcodes: barcodes)
    }

    /// 过滤掉系统不支持的语言代码；全被过滤时回退到 en-US（或系统支持的第一个）。
    private static func sanitizedLanguages(_ languages: [String],
                                           for request: VNRecognizeTextRequest) -> [String] {
        let requested = languages
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let wanted = requested.isEmpty ? ["zh-Hans", "en-US"] : requested
        guard let supported = try? request.supportedRecognitionLanguages(),
              !supported.isEmpty else {
            return wanted
        }
        let filtered = wanted.filter { supported.contains($0) }
        if !filtered.isEmpty { return filtered }
        if supported.contains("en-US") { return ["en-US"] }
        return [supported[0]]
    }

    /// 把文字观测按阅读顺序排列：先按纵向位置从上到下分组（同一行），
    /// 组内再按横向位置从左到右。
    /// Vision 的 boundingBox 是归一化坐标、原点在左下，所以越靠上 midY 越大。
    private static func orderedLines(from observations: [VNRecognizedTextObservation]) -> [String] {
        struct Line {
            var text: String
            var midY: CGFloat
            var minX: CGFloat
            var height: CGFloat
        }
        let lines: [Line] = observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            let box = observation.boundingBox
            return Line(text: text, midY: box.midY, minX: box.minX, height: box.height)
        }
        guard !lines.isEmpty else { return [] }

        // 从上到下排序后贪心分组：与当前组锚点行的纵向距离小于半行高视为同一行。
        let sorted = lines.sorted { $0.midY > $1.midY }
        var groups: [[Line]] = []
        for line in sorted {
            if var last = groups.last, let anchor = last.first,
               abs(line.midY - anchor.midY) <= max(anchor.height, line.height) * 0.5 {
                last.append(line)
                groups[groups.count - 1] = last
            } else {
                groups.append([line])
            }
        }
        // 组内左到右；同一视觉行内的多个片段用空格连接。
        return groups.map { group in
            group.sorted { $0.minX < $1.minX }
                .map { $0.text }
                .joined(separator: " ")
        }
    }

    // MARK: - NSImage → CGImage

    /// 稳妥转换：先走 cgImage(forProposedRect:)，失败再把图片画进位图上下文。
    private static func cgImage(from image: NSImage) -> CGImage? {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cgImage
        }
        // 退路：按图片的像素尺寸（取最大 representation）重绘。
        var pixelWidth = Int(image.size.width.rounded())
        var pixelHeight = Int(image.size.height.rounded())
        for rep in image.representations {
            pixelWidth = max(pixelWidth, rep.pixelsWide)
            pixelHeight = max(pixelHeight, rep.pixelsHigh)
        }
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: image.size.width, height: image.size.height))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}
