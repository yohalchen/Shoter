import AppKit
import AVFoundation
import Foundation

/// 截屏/OCR/滚动/录屏编排：权限门禁 -> 捕获 -> 历史 -> After Capture 动作。
final class CaptureCoordinator {
    private let overlay = SelectionOverlayController()
    private let cards: QuickAccessPanelController
    private let scrolling = ScrollingCaptureController()
    private let allInOneBar = AllInOneBarController()

    var onPermissionNeeded: (() -> Void)?
    var onCaptureFinished: (() -> Void)?
    /// 录制状态变化（菜单栏计时）：(是否录制中, 已录秒数)
    var onRecordingStateChanged: ((Bool, TimeInterval) -> Void)?

    private var wasDesktopHiddenBeforeCapture = false

    init(cards: QuickAccessPanelController) {
        self.cards = cards
        scrolling.onFinished = { [weak self] image in
            self?.handleCaptured(image: image, source: "scrolling")
        }
        ScreenRecorder.shared.onTick = { [weak self] seconds in
            if seconds == 0 { HUDPresenter.show("录制中，再按录屏快捷键或菜单停止") }
            self?.onRecordingStateChanged?(true, seconds)
        }
        ScreenRecorder.shared.onStopped = { [weak self] in
            self?.onRecordingStateChanged?(false, 0)
        }
        ScreenRecorder.shared.onFinished = { [weak self] url in
            self?.handleRecordedFile(url)
        }
        ScreenRecorder.shared.onError = { message in
            HUDPresenter.show(message)
        }
    }

    // MARK: - 基础截屏

    func captureArea() {
        guard ensurePermission() else { return }
        selectArea { [weak self] rect, screen in
            guard let self else { return }
            SettingsStore.shared.previousArea = (
                rect: rect,
                displayID: ScreenCaptureService.shared.displayID(for: screen)
            )
            self.performCapture(source: "area") {
                try await ScreenCaptureService.shared.captureArea(rect: rect, screen: screen)
            }
        }
    }

    func capturePreviousArea() {
        guard ensurePermission() else { return }
        guard let previous = SettingsStore.shared.previousArea,
              let screen = ScreenCaptureService.shared.screen(forDisplayID: previous.displayID)
                ?? NSScreen.main else {
            HUDPresenter.show("还没有上次选区，先截一次区域")
            return
        }
        let rect = previous.rect
        performCapture(source: "previous-area") {
            try await ScreenCaptureService.shared.captureArea(rect: rect, screen: screen)
        }
    }

    func captureFullscreen() {
        guard ensurePermission() else { return }
        let screen = ScreenCaptureService.shared.screenUnderMouse()
        performCapture(source: "fullscreen") {
            try await ScreenCaptureService.shared.captureDisplay(screen)
        }
    }

    func captureWindow() {
        guard ensurePermission() else { return }
        Task { @MainActor in
            do {
                let windows = try await ScreenCaptureService.shared.capturableWindows()
                overlay.begin(mode: .window, windows: windows) { [weak self] result in
                    guard let self else { return }
                    if case let .window(info) = result {
                        self.performCapture(source: "window") {
                            let captured = try await ScreenCaptureService.shared.captureWindow(windowID: info.windowID)
                            return self.decorateWindowCapture(captured)
                        }
                    }
                }
            } catch {
                self.showError(error)
            }
        }
    }

    func restoreLastCapture() {
        guard let entry = HistoryStore.shared.lastEntry(),
              let image = HistoryStore.shared.image(for: entry) else {
            HUDPresenter.show("暂无历史截图")
            return
        }
        cards.show(image: image, pixelWidth: entry.pixelWidth, pixelHeight: entry.pixelHeight)
    }

    // MARK: - All-In-One / 定时 / OCR / 滚动

