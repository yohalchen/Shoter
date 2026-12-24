import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Only the composite is exported. The card keeps the layers in memory until dismissed.
struct EditedCapture {
    let composite: NSImage
    let base: NSImage
    let items: [AnnotationItem]
    let background: BackgroundSettings
}

/// 一个编辑窗口的全部状态与动作。画布（AppKit）与工具栏（SwiftUI）共用。
/// 标注坐标为图片点坐标、原点左下、y 向上（见 AnnotationModel 注释）。
final class AnnotateSession: ObservableObject {

    // 底图与标注
    @Published var baseImage: NSImage
    @Published var items: [AnnotationItem] = []
    @Published var selectedID: UUID?

    // 工具状态。切到裁剪工具立即显示四角裁剪框（0.4.1），
    // 离开裁剪工具（未应用）则收起裁剪框。
    @Published var tool: AnnotateTool = .select {
        didSet {
            guard tool != oldValue else { return }
            if tool == .crop {
                beginCrop()
            } else if oldValue == .crop {
                cropRect = nil
                hasCropRect = false
            }
            refreshCanvas()
        }
    }
    /// 色彩选择行是否展开（默认隐藏，手动点顶部「颜色」按钮展开）。
    @Published var showColorBar: Bool = false
    @Published var colorHex: String
    @Published var lineWidth: Double = 4
    @Published var arrowStyle: String = "standard" // standard/double/curved
    @Published var mosaicMode: String
    @Published var mosaicStrength: Double
    @Published var textFontSize: Double = 28
    @Published var textLabelStyle: Bool = false
    @Published var editingText = false
    @Published var nextCounter: Int = 1

    // 裁剪
    @Published var cropAspect: String = "free" { // free/1:1/16:9/4:3
        didSet {
            // 裁剪中切换比例：现有框居中适配新比例。
            guard tool == .crop, let rect = cropRect,
                  let ratio = AnnotateBackgroundLayout.aspectRatio(cropAspect) else { return }
            let bounds = NSRect(origin: .zero, size: baseImage.size)
            cropRect = CropGeometry.fitAspect(rect, ratio: ratio, in: bounds)
            hasCropRect = true
            refreshCanvas()
        }
    }
    @Published var hasCropRect: Bool = false
    var cropRect: NSRect?

    // 背景美化
    @Published var background: BackgroundSettings {
        didSet { persistBackground() }
    }
    @Published var showBackgroundPanel: Bool = false

    // 画布与反馈
    @Published var zoomPercent: Int = 100
    @Published var feedback: String?

    let sourceName: String
    var onDone: ((EditedCapture) -> Void)?
    var onPin: ((NSImage) -> Void)?
    var closeWindow: (() -> Void)?
    weak var window: NSWindow?
    weak var canvas: AnnotateCanvasView?

    private var copiedItem: AnnotationItem?
    private var feedbackTimer: Timer?

    init(image: NSImage, sourceName: String,
         items: [AnnotationItem] = [], background: BackgroundSettings? = nil) {
        self.baseImage = image
        self.sourceName = sourceName
        self.items = items
        let settings = SettingsStore.shared
        self.colorHex = settings.annotateDefaultColorHex
        self.mosaicMode = ["blur", "solid"].contains(settings.mosaicStyle) ? settings.mosaicStyle : "pixelate"
        self.mosaicStrength = max(2, settings.mosaicStrength)
        // 背景设置记住上次（UserDefaults 键 annotateBackground）；
        // 打开工程时以工程内保存的背景为准。
        if let background {
            self.background = background
        } else if let data = UserDefaults.standard.data(forKey: "annotateBackground"),
                  let saved = try? JSONDecoder().decode(BackgroundSettings.self, from: data) {
            self.background = saved
        } else {
            self.background = .none
        }
        // 序号从已有标注的最大值之后继续，避免打开工程后重号。
        let maxNumber = items.filter { $0.kind == "counter" }.map { $0.number }.max() ?? 0
        self.nextCounter = maxNumber + 1
    }

    private func persistBackground() {
        if let data = try? JSONEncoder().encode(background) {
            UserDefaults.standard.set(data, forKey: "annotateBackground")
        }
        canvas?.needsDisplay = true
    }

    func showFeedback(_ message: String) {
        feedback = message
        feedbackTimer?.invalidate()
        feedbackTimer = Timer.scheduledTimer(withTimeInterval: 2.4, repeats: false) { [weak self] _ in
            self?.feedback = nil
        }
    }

