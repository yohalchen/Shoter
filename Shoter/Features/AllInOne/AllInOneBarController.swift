import AppKit
import Foundation

/// All-In-One 选区浮条：框选完成后在选区下方（空间不足时上方）出现，
/// 提供 截图 / OCR / 滚动长截图 / 录屏 / 取消 五个真实动作。
/// 点选后自动关闭再回调；Esc 或点击浮条外区域等同取消。
/// onPick 取值："capture" / "ocr" / "scrolling" / "record" / "cancel"。
final class AllInOneBarController {

    private var panel: AllInOnePanel?
    private var borderPanel: NSPanel?
    private var onPick: ((String) -> Void)?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var finished = true

    private struct Item {
        var title: String
        var symbol: String
        var value: String
        var width: CGFloat
    }

    private let items: [Item] = [
        Item(title: "截图", symbol: "camera.viewfinder", value: "capture", width: 84),
        Item(title: "OCR", symbol: "text.viewfinder", value: "ocr", width: 84),
        Item(title: "滚动长截图", symbol: "arrow.up.arrow.down", value: "scrolling", width: 128),
        Item(title: "录屏", symbol: "record.circle", value: "record", width: 84),
        Item(title: "取消", symbol: "xmark", value: "cancel", width: 84)
    ]

    private let barHeight: CGFloat = 52
    private let itemSpacing: CGFloat = 8
    private let barPadding: CGFloat = 10
    private let gapFromRect: CGFloat = 10

    deinit {
        removeMonitors()
    }

    /// 在选区附近显示浮条。rect 为全局 Cocoa 坐标。
    /// 若浮条已在显示，旧的会被静默关闭（不回调），以新选区为准。
    func show(near rect: NSRect, screen: NSScreen, onPick: @escaping (String) -> Void) {
        closeSilently()
        self.onPick = onPick
        finished = false

        let barWidth = items.reduce(0) { $0 + $1.width }
            + itemSpacing * CGFloat(items.count - 1)
            + barPadding * 2
        let visible = screen.visibleFrame

        // 优先放在选区下方居中；下方放不下则放上方；最后夹进可见区域。
        var originX = rect.midX - barWidth / 2
        var originY = rect.minY - gapFromRect - barHeight
        if originY < visible.minY + 4 {
            originY = rect.maxY + gapFromRect
        }
        originX = min(max(originX, visible.minX + 4), visible.maxX - barWidth - 4)
        originY = min(max(originY, visible.minY + 4), visible.maxY - barHeight - 4)
        let barFrame = NSRect(x: originX, y: originY, width: barWidth, height: barHeight)

        showBorder(around: rect)
        showBar(frame: barFrame)
        installMonitors()
    }

    /// 主动关闭浮条（不回调）。协调者在流程被外部打断时调用。
    func dismiss() {
        closeSilently()
    }

    // MARK: - 浮条构建

    private func showBar(frame: NSRect) {
        let panel = AllInOnePanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.onEscape = { [weak self] in self?.pick("cancel") }

        let effectView = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 14
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 0.5
        effectView.layer?.borderColor = NSColor.separatorColor.cgColor
        panel.contentView = effectView

        var x = barPadding
        for (index, item) in items.enumerated() {
            // 取消按钮前加一条竖分隔线，与动作组区分。
            if item.value == "cancel" {
                let separator = NSBox(frame: NSRect(x: x - itemSpacing / 2, y: 12,
                                                    width: 1, height: barHeight - 24))
                separator.boxType = .separator
                effectView.addSubview(separator)
            }
            let button = NSButton(frame: NSRect(
                x: x,
                y: (barHeight - 36) / 2,
                width: item.width,
                height: 36
            ))
            button.title = item.title
            button.image = NSImage(systemSymbolName: item.symbol,
                                   accessibilityDescription: item.title)
            button.imagePosition = .imageLeading
            button.bezelStyle = .rounded
            button.font = NSFont.systemFont(ofSize: 13, weight: .medium)
            button.tag = index
            button.target = self
            button.action = #selector(buttonClicked(_:))
            if item.value == "capture" {
                button.keyEquivalent = "\r"
            }
            effectView.addSubview(button)
            x += item.width + itemSpacing
        }

        self.panel = panel
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }
    }

    /// 选区边框提示（鼠标穿透），让用户确认浮条对应的区域。
    /// 本应用窗口在截图时会被 ScreenCaptureService 排除，不会拍进图里。
    private func showBorder(around rect: NSRect) {
        let inset: CGFloat = 2
        let frame = rect.insetBy(dx: -inset, dy: -inset)
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let borderView = AllInOneBorderView(frame: NSRect(origin: .zero, size: frame.size))
        borderView.autoresizingMask = [.width, .height]
        panel.contentView = borderView
        borderPanel = panel
        panel.orderFrontRegardless()
    }

    // MARK: - 事件

    @objc private func buttonClicked(_ sender: NSButton) {
        guard items.indices.contains(sender.tag) else { return }
        pick(items[sender.tag].value)
    }

    private func pick(_ value: String) {
        guard !finished else { return }
        finished = true
        let callback = onPick
        closeSilently()
        callback?(value)
    }

    private func installMonitors() {
        // Esc：本地监听（应用活跃时）。面板 keyDown 是第二道。
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard let self = self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    self.pick("cancel")
                    return nil
                }
                return event
            }
            // 点击本应用其它窗口（非浮条本身）视为取消。
            if let panel = self.panel, event.window !== panel {
                self.pick("cancel")
            }
            return event
        }
        // 点击其它应用区域：全局鼠标监听不需要辅助功能权限（键盘全局监听才需要）。
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self = self, let panel = self.panel else { return }
            if !panel.frame.contains(NSEvent.mouseLocation) {
                self.pick("cancel")
            }
        }
    }

    private func removeMonitors() {
        if let localMonitor = localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor = globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
    }

    private func closeSilently() {
        removeMonitors()
        panel?.orderOut(nil)
        panel = nil
        borderPanel?.orderOut(nil)
        borderPanel = nil
        onPick = nil
        finished = true
    }
}

/// 可成为 key（接收 Esc / 回车）但不激活应用的浮条面板。
private final class AllInOnePanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
        } else {
            super.keyDown(with: event)
        }
    }
}

/// 选区边框：靛蓝描边 + 四角加粗标记。
private final class AllInOneBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(rect: rect)
        path.lineWidth = 2
        NSColor.systemIndigo.setStroke()
        path.stroke()

        let corner: CGFloat = 14
        NSColor.systemIndigo.setStroke()
        let corners: [(NSPoint, NSPoint, NSPoint)] = [
            (NSPoint(x: rect.minX, y: rect.minY + corner), NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: rect.minX + corner, y: rect.minY)),
            (NSPoint(x: rect.maxX - corner, y: rect.minY), NSPoint(x: rect.maxX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.minY + corner)),
            (NSPoint(x: rect.maxX, y: rect.maxY - corner), NSPoint(x: rect.maxX, y: rect.maxY), NSPoint(x: rect.maxX - corner, y: rect.maxY)),
            (NSPoint(x: rect.minX + corner, y: rect.maxY), NSPoint(x: rect.minX, y: rect.maxY), NSPoint(x: rect.minX, y: rect.maxY - corner))
        ]
        for (a, b, c) in corners {
            let cornerPath = NSBezierPath()
            cornerPath.lineWidth = 3
            cornerPath.move(to: a)
            cornerPath.line(to: b)
            cornerPath.line(to: c)
            cornerPath.stroke()
        }
    }
}
