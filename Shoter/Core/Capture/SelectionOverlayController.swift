import AppKit
import Foundation

enum SelectionMode {
    case area
    case window
}

enum SelectionResult {
    case area(rect: NSRect, screen: NSScreen)
    case window(WindowInfo)
    case cancelled
}

/// 全屏选区遮罩：区域拖拽（压暗 + 尺寸标签 + Esc 取消 + 十字准星）
/// 与窗口悬停高亮点击截取（基础版）共用同一块遮罩。
final class SelectionOverlayController {
    private var panel: SelectionPanel?
    private var completion: ((SelectionResult) -> Void)?

    func begin(mode: SelectionMode, windows: [WindowInfo] = [], completion: @escaping (SelectionResult) -> Void) {
        cancelSilently()
        self.completion = completion

        let screen = ScreenCaptureService.shared.screenUnderMouse()
        let panel = SelectionPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = false

        let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.mode = mode
        view.screen = screen
        view.windows = windows
        view.onFinish = { [weak self] result in
            self?.finish(result)
        }
        panel.contentView = view
        self.panel = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        NSCursor.crosshair.set()
    }

    private func finish(_ result: SelectionResult) {
        panel?.orderOut(nil)
        panel = nil
        NSCursor.arrow.set()
        let completion = self.completion
        self.completion = nil
        // 先隐藏遮罩并短暂延迟，再真正截屏，避免把遮罩截进去。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            completion?(result)
        }
    }

    private func cancelSilently() {
        panel?.orderOut(nil)
        panel = nil
        completion = nil
    }
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class SelectionView: NSView {
    var mode: SelectionMode = .area
    var screen: NSScreen?
    var windows: [WindowInfo] = []
    var onFinish: ((SelectionResult) -> Void)?

    private var dragStart: NSPoint?
    private var currentRect: NSRect?
    private var hoveredWindow: WindowInfo?
    private var trackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    // MARK: - 键盘

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onFinish?(.cancelled)
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: - 鼠标

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
        guard mode == .window else { return }
        let point = convert(event.locationInWindow, from: nil)
        let global = globalPoint(point)
        // windows 按从前到后排列，取第一个命中的即最上层窗口。
        let hit = windows.first { NSMouseInRect(global, $0.frame, false) }
        if hit?.windowID != hoveredWindow?.windowID {
            hoveredWindow = hit
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch mode {
        case .area:
            dragStart = point
            currentRect = NSRect(origin: point, size: .zero)
            needsDisplay = true
        case .window:
            if let hoveredWindow {
                onFinish?(.window(hoveredWindow))
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .area, let dragStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        currentRect = NSRect(
            x: min(dragStart.x, point.x),
            y: min(dragStart.y, point.y),
            width: abs(point.x - dragStart.x),
            height: abs(point.y - dragStart.y)
        )
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard mode == .area else { return }
        defer {
            dragStart = nil
            currentRect = nil
        }
        guard let rect = currentRect, rect.width >= 4, rect.height >= 4, let screen else {
            onFinish?(.cancelled)
            return
        }
        let globalRect = rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        onFinish?(.area(rect: globalRect, screen: screen))
    }

    private func globalPoint(_ point: NSPoint) -> NSPoint {
        guard let screen else { return point }
        return NSPoint(x: point.x + screen.frame.minX, y: point.y + screen.frame.minY)
    }

    private func localRect(_ globalRect: NSRect) -> NSRect {
        guard let screen else { return globalRect }
        return globalRect.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let highlight: NSRect?
        switch mode {
        case .area:
            highlight = currentRect
        case .window:
            highlight = hoveredWindow.map { localRect($0.frame) }
        }

        // 压暗全屏，选区/高亮窗口挖空（even-odd 填充）。
        let dimPath = NSBezierPath(rect: bounds)
        if let highlight, highlight.width > 0, highlight.height > 0 {
            dimPath.appendRect(highlight)
        }
        dimPath.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.35).setFill()
        dimPath.fill()

        guard let highlight, highlight.width > 0, highlight.height > 0 else {
            drawHint()
            return
        }

        let accent = NSColor(calibratedRed: 0x58 / 255.0, green: 0x56 / 255.0, blue: 0xD6 / 255.0, alpha: 1)
        accent.setStroke()
        let border = NSBezierPath(rect: highlight.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1.5
        border.stroke()

        // 尺寸 / 窗口名标签
        let labelText: String
        if mode == .window, let hoveredWindow {
            labelText = hoveredWindow.title.isEmpty ? hoveredWindow.appName : "\(hoveredWindow.appName) — \(hoveredWindow.title)"
        } else {
            labelText = "\(Int(highlight.width)) × \(Int(highlight.height))"
        }
        drawLabel(labelText, near: highlight)
    }

    private func drawHint() {
        let text = mode == .area ? "拖拽选择区域，Esc 取消" : "移动鼠标高亮窗口，点击截取，Esc 取消"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let origin = NSPoint(x: (bounds.width - size.width) / 2, y: bounds.height - 64)
        let pill = NSRect(x: origin.x - 14, y: origin.y - 7, width: size.width + 28, height: size.height + 14)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }

    private func drawLabel(_ text: String, near rect: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        var origin = NSPoint(x: rect.minX, y: rect.maxY + 8)
        if origin.y + size.height > bounds.height - 4 {
            origin.y = rect.maxY - size.height - 8
        }
        origin.x = min(max(origin.x, 4), bounds.width - size.width - 4)
        let pill = NSRect(x: origin.x - 8, y: origin.y - 4, width: size.width + 16, height: size.height + 8)
        NSColor.black.withAlphaComponent(0.65).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }
}
