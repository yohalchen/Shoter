import AppKit
import Foundation

/// 桌面贴图：无边框置顶浮窗，可拖拽、滚轮调不透明度、⌘+滚轮/双指缩放、
/// 方向键 1px 微调（Shift 10px）、右键菜单复制/标注/保存/关闭/锁定穿透。
/// 左上角常显圆形「取消钉住」按钮（pin.fill，2026-12-22 用户反馈找不到关闭入口后加）：
/// 半透明底、悬停变实，点击关闭该贴图；按钮是子视图，点击不触发拖图。
/// 锁定穿透时整窗 ignoresMouseEvents，按钮点不到属预期，靠菜单栏解锁（见下）。
///
/// Lock Mode：锁定后窗口 ignoresMouseEvents，鼠标直接穿透到下层应用，
/// 因此锁定的贴图无法再用鼠标右键解锁。解锁途径：
/// 1. 菜单栏「解锁贴图」——协调者把菜单项接到 unlockAll()；
/// 2. 再次调用 pin(image:) 贴新图时，会先自动解锁已锁定的贴图；
/// 3. 程序内调用 unlockAll() / closeAll()。
/// 锁定时会用 HUD 把这条途径提示给用户，避免贴图"消失不掉"。
final class PinWindowController {
    static let shared = PinWindowController()

    /// 右键菜单「标注」的回调，协调者接 AnnotateWindowController。
    var onAnnotate: ((NSImage) -> Void)?

    private final class PinEntry {
        var panel: PinPanel
        var view: PinContentView
        var locked: Bool = false
        init(panel: PinPanel, view: PinContentView) {
            self.panel = panel
            self.view = view
        }
    }

    private var entries: [PinEntry] = []

    private let minWidth: CGFloat = 80
    private let cornerRadius: CGFloat = 10

    private init() {}

    /// 当前贴图数量（含已锁定的）。
    var pinCount: Int { entries.count }

    /// 是否有贴图处于穿透锁定状态（供菜单项显隐/文案）。
    var hasLockedPins: Bool { entries.contains { $0.locked } }

    // MARK: - 贴图

    func pin(image: NSImage) {
        // 再次贴图先解锁旧贴图，保证锁定状态永远有出口（见类注释）。
        if hasLockedPins {
            unlockAll()
        }

        let screen = ScreenCaptureService.shared.screenUnderMouse()
        let visible = screen.visibleFrame
        let size = fittedSize(for: image, in: visible)

        // 多张贴图时逐张错开，避免完全重叠。
        let cascade = CGFloat(entries.count % 8) * 28
        var origin = NSPoint(
            x: visible.midX - size.width / 2 + cascade,
            y: visible.midY - size.height / 2 - cascade
        )
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)

        let panel = PinPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = SettingsStore.shared.pinShadow
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false

        let view = PinContentView(frame: NSRect(origin: .zero, size: size), image: image)
        view.autoresizingMask = [.width, .height]
        view.cornerRadius = SettingsStore.shared.pinCornerRadius ? cornerRadius : 0
        view.showsBorder = SettingsStore.shared.pinBorder
        panel.contentView = view