    var selectedItem: AnnotationItem? {
        guard let selectedID else { return nil }
        return items.first { $0.id == selectedID }
    }

    func refreshCanvas() {
        canvas?.needsDisplay = true
    }

    /// 统一的工具切换入口（工具栏按钮 / 单键快捷键 / DEBUG 共用）。
    /// 选工具不自动展开色彩栏；切到裁剪由 tool 的 didSet 显示四角框。
    func selectTool(_ newTool: AnnotateTool) {
        canvas?.finishText()
        if newTool != .select { selectedID = nil }
        tool = newTool
        refreshCanvas()
        if let canvas {
            canvas.window?.invalidateCursorRects(for: canvas)
        }
    }

    /// 进入裁剪：立即显示四角裁剪框（图片内缩约 8%，比例锁定时居中适配）。
    func beginCrop() {
        cropRect = CropGeometry.initialRect(imageSize: baseImage.size, aspect: cropAspect)
        hasCropRect = true
        refreshCanvas()
    }

    // MARK: - Undo / Redo（完整快照栈：底图 + 标注 + 背景 + 序号）

    private struct Snapshot {
        var base: NSImage
        var items: [AnnotationItem]
        var background: BackgroundSettings
        var nextCounter: Int
        var selectedID: UUID?
    }

    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    @Published var canUndo: Bool = false
    @Published var canRedo: Bool = false

    private func makeSnapshot() -> Snapshot {
        Snapshot(base: baseImage, items: items,
                 background: background, nextCounter: nextCounter, selectedID: selectedID)
    }

    private func applySnapshot(_ snapshot: Snapshot) {
        baseImage = snapshot.base
        items = snapshot.items
        background = snapshot.background
        nextCounter = snapshot.nextCounter
        selectItem(items.first { $0.id == snapshot.selectedID })
        cropRect = nil
        hasCropRect = false
        AnnotationRenderer.invalidateMosaicCache()
        refreshCanvas()
    }

