import AppKit
import Foundation

/// P4 导出扩展：格式（PNG/JPG/TIFF）、命名模板、剪贴板模式。
extension ImageExporter {
    static func fileExtension(for format: String) -> String {
        switch format.lowercased() {
        case "jpg", "jpeg": return "jpg"
        case "tiff", "tif": return "tiff"
        case "gif": return "gif"
        case "mp4": return "mp4"
        default: return "png"
        }
    }

    static func data(from image: NSImage, format: String, jpegQuality: Double) -> Data? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = image.size
        switch format.lowercased() {
        case "jpg", "jpeg":
            return rep.representation(
                using: .jpeg,
                properties: [.compressionFactor: NSNumber(value: min(max(jpegQuality, 0.1), 1.0))]
            )
        case "tiff", "tif":
            return rep.representation(using: .tiff, properties: [:])
        default:
            return rep.representation(using: .png, properties: [:])
        }
    }

    private static let counterLock = NSLock()

    /// 命名模板解析：{date} {time} {app} {counter}，预览仅读取下一序号。
    static func makeFileName(template: String, appName: String, format: String, retina: Bool,
                             preview: Bool = false) -> String {
        let now = Date()
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HH.mm.ss"
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")

        let settings = SettingsStore.shared
        let counter = counterLock.withLock {
            let next = settings.fileCounter + 1
            if !preview && template.contains("{counter}") { settings.fileCounter = next }
            return next
        }

        var name = template.isEmpty ? "Shoter {date} {time}" : template
        name = name.replacingOccurrences(of: "{date}", with: dateFormatter.string(from: now))
        name = name.replacingOccurrences(of: "{time}", with: timeFormatter.string(from: now))
        name = name.replacingOccurrences(of: "{app}", with: appName.isEmpty ? "Shoter" : appName)
        name = name.replacingOccurrences(of: "{counter}", with: String(counter))
        // 文件名里不允许的字符替换掉，避免保存失败。
        for bad in ["/", ":", "\\"] {
            name = name.replacingOccurrences(of: bad, with: "-")
        }
        if retina && settings.retinaSuffix {
            name += "@2x"
        }
        return "\(name).\(fileExtension(for: format))"
    }

    /// 按设置格式与命名模板保存图片到目录，同名自动加序号。
    @discardableResult
    static func saveImage(_ image: NSImage, to directory: URL, fileName: String? = nil,
                          encodedPNG: Data? = nil) throws -> URL {
        let settings = SettingsStore.shared
        let format = settings.imageFormat
        let reusable = fileExtension(for: format) == "png" ? encodedPNG : nil
        guard let data = reusable ?? data(from: image, format: format, jpegQuality: settings.jpegQuality) else {
            throw NSError(domain: "Shoter", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法编码图片"])
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let baseName = fileName ?? makeFileName(
            template: settings.fileNameTemplate,
            appName: "Shoter",
            format: format,
            retina: true
        )
        var url = directory.appendingPathComponent(baseName)
        if FileManager.default.fileExists(atPath: url.path) {
            let stem = (baseName as NSString).deletingPathExtension
            let ext = (baseName as NSString).pathExtension
            var index = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = directory.appendingPathComponent(ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)")
                index += 1
            }
        }
        try data.write(to: url, options: .atomic)
        return url
    }

    @discardableResult
    static func copyFileToPasteboard(_ url: URL, pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects([url as NSURL])
    }

    @discardableResult
    static func copyImageRespectingMode(_ image: NSImage, encodedPNG: Data? = nil,
                                        pasteboard: NSPasteboard = .general,
                                        mode: String = SettingsStore.shared.clipboardMode) -> Bool {
        guard mode == "both" || mode == "file" else {
            return copyToPasteboard(image, encodedPNG: encodedPNG, pasteboard: pasteboard)
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShoterClipboard", isDirectory: true)
        guard let url = try? saveImage(image, to: directory, encodedPNG: encodedPNG) else {
            return mode == "both" && copyToPasteboard(image, encodedPNG: encodedPNG, pasteboard: pasteboard)
        }
        if mode == "file" { return copyFileToPasteboard(url, pasteboard: pasteboard) }
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        if let data = encodedPNG ?? pngData(from: image) { item.setData(data, forType: .png) }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    /// 给图片加 1px 边框（设置开启时）。
    static func addingBorder(_ image: NSImage) -> NSImage {
        let size = image.size
        let result = NSImage(size: size)
        result.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: size))
        NSColor.black.withAlphaComponent(0.35).setStroke()
        let path = NSBezierPath(rect: NSRect(x: 0.5, y: 0.5, width: size.width - 1, height: size.height - 1))
        path.lineWidth = 1
        path.stroke()
        result.unlockFocus()
        return result
    }

    /// 缩放到 1x（Retina 设置）：像素尺寸减半。
    static func scaledTo1x(_ image: NSImage) -> NSImage {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return image
        }
        let width = max(1, cgImage.width / 2)
        let height = max(1, cgImage.height / 2)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { return image }
        return NSImage(cgImage: scaled, size: image.size)
    }
}
