import AppKit
import Foundation
import ImageIO

/// 历史记录浏览器：网格缩略图，每项可标注 / 复制 / 删除 / 在 Finder 显示；
/// 顶部可打开历史文件夹、刷新、清空（带确认）。
/// 数据全部来自 HistoryStore（本地 Application Support），不联网。
final class HistoryWindowController: NSObject, NSWindowDelegate {
    static let shared = HistoryWindowController()

    /// 「标注」回调，协调者接 AnnotateWindowController。
    var onAnnotate: ((NSImage) -> Void)?

    private let thumbnails: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private var window: NSWindow?
    private var scrollView: NSScrollView?
    private var gridView: HistoryGridView?
    private var emptyLabel: NSTextField?
    private var countLabel: NSTextField?
    private var entries: [HistoryEntry] = []

    private override init() {
        super.init()
    }

    func show() {
        if window == nil {
            buildWindow()
        }
        reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - 窗口构建

    private func buildWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "历史记录"
        window.minSize = NSSize(width: 640, height: 440)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window

        guard let content = window.contentView else { return }

        // 顶部工具条
        let toolbarHeight: CGFloat = 48
        let toolbar = NSView(frame: NSRect(
            x: 0,
            y: content.bounds.height - toolbarHeight,
            width: content.bounds.width,
            height: toolbarHeight
        ))
        toolbar.autoresizingMask = [.width, .minYMargin]
        content.addSubview(toolbar)

        let openFolderButton = makeToolbarButton(title: "打开历史文件夹", symbol: "folder",
                                                 action: #selector(openHistoryFolder))
        openFolderButton.frame = NSRect(x: 16, y: 9, width: 150, height: 30)
        toolbar.addSubview(openFolderButton)

        let refreshButton = makeToolbarButton(title: "刷新", symbol: "arrow.clockwise",
                                              action: #selector(refresh))
        refreshButton.frame = NSRect(x: 174, y: 9, width: 84, height: 30)
        toolbar.addSubview(refreshButton)

        let clearButton = makeToolbarButton(title: "清空", symbol: "trash",
                                            action: #selector(clearAll))
        clearButton.frame = NSRect(x: content.bounds.width - 100, y: 9, width: 84, height: 30)
        clearButton.autoresizingMask = [.minXMargin]
        clearButton.contentTintColor = .systemRed
        toolbar.addSubview(clearButton)

        let countLabel = NSTextField(labelWithString: "")
        countLabel.font = NSFont.systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .center
        countLabel.frame = NSRect(
            x: 270,
            y: 15,
            width: max(0, content.bounds.width - 270 - 116),
            height: 18
        )
        countLabel.autoresizingMask = [.width]
        toolbar.addSubview(countLabel)
        self.countLabel = countLabel

        let separator = NSBox(frame: NSRect(x: 0, y: 0, width: content.bounds.width, height: 1))
        separator.boxType = .separator
        separator.autoresizingMask = [.width]
        toolbar.addSubview(separator)

        // 网格滚动区
        let scrollView = NSScrollView(frame: NSRect(
            x: 0,
            y: 0,
            width: content.bounds.width,
            height: content.bounds.height - toolbarHeight
        ))
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        let gridView = HistoryGridView(frame: NSRect(
            x: 0,
            y: 0,
            width: scrollView.contentSize.width,
            height: scrollView.contentSize.height
        ))
        scrollView.documentView = gridView
        content.addSubview(scrollView)
        self.scrollView = scrollView
        self.gridView = gridView

        // 空状态
        let emptyLabel = NSTextField(labelWithString: "暂无历史记录\n截图后会自动保存在这里，可再次标注、复制或删除")
        emptyLabel.font = NSFont.systemFont(ofSize: 14)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.frame = NSRect(
            x: 40,
            y: (content.bounds.height - toolbarHeight) / 2 - 30,
            width: content.bounds.width - 80,
            height: 60
        )
        emptyLabel.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        content.addSubview(emptyLabel)
        self.emptyLabel = emptyLabel
    }

    private func makeToolbarButton(title: String, symbol: String, action: Selector) -> NSButton {
        let button = NSButton(frame: .zero)
        button.title = title
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.imagePosition = .imageLeading
        button.bezelStyle = .rounded
        button.font = NSFont.systemFont(ofSize: 13)
        button.target = self
        button.action = action
        return button
    }

    // MARK: - 数据

    private func reload() {
        entries = HistoryStore.shared.entries()
        countLabel?.stringValue = entries.isEmpty ? "" : "共 \(entries.count) 条"
        emptyLabel?.isHidden = !entries.isEmpty
        scrollView?.isHidden = entries.isEmpty
        rebuildItems()
    }

    private func rebuildItems() {
        guard let gridView = gridView, let scrollView = scrollView else { return }
        thumbnails.cancelAllOperations()
        for subview in gridView.subviews {
            subview.removeFromSuperview()
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short

        for entry in entries {
            let item = HistoryItemView(entry: entry, dateText: formatter.string(from: entry.createdAt))
            let url = HistoryStore.shared.fileURL(for: entry)
            thumbnails.addOperation { [weak item] in
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 408,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                else { return }
                DispatchQueue.main.async { [weak item] in
                    item?.thumbnail = NSImage(cgImage: cg, size: .zero)
                }
            }
            item.onAnnotate = { [weak self] in self?.annotate(entry: entry) }
            item.onCopy = { [weak self] in self?.copy(entry: entry) }
            item.onDelete = { [weak self] in self?.delete(entry: entry) }
            item.onReveal = { [weak self] in self?.reveal(entry: entry) }
            gridView.addSubview(item)
        }
        gridView.availableWidth = scrollView.contentSize.width
        gridView.layoutItems()
        // 回到顶部（document view 为 flipped 坐标，y=0 即顶部）。
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: - 每项动作

    private func annotate(entry: HistoryEntry) {
        guard let image = HistoryStore.shared.image(for: entry) else {
            HUDPresenter.show("历史图片已不存在")
            reload()
            return
        }
        if let onAnnotate = onAnnotate {
            onAnnotate(image)
        } else {
            HUDPresenter.show("标注功能尚未接入")
        }
    }

    private func copy(entry: HistoryEntry) {
        guard let image = HistoryStore.shared.image(for: entry) else {
            HUDPresenter.show("历史图片已不存在")
            reload()
            return
        }
        ImageExporter.copyToPasteboard(image)
        HUDPresenter.show("已复制到剪贴板")
    }

    private func delete(entry: HistoryEntry) {
        let ok = HistoryStore.shared.deleteToTrash(entry: entry)
        reload()
        HUDPresenter.show(ok ? "已移入废纸篓" : "未能完整删除历史记录")
    }

    private func reveal(entry: HistoryEntry) {
        let url = HistoryStore.shared.fileURL(for: entry)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            HUDPresenter.show("历史文件已不存在")
            reload()
        }
    }

    // MARK: - 工具条动作

    @objc private func openHistoryFolder() {
        let directory = HistoryStore.shared.historyDirectory
        try? FileManager.default.createDirectory(at: directory,
                                                 withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    @objc private func refresh() {
        reload()
    }

    @objc private func clearAll() {
        guard !entries.isEmpty else {
            HUDPresenter.show("历史记录已经是空的")
            return
        }
        let targets = entries
        let alert = NSAlert()
        alert.messageText = "清空全部历史记录？"
        alert.informativeText = "将把这 \(entries.count) 条历史截图移入废纸篓。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        if let window = window {
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn else { return }
                self?.performClearAll(targets)
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            performClearAll(targets)
        }
    }

    private func performClearAll(_ targets: [HistoryEntry]) {
        let ok = HistoryStore.shared.deleteToTrash(entries: targets)
        reload()
        HUDPresenter.show(ok ? "所选历史记录已移入废纸篓" : "部分历史记录未能清除")
    }

    func windowWillClose(_ notification: Notification) {
        thumbnails.cancelAllOperations()
        gridView?.subviews.forEach { $0.removeFromSuperview() }
    }

    // MARK: - NSWindowDelegate

    func windowDidResize(_ notification: Notification) {
        guard let gridView = gridView, let scrollView = scrollView else { return }
        gridView.availableWidth = scrollView.contentSize.width
        gridView.layoutItems()
    }
}

/// 网格容器：flipped 坐标（原点左上），按可用宽度计算列数手动排布。
private final class HistoryGridView: NSView {
    var availableWidth: CGFloat = 800

    private let itemWidth: CGFloat = 204
    private let itemHeight: CGFloat = 196
    private let spacing: CGFloat = 16
    private let padding: CGFloat = 16

    override var isFlipped: Bool { true }

    func layoutItems() {
        let usable = max(availableWidth, itemWidth + padding * 2)
        let columns = max(1, Int((usable - padding * 2 + spacing) / (itemWidth + spacing)))
        // 居中排布：把剩余宽度均分到左右。
        let gridWidth = CGFloat(columns) * itemWidth + CGFloat(columns - 1) * spacing
        let startX = max(padding, (usable - gridWidth) / 2)

        for (index, subview) in subviews.enumerated() {
            let column = index % columns
            let row = index / columns
            subview.frame = NSRect(
                x: startX + CGFloat(column) * (itemWidth + spacing),
                y: padding + CGFloat(row) * (itemHeight + spacing),
                width: itemWidth,
                height: itemHeight
            )
        }
        let rows = subviews.isEmpty ? 0 : (subviews.count + columns - 1) / columns
        let totalHeight = rows == 0
            ? 0
            : padding * 2 + CGFloat(rows) * itemHeight + CGFloat(rows - 1) * spacing
        setFrameSize(NSSize(width: usable, height: max(totalHeight, 1)))
    }
}

/// 单条历史卡片：缩略图（双击标注）+ 时间/来源/尺寸 + 四个动作按钮。
private final class HistoryItemView: NSView {
    var thumbnail: NSImage? {
        didSet { imageView.image = thumbnail }
    }
    var onAnnotate: (() -> Void)?
    var onCopy: (() -> Void)?
    var onDelete: (() -> Void)?
    var onReveal: (() -> Void)?

    private let imageView = NSImageView()
    private let entry: HistoryEntry

    init(entry: HistoryEntry, dateText: String) {
        self.entry = entry
        super.init(frame: NSRect(x: 0, y: 0, width: 204, height: 196))
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor

        // flipped 父视图下子视图坐标仍为左下原点，按卡片内部布局摆放。
        imageView.frame = NSRect(x: 8, y: 64, width: 188, height: 124)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 6
        imageView.layer?.masksToBounds = true
        imageView.layer?.backgroundColor = NSColor.quaternaryLabelColor
            .withAlphaComponent(0.25).cgColor
        addSubview(imageView)

        let doubleClick = NSClickGestureRecognizer(target: self,
                                                   action: #selector(thumbnailDoubleClicked))
        doubleClick.numberOfClicksRequired = 2
        imageView.addGestureRecognizer(doubleClick)

        let titleLabel = NSTextField(labelWithString: dateText)
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: 10, y: 42, width: 184, height: 16)
        addSubview(titleLabel)

        let detail = "\(entry.source) · \(entry.pixelWidth)×\(entry.pixelHeight)"
        let detailLabel = NSTextField(labelWithString: detail)
        detailLabel.font = NSFont.systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.frame = NSRect(x: 10, y: 26, width: 184, height: 14)
        addSubview(detailLabel)

        let actions: [(String, Selector)] = [
            ("标注", #selector(annotateClicked)),
            ("复制", #selector(copyClicked)),
            ("Finder", #selector(revealClicked)),
            ("删除", #selector(deleteClicked))
        ]
        let buttonWidth: CGFloat = 44
        var x: CGFloat = 8
        for (title, action) in actions {
            let button = NSButton(frame: NSRect(x: x, y: 4, width: buttonWidth, height: 20))
            button.title = title
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = NSFont.systemFont(ofSize: 11)
            button.target = self
            button.action = action
            if title == "删除" {
                button.contentTintColor = .systemRed
            }
            addSubview(button)
            x += buttonWidth + 4
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func thumbnailDoubleClicked() { onAnnotate?() }
    @objc private func annotateClicked() { onAnnotate?() }
    @objc private func copyClicked() { onCopy?() }
    @objc private func revealClicked() { onReveal?() }
    @objc private func deleteClicked() { onDelete?() }
}
