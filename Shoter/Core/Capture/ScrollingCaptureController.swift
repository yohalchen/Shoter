import AppKit
import Foundation

/// 滚动长截图流程控制：
/// 选区边框提示（鼠标穿透）+ 控制面板（开始/暂停/继续/完成/取消、
/// 已捕获帧数、自动滚动开关）。
///
/// 手动模式：点开始后每 0.6 秒截一帧，用户自己滚动目标应用；
/// 与上一保留帧几乎相同的帧会被丢弃（没滚动就不重复存）。
/// 自动模式：每截一帧合成一次滚轮事件发往选区中心（约滚 45% 选区高，
/// 保留足够重叠给拼接），连续 3 帧无变化视为到底部自动完成。
/// 自动滚动需要辅助功能权限：未授权时开关禁用并注明原因，
/// 绝不弹窗索取——授权入口在设置/权限页，由用户主动去开。
///
/// 本应用窗口在截图时被 ScreenCaptureService 排除，
/// 边框与控制面板不会拍进长图。面板为 nonactivating，
/// 不抢目标应用焦点，手动模式下键盘滚动仍作用于目标应用。
final class ScrollingCaptureController {
    var onFinished: ((NSImage) -> Void)?
    var onCancelled: (() -> Void)?

    private enum State {
        case idle     // 已显示面板，等用户滚动到起始位置点开始
        case running  // 定时截帧中
        case paused   // 暂停截帧，帧保留
    }

    private var rect: NSRect = .zero
    private var screen: NSScreen?
    private var state: State = .idle
    private var isActive = false
    private var frameCount = 0
    private let stitchQueue = DispatchQueue(label: "com.local.shoter.stitch", qos: .userInitiated)
    private var session = ScrollStitcher.Session()
    private var lastKeptCGImage: CGImage?
    private var unchangedStreak = 0
    private var autoScroll = false
    private var captureInFlight = false
    private var timer: Timer?
    private var keyMonitor: Any?

    private var borderPanel: NSPanel?
    private var controlPanel: ScrollingControlPanel?
    private var startPauseButton: NSButton?
    private var finishButton: NSButton?
    private var autoScrollCheckbox: NSButton?
    private var statusLabel: NSTextField?
    private var noteLabel: NSTextField?

    private let captureInterval: TimeInterval = 0.6
    private let maxFrames = 200
    /// 拼接时排除的右侧滚动条宽度（点）。
    private let scrollbarExcludePoints: CGFloat = 16