        let entry = PinEntry(panel: panel, view: view)
        wire(entry: entry)
        entries.append(entry)

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 1
        }
    }

    /// 解锁全部穿透锁定的贴图（菜单栏「解锁贴图」接这里）。
    func unlockAll() {
        var unlockedAny = false
        for entry in entries where entry.locked {
            entry.locked = false
            entry.panel.ignoresMouseEvents = false
            entry.view.isLocked = false
            unlockedAny = true
        }
        if unlockedAny {
            HUDPresenter.show("贴图已解锁")
        }
    }

    /// 关闭全部贴图（含锁定状态的）。
    func closeAll() {
        for entry in entries {
            entry.panel.orderOut(nil)
        }
        entries.removeAll()
    }

    // MARK: - 尺寸

    /// 图片点尺寸若超过屏幕可用区 80% 则等比缩小；小图保持原尺寸。
    private func fittedSize(for image: NSImage, in visible: NSRect) -> NSSize {
        var size = image.size
        if size.width < 1 || size.height < 1 {
            size = NSSize(width: 320, height: 240)
        }
        let maxWidth = visible.width * 0.8
        let maxHeight = visible.height * 0.8
        let scale = min(1, maxWidth / size.width, maxHeight / size.height)
        return NSSize(
            width: max(minWidth, (size.width * scale).rounded()),
            height: max(40, (size.height * scale).rounded())
        )
    }

    /// 以窗口中心为锚点缩放，夹在最小宽度与屏幕可用区之间。
    private func resize(entry: PinEntry, factor: CGFloat) {
        guard factor > 0, factor != 1 else { return }
        let frame = entry.panel.frame
        let screen = entry.panel.screen ?? ScreenCaptureService.shared.screenUnderMouse()
        let visible = screen.visibleFrame
        let aspect = frame.height / max(frame.width, 1)
        var newWidth = frame.width * factor
        newWidth = min(max(newWidth, minWidth), visible.width * 0.95)
        var newHeight = newWidth * aspect
        if newHeight > visible.height * 0.95 {
            newHeight = visible.height * 0.95
            newWidth = newHeight / max(aspect, 0.01)
        }
        let newFrame = NSRect(
            x: frame.midX - newWidth / 2,
            y: frame.midY - newHeight / 2,
            width: newWidth,
            height: newHeight
        )
        entry.panel.setFrame(newFrame, display: true)
        entry.view.needsDisplay = true
    }

    // MARK: - 动作接线

    private func wire(entry: PinEntry) {
        let view = entry.view

        view.onClose = { [weak self, weak entry] in
            guard let self = self, let entry = entry else { return }
            self.close(entry: entry)
        }
        view.onCopy = { [weak entry] in
            guard let entry = entry else { return }
            ImageExporter.copyToPasteboard(entry.view.image)
            HUDPresenter.show("已复制贴图")
        }
        view.onAnnotate = { [weak self, weak entry] in
            guard let self = self, let entry = entry else { return }
            if let onAnnotate = self.onAnnotate {
                onAnnotate(entry.view.image)
            } else {
                HUDPresenter.show("标注功能尚未接入")
            }
        }
        view.onSave = { [weak entry] in
            guard let entry = entry else { return }
            PinWindowController.saveWithPanel(image: entry.view.image)
        }
        view.onToggleLock = { [weak self, weak entry] in
            guard let self = self, let entry = entry else { return }
            self.setLocked(!entry.locked, entry: entry)
        }
        view.onOpacityChange = { [weak entry] delta in
            guard let entry = entry else { return }
            let next = min(1.0, max(0.1, entry.panel.alphaValue + delta))
            entry.panel.alphaValue = next
        }
        view.onSetOpacity = { [weak entry] value in
            entry?.panel.alphaValue = min(1.0, max(0.1, value))
        }
        view.onScale = { [weak self, weak entry] factor in
            guard let self = self, let entry = entry else { return }
            self.resize(entry: entry, factor: factor)
        }
        view.onResetSize = { [weak self, weak entry] in
            guard let self = self, let entry = entry else { return }
            let screen = entry.panel.screen ?? ScreenCaptureService.shared.screenUnderMouse()
            let size = self.fittedSize(for: entry.view.image, in: screen.visibleFrame)
            let frame = entry.panel.frame
            entry.panel.setFrame(
                NSRect(x: frame.midX - size.width / 2,
                       y: frame.midY - size.height / 2,
                       width: size.width,
                       height: size.height),
                display: true
            )
            entry.view.needsDisplay = true
        }
        view.isLockedProvider = { [weak entry] in entry?.locked ?? false }
    }

    private func setLocked(_ locked: Bool, entry: PinEntry) {
        entry.locked = locked
        entry.panel.ignoresMouseEvents = locked
        entry.view.isLocked = locked
        if locked {
            HUDPresenter.show("贴图已锁定穿透 · 菜单栏「解锁贴图」或再次贴图可解锁")
        } else {
            HUDPresenter.show("贴图已解锁")
        }
    }

    private func close(entry: PinEntry) {
        entry.panel.orderOut(nil)
        entries.removeAll { $0 === entry }
    }

    private static func saveWithPanel(image: NSImage) {
        let savePanel = NSSavePanel()
        savePanel.title = "保存贴图"
        savePanel.nameFieldStringValue = ImageExporter.timestampedFileName()
        savePanel.directoryURL = SettingsStore.shared.saveDirectory
        savePanel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard savePanel.runModal() == .OK, let url = savePanel.url else { return }
        guard let data = ImageExporter.pngData(from: image) else {
            HUDPresenter.show("保存失败：无法编码图片")
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            HUDPresenter.show("已保存到 \(url.lastPathComponent)")
        } catch {
            HUDPresenter.show("保存失败：\(error.localizedDescription)")
        }
    }
}

