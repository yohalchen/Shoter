import AppKit
import Foundation

/// 定时截图 / 录制倒计时：鼠标所在屏幕居中显示大数字，逐秒递减，
/// 归零后隐藏并回调。面板鼠标穿透、不激活应用；
/// Esc 可取消（仅当本应用处于活跃状态时键盘事件才送达，
/// 这是 macOS 对后台应用的限制，不为此索取辅助功能权限）。
enum CountdownHUD {

    private static var panel: CountdownPanel?
    private static var countdownView: CountdownView?
    private static var timer: Timer?
    private static var remaining: Int = 0
    private static var completion: (() -> Void)?
    private static var keyMonitor: Any?

    /// 开始倒计时。seconds <= 0 时立即回调（不显示）。
    /// 若已有倒计时在跑，旧的会被取消且不回调。
    static func run(seconds: Int, completion: @escaping () -> Void) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { run(seconds: seconds, completion: completion) }
            return
        }
        cancelInternal()
        guard seconds > 0 else {
            completion()
            return
        }

        self.completion = completion
        remaining = seconds

        let screen = ScreenCaptureService.shared.screenUnderMouse()
        let panel = CountdownPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.onEscape = { cancel() }

        let view = CountdownView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.autoresizingMask = [.width, .height]
        view.value = remaining
        panel.contentView = view

        self.panel = panel
        self.countdownView = view
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 1
        }

        // 本地键盘监听：应用活跃时 Esc 取消（不请求任何权限）。
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc
                cancel()
                return nil
            }
            return event
        }

        let timer = Timer(timeInterval: 1.0, repeats: true) { _ in tick() }
        // common modes：菜单打开等 tracking 期间也继续倒数。
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 取消当前倒计时（不触发完成回调）。没有在跑时无操作。
    static func cancel() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { cancel() }
            return
        }
        cancelInternal()
    }

    /// 是否正在倒计时。
    static var isRunning: Bool { timer != nil }

    // MARK: - 内部

    private static func tick() {
        remaining -= 1
        if remaining <= 0 {
            let done = completion
            cancelInternal()
            done?()
            return
        }
        countdownView?.value = remaining
        countdownView?.needsDisplay = true
        pulse()
    }

    /// 每秒一次的轻微呼吸动画，帮助感知节奏。
    private static func pulse() {
        guard let panel = panel else { return }
        panel.alphaValue = 0.55
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.45
            panel.animator().alphaValue = 1
        }
    }

    private static func cancelInternal() {
        timer?.invalidate()
        timer = nil
        if let keyMonitor = keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
        countdownView = nil
        completion = nil
        remaining = 0
    }
}

/// 不抢焦点的全屏面板；万一成为 key 时 Esc 也能取消。
private final class CountdownPanel: NSPanel {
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

/// 居中绘制半透明深色圆盘 + 大数字。坐标为 AppKit 左下原点，居中绘制与原点无关。
private final class CountdownView: NSView {
    var value: Int = 0

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let diameter: CGFloat = 180
        let circleRect = NSRect(
            x: bounds.midX - diameter / 2,
            y: bounds.midY - diameter / 2,
            width: diameter,
            height: diameter
        )
        let circle = NSBezierPath(ovalIn: circleRect)
        NSColor.black.withAlphaComponent(0.55).setFill()
        circle.fill()
        NSColor.white.withAlphaComponent(0.35).setStroke()
        circle.lineWidth = 1
        circle.stroke()

        let text = "\(value)" as NSString
        let font = NSFont.systemFont(ofSize: 96, weight: .bold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let textSize = text.size(withAttributes: attributes)
        let textRect = NSRect(
            x: bounds.midX - textSize.width / 2,
            y: bounds.midY - textSize.height / 2,
            width: textSize.width,
            height: textSize.height
        )
        text.draw(in: textRect, withAttributes: attributes)
    }
}
