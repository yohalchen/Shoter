import AppKit
import Foundation

/// 历史扩展：删除、回写标注结果、按保留天数清理。
extension HistoryStore {
    func fileURL(for entry: HistoryEntry) -> URL {
        historyDirectory.appendingPathComponent(entry.fileName)
    }

    /// 无法移入废纸篓时保留原件，交给界面提示。
    static func trashFile(at url: URL) -> Bool {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return true
        } catch {
            NSLog("Shoter: trash failed: \(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    func deleteToTrash(entry: HistoryEntry) -> Bool {
        deleteToTrash(entries: [entry])
    }

    /// 只处理确认时的快照。期间新增的记录和移除失败的文件继续保留。
    func deleteToTrash(entries targets: [HistoryEntry]) -> Bool {
        guard let all = try? readEntries() else { return false }
        let removed = Set(targets.filter { Self.trashFile(at: fileURL(for: $0)) }.map(\.id))
        guard !removed.isEmpty else { return targets.isEmpty }
        let kept = all.filter { !removed.contains($0.id) }
        return saveMetadata(kept) && removed.count == targets.count
    }

    /// 标注 Done 后回写同一条历史图片。
    func updateImage(entry: HistoryEntry, image: NSImage) {
        var all = entries()
        guard let index = all.firstIndex(where: { $0.id == entry.id }),
              let data = ImageExporter.pngData(from: image) else { return }
        do {
            try data.write(to: fileURL(for: entry), options: .atomic)
            let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            all[index].pixelWidth = cgImage?.width ?? all[index].pixelWidth
            all[index].pixelHeight = cgImage?.height ?? all[index].pixelHeight
            saveMetadata(all)
        } catch {
            NSLog("Shoter: history update: \(error.localizedDescription)")
        }
    }

    /// 按设置保留天数清理（0=永久保留）。
    func pruneByRetention() {
        let days = SettingsStore.shared.historyRetentionDays
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        let all = entries()
        let kept = all.filter { $0.createdAt >= cutoff }
        guard kept.count != all.count, saveMetadata(kept) else { return }
        for entry in all where entry.createdAt < cutoff {
            try? FileManager.default.removeItem(at: fileURL(for: entry))
        }
    }
}