/// 可成为 key（接收方向键）但不激活应用的贴图面板。
private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 贴图内容视图：绘制图片 + 圆角/边框，处理拖拽、滚轮、缩放、方向键、右键菜单。
private final class PinContentView: NSView {
    let image: NSImage
    var cornerRadius: CGFloat = 10
    var showsBorder: Bool = false
    var isLocked: Bool = false

    var onClose: (() -> Void)?
    var onCopy: (() -> Void)?
    var onAnnotate: (() -> Void)?
    var onSave: (() -> Void)?
    var onToggleLock: (() -> Void)?
    var onOpacityChange: ((CGFloat) -> Void)?
    var onSetOpacity: ((CGFloat) -> Void)?
    var onScale: ((CGFloat) -> Void)?
    var onResetSize: (() -> Void)?
    var isLockedProvider: (() -> Bool)?

    private var dragStartMouse: NSPoint = .zero
    private var dragStartOrigin: NSPoint = .zero
    private var isDragging = false

    /// 左上角常显「取消钉住」按钮（子视图，点击不冒泡到拖图逻辑）。
    private let unpinButton = NSButton()
    private var unpinTrackingArea: NSTrackingArea?

    init(frame: NSRect, image: NSImage) {
        self.image = image
        super.init(frame: frame)
        wantsLayer = true
        setUpUnpinButton()
    }