    /// 在任何修改之前调用。
    func pushUndo() {
        undoStack.append(makeSnapshot())
        if undoStack.count > 60 {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
        canUndo = true
        canRedo = false
    }

    func undo() {
        canvas?.finishText()
        guard let snapshot = undoStack.popLast() else { return }
        redoStack.append(makeSnapshot())
        applySnapshot(snapshot)
        canUndo = !undoStack.isEmpty
        canRedo = true
    }

    func redo() {
        canvas?.finishText()
        guard let snapshot = redoStack.popLast() else { return }
        undoStack.append(makeSnapshot())
        applySnapshot(snapshot)
        canUndo = true
        canRedo = !redoStack.isEmpty
    }

    // MARK: - 对象增删改

    func addItem(_ item: AnnotationItem) {
        pushUndo()
        items.append(item)
        selectedID = item.id
        refreshCanvas()
    }

    func moveItem(at index: Int, dx: CGFloat, dy: CGFloat) {
        var item = items[index]
        item.translate(dx: dx, dy: dy)
        if item.kind == "text" || item.kind == "mosaic" || item.isFrameShape {
            item.rect.origin.x = max(0, min(item.rect.minX, baseImage.size.width - item.rect.width))
            item.rect.origin.y = max(0, min(item.rect.minY, baseImage.size.height - item.rect.height))
        }
        items[index] = item
        refreshCanvas()
    }

    func deleteSelected() {
        guard let selectedID else { return }
        pushUndo()
        items.removeAll { $0.id == selectedID }
        self.selectedID = nil
        refreshCanvas()
    }

    func duplicateSelected() {
        guard var item = selectedItem else { return }
        pushUndo()
        item.id = UUID()
        item.translate(dx: 16, dy: -16)
        items.append(item)
        selectedID = item.id
        refreshCanvas()
    }

    func copySelected() {
        copiedItem = selectedItem
        if copiedItem != nil {
            showFeedback("已复制标注对象（⌘V 粘贴）")
        }
    }

    func pasteItem() {
        guard var item = copiedItem else { return }
        pushUndo()
        item.id = UUID()
        item.translate(dx: 16, dy: -16)
        items.append(item)
        selectedID = item.id
        copiedItem = item
        refreshCanvas()
    }

    /// 色板点击时若有选中对象，同步改它的颜色（可撤销）。
    func applyColorToSelected(_ hex: String) {
        colorHex = hex
        if editingText { canvas?.layoutEditor(); return }
        guard let selectedID,
              let index = items.firstIndex(where: { $0.id == selectedID }) else { return }
        pushUndo()
        items[index].colorHex = hex
        refreshCanvas()
    }

    func selectItem(_ item: AnnotationItem?) {
        selectedID = item?.id
        if let item {
            colorHex = item.colorHex
            if item.usesStroke && item.kind != "highlighter" { lineWidth = item.lineWidth }
        }
        refreshCanvas()
    }

    var showsStrokeWidth: Bool {
        if let item = selectedItem { return item.usesStroke }
        return [.rect, .ellipse, .line, .arrow, .pen, .highlighter].contains(tool)
    }

    var strokeWidth: Double {
        if let item = selectedItem, item.usesStroke { return item.lineWidth }
        return tool == .highlighter ? highlighterWidth : lineWidth
    }

    @Published var highlighterWidth: Double = 14
    var widthRange: ClosedRange<Double> {
        (selectedItem?.kind == "highlighter" || tool == .highlighter) ? 1...140 : 1...40
    }

    private var adjustingWidth = false
    private var widthSnapshotTaken = false

    func editingWidth(_ editing: Bool) {
        adjustingWidth = editing
        widthSnapshotTaken = false
    }

    func setStrokeWidth(_ value: Double) {
        let width = min(widthRange.upperBound, max(widthRange.lowerBound, value.rounded()))
        guard width != strokeWidth else { return }
        if selectedItem?.kind == "highlighter" || tool == .highlighter { highlighterWidth = width }
        else { lineWidth = width }
        guard let index = items.firstIndex(where: { $0.id == selectedID }), items[index].usesStroke else { return }
        if !adjustingWidth || !widthSnapshotTaken {
            pushUndo()
            widthSnapshotTaken = true
        }
        var item = items[index]
        item.lineWidth = width
        if !item.points.isEmpty { item.updateBoundsFromPoints() }
        items[index] = item
        refreshCanvas()
    }

    func adjustLineWidth(by delta: Double) {
        setStrokeWidth(strokeWidth + delta)
    }

    // MARK: - 文本与序号放置

    var activeMosaic: AnnotationItem? {
        (tool == .select || tool == .mosaic) && selectedItem?.kind == "mosaic" ? selectedItem : nil
    }

    func updateMosaic(mode: String? = nil, strength: Double? = nil, snapshot: Bool = true) {
        if let mode { mosaicMode = mode }
        if let strength { mosaicStrength = strength }
        guard var item = activeMosaic, let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        if snapshot { pushUndo() }
        if let mode { item.style = mode }
        if let strength { item.strength = strength }
        items[index] = item
        refreshCanvas()
    }

    var activeText: AnnotationItem? {
        tool == .select && selectedItem?.kind == "text" ? selectedItem : nil
    }

    func updateText(size: Double? = nil, label: Bool? = nil, snapshot: Bool = true) {
        if let size { textFontSize = min(240, max(6, size)) }
        if let label { textLabelStyle = label }
        if editingText { canvas?.layoutEditor(); return }
        guard var item = activeText, let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        if snapshot { pushUndo() }
        if size != nil { item.fontSize = textFontSize }
        if label != nil { item.style = textLabelStyle ? "label" : "plain" }
        item.layoutText(topLeft: NSPoint(x: item.rect.minX, y: item.rect.maxY), image: baseImage.size)
        items[index] = item
        refreshCanvas()
    }

    func placeCounter(at point: NSPoint) {
        var item = AnnotationItem(kind: "counter")
        let size: CGFloat = 34
        item.rect = NSRect(x: point.x - size / 2, y: point.y - size / 2,
                           width: size, height: size)
        item.colorHex = colorHex
        item.number = nextCounter
        item.lineWidth = lineWidth
        addItem(item)
        nextCounter += 1
    }

    func resetCounter() {
        nextCounter = 1
        showFeedback("步骤序号已重置，下一个为 1")
    }

    // MARK: - 裁剪 / 旋转 / 翻转（标注坐标同步变换，不清空）

    func applyCrop() {
        guard let cropRect else { return }
        let bounds = NSRect(origin: .zero, size: baseImage.size)
        let clipped = cropRect.intersection(bounds)
        guard clipped.width > 4, clipped.height > 4 else {
            showFeedback("裁剪区域太小")
            return
        }
        pushUndo()
        baseImage = AnnotateImageUtil.cropped(baseImage, to: clipped)
        for index in items.indices {
            items[index].translate(dx: -clipped.minX, dy: -clipped.minY)
        }
        self.cropRect = nil
        hasCropRect = false
        tool = .select
        AnnotationRenderer.invalidateMosaicCache()
        // 裁剪后新图自动 fit 并居中（布局稳定后再 fit 一次，确保比例变化后居中）。
        canvas?.fitToWindow()
        DispatchQueue.main.async { [weak self] in
            self?.canvas?.fitToWindow()
            self?.refreshCanvas()
        }
        refreshCanvas()
        showFeedback("已裁剪")
    }

    func cancelCrop() {
        cropRect = nil
        hasCropRect = false
        tool = .select
        refreshCanvas()
    }

    /// mode: rotateCW / flipH / flipV。底图变换的同时同步变换标注坐标。
    func transformBase(mode: String) {
        canvas?.finishText()
        let oldSize = baseImage.size
        pushUndo()
        baseImage = AnnotateImageUtil.transformed(baseImage, mode: mode)
        for index in items.indices {
            items[index] = transformedItem(items[index], mode: mode, oldSize: oldSize)
        }
        cropRect = nil
        hasCropRect = false
        AnnotationRenderer.invalidateMosaicCache()
        canvas?.fitToWindow()
        refreshCanvas()
    }

    private func transformedItem(_ item: AnnotationItem, mode: String,
                                 oldSize: NSSize) -> AnnotationItem {
        var result = item
        func map(_ p: NSPoint) -> NSPoint {
            switch mode {
            case "rotateCW":
                return NSPoint(x: p.y, y: oldSize.width - p.x)
            case "flipH":
                return NSPoint(x: oldSize.width - p.x, y: p.y)
            case "flipV":
                return NSPoint(x: p.x, y: oldSize.height - p.y)
            default:
                return p
            }
        }
        result.points = item.points.map { AnnotatePoint(map($0.nsPoint)) }
        let corners = [
            map(NSPoint(x: item.rect.minX, y: item.rect.minY)),
            map(NSPoint(x: item.rect.maxX, y: item.rect.minY)),
            map(NSPoint(x: item.rect.minX, y: item.rect.maxY)),
            map(NSPoint(x: item.rect.maxX, y: item.rect.maxY)),
        ]
        let minX = corners.map { $0.x }.min() ?? 0
        let maxX = corners.map { $0.x }.max() ?? 0
        let minY = corners.map { $0.y }.min() ?? 0
        let maxY = corners.map { $0.y }.max() ?? 0
        result.rect = NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        return result
    }

    // MARK: - 叠加图片

    func importOverlayImage() {
        canvas?.finishText()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "选择要叠加到画布的图片"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url,
              let image = NSImage(contentsOf: url),
              let pngData = ImageExporter.pngData(from: image) else {
            return
        }
        // 缩放到不超过底图宽度的 45%，居中放置，之后可移动/缩放。
        let maxWidth = baseImage.size.width * 0.45
        let ratio = image.size.height / max(image.size.width, 1)
        let width = min(image.size.width, maxWidth)
        let height = width * ratio
        var item = AnnotationItem(kind: "image")
        item.rect = NSRect(x: (baseImage.size.width - width) / 2,
                           y: (baseImage.size.height - height) / 2,
                           width: width, height: height)
        item.imageData = pngData
        addItem(item)
        tool = .select
        showFeedback("已叠加图片，可拖拽移动、拖右下角缩放")
    }

    // MARK: - 背景美化

    func setBackgroundPreset(_ presetID: String) {
        background.presetID = presetID
        canvas?.fitToWindow()
        refreshCanvas()
    }

    /// Auto Balance：padding 取图片短边 8%，画幅原始比例，图片居中。
    func autoBalanceBackground() {
        var updated = background
        if updated.presetID == "none" {
            updated.presetID = "indigo"
        }
        updated.padding = Double(min(baseImage.size.width, baseImage.size.height)) * 0.08
        updated.aspect = "original"
        if updated.cornerRadius <= 0 { updated.cornerRadius = 12 }
        if updated.shadow <= 0 { updated.shadow = 24 }
        background = updated
        canvas?.fitToWindow()
        refreshCanvas()
        showFeedback("已自动平衡边距")
    }

    // MARK: - 合成与导出

    func compositeImage() -> NSImage {
        canvas?.finishText()
        return AnnotationRenderer.render(base: baseImage, items: items,
                                  background: background.hasBackground ? background : nil)
    }

    /// Drag Me：把合成图写成临时文件供拖拽（格式按设置）。
    func dragFileURL() -> URL? {
        let settings = SettingsStore.shared
        let format = settings.imageFormat
        let image = compositeImage()
        guard let data = ImageExporter.data(from: image, format: format,
                                            jpegQuality: settings.jpegQuality) else {
            return nil
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShoterDrag", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory,
                                                 withIntermediateDirectories: true)
        let name = ImageExporter.makeFileName(template: settings.fileNameTemplate,
                                              appName: sourceName,
                                              format: format, retina: false)
        let url = directory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    func copyComposite(pasteboard: NSPasteboard = .general) {
        let image = compositeImage()
        guard ImageExporter.copyImageRespectingMode(image, pasteboard: pasteboard) else {
            showFeedback("复制失败，请重试")
            return
        }
        onDone?(EditedCapture(composite: image, base: baseImage, items: items, background: background))
        closeWindow?()
    }

    func pinComposite() {
        if let onPin {
            onPin(compositeImage())
            showFeedback("已贴图到屏幕")
        } else {
            showFeedback("贴图功能尚未连接")
        }
    }

    func shareComposite() {
        guard let window, let contentView = window.contentView else { return }
        let picker = NSSharingServicePicker(items: [compositeImage()])
        let anchor = NSRect(x: contentView.bounds.maxX - 220, y: 8, width: 40, height: 28)
        picker.show(relativeTo: anchor, of: contentView, preferredEdge: .minY)
    }

    func saveAs() {
        canvas?.finishText()
        let settings = SettingsStore.shared
        let format = settings.imageFormat
        let panel = NSSavePanel()
        panel.allowedContentTypes = [contentType(forFormat: format)]
        panel.nameFieldStringValue = ImageExporter.makeFileName(
            template: settings.fileNameTemplate, appName: sourceName,
            format: format, retina: false)
        panel.directoryURL = settings.saveDirectory
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = ImageExporter.data(from: compositeImage(), format: format,
                                            jpegQuality: settings.jpegQuality) else {
            showFeedback("保存失败：无法编码图片")
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            showFeedback("已保存到 \(url.lastPathComponent)")
        } catch {
            showFeedback("保存失败：\(error.localizedDescription)")
        }
    }

    func saveProject() {
        canvas?.finishText()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "shoter") ?? .folder]
        panel.nameFieldStringValue = projectFileName()
        panel.directoryURL = SettingsStore.shared.saveDirectory
        panel.canCreateDirectories = true
        panel.message = "保存为可二次编辑的 .shoter 工程包"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if url.pathExtension.lowercased() != "shoter" {
            url = url.appendingPathExtension("shoter")
        }
        do {
            try ShoterProject.save(base: baseImage, items: items,
                                   background: background.hasBackground ? background : nil,
                                   to: url)
            showFeedback("工程已保存：\(url.lastPathComponent)")
        } catch {
            showFeedback("工程保存失败：\(error.localizedDescription)")
        }
    }

    private func projectFileName() -> String {
        let raw = sourceName.isEmpty ? "Shoter" : sourceName
        let stem = raw.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return "\(stem).shoter"
    }

    private func contentType(forFormat format: String) -> UTType {
        switch format.lowercased() {
        case "jpg", "jpeg": return .jpeg
        case "tiff": return .tiff
        default: return .png
        }
    }

    /// Done：回调合成图并关窗；keepProjectFile 开启时同时在保存目录存工程。
    func done() {
        let image = compositeImage()
        if SettingsStore.shared.keepProjectFile {
            let url = SettingsStore.shared.saveDirectory
                .appendingPathComponent(projectFileName())
            try? FileManager.default.createDirectory(
                at: SettingsStore.shared.saveDirectory, withIntermediateDirectories: true)
            try? ShoterProject.save(base: baseImage, items: items,
                                    background: background.hasBackground ? background : nil,
                                    to: url)
        }
        onDone?(EditedCapture(composite: image, base: baseImage, items: items, background: background))
        closeWindow?()
    }
}
