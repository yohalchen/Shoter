import AppKit
import AVFoundation
import Foundation

// MARK: - 录制覆盖层总览
//
// 三个覆盖层（点击高亮 / 按键 HUD / 摄像头画中画）的共同约定：
// - 全部只在录制期间存在，由 ScreenRecorder 按 RecordingOptions 启停，
//   录制结束全部关闭。
// - 覆盖层窗口的 sharingType 保持 .readOnly（系统默认），这样它们会被
//   ScreenCaptureKit 录进画面——这正是目的。切勿改成 .none。
// - 不触发任何权限弹窗：全局按键监听需要辅助功能授权，未授权时系统
//   只是不投递 keyDown 事件（自然无 HUD）；摄像头只在
//   PermissionsManager.cameraGranted 为 true 时才创建采集会话。
// - 所有 start/stop 必须在主线程调用（ScreenRecorder 负责切到主线程）。
//   这里不标 @MainActor，是为了让协调者的集成代码从菜单动作等
//   非隔离上下文调用契约 API 时不需要额外包装；内部事件回调一律
//   先切回主线程再碰 UI。

/// 覆盖层窗口的统一配置：无边框、透明、置顶、跨空间、可被录制。
private func makeOverlayWindow(frame: NSRect, ignoresMouse: Bool) -> NSWindow {
    let window = NSWindow(
        contentRect: frame,
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = ignoresMouse
    // overlay 层级在普通浮窗之上、屏保之下，录制时能盖住被录应用。
    window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    window.sharingType = .readOnly
    window.isReleasedWhenClosed = false
    return window
}

private func screenUnderMouse() -> NSScreen {
    let location = NSEvent.mouseLocation
    return NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) }
        ?? NSScreen.main
        ?? NSScreen.screens[0]
}

// MARK: - 点击高亮

/// 鼠标点击处扩散的波纹圆环。左键靛蓝、右键橙色，便于区分。
/// 全局鼠标监听在未授予辅助功能时也可能收不到事件，此时只是没有波纹，
/// 不弹窗索取权限。
final class ClickHighlightOverlay {
    private var monitor: Any?
    private var ripples: [Ripple] = []

    /// 当前还活着的波纹窗口 ID（通常为空，波纹是瞬时的）。
    var windowIDs: [CGWindowID] {
        ripples.compactMap { ripple in
            let number = ripple.window.windowNumber
            return number > 0 ? CGWindowID(number) : nil
        }
    }

    func start() {
        stop()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let isRightClick = event.type == .rightMouseDown
            // 全局监听事件的 locationInWindow 不可靠，点击位置以回调时刻的
            // 鼠标全局坐标为准（误差可忽略）。
            let location = NSEvent.mouseLocation
            DispatchQueue.main.async {
                self?.showRipple(at: location, isRightClick: isRightClick)
            }
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        for ripple in ripples {
            ripple.timer?.invalidate()
            ripple.window.orderOut(nil)
            ripple.window.close()
        }
        ripples.removeAll()
    }

    private func showRipple(at location: NSPoint, isRightClick: Bool) {
        let size: CGFloat = 96
        let frame = NSRect(
            x: location.x - size / 2,
            y: location.y - size / 2,
            width: size,
            height: size
        )
        let window = makeOverlayWindow(frame: frame, ignoresMouse: true)
        let view = RippleView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        view.ringColor = isRightClick
            ? NSColor.systemOrange
            : NSColor(calibratedRed: 0x58 / 255.0, green: 0x56 / 255.0, blue: 0xD6 / 255.0, alpha: 1)
        window.contentView = view
        window.orderFrontRegardless()

        let ripple = Ripple(window: window, view: view)
        ripples.append(ripple)

        // 0.45 秒内圆环从中心扩散并淡出，结束后关窗并从列表移除。
        let duration: TimeInterval = 0.45
        let startDate = Date()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self, weak ripple] timer in
            guard let self, let ripple else {
                timer.invalidate()
                return
            }
            let progress = min(1, Date().timeIntervalSince(startDate) / duration)
            ripple.view.progress = CGFloat(progress)
            ripple.view.needsDisplay = true
            if progress >= 1 {
                timer.invalidate()
                ripple.window.orderOut(nil)
                ripple.window.close()
                self.ripples.removeAll { $0 === ripple }
            }
        }
        ripple.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private final class Ripple {
        let window: NSWindow
        let view: RippleView
        var timer: Timer?
        init(window: NSWindow, view: RippleView) {
            self.window = window
            self.view = view
        }
    }
}