    func allInOne() {
        guard ensurePermission() else { return }
        let start: (NSRect, NSScreen) -> Void = { [weak self] rect, screen in
            guard let self else { return }
            if SettingsStore.shared.allInOneRememberArea {
                SettingsStore.shared.previousArea = (
                    rect: rect,
                    displayID: ScreenCaptureService.shared.displayID(for: screen)
                )
            }
            self.allInOneBar.show(near: rect, screen: screen) { [weak self] pick in
                guard let self else { return }
                switch pick {
                case "capture":
                    self.performCapture(source: "all-in-one") {
                        try await ScreenCaptureService.shared.captureArea(rect: rect, screen: screen)
                    }
                case "ocr":
                    self.performOCR(rect: rect, screen: screen)
                case "scrolling":
                    self.scrolling.begin(rect: rect, screen: screen)
                case "record":
                    self.startRecording(area: rect, screen: screen)
                default:
                    break
                }
            }
        }
        if SettingsStore.shared.allInOneRememberArea,
           let previous = SettingsStore.shared.previousArea,
           let screen = ScreenCaptureService.shared.screen(forDisplayID: previous.displayID) {
            // 记住上次选区：直接在上次区域出浮条（Esc/取消后可重新框选）。
            start(previous.rect, screen)
        } else {
            selectArea(start)
        }
    }

    func selfTimer() {
        guard ensurePermission() else { return }
        let seconds = max(1, SettingsStore.shared.selfTimerSeconds)
        CountdownHUD.run(seconds: seconds) { [weak self] in
            self?.captureArea()
        }
    }

    func captureText() {
        guard ensurePermission() else { return }
        selectArea { [weak self] rect, screen in
            self?.performOCR(rect: rect, screen: screen)
        }
    }

    func scrollingCapture() {
        guard ensurePermission() else { return }
        selectArea { [weak self] rect, screen in
            self?.scrolling.begin(rect: rect, screen: screen)
        }
    }

    private func performOCR(rect: NSRect, screen: NSScreen) {
        Task { @MainActor in
            do {
                let captured = try await ScreenCaptureService.shared.captureArea(rect: rect, screen: screen)
                let settings = SettingsStore.shared
                let languages = settings.ocrLanguages
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                let result = await OCREngine.recognize(
                    image: captured.image,
                    languages: languages.isEmpty ? ["zh-Hans", "en-US"] : languages,
                    keepLineBreaks: settings.ocrKeepLineBreaks,
                    detectBarcodes: true
                )
                var parts: [String] = []
                if !result.text.isEmpty { parts.append(result.text) }
                parts.append(contentsOf: result.barcodes)
                let combined = parts.joined(separator: "\n")
                if combined.isEmpty {
                    HUDPresenter.show("未识别到文字或二维码")
                } else {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(combined, forType: .string)
                    let preview = combined.replacingOccurrences(of: "\n", with: " ")
                    HUDPresenter.show("已复制识别结果：\(String(preview.prefix(40)))")
                }
                HistoryStore.shared.add(image: captured.image, source: "ocr")
            } catch {
                self.showError(error)
            }
        }
    }

    // MARK: - 录屏

    func recordToggle() {
        if ScreenRecorder.shared.isRecording {
            ScreenRecorder.shared.stop()
            return
        }
        guard ensurePermission() else { return }
        // 菜单/快捷键录屏：先框选区域，Esc 取消；全屏录制走 URL/All-In-One 外的入口见 recordFullscreen。
        selectArea { [weak self] rect, screen in
            self?.startRecording(area: rect, screen: screen)
        }
    }

    func recordFullscreen() {
        guard ensurePermission() else { return }
        if ScreenRecorder.shared.isRecording {
            ScreenRecorder.shared.stop()
            return
        }
        startRecording(area: nil, screen: ScreenCaptureService.shared.screenUnderMouse())
    }

    private func startRecording(area: NSRect?, screen: NSScreen) {
        let countdown = SettingsStore.shared.recordingCountdown
        let begin: () -> Void = { [weak self] in
            guard self != nil else { return }
            ScreenRecorder.shared.start(
                area: area,
                screen: screen,
                options: RecordingOptions.fromSettings()
            )
        }
        if countdown > 0 {
            CountdownHUD.run(seconds: countdown, completion: begin)
        } else {
            begin()
        }
    }

