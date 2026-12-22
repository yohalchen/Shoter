import AppKit
import Foundation

struct HistoryEntry: Codable, Identifiable {
    var id: UUID
    var createdAt: Date
    var fileName: String
    var pixelWidth: Int
    var pixelHeight: Int
    var source: String
}

/// 历史原图和 metadata.json 共用目录，自测注入独立的临时目录。
final class HistoryStore {
    static let shared = HistoryStore()

    private let maxEntries = 50

    let historyDirectory: URL

    init(directory: URL) {
        historyDirectory = directory
    }

    private convenience init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        self.init(directory: base.appendingPathComponent("Shoter/History", isDirectory: true))
    }

    private var metadataURL: URL {
        historyDirectory.appendingPathComponent("metadata.json")
    }

    func entries() -> [HistoryEntry] {
        (try? readEntries()) ?? []
    }

    func readEntries() throws -> [HistoryEntry] {
        do {
            let data = try Data(contentsOf: metadataURL)
            let decoded = try JSONDecoder().decode([HistoryEntry].self, from: data)
            // 兼容旧文件名，历史条目仅可引用本目录下的 PNG。
            guard decoded.allSatisfy({ !$0.fileName.contains("/") && $0.fileName.lowercased().hasSuffix(".png") }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return decoded.sorted { $0.createdAt > $1.createdAt }
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    @discardableResult
    func add(image: NSImage, source: String, encodedPNG: Data? = nil) -> HistoryEntry? {
        do {
            try FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
            var all = try readEntries()
            let id = UUID()
            let fileName = "\(id.uuidString).png"
            guard let data = encodedPNG ?? ImageExporter.pngData(from: image) else { return nil }
            try data.write(to: historyDirectory.appendingPathComponent(fileName), options: .atomic)

            let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let entry = HistoryEntry(
                id: id,
                createdAt: Date(),
                fileName: fileName,
                pixelWidth: cgImage?.width ?? Int(image.size.width),
                pixelHeight: cgImage?.height ?? Int(image.size.height),
                source: source
            )
            all.insert(entry, at: 0)
            let kept = Array(all.prefix(maxEntries))
            guard saveMetadata(kept) else {
                // 仅撤销本次未入索引的新文件。
                try? FileManager.default.removeItem(at: fileURL(for: entry))
                return nil
            }
            for old in all.dropFirst(maxEntries) {
                try? FileManager.default.removeItem(at: fileURL(for: old))
            }
            return entry
        } catch {
            NSLog("Shoter: history add failed: \(error)")
            return nil
        }
    }

    func lastEntry() -> HistoryEntry? {
        entries().first
    }

    func image(for entry: HistoryEntry) -> NSImage? {
        let url = historyDirectory.appendingPathComponent(entry.fileName)
        return NSImage(contentsOf: url)
    }

    @discardableResult
    func saveMetadata(_ entries: [HistoryEntry]) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(entries)
            try FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
            try data.write(to: metadataURL, options: .atomic)
            return true
        } catch {
            NSLog("Shoter: history metadata: \(error.localizedDescription)")
            return false
        }
    }
}