/// 波纹绘制：外扩圆环 + 中心实心点，透明度随 progress 衰减。
private final class RippleView: NSView {
    var progress: CGFloat = 0
    var ringColor: NSColor = .systemBlue

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let maxRadius = min(bounds.width, bounds.height) / 2 - 4
        let radius = 8 + (maxRadius - 8) * progress
        let alpha = (1 - progress) * 0.9

        let ring = NSBezierPath(
            ovalIn: NSRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            )
        )
        ring.lineWidth = 3
        ringColor.withAlphaComponent(alpha).setStroke()
        ring.stroke()

        let dotRadius: CGFloat = 4
        let dot = NSBezierPath(
            ovalIn: NSRect(
                x: center.x - dotRadius,
                y: center.y - dotRadius,
                width: dotRadius * 2,
                height: dotRadius * 2
            )
        )
        ringColor.withAlphaComponent(alpha).setFill()
        dot.fill()
    }
}

// MARK: - 按键 HUD

/// 屏幕底部居中的按键胶囊：显示按键或快捷键组合，1.2 秒后消失。
/// 全局 keyDown 监听需要辅助功能授权，未授权时收不到事件、自然不显示，
/// 不弹窗索取权限（授权入口在设置页，由用户主动点击）。
final class KeyHUDOverlay {
    private var monitor: Any?
    private var window: NSWindow?
    private var label: NSTextField?
    private var hideWorkItem: DispatchWorkItem?

    var windowIDs: [CGWindowID] {
        guard let window, window.windowNumber > 0 else { return [] }
        return [CGWindowID(window.windowNumber)]
    }

    func start() {
        stop()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let text = KeyHUDOverlay.displayText(for: event) else { return }
            DispatchQueue.main.async {
                self?.show(text: text)
            }
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        hideWorkItem?.cancel()
        hideWorkItem = nil
        window?.orderOut(nil)
        window?.close()
        window = nil
        label = nil
    }

    private func show(text: String) {
        let screen = screenUnderMouse()
        let font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let width = max(72, textSize.width + 40)
        let height: CGFloat = 48
        let visible = screen.visibleFrame
        let frame = NSRect(
            x: visible.midX - width / 2,
            y: visible.minY + 72,
            width: width,
            height: height
        )

        let window: NSWindow
        let label: NSTextField
        if let existingWindow = self.window, let existingLabel = self.label {
            window = existingWindow
            label = existingLabel
            window.setFrame(frame, display: true)
        } else {
            window = makeOverlayWindow(frame: frame, ignoresMouse: true)
            let background = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            background.material = .hudWindow
            background.blendingMode = .behindWindow
            background.state = .active
            background.wantsLayer = true
            background.layer?.cornerRadius = height / 2
            background.layer?.masksToBounds = true
            background.autoresizingMask = [.width, .height]

            label = NSTextField(labelWithString: text)
            label.font = font
            label.textColor = .white
            label.alignment = .center
            label.autoresizingMask = [.width, .height]
            background.addSubview(label)
            window.contentView = background
            self.window = window
            self.label = label
        }

        label.stringValue = text
        label.frame = NSRect(x: 0, y: (height - textSize.height) / 2, width: width, height: textSize.height)
        window.orderFrontRegardless()

        hideWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.window?.orderOut(nil)
        }
        hideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: workItem)
    }

    /// 把 keyDown 事件格式化成 ⌃⌥⇧⌘ + 按键名。无法命名的按键返回 nil。
    static func displayText(for event: NSEvent) -> String? {
        var parts = ""
        let flags = event.modifierFlags
        if flags.contains(.control) { parts += "⌃" }
        if flags.contains(.option) { parts += "⌥" }
        if flags.contains(.shift) { parts += "⇧" }
        if flags.contains(.command) { parts += "⌘" }

        if let special = specialKeyNames[event.keyCode] {
            return parts + special
        }
        guard let characters = event.charactersIgnoringModifiers, !characters.isEmpty else {
            return nil
        }
        // 过滤控制字符（如组合键产生的不可见字符）。
        let printable = characters.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }
        guard !printable.isEmpty else { return nil }
        let key = String(String.UnicodeScalarView(printable)).uppercased()
        return parts + key
    }

    private static let specialKeyNames: [UInt16: String] = [
        36: "⏎", 76: "⌤", 48: "⇥", 49: "␣", 51: "⌫", 53: "⎋",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟", 117: "⌦",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"
    ]
}

// MARK: - 摄像头画中画

