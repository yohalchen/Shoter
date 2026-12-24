import AppKit
import Foundation
import SwiftUI

/// 标注编辑窗口控制器（契约 API）。支持同时打开多个编辑窗口，
/// 每个窗口一个 AnnotateSession；Done 回调合成图并关窗。
final class AnnotateWindowController: NSObject, NSWindowDelegate {

    static let shared = AnnotateWindowController()

    /// Pin 按钮回调（由协调者接到 PinWindowController）。
    var onPin: ((NSImage) -> Void)?

    private struct Entry {
        var window: NSWindow
        var session: AnnotateSession
        var keyMonitor: Any?
    }

    private var entries: [Entry] = []

    private override init() {
        super.init()
    }

    // MARK: - 契约 API

    func open(image: NSImage, sourceName: String, layers: EditedCapture? = nil, onDone: ((EditedCapture) -> Void)?) {
        openEditor(image: layers?.base ?? image, sourceName: sourceName, items: layers?.items ?? [],
                   background: layers?.background, onDone: onDone)
    }

    func openProject(url: URL, onDone: ((EditedCapture) -> Void)?) {
        do {
            let project = try ShoterProject.load(from: url)
            let name = url.deletingPathExtension().lastPathComponent
            openEditor(image: project.image, sourceName: name, items: project.items,
                       background: project.background, onDone: onDone)
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "无法打开工程"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
    }

    #if DEBUG
    /// 演示入口：示例图 + 预置矩形/箭头/文本/序号/高亮区域标注。
    /// showColors 展开色彩栏截图；startInCrop 直接进入裁剪四角框截图。
    func openDemo(showColors: Bool = false, startInCrop: Bool = false) {
        let image = makeDemoImage()
        var rect = AnnotationItem(kind: "rect")
        rect.rect = NSRect(x: 90, y: 300, width: 300, height: 150)
        rect.colorHex = "#FF3B30"
        rect.lineWidth = 5

        var arrow = AnnotationItem(kind: "arrow")
        arrow.points = [AnnotatePoint(x: 470, y: 180), AnnotatePoint(x: 640, y: 330)]
        arrow.colorHex = "#5856D6"
        arrow.lineWidth = 6
        arrow.style = "standard"
        arrow.updateBoundsFromPoints()

        var text = AnnotationItem(kind: "text")
        text.text = "重点看这里"
        text.fontSize = 30
        text.style = "label"
        text.colorHex = "#FF9500"
        text.rect = NSRect(x: 600, y: 350, width: 210, height: 48)

        var counter = AnnotationItem(kind: "counter")
        counter.number = 1
        counter.colorHex = "#34C759"
        counter.rect = NSRect(x: 70, y: 440, width: 36, height: 36)

        // 预置两个高亮区域，截图可直接看到多区域外压暗效果。
        var spotlight1 = AnnotationItem(kind: "spotlight")
        spotlight1.rect = NSRect(x: 60, y: 270, width: 380, height: 215)
        var spotlight2 = AnnotationItem(kind: "spotlight")
        spotlight2.rect = NSRect(x: 595, y: 100, width: 215, height: 90)

        openEditor(image: image, sourceName: "示例图片",
                   items: [spotlight1, spotlight2, rect, arrow, text, counter],
                   background: nil, onDone: nil) { session in
            if CommandLine.arguments.contains("--demo-editor-mosaic") {
                session.selectTool(.mosaic)
                session.mosaicMode = "pixelate"
                var mask = AnnotationItem(kind: "mosaic")
                mask.style = "pixelate"
                mask.strength = 9
                mask.rect = NSRect(x: 103, y: 341, width: 326, height: 40)
                session.addItem(mask)
            }
            if CommandLine.arguments.contains("--demo-frame") {
                session.selectTool(.rect)
                session.selectItem(rect)
                session.setStrokeWidth(8)
                session.showColorBar = true
            }
            if showColors {
                session.showColorBar = true
            }
            if startInCrop {
                session.selectTool(.crop)
            }
        }
    }

    private func makeDemoImage() -> NSImage {
        let size = NSSize(width: 900, height: 560)
        return AnnotateImageUtil.makeImage(pointSize: size, scale: 2) { rect in
            if let gradient = NSGradient(colors: [
                AnnotateColor.nsColor(hex: "#E0E7FF"),
                AnnotateColor.nsColor(hex: "#F5F5F7"),
            ]) {
                gradient.draw(in: rect, angle: -60)
            }
            // 模拟一张应用窗口截图
            NSColor.white.setFill()
            NSBezierPath(roundedRect: NSRect(x: 70, y: 80, width: 760, height: 400),
                         xRadius: 14, yRadius: 14).fill()
            AnnotateColor.nsColor(hex: "#5856D6").setFill()
            NSBezierPath(roundedRect: NSRect(x: 70, y: 420, width: 760, height: 60),
                         xRadius: 14, yRadius: 14).fill()
            NSRect(x: 70, y: 420, width: 760, height: 14).fill()
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 26),
                .foregroundColor: NSColor.white,
            ]
            ("Shoter 示例窗口" as NSString).draw(
                at: NSPoint(x: 100, y: 436), withAttributes: titleAttrs)
            let bodyAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 20),
                .foregroundColor: NSColor.darkGray,
            ]
            let lines = [
                "这是一张用于验证标注编辑器的示例图。",
                "已预置矩形、箭头、文本标签与步骤序号。",
                "试试打码、高亮区域、荧光笔与背景美化。",
                "点「完成」结束编辑，或拖出合成图。",
            ]
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: NSPoint(x: 110, y: 350 - CGFloat(index) * 52),
                    withAttributes: bodyAttrs)
            }
            AnnotateColor.nsColor(hex: "#0EA5E9").setFill()
            NSBezierPath(roundedRect: NSRect(x: 620, y: 120, width: 160, height: 48),
                         xRadius: 24, yRadius: 24).fill()
            let buttonAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 19),
                .foregroundColor: NSColor.white,
            ]
            ("开始使用" as NSString).draw(at: NSPoint(x: 655, y: 133),
                                          withAttributes: buttonAttrs)
        }
    }
    #endif

    // MARK: - 窗口创建

    private func openEditor(image: NSImage, sourceName: String,
                            items: [AnnotationItem],
                            background: BackgroundSettings?,
                            onDone: ((EditedCapture) -> Void)?,
                            configure: ((AnnotateSession) -> Void)? = nil) {
        let session = AnnotateSession(image: image, sourceName: sourceName,
                                      items: items, background: background)
        configure?(session)
        session.onDone = onDone
        session.onPin = { [weak self] composite in
            self?.onPin?(composite)
        }

        let screen = NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let windowWidth = min(max(image.size.width + 200, 960), visible.width - 40)
        let windowHeight = min(max(image.size.height + 260, 640), visible.height - 40)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.title = sourceName.isEmpty ? "标注编辑" : "标注编辑 — \(sourceName)"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 820, height: 580)
        window.center()
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let host = NSHostingView(rootView: AnnotateEditorView(session: session))
        host.safeAreaRegions = []
        window.contentView = host
        session.window = window
        session.closeWindow = { [weak window] in
            window?.close()
        }

        let monitor = installKeyMonitor(session: session, window: window)
        entries.append(Entry(window: window, session: session, keyMonitor: monitor))

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // 布局完成后再适应窗口，确保画布尺寸正确。
        DispatchQueue.main.async { [weak session] in
            session?.canvas?.fitToWindow()
            if let canvas = session?.canvas {
                window.makeFirstResponder(canvas)
                #if DEBUG
                if CommandLine.arguments.contains("--demo-editor-input") {
                    session?.selectTool(.text)
                    canvas.beginText(at: NSPoint(x: 105, y: 120))
                    (window.firstResponder as? NSTextView)?.insertText("直接在截图上输入", replacementRange: NSRange(location: NSNotFound, length: 0))
                }
                #endif
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if let index = entries.firstIndex(where: { $0.window === window }) {
            if let monitor = entries[index].keyMonitor {
                NSEvent.removeMonitor(monitor)
            }
            entries.remove(at: index)
        }
    }

    // MARK: - 键盘快捷键（本地监听，仅本编辑窗口为 key window 时生效）

    private func installKeyMonitor(session: AnnotateSession, window: NSWindow) -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak session, weak window] event in
            guard let session, let window, event.window === window else {
                return event
            }
            if session.editingText, !(window.firstResponder is NSTextView) {
                session.canvas?.restoreInputFocus()
            }
            if let input = window.firstResponder as? NSTextView {
                if event.type == .keyDown, event.modifierFlags.contains(.command),
                   !input.hasMarkedText() {
                    switch event.charactersIgnoringModifiers?.lowercased() {
                    case "a": input.selectAll(nil)
                    case "c": input.copy(nil)
                    case "v": input.pasteAsPlainText(nil)
                    case "x": input.cut(nil)
                    case "z":
                        if event.modifierFlags.contains(.shift) { input.undoManager?.redo() }
                        else { input.undoManager?.undo() }
                    case "s": session.saveAs()
                    default: return event
                    }
                    return nil
                }
                return event
            }
            // 空格平移：按下/松开切换画布状态。
            if event.keyCode == 49 {
                session.canvas?.spaceDown = (event.type == .keyDown)
                return nil
            }
            guard event.type == .keyDown else { return event }

            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let chars = (event.charactersIgnoringModifiers ?? "").lowercased()

            if modifiers.contains(.command) {
                switch chars {
                case "z":
                    if modifiers.contains(.shift) {
                        session.redo()
                    } else {
                        session.undo()
                    }
                    return nil
                case "d":
                    session.duplicateSelected()
                    return nil
                case "c":
                    if modifiers.contains(.shift) {
                        session.copyComposite()
                    } else {
                        session.copySelected()
                    }
                    return nil
                case "v":
                    session.pasteItem()
                    return nil
                case "s":
                    if modifiers.contains(.shift) {
                        session.saveAs()
                        return nil
                    }
                    return event
                case "i":
                    session.importOverlayImage()
                    return nil
                default:
                    return event
                }
            }

            if (123...126).contains(event.keyCode), (session.tool == .select || session.tool.drawsFrame),
               let index = session.items.firstIndex(where: { $0.id == session.selectedID }) {
                let step: CGFloat = modifiers.contains(.shift) ? 10 : 1
                if !event.isARepeat { session.pushUndo() }
                session.moveItem(at: index, dx: event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0,
                                 dy: event.keyCode == 125 ? -step : event.keyCode == 126 ? step : 0)
                return nil
            }
            // 删除键
            if event.keyCode == 51 || event.keyCode == 117 {
                session.deleteSelected()
                return nil
            }
            // Enter：裁剪中应用裁剪（与「应用裁剪」按钮一致）
            if event.keyCode == 36 || event.keyCode == 76 {
                if session.tool == .crop {
                    session.applyCrop()
                    return nil
                } else if let item = session.activeText {
                    session.canvas?.beginText(at: item.rect.origin, existing: item)
                    return nil
                }
                return event
            }
            // Esc：取消裁剪或取消选中
            if event.keyCode == 53 {
                if session.tool == .crop {
                    session.cancelCrop()
                } else {
                    session.selectedID = nil
                    session.refreshCanvas()
                }
                return nil
            }
            // 线宽增减
            if chars == "=" || chars == "+" {
                session.adjustLineWidth(by: 1)
                return nil
            }
            if chars == "-" || chars == "_" {
                session.adjustLineWidth(by: -1)
                return nil
            }

            // 单键工具快捷键
            let toolKeys: [String: AnnotateTool] = [
                "v": .select, "r": .rect, "f": .filledRect, "e": .ellipse,
                "l": .line, "a": .arrow, "t": .text, "p": .mosaic,
                "h": .spotlight, "c": .counter, "d": .pen, "m": .highlighter,
                "k": .crop,
            ]
            if let tool = toolKeys[chars] {
                session.selectTool(tool)
                return nil
            }
            if chars == "b" {
                session.showBackgroundPanel.toggle()
                return nil
            }
            return event
        }
    }
}