    private func handleRecordedFile(_ url: URL) {
        playShutterSound()
        let thumbnail = videoThumbnail(url: url) ?? DemoImageFactorySafe.placeholder()
        let isGIF = url.pathExtension.lowercased() == "gif"
        cards.show(
            image: thumbnail,
            pixelWidth: Int(thumbnail.size.width),
            pixelHeight: Int(thumbnail.size.height),
            fileURL: url,
            badgeText: isGIF ? "GIF" : "视频"
        )
        HUDPresenter.show("录制已保存：\(url.lastPathComponent)")
        onCaptureFinished?()
    }

    private func videoThumbnail(url: URL) -> NSImage? {
        if url.pathExtension.lowercased() == "gif" {
            return NSImage(contentsOf: url)
        }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        if let cgImage = try? generator.copyCGImage(at: CMTime(seconds: 0.1, preferredTimescale: 600), actualTime: nil) {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        return nil
    }

    // MARK: - 打开 / 剪贴板 / 贴图

    func openFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) {
            AnnotateWindowController.shared.open(image: image, sourceName: url.lastPathComponent) { [weak self] edited in
                self?.handleEdited(edited, source: "open-file")
            }
        }
    }

    func openProjectFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            AnnotateWindowController.shared.openProject(url: url) { [weak self] edited in
                self?.handleEdited(edited, source: "project")
            }
        }
    }

    func openFromClipboard() {
        guard let image = clipboardImage() else {
            HUDPresenter.show("剪贴板里没有图片")
            return
        }
        AnnotateWindowController.shared.open(image: image, sourceName: "剪贴板图片") { [weak self] edited in
            self?.handleEdited(edited, source: "clipboard")
        }
    }

    func pinFromClipboard() {
        guard let image = clipboardImage() else {
            HUDPresenter.show("剪贴板里没有图片")
            return
        }
        PinWindowController.shared.pin(image: image)
    }

    func pinFromFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) {
            PinWindowController.shared.pin(image: image)
        }
    }

    private func clipboardImage() -> NSImage? {
        let pasteboard = NSPasteboard.general
        if let image = NSImage(pasteboard: pasteboard) {
            return image
        }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL],
           let first = urls.first {
            return NSImage(contentsOf: first)
        }
        return nil
    }

    // MARK: - 内部

    private func selectArea(_ completion: @escaping (NSRect, NSScreen) -> Void) {
        overlay.begin(mode: .area) { result in
            if case let .area(rect, screen) = result {
                completion(rect, screen)
            }
        }
    }

    private func ensurePermission() -> Bool {
        if PermissionsManager.screenCaptureGranted { return true }
        if !SettingsStore.shared.hasRequestedScreenCapture {
            PermissionsManager.requestScreenCapture()
            if PermissionsManager.screenCaptureGranted { return true }
        }
        onPermissionNeeded?()
        return false
    }

    private func performCapture(source: String, operation: @escaping () async throws -> CapturedImage) {
        let hideIcons = SettingsStore.shared.hideDesktopIconsOnCapture
        if hideIcons && !DesktopIconHider.shared.isHidden {
            wasDesktopHiddenBeforeCapture = false
            DesktopIconHider.shared.setHidden(true)
        } else {
            wasDesktopHiddenBeforeCapture = DesktopIconHider.shared.isHidden
        }
        Task { @MainActor in
            do {
                // 给桌面图标覆盖层一点时间生效。
                if hideIcons {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
                let captured = try await operation()
                if hideIcons && !self.wasDesktopHiddenBeforeCapture {
                    DesktopIconHider.shared.setHidden(false)
                }
                self.handleCaptured(image: captured.image, source: source)
            } catch {
                if hideIcons && !self.wasDesktopHiddenBeforeCapture {
                    DesktopIconHider.shared.setHidden(false)
                }
                self.showError(error)
            }
        }
    }

    /// 编辑回交只生成一张待保存卡片，不重复触发截屏动作、声音和边框。
    func handleEdited(_ result: EditedCapture, source: String) {
        let settings = SettingsStore.shared
        showPendingCard(image: result.composite, source: source, layers: result, shouldAutoSave: settings.afterCaptureSave,
                        directory: settings.saveDirectory)
    }

    /// 截图后统一处理：Retina/边框设置、快门音、历史、After Capture 动作矩阵。
    func handleCaptured(image: NSImage, source: String) {
        var finalImage = image
        if SettingsStore.shared.retinaScaleTo1x {
            finalImage = ImageExporter.scaledTo1x(finalImage)
        }
        if SettingsStore.shared.addBorder {
            finalImage = ImageExporter.addingBorder(finalImage)
        }
        playShutterSound()
        let settings = SettingsStore.shared
        if settings.afterCaptureCopy {
            // 剪贴板动作保持即时；两种含文件的模式都会生成临时文件。
            ImageExporter.copyImageRespectingMode(finalImage)
        }

        // 卡片存在时截屏只留在内存中。点击 × 不产生历史文件、自动保存文件或废纸篓项目。
        let shouldAutoSave = settings.afterCaptureSave
        let directory = settings.saveDirectory
        if settings.afterCaptureOpenEditor {
            AnnotateWindowController.shared.open(image: finalImage, sourceName: "截图") { [weak self] edited in
                self?.showPendingCard(image: edited.composite, source: source, layers: edited,
                                      shouldAutoSave: shouldAutoSave, directory: directory)
            }
        } else if settings.afterCaptureShowCard {
            showPendingCard(image: finalImage, source: source,
                            shouldAutoSave: shouldAutoSave, directory: directory)
        } else {
            // 不展示卡片时仍按原有设置即时记录历史与自动保存。
            persistScreenshot(image: finalImage, source: source,
                              shouldAutoSave: shouldAutoSave, directory: directory)
        }
        onCaptureFinished?()
    }

    private func persistScreenshot(image: NSImage, source: String,
                                   shouldAutoSave: Bool, directory: URL) {
        let png = ImageExporter.pngData(from: image)
        if HistoryStore.shared.add(image: image, source: source, encodedPNG: png) == nil {
            HUDPresenter.show("未能写入截图历史")
        }
        HistoryStore.shared.pruneByRetention()
        if shouldAutoSave {
            do {
                _ = try ImageExporter.saveImage(image, to: directory, encodedPNG: png)
            } catch {
                HUDPresenter.show("自动保存失败：\(error.localizedDescription)")
            }
        }
    }

    private func showPendingCard(image: NSImage, source: String, layers: EditedCapture? = nil,
                                 shouldAutoSave: Bool, directory: URL) {
        let pending = PendingScreenshot { [weak self] alreadySaved in
            self?.persistScreenshot(image: image, source: source,
                                    shouldAutoSave: shouldAutoSave && !alreadySaved,
                                    directory: directory)
        }
        let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        cards.show(image: image,
                   pixelWidth: cgImage?.width ?? Int(image.size.width),
                   pixelHeight: cgImage?.height ?? Int(image.size.height),
                   layers: layers, pending: pending)
    }

    /// 窗口截图装饰：壁纸/纯色背景 + padding + 阴影（设置开启时）。
    private func decorateWindowCapture(_ captured: CapturedImage) -> CapturedImage {
        let settings = SettingsStore.shared
        let padding = CGFloat(settings.windowCapturePadding)
        guard settings.windowCaptureWallpaper || padding > 0 else { return captured }
        let image = captured.image
        let size = NSSize(width: image.size.width + padding * 2, height: image.size.height + padding * 2)
        let result = NSImage(size: size)
        result.lockFocus()
        if settings.windowCaptureWallpaper {
            drawWallpaper(in: NSRect(origin: .zero, size: size))
        }
        if settings.windowCaptureShadow {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            shadow.shadowBlurRadius = 18
            shadow.shadowOffset = NSSize(width: 0, height: -6)
            shadow.set()
        }
        image.draw(in: NSRect(x: padding, y: padding, width: image.size.width, height: image.size.height))
        result.unlockFocus()
        let cgImage = result.cgImage(forProposedRect: nil, context: nil, hints: nil)
        return CapturedImage(
            image: result,
            pixelWidth: cgImage?.width ?? Int(size.width),
            pixelHeight: cgImage?.height ?? Int(size.height)
        )
    }

    private func drawWallpaper(in rect: NSRect) {
        let settings = SettingsStore.shared
        switch settings.wallpaperMode {
        case "custom":
            if !settings.wallpaperImagePath.isEmpty,
               let image = NSImage(contentsOfFile: settings.wallpaperImagePath) {
                image.draw(in: rect)
                return
            }
            NSColor(calibratedRed: 0x58 / 255.0, green: 0x56 / 255.0, blue: 0xD6 / 255.0, alpha: 1).setFill()
            rect.fill()
        case "color":
            (NSColor(hexString: settings.wallpaperColorHex)
                ?? NSColor(calibratedRed: 0x58 / 255.0, green: 0x56 / 255.0, blue: 0xD6 / 255.0, alpha: 1)).setFill()
            rect.fill()
        case "gradient":
            let gradient = NSGradient(colors: [
                NSColor(calibratedRed: 0x58 / 255.0, green: 0x56 / 255.0, blue: 0xD6 / 255.0, alpha: 1),
                NSColor(calibratedRed: 0x0E / 255.0, green: 0xA5 / 255.0, blue: 0xE9 / 255.0, alpha: 1),
            ])
            gradient?.draw(in: rect, angle: -35)
        default:
            let screen = ScreenCaptureService.shared.screenUnderMouse()
            if let url = NSWorkspace.shared.desktopImageURL(for: screen),
               let image = NSImage(contentsOf: url) {
                image.draw(in: rect)
            } else {
                NSColor(calibratedRed: 0x58 / 255.0, green: 0x56 / 255.0, blue: 0xD6 / 255.0, alpha: 1).setFill()
                rect.fill()
            }
        }
    }

    private func playShutterSound() {
        guard SettingsStore.shared.playShutterSound else { return }
        NSSound(named: SettingsStore.shared.shutterSoundName)?.play()
    }

    private func showError(_ error: Error) {
        NSLog("Shoter: capture failed: \(error)")
        HUDPresenter.show("操作失败：\(error.localizedDescription)")
    }
}