/// 右下角圆角矩形摄像头浮窗，可拖动。仅在摄像头已授权时启用，
/// 未授权直接不创建会话、不弹窗（授权入口在设置页）。
final class CameraOverlay {
    private var window: NSWindow?
    private var session: AVCaptureSession?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let sessionQueue = DispatchQueue(label: "com.local.shoter.camera-overlay")

    var windowIDs: [CGWindowID] {
        guard let window, window.windowNumber > 0 else { return [] }
        return [CGWindowID(window.windowNumber)]
    }

    /// 返回是否成功启用（未授权或无摄像头时为 false，调用方据此提示）。
    @discardableResult
    func start() -> Bool {
        stop()
        guard PermissionsManager.cameraGranted else { return false }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video) else {
            return false
        }

        let session = AVCaptureSession()
        session.beginConfiguration()
        if session.canSetSessionPreset(.vga640x480) {
            session.sessionPreset = .vga640x480
        } else if session.canSetSessionPreset(.medium) {
            session.sessionPreset = .medium
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                return false
            }
            session.addInput(input)
        } catch {
            session.commitConfiguration()
            return false
        }
        session.commitConfiguration()

        // 右下角浮窗，240×180，圆角裁切 + 白色描边，录进画面时边界清晰。
        let size = NSSize(width: 240, height: 180)
        let visible = screenUnderMouse().visibleFrame
        let frame = NSRect(
            x: visible.maxX - size.width - 24,
            y: visible.minY + 24,
            width: size.width,
            height: size.height
        )
        let window = makeOverlayWindow(frame: frame, ignoresMouse: false)
        window.isMovableByWindowBackground = true
        window.hasShadow = true

        let contentView = NSView(frame: NSRect(origin: .zero, size: size))
        contentView.wantsLayer = true
        contentView.layer?.cornerRadius = 18
        contentView.layer?.masksToBounds = true
        contentView.layer?.borderWidth = 2
        contentView.layer?.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        contentView.layer?.backgroundColor = NSColor.black.cgColor

        let previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.frame = contentView.bounds
        previewLayer.videoGravity = .resizeAspectFill
        // 前置摄像头镜像显示，符合自拍直觉。
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        contentView.layer?.addSublayer(previewLayer)
        window.contentView = contentView
        window.orderFrontRegardless()

        self.window = window
        self.session = session
        self.previewLayer = previewLayer

        // startRunning 可能阻塞，放后台队列。
        sessionQueue.async {
            session.startRunning()
        }
        return true
    }

    func stop() {
        if let session {
            sessionQueue.async {
                session.stopRunning()
            }
        }
        session = nil
        previewLayer = nil
        window?.orderOut(nil)
        window?.close()
        window = nil
    }
}

// MARK: - 汇总启停

/// ScreenRecorder 持有的覆盖层集合：按选项启停，返回需要在录制 filter
/// 中保留（不排除）的自身窗口 ID，使覆盖层能被录进画面。
final class RecordingOverlays {
    private let clickHighlight = ClickHighlightOverlay()
    private let keyHUD = KeyHUDOverlay()
    private let camera = CameraOverlay()

    /// 当前覆盖层窗口 ID。启动时通常只有摄像头浮窗（点击波纹与按键 HUD
    /// 窗口在首次触发时才创建）；录制开始后新出现的覆盖层窗口不在
    /// filter 的排除列表里，因此同样会被录到。
    var activeWindowIDs: [CGWindowID] {
        clickHighlight.windowIDs + keyHUD.windowIDs + camera.windowIDs
    }

    /// 按选项启动覆盖层，返回覆盖层窗口 ID。
    /// 摄像头未授权时不启用并返回 cameraStarted = false 供调用方提示；
    /// 按键 HUD 未授辅助功能时监听装上也收不到事件，不在此拦截。
    @discardableResult
    func start(clickHighlightEnabled: Bool, keyHUDEnabled: Bool, cameraEnabled: Bool)
        -> (windowIDs: [CGWindowID], cameraStarted: Bool)
    {
        stop()
        if clickHighlightEnabled {
            clickHighlight.start()
        }
        if keyHUDEnabled {
            // HUD 窗口在首次按键时才创建，新窗口不在 filter 排除列表中，
            // 天然会被录到，无需预建。
            keyHUD.start()
        }
        var cameraStarted = true
        if cameraEnabled {
            cameraStarted = camera.start()
        }
        return (activeWindowIDs, cameraStarted)
    }

    func stop() {
        clickHighlight.stop()
        keyHUD.stop()
        camera.stop()
    }
}
