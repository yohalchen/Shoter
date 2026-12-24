import AppKit
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let menuBar = MenuBarController()
    private let cards = QuickAccessPanelController()
    private let hotKeys = HotKeyManager()
    private lazy var coordinator = CaptureCoordinator(cards: cards)
    private var hotKeyObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        if let hotKeyObserver { NotificationCenter.default.removeObserver(hotKeyObserver) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        wireMenu()
        menuBar.onTrackingChanged = { [weak self] tracking in
            self?.hotKeys.setMenuTracking(tracking)
        }
        wireCards()
        menuBar.install()

        coordinator.onPermissionNeeded = {
            SettingsWindowController.shared.show(tab: .permissions)
        }
        coordinator.onRecordingStateChanged = { [weak self] recording, seconds in
            guard let self else { return }
            menuBar.isRecording = recording
            menuBar.setRecordingSeconds(recording ? seconds : nil)
        }

        AnnotateWindowController.shared.onPin = { image in
            PinWindowController.shared.pin(image: image)
        }
        PinWindowController.shared.onAnnotate = { [weak self] image in
            AnnotateWindowController.shared.open(image: image, sourceName: "贴图") { edited in
                self?.coordinator.handleEdited(edited, source: "pin-edit")
            }
        }
        HistoryWindowController.shared.onAnnotate = { [weak self] image in
            AnnotateWindowController.shared.open(image: image, sourceName: "历史截图") { edited in
                self?.coordinator.handleEdited(edited, source: "history-edit")
            }
        }

        hotKeys.onAction = { [weak self] action in
            self?.handleHotKey(action)
        }
        hotKeys.register()

        hotKeyObserver = NotificationCenter.default.addObserver(
            forName: .shoterHotKeysChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.menuBar.refreshMenu(force: true)
        }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .shoterSettingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            menuBar.setVisible(SettingsStore.shared.showMenuBarIcon)
            menuBar.refreshMenu()
        }

        HistoryStore.shared.pruneByRetention()
        handleDebugArguments()
    }

    func applicationWillTerminate(_ notification: Notification) {
        cards.closeAll()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - 菜单接线

    private func wireMenu() {
        menuBar.onAllInOne = { [weak self] in self?.coordinator.allInOne() }
        menuBar.onCaptureArea = { [weak self] in self?.coordinator.captureArea() }
        menuBar.onCapturePreviousArea = { [weak self] in self?.coordinator.capturePreviousArea() }
        menuBar.onCaptureFullscreen = { [weak self] in self?.coordinator.captureFullscreen() }
        menuBar.onCaptureWindow = { [weak self] in self?.coordinator.captureWindow() }
        menuBar.onScrollingCapture = { [weak self] in self?.coordinator.scrollingCapture() }
        menuBar.onSelfTimer = { [weak self] in self?.coordinator.selfTimer() }
        menuBar.onCaptureText = { [weak self] in self?.coordinator.captureText() }
        menuBar.onRecordToggle = { [weak self] in self?.coordinator.recordToggle() }
        menuBar.onToggleDesktopIcons = { [weak self] in
            DesktopIconHider.shared.toggle()
            self?.menuBar.desktopIconsHidden = DesktopIconHider.shared.isHidden
            HUDPresenter.show(DesktopIconHider.shared.isHidden ? "桌面图标已隐藏" : "桌面图标已显示")
        }
        menuBar.onOpenFile = { [weak self] in self?.coordinator.openFile() }
        menuBar.onOpenClipboard = { [weak self] in self?.coordinator.openFromClipboard() }
        menuBar.onPinFile = { [weak self] in self?.coordinator.pinFromFile() }
        menuBar.onPinClipboard = { [weak self] in self?.coordinator.pinFromClipboard() }
        menuBar.onHistory = { HistoryWindowController.shared.show() }
        menuBar.onRestoreLastCapture = { [weak self] in self?.coordinator.restoreLastCapture() }
        menuBar.onHideAllCards = { [weak self] in self?.cards.closeAll() }
        menuBar.onOpenSettings = { SettingsWindowController.shared.show(tab: .general) }
        menuBar.onOpenAbout = { SettingsWindowController.shared.show(tab: .about) }
    }

    private func wireCards() {
        cards.onEdit = { [weak self] image, fileURL, layers in
            if let fileURL, fileURL.pathExtension.lowercased() != "gif" {
                VideoEditorWindowController.shared.open(url: fileURL)
            } else {
                AnnotateWindowController.shared.open(image: image, sourceName: "截图", layers: layers) { edited in
                    self?.coordinator.handleEdited(edited, source: "card-edit")
                }
            }
        }
        cards.onPin = { image in
            PinWindowController.shared.pin(image: image)
        }
    }

    private func handleHotKey(_ action: String) {
        switch action {
        case "fullscreen": coordinator.captureFullscreen()
        case "area": coordinator.captureArea()
        case "previousArea": coordinator.capturePreviousArea()
        case "ocr": coordinator.captureText()
        case "scrolling": coordinator.scrollingCapture()
        case "record": coordinator.recordToggle()
        case "allInOne": coordinator.allInOne()
        case "pinClipboard": coordinator.pinFromClipboard()
        case "history": HistoryWindowController.shared.show()
        default: break
        }
    }

    // MARK: - URL Scheme（shoter://，供快捷指令/Raycast 本地调用）

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            handleURL(url)
        }
    }

    private func handleURL(_ url: URL) {
        guard url.scheme?.lowercased() == "shoter" else { return }
        let route = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        switch route {
        case "capture-area": coordinator.captureArea()
        case "capture-fullscreen": coordinator.captureFullscreen()
        case "capture-previous", "previous-area": coordinator.capturePreviousArea()
        case "capture-window": coordinator.captureWindow()
        case "ocr": coordinator.captureText()
        case "scrolling": coordinator.scrollingCapture()
        case "record": coordinator.recordToggle()
        case "record-fullscreen": coordinator.recordFullscreen()
        case "all-in-one": coordinator.allInOne()
        case "pin-clipboard": coordinator.pinFromClipboard()
        case "history": HistoryWindowController.shared.show()
        case "settings": SettingsWindowController.shared.show(tab: .general)
        case "toggle-desktop-icons":
            DesktopIconHider.shared.toggle()
            menuBar.desktopIconsHidden = DesktopIconHider.shared.isHidden
        default:
            HUDPresenter.show("未知 URL 路由：\(route)")
        }
    }

    /// 双击 .shoter 工程包或图片文件打开。
    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        if url.pathExtension.lowercased() == "shoter" {
            AnnotateWindowController.shared.openProject(url: url) { [weak self] edited in
                self?.coordinator.handleEdited(edited, source: "project")
            }
            return true
        }
        if let image = NSImage(contentsOf: url) {
            AnnotateWindowController.shared.open(image: image, sourceName: url.lastPathComponent) { [weak self] edited in
                self?.coordinator.handleEdited(edited, source: "open-file")
            }
            return true
        }
        return false
    }

    // MARK: - DEBUG 验收开关（仅 Debug 构建）

    private func handleDebugArguments() {
        #if DEBUG
        let arguments = CommandLine.arguments
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            if arguments.contains("--card-lifecycle-test") {
                Task { @MainActor in await self.cards.testCardLifecycle() }
            }
            if arguments.contains("--self-test") {
                SelfTest.run()
            }
            if arguments.contains("--demo-card") || arguments.contains("--demo-card-hover") {
                let image = DemoImageFactory.makeDemoImage()
                cards.show(
                    image: image,
                    pixelWidth: 960,
                    pixelHeight: 540,
                    forceHover: arguments.contains("--demo-card-hover")
                )
            }
            if arguments.contains("--demo-editor") {
                AnnotateWindowController.shared.openDemo()
            }
            if arguments.contains("--demo-editor-colors") {
                AnnotateWindowController.shared.openDemo(showColors: true)
            }
            if arguments.contains("--demo-editor-crop") {
                AnnotateWindowController.shared.openDemo(startInCrop: true)
            }
            if arguments.contains("--demo-pin") {
                PinWindowController.shared.pin(image: DemoImageFactory.makeDemoImage())
            }
            if arguments.contains("--demo-menu") {
                // 展开菜单栏菜单供截图：验证中文标题与快捷键右对齐列。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.menuBar.showMenuForDemo()
                }
            }
            if arguments.contains("--demo-history") {
                HistoryWindowController.shared.show()
            }
            if arguments.contains("--open-settings") {
                SettingsWindowController.shared.show(tab: .general)
            }
            if arguments.contains("--open-permissions") {
                SettingsWindowController.shared.show(tab: .permissions)
            }
            for argument in arguments where argument.hasPrefix("--settings-tab=") {
                let name = String(argument.dropFirst("--settings-tab=".count))
                if let tab = SettingsTab(rawValue: name) {
                    SettingsWindowController.shared.show(tab: tab)
                }
            }
        }
        #endif
    }
}
