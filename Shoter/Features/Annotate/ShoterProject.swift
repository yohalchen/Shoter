import AppKit
import Foundation

/// .shoter 工程包：一个目录包，内含
/// - base.png    原始底图（无标注，可二次编辑）
/// - project.json 标注对象 + 背景设置（AnnotationItem 的 Codable 往返）
/// 保存时由保存面板选路径后创建目录；打开时读取目录。
enum ShoterProject {

    private struct ProjectFile: Codable {
        var version: Int
        var items: [AnnotationItem]
        var background: BackgroundSettings?
        /// 底图 point 尺寸（标注坐标系基准；PNG 像素数可能是它的 2 倍）。
        var basePointWidth: Double?
        var basePointHeight: Double?
    }

    /// 契约 API：保存工程到 url（应以 .shoter 结尾的目录路径）。
    static func save(base: NSImage, items: [AnnotationItem],
                     background: BackgroundSettings?, to url: URL) throws {
        let fileManager = FileManager.default
        // 已存在同名包时先移除，避免残留旧文件。
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)

        guard let pngData = ImageExporter.pngData(from: base) else {
            throw NSError(domain: "Shoter", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "无法编码工程底图"])
        }
        try pngData.write(to: url.appendingPathComponent("base.png"), options: .atomic)

        let project = ProjectFile(version: 1, items: items, background: background,
                                  basePointWidth: Double(base.size.width),
                                  basePointHeight: Double(base.size.height))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = try encoder.encode(project)
        try jsonData.write(to: url.appendingPathComponent("project.json"), options: .atomic)
    }

    /// 契约 API：从工程包读取底图、标注与背景设置。
    static func load(from url: URL) throws
        -> (image: NSImage, items: [AnnotationItem], background: BackgroundSettings?) {
        let baseURL = url.appendingPathComponent("base.png")
        let jsonURL = url.appendingPathComponent("project.json")
        guard let image = NSImage(contentsOf: baseURL) else {
            throw NSError(domain: "Shoter", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "工程包缺少 base.png 或无法读取"])
        }
        let jsonData = try Data(contentsOf: jsonURL)
        let project = try JSONDecoder().decode(ProjectFile.self, from: jsonData)
        if let w = project.basePointWidth, let h = project.basePointHeight, w > 0, h > 0 {
            image.size = NSSize(width: w, height: h)
        }
        return (image, project.items, project.background)
    }
}
