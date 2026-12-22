import AppKit
import Foundation
import ImageIO

#if DEBUG
/// 应用内自测（--self-test）：不依赖用户在场、不触发权限弹窗。
/// 覆盖标注合成渲染、.shoter 工程往返、OCR、滚动拼接合成图、GIF 编码、命名模板。
/// 结果写 Application Support/Shoter/self-test.log。
enum SelfTest {
    static func run() {
        Task { @MainActor in
            var lines: [String] = []
            var passed = 0
            var failed = 0
            func check(_ name: String, _ condition: Bool, _ detail: String = "") {
                if condition {
                    passed += 1
                    lines.append("PASS \(name) \(detail)")
                } else {
                    failed += 1
                    lines.append("FAIL \(name) \(detail)")
                }
            }

            let base = DemoImageFactory.makeDemoImage()

            // 1. 标注合成渲染（空标注 + 背景美化应放大画布）
            let background = BackgroundSettings(
                presetID: "gradient-indigo",
                padding: 40,
                cornerRadius: 16,
                shadow: 0.4,
                aspect: "original"
            )
            let rendered = AnnotationRenderer.render(base: base, items: [], background: background)
            check(
                "annotate-render",
                rendered.size.width > base.size.width && rendered.size.height > base.size.height,
                "base=\(Int(base.size.width))x\(Int(base.size.height)) rendered=\(Int(rendered.size.width))x\(Int(rendered.size.height))"
            )
            let plain = AnnotationRenderer.render(base: base, items: [], background: nil)
            check("annotate-render-plain", plain.size.width > 0 && plain.size.height > 0)

            // 2. .shoter 工程往返
            do {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("ShoterSelfTest-\(UUID().uuidString).shoter", isDirectory: true)
                try ShoterProject.save(base: base, items: [], background: background, to: directory)
                let loaded = try ShoterProject.load(from: directory)
                check(
                    "project-roundtrip",
                    loaded.image.size.width > 0 && loaded.items.isEmpty && loaded.background != nil,
                    "loaded=\(Int(loaded.image.size.width))x\(Int(loaded.image.size.height))"
                )
                try? FileManager.default.removeItem(at: directory)
            } catch {
                check("project-roundtrip", false, "\(error.localizedDescription)")
            }

            // 3. OCR 渲染文字图识别
            let textImage = makeTextImage("Shoter OCR 12345")
            let ocr = await OCREngine.recognize(
                image: textImage,
                languages: ["en-US"],
                keepLineBreaks: true,
                detectBarcodes: true
            )
            let ocrText = ocr.text.lowercased()
            check(
                "ocr",
                ocrText.contains("shoter") || ocrText.contains("12345"),
                "recognized=\(ocr.text.replacingOccurrences(of: "\n", with: " "))"
            )

            // 4. 滚动拼接合成长图：切帧后重拼，高度应接近原图
            let tall = makeTallImage(width: 400, height: 1200)
            let frames = sliceFrames(tall, frameHeight: 500, step: 200)
            if let stitched = ScrollStitcher.stitch(frames: frames, excludeRightPoints: 16) {
                let height = stitched.size.height
                check(
                    "scroll-stitch",
                    abs(height - 1200) <= 60,
                    "frames=\(frames.count) stitchedHeight=\(Int(height)) expected=1200"
                )
            } else {
                check("scroll-stitch", false, "stitch returned nil")
            }

            // 5. GIF 编码
            let gifFrames = [NSColor.red, .blue, .green].map {
                makeSolidImage(size: NSSize(width: 96, height: 64), color: $0)
            }
            if let data = GIFEncoder.makeGIFData(frames: gifFrames, fps: 5) {
                let header = String(data: data.prefix(3), encoding: .ascii) ?? ""
                let gifURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("ShoterSelfTest-\(UUID().uuidString).gif")
                defer { try? FileManager.default.removeItem(at: gifURL) }
                let compressed = gifFrames.enumerated().compactMap { index, image -> GIFEncoder.Frame? in
                    guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
                    return GIFEncoder.Frame(cg, time: Double(index) / 5)
                }
                var decoded = 0
                do {
                    try GIFEncoder.writeGIF(frames: compressed, fps: 5, duration: 0.6, to: gifURL)
                    if let source = CGImageSourceCreateWithURL(gifURL as CFURL, nil) {
                        decoded = CGImageSourceGetCount(source)
                    }
                } catch {
                    lines.append(error.localizedDescription)
                }
                check("gif-encode", header == "GIF" && data.count > 100 && decoded == gifFrames.count,
                      "bytes=\(data.count) frames=\(decoded)")
            } else {
                check("gif-encode", false, "makeGIFData returned nil")
            }

            // 6. 命名模板
            let counterBefore = SettingsStore.shared.fileCounter
            let name = ImageExporter.makeFileName(
                template: "Shoter {date} {time} {app} {counter}",
                appName: "TestApp",
                format: "png",
                retina: false, preview: true
            )
            check(
                "filename-template",
                counterBefore == SettingsStore.shared.fileCounter && name.contains("TestApp") && name.hasSuffix(".png") && !name.contains("{"),
                "name=\(name)"
            )

            // 7. 图片格式编码
            check("format-png", ImageExporter.data(from: base, format: "png", jpegQuality: 0.9) != nil)
            check("format-jpg", ImageExporter.data(from: base, format: "jpg", jpegQuality: 0.9) != nil)
            check("format-tiff", ImageExporter.data(from: base, format: "tiff", jpegQuality: 0.9) != nil)

            // 8. 高亮区域多区域压暗：两个区域内亮度不变、区域外明显变暗
            let whiteBase = makeSolidImage(size: NSSize(width: 400, height: 300),
                                           color: .white)
            var spot1 = AnnotationItem(kind: "spotlight")
            spot1.rect = NSRect(x: 40, y: 100, width: 100, height: 100)
            var spot2 = AnnotationItem(kind: "spotlight")
            spot2.rect = NSRect(x: 260, y: 100, width: 100, height: 100)
            let spotted = AnnotationRenderer.render(base: whiteBase,
                                                    items: [spot1, spot2],
                                                    background: nil)
            // 采样点都在垂直中线，避开位图 y 方向约定差异。
            let inside1 = brightness(of: spotted, fractionX: 90.0 / 400.0)
            let outside = brightness(of: spotted, fractionX: 200.0 / 400.0)
            let inside2 = brightness(of: spotted, fractionX: 310.0 / 400.0)
            check(
                "spotlight-multi",
                inside1 > 0.9 && inside2 > 0.9 && outside < 0.65,
                "inside1=\(String(format: "%.2f", inside1)) outside=\(String(format: "%.2f", outside)) inside2=\(String(format: "%.2f", inside2))"
            )

            // 9. 裁剪四角框几何：初始内缩、拖角钳制、比例锁定、移动钳制
            let cropBounds = NSRect(x: 0, y: 0, width: 900, height: 560)
            let initial = CropGeometry.initialRect(imageSize: cropBounds.size, aspect: "free")
            let insetOK = abs(initial.minX - 72) < 1 && abs(initial.width - 756) < 1
            let dragged = CropGeometry.dragCorner(
                rect: initial, corner: .bottomRight,
                to: NSPoint(x: 5000, y: -500), bounds: cropBounds, aspect: "free")
            let clampOK = dragged.maxX <= cropBounds.maxX + 0.5
                && dragged.minY >= cropBounds.minY - 0.5
                && dragged.minX == initial.minX && dragged.maxY == initial.maxY
            let ratioRect = CropGeometry.dragCorner(
                rect: initial, corner: .topRight,
                to: NSPoint(x: 600, y: 500), bounds: cropBounds, aspect: "16:9")
            let ratioOK = abs(ratioRect.width / ratioRect.height - 16.0 / 9.0) < 0.01
                && ratioRect.minX == initial.minX && ratioRect.minY == initial.minY
            let moved = CropGeometry.move(rect: initial, dx: 5000, dy: 5000,
                                          bounds: cropBounds)
            let moveOK = moved.maxX <= cropBounds.maxX + 0.5
                && moved.maxY <= cropBounds.maxY + 0.5
                && moved.width == initial.width && moved.height == initial.height
            check(
                "crop-geometry",
                insetOK && clampOK && ratioOK && moveOK,
                "initial=\(Int(initial.width))x\(Int(initial.height)) ratio=\(String(format: "%.3f", ratioRect.width / ratioRect.height))"
            )

            // 10. 卡片 × 删除：临时文件移入废纸篓 + 历史条目删除往返
            let trashProbe = FileManager.default.temporaryDirectory
                .appendingPathComponent("ShoterSelfTest-trash-\(UUID().uuidString).txt")
            try? "shoter".write(to: trashProbe, atomically: true, encoding: .utf8)
            let trashOK = FileManager.default.fileExists(atPath: trashProbe.path)
                && HistoryStore.trashFile(at: trashProbe)
                && !FileManager.default.fileExists(atPath: trashProbe.path)
            let historyRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("ShoterSelfTest-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: historyRoot) }
            let history = HistoryStore(directory: historyRoot)
            var historyOK = false
            if let probeEntry = history.add(image: base, source: "self-test"),
               let later = history.add(image: base, source: "later") {
                historyOK = history.deleteToTrash(entries: [probeEntry])
                    && !FileManager.default.fileExists(atPath: history.fileURL(for: probeEntry).path)
                    && history.entries().map(\.id) == [later.id]
            }
            check("trash-delete", trashOK && historyOK,
                  "trashFile=\(trashOK) historyRoundtrip=\(historyOK)")

            // 新卡片的保存决定执行一次，不先造文件再删除。
            let pendingRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("ShoterPending-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: pendingRoot) }
            let pendingHistory = HistoryStore(directory: pendingRoot)
            let dropped = PendingScreenshot { _ in
                _ = pendingHistory.add(image: base, source: "discard-probe")
            }
            dropped.discard()
            dropped.keep()
            check("pending-screenshot-discard", !FileManager.default.fileExists(atPath: pendingRoot.path))
            var commits = 0
            var alreadySaved = false
            let accepted = PendingScreenshot { manual in
                commits += 1
                alreadySaved = manual
                _ = pendingHistory.add(image: base, source: "keep-probe")
            }
            accepted.keep(alreadySaved: true)
            accepted.keep()
            accepted.discard()
            check("pending-screenshot-commit-once", commits == 1 && alreadySaved
                  && pendingHistory.entries().count == 1)

            // 贴图按钮位于图片右上角顶边，半内半外，并允许从图片移动到按钮再点击。
            let pinBounds = NSRect(origin: .zero, size: PinHoverLayout.panelSize(
                for: NSSize(width: 320, height: 180)))
            let pinnedImage = PinHoverLayout.imageRect(in: pinBounds)
            let pinButton = PinHoverLayout.buttonFrame(in: pinBounds)
            let hoverImage = NSPoint(x: pinnedImage.midX, y: pinnedImage.midY)
            let hoverOutsideButton = NSPoint(x: pinButton.midX, y: pinnedImage.maxY + 5)
            check("pin-button-half-outside",
                  pinnedImage.size == NSSize(width: 320, height: 180)
                  && abs(pinButton.midY - pinnedImage.maxY) < 0.01
                  && abs(pinButton.maxX - (pinnedImage.maxX - 3)) < 0.01
                  && pinBounds.contains(pinButton))
            check("pin-button-hover",
                  PinHoverLayout.shouldShow(at: hoverImage, in: pinBounds, alreadyVisible: false, locked: false)
                  && PinHoverLayout.shouldShow(at: hoverOutsideButton, in: pinBounds, alreadyVisible: true, locked: false)
                  && !PinHoverLayout.shouldShow(at: hoverOutsideButton, in: pinBounds, alreadyVisible: false, locked: false)
                  && !PinHoverLayout.shouldShow(at: NSPoint(x: pinBounds.midX, y: pinBounds.maxY + 1),
                                                in: pinBounds, alreadyVisible: true, locked: false)
                  && !PinHoverLayout.shouldShow(at: hoverImage, in: pinBounds, alreadyVisible: true, locked: true))

            lines.append("SELF_TEST_DONE passed=\(passed) failed=\(failed)")
            let output = lines.joined(separator: "\n") + "\n"
            NSLog("Shoter self-test:\n\(output)")

            let baseDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            let directory = baseDirectory.appendingPathComponent("Shoter", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? output.write(
                to: directory.appendingPathComponent("self-test.log"),
                atomically: true,
                encoding: .utf8
            )
            HUDPresenter.show("自测完成：通过 \(passed)，失败 \(failed)")
        }
    }

    private static func makeSolidImage(size: NSSize, color: NSColor) -> NSImage {
        AnnotateImageUtil.makeImage(pointSize: size, scale: 1) { rect in
            color.setFill()
            rect.fill()
        }
    }

    /// 采样图片垂直中线、水平 fractionX 处的亮度（0...1）。
    private static func brightness(of image: NSImage, fractionX: CGFloat) -> CGFloat {
        guard let rep = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
              rep.pixelsWide > 0, rep.pixelsHigh > 0 else {
            return -1
        }
        let x = min(max(Int(fractionX * CGFloat(rep.pixelsWide)), 0), rep.pixelsWide - 1)
        let y = rep.pixelsHigh / 2
        guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
            return -1
        }
        return (color.redComponent + color.greenComponent + color.blueComponent) / 3
    }

    private static func makeTextImage(_ text: String) -> NSImage {
        let size = NSSize(width: 800, height: 200)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 64, weight: .bold),
            .foregroundColor: NSColor.black,
        ]
        (text as NSString).draw(at: NSPoint(x: 40, y: 70), withAttributes: attributes)
        image.unlockFocus()
        return image
    }