    deinit {
        timer?.invalidate()
        if let keyMonitor = keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    // MARK: - 入口

    /// 显示边框与控制面板，等待用户点开始。rect 为全局 Cocoa 坐标。
    /// 若已有流程在进行，旧流程会被静默清理（不回调）。
    func begin(rect: NSRect, screen: NSScreen) {
        cleanup()
        self.rect = rect
        self.screen = screen
        state = .idle
        isActive = true
        frameCount = 0
        lastKeptCGImage = nil
        unchangedStreak = 0
        autoScroll = false
        captureInFlight = false

        showBorder()
        showControlPanel()
        installKeyMonitor()
        updateUI()
    }

    /// 外部打断时静默关闭（不回调）。
    func dismiss() {
        cleanup()
    }

    // MARK: - 控制面板动作

    @objc private func startPauseClicked() {
        switch state {
        case .idle, .paused:
            state = .running
            startTimer()
            captureNow()
        case .running:
            state = .paused
            stopTimer()
        }
        updateUI()
    }

    @objc private func finishClicked() {
        finish()
    }

    @objc private func cancelClicked() {
        cancel()
    }

    @objc private func autoScrollToggled(_ sender: NSButton) {
        if sender.state == .on, !PermissionsManager.accessibilityGranted {
            // 开关在未授权时本应禁用；双保险：拒绝开启并说明，不弹窗。
            sender.state = .off
            autoScroll = false
            HUDPresenter.show("自动滚动需要辅助功能权限，请在设置中授权")
            updateUI()
            return
        }
        autoScroll = sender.state == .on
        updateUI()
    }

    private func finish() {
        guard isActive else { return }
        guard frameCount > 0 else {
            HUDPresenter.show("还没有捕获帧，先滚动到起始位置点「开始」")
            return
        }
        stopTimer()
        let completed = session
        let finished = onFinished
        let cancelled = onCancelled
        cleanup()
        stitchQueue.async {
            let stitched = completed.result()
            DispatchQueue.main.async {
                if let stitched {
                    finished?(stitched)
                } else {
                    HUDPresenter.show("拼接失败，未能生成长图")
                    cancelled?()
                }
            }
        }
    }

    private func cancel() {
        guard isActive else { return }
        let cancelled = onCancelled
        cleanup()
        cancelled?()
    }

    // MARK: - 定时截帧

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: captureInterval, repeats: true) { [weak self] _ in
            self?.captureNow()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func captureNow() {
        guard isActive, state == .running, !captureInFlight,
              let screen = screen else { return }
        captureInFlight = true
        let activeSession = session
        let captureRect = rect
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let captured = try await ScreenCaptureService.shared
                    .captureArea(rect: captureRect, screen: screen)
                guard self.session === activeSession else { return }
                self.handleCaptured(captured.image)
            } catch {
                guard self.session === activeSession else { return }
                self.captureInFlight = false
                if self.isActive {
                    self.statusLabel?.stringValue =
                        "截帧失败：\(error.localizedDescription)（已捕获 \(self.frameCount) 帧）"
                }
            }
        }
    }

    private func handleCaptured(_ image: NSImage) {
        // 完成/取消后迟到的帧直接丢弃；暂停期间在途的帧仍保留。
        guard isActive, state != .idle else { return }

        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            captureInFlight = false
            return
        }
        let size = image.size
        let current = session
        let last = lastKeptCGImage
        let exclude = scrollbarExcludePoints
        // 配准慢时跳过定时器 tick，防止队列积压大图。
        stitchQueue.async { [weak self] in
            let changed = last.map { Self.sampledMeanDiff($0, cg) > 1.2 } ?? true
            if changed {
                autoreleasepool { current.append(cg, size: size, excludeRightPoints: exclude) }
            }
            let full = current.isFull
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session === current else { return }
                self.captureInFlight = false
                if changed {
                    self.frameCount += 1
                    self.lastKeptCGImage = cg
                    self.unchangedStreak = 0
                } else {
                    self.unchangedStreak += 1
                }
                self.didProcessFrame(changed: changed, full: full)
            }
        }
    }

    private func didProcessFrame(changed: Bool, full: Bool) {
        updateUI()

        if full || frameCount >= maxFrames {
            HUDPresenter.show("已达拼接上限，自动完成拼接")
            finish()
            return
        }

        guard autoScroll, state == .running else { return }
        if !changed, unchangedStreak >= 3, frameCount > 0 {
            HUDPresenter.show("画面不再变化，已到底部，自动完成")
            finish()
            return
        }
        postAutoScroll()
    }

    /// 合成滚轮事件发往选区中心。调用前已确认辅助功能已授权。
    private func postAutoScroll() {
        guard PermissionsManager.accessibilityGranted else {
            autoScroll = false
            autoScrollCheckbox?.state = .off
            HUDPresenter.show("辅助功能权限已失效，自动滚动已关闭")
            updateUI()
            return
        }
        // Cocoa 全局坐标（原点主屏左下）→ Quartz 坐标（原点主屏左上）。
        let primaryHeight = NSScreen.screens.first?.frame.height ?? rect.maxY
        let center = CGPoint(x: rect.midX, y: primaryHeight - rect.midY)

        // 先把鼠标移到选区中心，确保滚轮事件落在目标滚动区域上。
        if let move = CGEvent(mouseEventSource: nil,
                              mouseType: .mouseMoved,
                              mouseCursorPosition: center,
                              mouseButton: .left) {
            move.post(tap: .cghidEventTap)
        }
        // wheel1 负值 = 向下滚动；滚约 45% 选区高，保留 >50% 重叠便于拼接。
        let amount = max(120, Int(rect.height * 0.45))
        if let scroll = CGEvent(scrollWheelEvent2Source: nil,
                                units: .pixel,
                                wheelCount: 1,
                                wheel1: Int32(-amount),
                                wheel2: 0,
                                wheel3: 0) {
            scroll.location = center
            scroll.post(tap: .cghidEventTap)
        }
    }

    /// 两帧缩到 64×64 后抽样比较的平均绝对差（0-255）。
    /// 只用于"有没有变化"的粗判，精确 shift 由 ScrollStitcher 负责。
    private static func sampledMeanDiff(_ a: CGImage, _ b: CGImage) -> Double {
        let side = 64
        func thumbnail(_ image: CGImage) -> [UInt8]? {
            guard let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let data = context.data else { return nil }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
            return Array(UnsafeBufferPointer(start: pixels, count: side * side * 4))
        }
        guard let pixelsA = thumbnail(a), let pixelsB = thumbnail(b) else {
            return Double.greatestFiniteMagnitude
        }
        var total = 0
        var count = 0
        var index = 0
        while index < pixelsA.count {
            total += abs(Int(pixelsA[index]) - Int(pixelsB[index]))
            total += abs(Int(pixelsA[index + 1]) - Int(pixelsB[index + 1]))
            total += abs(Int(pixelsA[index + 2]) - Int(pixelsB[index + 2]))
            count += 3
            index += 4
        }
        guard count > 0 else { return 0 }
        return Double(total) / Double(count)
    }

    // MARK: - 窗口构建

    private func showBorder() {
        let frame = rect.insetBy(dx: -2, dy: -2)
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

        let borderView = ScrollingBorderView(frame: NSRect(origin: .zero, size: frame.size))
        borderView.autoresizingMask = [.width, .height]
        panel.contentView = borderView
        borderPanel = panel
        panel.orderFrontRegardless()
    }

    private func showControlPanel() {
        guard let screen = screen else { return }
        let visible = screen.visibleFrame
        let panelWidth = min(620, visible.width - 16)
        let panelHeight: CGFloat = 88

        var originX = rect.midX - panelWidth / 2
        var originY = rect.minY - panelHeight - 10
        if originY < visible.minY + 4 {
            originY = rect.maxY + 10
        }
        originX = min(max(originX, visible.minX + 4), visible.maxX - panelWidth - 4)
        originY = min(max(originY, visible.minY + 4), visible.maxY - panelHeight - 4)
        let frame = NSRect(x: originX, y: originY, width: panelWidth, height: panelHeight)

        let panel = ScrollingControlPanel(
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
        panel.onEscape = { [weak self] in self?.cancel() }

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

        // 第一行：状态 + 权限说明
        let statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.frame = NSRect(x: 16, y: panelHeight - 34,
                                   width: panelWidth - 32, height: 20)
        effectView.addSubview(statusLabel)
        self.statusLabel = statusLabel

        let noteLabel = NSTextField(labelWithString: "")
        noteLabel.font = NSFont.systemFont(ofSize: 11)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.lineBreakMode = .byTruncatingTail
        noteLabel.frame = NSRect(x: 16, y: panelHeight - 54,
                                 width: panelWidth - 32, height: 16)
        effectView.addSubview(noteLabel)
        self.noteLabel = noteLabel

        // 第二行：开始/暂停/继续、完成、取消、自动滚动开关
        var x: CGFloat = 16
        let buttonY: CGFloat = 10
        let buttonHeight: CGFloat = 30

        let startPause = makeButton(title: "开始", action: #selector(startPauseClicked))
        startPause.frame = NSRect(x: x, y: buttonY, width: 96, height: buttonHeight)
        startPause.keyEquivalent = "\r"
        effectView.addSubview(startPause)
        startPauseButton = startPause
        x += 96 + 8

        let finish = makeButton(title: "完成", action: #selector(finishClicked))
        finish.frame = NSRect(x: x, y: buttonY, width: 84, height: buttonHeight)
        effectView.addSubview(finish)
        finishButton = finish
        x += 84 + 8

        let cancel = makeButton(title: "取消", action: #selector(cancelClicked))
        cancel.frame = NSRect(x: x, y: buttonY, width: 84, height: buttonHeight)
        effectView.addSubview(cancel)
        x += 84 + 16

        let checkbox = NSButton(checkboxWithTitle: "自动滚动",
                                target: self,
                                action: #selector(autoScrollToggled(_:)))
        checkbox.frame = NSRect(x: x, y: buttonY + 3, width: 110, height: 24)
        checkbox.font = NSFont.systemFont(ofSize: 13)
        effectView.addSubview(checkbox)
        autoScrollCheckbox = checkbox

        controlPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    private func makeButton(title: String, action: Selector) -> NSButton {
        let button = NSButton(frame: .zero)
        button.title = title
        button.bezelStyle = .rounded
        button.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        button.target = self
        button.action = action
        return button
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc 取消
                self?.cancel()
                return nil
            }
            return event
        }
    }

    // MARK: - UI 状态

    private func updateUI() {
        switch state {
        case .idle:
            startPauseButton?.title = "开始"
            statusLabel?.stringValue = "滚动到起始位置后点「开始」，再缓慢向下滚动"
        case .running:
            startPauseButton?.title = "暂停"
            statusLabel?.stringValue = autoScroll
                ? "自动滚动捕获中 · 已捕获 \(frameCount) 帧"
                : "捕获中，请缓慢向下滚动 · 已捕获 \(frameCount) 帧"
        case .paused:
            startPauseButton?.title = "继续"
            statusLabel?.stringValue = "已暂停 · 已捕获 \(frameCount) 帧"
        }
        finishButton?.isEnabled = frameCount > 0

        // 辅助功能未授权：自动滚动开关禁用并注明，不弹窗索取。
        let granted = PermissionsManager.accessibilityGranted
        autoScrollCheckbox?.isEnabled = granted
        if !granted {
            autoScroll = false
            autoScrollCheckbox?.state = .off
            noteLabel?.stringValue = "自动滚动需辅助功能权限（未授权，开关已禁用；手动滚动不受影响）"
        } else {
            noteLabel?.stringValue = "自动滚动已可用：开始后将自动向下滚动并截帧，到底自动完成"
        }
    }

    // MARK: - 清理

    private func cleanup() {
        session = ScrollStitcher.Session()
        stopTimer()
        if let keyMonitor = keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        borderPanel?.orderOut(nil)
        borderPanel = nil
        controlPanel?.orderOut(nil)
        controlPanel = nil
        startPauseButton = nil
        finishButton = nil
        autoScrollCheckbox = nil
        statusLabel = nil
        noteLabel = nil
        frameCount = 0
        lastKeptCGImage = nil
        unchangedStreak = 0
        autoScroll = false
        captureInFlight = false
        state = .idle
        isActive = false
        screen = nil
    }
}

/// 可成为 key（接收 Esc / 回车）但不激活应用的控制面板。
private final class ScrollingControlPanel: NSPanel {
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

/// 滚动选区边框：靛蓝描边 + 四角标记，鼠标穿透。
private final class ScrollingBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(rect: rect)
        path.lineWidth = 2
        NSColor.systemIndigo.setStroke()
        path.stroke()

        let corner: CGFloat = 16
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