/// NSColor 十六进制解析（#RRGGBB）。
extension NSColor {
    convenience init?(hexString: String) {
        var hex = hexString.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        self.init(
            calibratedRed: CGFloat((value >> 16) & 0xFF) / 255.0,
            green: CGFloat((value >> 8) & 0xFF) / 255.0,
            blue: CGFloat(value & 0xFF) / 255.0,
            alpha: 1
        )
    }
}

/// 录屏缩略图失败时的占位图（非 DEBUG 也可用）。
enum DemoImageFactorySafe {
    static func placeholder() -> NSImage {
        let size = NSSize(width: 640, height: 360)
        let image = NSImage(size: size)
        image.lockFocus()
        let gradient = NSGradient(colors: [
            NSColor(calibratedRed: 0x58 / 255.0, green: 0x56 / 255.0, blue: 0xD6 / 255.0, alpha: 1),
            NSColor(calibratedRed: 0x0E / 255.0, green: 0xA5 / 255.0, blue: 0xE9 / 255.0, alpha: 1),
        ])
        gradient?.draw(in: NSRect(origin: .zero, size: size), angle: -35)
        let text = "Shoter 录制"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 36, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        (text as NSString).draw(at: NSPoint(x: 40, y: 160), withAttributes: attributes)
        image.unlockFocus()
        return image
    }
}
