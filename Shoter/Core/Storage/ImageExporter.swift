import AppKit
import Foundation
import UniformTypeIdentifiers

/// PNG 编码、保存到磁盘、复制到剪贴板。全部本地完成。
enum ImageExporter {
    static func pngData(from image: NSImage) -> Data? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = image.size
        return rep.representation(using: .png, properties: [:])
    }

    static func nsImage(from cgImage: CGImage, pointSize: NSSize) -> NSImage {
        NSImage(cgImage: cgImage, size: pointSize)
    }

    /// 时间戳文件名，如 Shoter 2026-12-22 18.30.05.png
    static func timestampedFileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return "Shoter \(formatter.string(from: date)).png"
    }

    /// 保存 PNG 到目录（自动创建），同名自动加序号。返回实际写入的 URL。
    @discardableResult
    static func savePNG(_ image: NSImage, to directory: URL, fileName: String? = nil) throws -> URL {
        guard let data = pngData(from: image) else {
            throw NSError(domain: "Shoter", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法编码 PNG"])
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let baseName = fileName ?? timestampedFileName()
        var url = directory.appendingPathComponent(baseName)
        if FileManager.default.fileExists(atPath: url.path) {
            let stem = (baseName as NSString).deletingPathExtension
            var index = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = directory.appendingPathComponent("\(stem) \(index).png")
                index += 1
            }
        }
        try data.write(to: url, options: .atomic)
        return url
    }

    /// 单个剪贴板条目直接携带图像数据，避免 file URL 或临时文件。
    @discardableResult
    static func copyToPasteboard(_ image: NSImage, encodedPNG: Data? = nil,
                                 pasteboard: NSPasteboard = .general) -> Bool {
        guard let data = encodedPNG ?? pngData(from: image) else { return false }
        let item = NSPasteboardItem()
        guard item.setData(data, forType: .png) else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}