    private func setUpUnpinButton() {
        let size: CGFloat = 26
        let margin: CGFloat = 8
        // 视图非 flipped：左上角 y = height - size - margin。
        unpinButton.frame = NSRect(x: margin,
                                   y: bounds.height - size - margin,
                                   width: size, height: size)
        // 锚定左上角：右/下边距可伸缩。
        unpinButton.autoresizingMask = [.maxXMargin, .minYMargin]
        unpinButton.isBordered = false
        unpinButton.bezelStyle = .circular
        unpinButton.imagePosition = .imageOnly
        unpinButton.image = NSImage(systemSymbolName: "pin.fill",
                                    accessibilityDescription: "取消钉住")
        unpinButton.contentTintColor = .white
        unpinButton.toolTip = "取消钉住"
        unpinButton.wantsLayer = true
        unpinButton.layer?.cornerRadius = size / 2
        unpinButton.layer?.borderWidth = 0.5
        unpinButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.45).cgColor
        setUnpinButtonHighlighted(false)
        unpinButton.target = self
        unpinButton.action = #selector(unpinButtonClicked)
        addSubview(unpinButton)
    }

    /// 常显但低调：平时半透明底，悬停变实。
    private func setUnpinButtonHighlighted(_ highlighted: Bool) {
        unpinButton.layer?.backgroundColor = NSColor.black
            .withAlphaComponent(highlighted ? 0.72 : 0.38).cgColor
        unpinButton.alphaValue = highlighted ? 1 : 0.85
    }

    @objc private func unpinButtonClicked() {
        onClose?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let unpinTrackingArea {
            removeTrackingArea(unpinTrackingArea)
        }
        let area = NSTrackingArea(
            rect: unpinButton.frame,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        unpinTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        setUnpinButtonHighlighted(true)
    }

    override func mouseExited(with event: NSEvent) {
        setUnpinButtonHighlighted(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let clipPath = NSBezierPath(roundedRect: bounds,
                                    xRadius: cornerRadius,
                                    yRadius: cornerRadius)
        NSGraphicsContext.saveGraphicsState()
        clipPath.addClip()
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: bounds,
                   from: NSRect(origin: .zero, size: image.size),
                   operation: .copy,
                   fraction: 1)
        NSGraphicsContext.restoreGraphicsState()

        if showsBorder {
            let borderPath = NSBezierPath(
                roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                xRadius: cornerRadius,
                yRadius: cornerRadius
            )
            borderPath.lineWidth = 1
            NSColor.separatorColor.setStroke()
            borderPath.stroke()
        }
    }

    // MARK: 拖拽移动

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        dragStartMouse = NSEvent.mouseLocation
        dragStartOrigin = window?.frame.origin ?? .zero
        isDragging = true
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, let window = window else { return }
        let current = NSEvent.mouseLocation
        let origin = NSPoint(
            x: dragStartOrigin.x + (current.x - dragStartMouse.x),
            y: dragStartOrigin.y + (current.y - dragStartMouse.y)
        )
        window.setFrameOrigin(origin)
    }

    override func mouseUp(with event: NSEvent) {
        isDragging = false
        NSCursor.openHand.set()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
        addCursorRect(unpinButton.frame, cursor: .pointingHand)
    }

    // MARK: 滚轮：调不透明度 / ⌘+滚轮缩放

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        // 触控板精确滚动的 delta 小得多，系数相应放大。
        let unit: CGFloat = event.hasPreciseScrollingDeltas ? 0.004 : 0.05
        if event.modifierFlags.contains(.command) {
            onScale?(1 + delta * unit * 2)
        } else {
            onOpacityChange?(delta * unit)
        }
    }

    /// 双指捏合缩放。
    override func magnify(with event: NSEvent) {
        onScale?(1 + event.magnification)
    }

    // MARK: 方向键微调 / Esc 关闭

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        guard let window = window else {
            super.keyDown(with: event)
            return
        }
        var origin = window.frame.origin
        switch event.keyCode {
        case 123: origin.x -= step // ←
        case 124: origin.x += step // →
        case 125: origin.y -= step // ↓（Cocoa 坐标 y 向上）
        case 126: origin.y += step // ↑
        case 53: // Esc
            onClose?()
            return
        default:
            // ⌘C 复制、⌘S 保存，与右键菜单一致。
            if event.modifierFlags.contains(.command),
               let chars = event.charactersIgnoringModifiers?.lowercased() {
                if chars == "c" { onCopy?(); return }
                if chars == "s" { onSave?(); return }
            }
            super.keyDown(with: event)
            return
        }
        window.setFrameOrigin(origin)
    }

    // MARK: 右键菜单

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(makeItem(title: "复制", action: #selector(menuCopy), key: "c"))
        menu.addItem(makeItem(title: "标注…", action: #selector(menuAnnotate), key: ""))
        menu.addItem(makeItem(title: "保存…", action: #selector(menuSave), key: "s"))
        menu.addItem(.separator())

        let opacityItem = NSMenuItem(title: "不透明度", action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu()
        for percent in [100, 75, 50, 25] {
            let item = NSMenuItem(title: "\(percent)%",
                                  action: #selector(menuOpacity(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.tag = percent
            opacityMenu.addItem(item)
        }
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)

        menu.addItem(makeItem(title: "恢复原始大小", action: #selector(menuResetSize), key: ""))
        menu.addItem(.separator())

        let locked = isLockedProvider?() ?? isLocked
        menu.addItem(makeItem(title: locked ? "解锁穿透" : "锁定穿透（鼠标穿透）",
                              action: #selector(menuToggleLock),
                              key: ""))
        menu.addItem(makeItem(title: "取消钉住（关闭贴图）", action: #selector(menuClose), key: ""))
        return menu
    }

    private func makeItem(title: String, action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if !key.isEmpty {
            item.keyEquivalentModifierMask = .command
        }
        return item
    }

    @objc private func menuCopy() { onCopy?() }
    @objc private func menuAnnotate() { onAnnotate?() }
    @objc private func menuSave() { onSave?() }
    @objc private func menuResetSize() { onResetSize?() }
    @objc private func menuToggleLock() { onToggleLock?() }
    @objc private func menuClose() { onClose?() }
    @objc private func menuOpacity(_ sender: NSMenuItem) {
        onSetOpacity?(CGFloat(sender.tag) / 100)
    }
}
