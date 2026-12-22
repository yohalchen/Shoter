import AppKit
import Foundation

/// 屏幕上方居中的毛玻璃胶囊提示（类似系统音量 HUD 的轻量版）。
/// 不抢焦点、不接收鼠标，显示 2 秒后淡出；重复调用会刷新文案并重新计时。
enum HUDPresenter {

    private static var panel: HUDPanel?
    private static var label: NSTextField?
    private static var hideWorkItem: DispatchWorkItem?

    private static let height: CGFloat = 36
    private static let horizontalPadding: CGFloat = 36
    private static let topMargin: CGFloat = 14
    private static let displayDuration: TimeInterval = 2.0

    /// 显示一条提示。可从任意线程调用，内部切回主线程。
    static func show(_ message: String) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { show(message) }
            return
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        guard let label = label else { return }

        label.stringValue = message

        // 按文案宽度定胶囊宽度，并夹在屏幕可用宽度内。
        let screen = ScreenCaptureService.shared.screenUnderMouse()
        let visible = screen.visibleFrame
        let font = label.font ?? NSFont.systemFont(ofSize: 13, weight: .medium)
        let textWidth = (message as NSString).size(withAttributes: [.font: font]).width
        let maxWidth = max(160, visible.width - 80)
        let width = min(maxWidth, max(120, ceil(textWidth) + horizontalPadding))
        let frame = NSRect(
            x: visible.midX - width / 2,
            y: visible.maxY - topMargin - height,
            width: width,
            height: height
        )
        panel.setFrame(frame, display: true)
        layoutLabel(in: panel)
        panel.contentView?.layer?.cornerRadius = height / 2

        hideWorkItem?.cancel()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }

        let workItem = DispatchWorkItem { hide() }
        hideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + displayDuration, execute: workItem)
    }

    /// 立即隐藏（淡出）。一般不需要手动调用，show 会自动计时隐藏。
    static func hide() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { hide() }
            return
        }
        hideWorkItem?.cancel()
        hideWorkItem = nil
        guard let panel = panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: {
            // 淡出期间若又 show 了新提示，alpha 已被拉回 1，不要误关。
            if panel.alphaValue < 0.05 {
                panel.orderOut(nil)
            }
        })
    }

    // MARK: - 面板构建

    private static func makePanel() -> HUDPanel {
        let panel = HUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let effectView = NSVisualEffectView()
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = height / 2
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 0.5
        effectView.layer?.borderColor = NSColor.separatorColor.cgColor
        panel.contentView = effectView

        let textField = NSTextField(labelWithString: "")
        textField.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        textField.textColor = .labelColor
        textField.alignment = .center
        textField.lineBreakMode = .byTruncatingTail
        textField.maximumNumberOfLines = 1
        effectView.addSubview(textField)
        label = textField

        return panel
    }

    private static func layoutLabel(in panel: NSPanel) {
        guard let label = label, let content = panel.contentView else { return }
        let bounds = content.bounds
        let labelHeight: CGFloat = 20
        label.frame = NSRect(
            x: 14,
            y: (bounds.height - labelHeight) / 2,
            width: max(0, bounds.width - 28),
            height: labelHeight
        )
    }
}

/// 永不成为 key/main 的面板，保证 HUD 不抢当前应用焦点。
private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