    /// 合成长图：每 100px 一条不同色带 + 行号文字，模拟滚动内容。
    private static func makeTallImage(width: Int, height: Int) -> NSImage {
        let size = NSSize(width: width, height: height)
        let image = NSImage(size: size)
        image.lockFocus()
        let bandHeight = 100
        var band = 0
        var y = 0
        while y < height {
            let hue = CGFloat(band % 12) / 12.0
            NSColor(calibratedHue: hue, saturation: 0.55, brightness: 0.9, alpha: 1).setFill()
            // NSImage 坐标原点左下；从顶部开始排色带，内容方向不影响拼接验证。
            NSRect(x: 0, y: height - y - bandHeight, width: width, height: bandHeight).fill()
            let label = "Line \(band) Shoter scrolling test content"
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
            (label as NSString).draw(
                at: NSPoint(x: 20, y: CGFloat(height - y - bandHeight + 38)),
                withAttributes: attributes
            )
            y += bandHeight
            band += 1
        }
        image.unlockFocus()
        return image
    }

    /// 把长图切成重叠帧（模拟滚动截帧）：帧高 frameHeight，每帧下移 step。
    private static func sliceFrames(_ image: NSImage, frameHeight: Int, step: Int) -> [NSImage] {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return []
        }
        var frames: [NSImage] = []
        var top = 0
        while top + frameHeight <= cgImage.height {
            let rect = CGRect(x: 0, y: top, width: cgImage.width, height: frameHeight)
            if let slice = cgImage.cropping(to: rect) {
                frames.append(NSImage(cgImage: slice, size: NSSize(width: slice.width, height: slice.height)))
            }
            top += step
        }
        // 最后一帧对齐底部
        let lastTop = cgImage.height - frameHeight
        if lastTop > top - step {
            let rect = CGRect(x: 0, y: lastTop, width: cgImage.width, height: frameHeight)
            if let slice = cgImage.cropping(to: rect) {
                frames.append(NSImage(cgImage: slice, size: NSSize(width: slice.width, height: slice.height)))
            }
        }
        return frames
    }
}
#endif
