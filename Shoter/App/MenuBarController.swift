import AppKit
import Foundation

/// 菜单栏入口：NSStatusItem + 自定义模板图标，规格模块 A 全部项且全部可用。
/// 录制时图标旁显示计时；菜单快捷键显示跟随设置里的绑定。
/// 菜单标题默认简体中文，设置→通用可切换 English（SettingsStore.uiLanguage）；
/// 使用 AppKit 原生快捷键列；菜单跟踪时暂时注销 Carbon 全局热键，关闭后恢复。
final class MenuBarController: NSObject, NSMenuDelegate {
    var onAllInOne: (() -> Void)?
    var onCaptureArea: (() -> Void)?
    var onCapturePreviousArea: (() -> Void)?
    var onCaptureFullscreen: (() -> Void)?
    var onCaptureWindow: (() -> Void)?
    var onScrollingCapture: (() -> Void)?
    var onSelfTimer: (() -> Void)?
    var onCaptureText: (() -> Void)?
    var onRecordToggle: (() -> Void)?
    var onToggleDesktopIcons: (() -> Void)?
    var onOpenFile: (() -> Void)?
    var onOpenClipboard: (() -> Void)?
    var onPinFile: (() -> Void)?
    var onPinClipboard: (() -> Void)?
    var onHistory: (() -> Void)?
    var onRestoreLastCapture: (() -> Void)?
    var onHideAllCards: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenAbout: (() -> Void)?
    var onTrackingChanged: ((Bool) -> Void)?

    /// 由协调者同步的状态（菜单打开时刷新勾选/文案）。
    var isRecording = false
    var desktopIconsHidden = false

    private var language = SettingsStore.shared.uiLanguage
    private var statusItem: NSStatusItem?
    private var previousAreaItem: NSMenuItem?
    private var restoreItem: NSMenuItem?
    private var recordItem: NSMenuItem?
    private var desktopIconsItem: NSMenuItem?

    /// 独立菜单栏资源，避免影响 Dock 图标；系统自动适配深浅色背景。
    private func makeIdleStatusImage() -> NSImage? {
        if let image = NSImage(named: NSImage.Name("MenuBarIcon"))?.copy() as? NSImage {
            image.size = NSSize(width: 22, height: 22)
            image.isTemplate = true
            image.accessibilityDescription = "Shoter"
            return image
        }
        let fallback = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Shoter")
        fallback?.isTemplate = true
        return fallback
    }

    func install() {
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                button.image = makeIdleStatusImage()
                button.imagePosition = .imageLeft
                button.toolTip = "Shoter"
            }
            statusItem = item
        }
        statusItem?.menu = buildMenu()
        statusItem?.isVisible = SettingsStore.shared.showMenuBarIcon
    }

    func setVisible(_ visible: Bool) {
        guard statusItem?.isVisible != visible else { return }
        statusItem?.isVisible = visible
    }

    /// 录制计时显示在菜单栏图标旁；nil 清除。
    func setRecordingSeconds(_ seconds: TimeInterval?) {
        guard let button = statusItem?.button else { return }
        if let seconds {
            let total = Int(seconds)
            button.title = String(format: " %02d:%02d", total / 60, total % 60)
            button.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "录制中")
            button.image?.isTemplate = true
        } else {
            button.title = ""
            button.image = makeIdleStatusImage()
        }
    }

    func refreshMenu(force: Bool = false) {
        guard force || language != SettingsStore.shared.uiLanguage else { return }
        statusItem?.menu = buildMenu()
    }

    private func shortcutDisplay(_ action: String) -> String {
        SettingsStore.shared.hotKeyBinding(for: action).display
    }

    /// 当前界面语言文案：中文默认，英文可选。
    private func t(_ zh: String, _ en: String) -> String {
        language.text(zh, en)
    }

    /// DEBUG 验收：程序化展开菜单供截图（验证中文标题与快捷键右对齐）。
    func showMenuForDemo() {
        #if DEBUG
        if let menu = statusItem?.menu {
            NSLog("Shoter menu width=\(menu.size.width) pt, native shortcuts, language=\(language.rawValue)")
        }
        #endif
        statusItem?.button?.performClick(nil)
    }

    /// Native monochrome symbol images keep a consistent leading icon column
    /// while allowing AppKit to handle contrast, selection, resizing, and disabled states.
    private func makeMenuImage(_ symbol: String) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = true
        return image
    }

    /// macOS 27 hides most menu images in automatic mode, even when an image is assigned.
    private func applyMenuImage(_ symbol: String, to item: NSMenuItem) {
        item.image = makeMenuImage(symbol)
        if #available(macOS 27.0, *) {
            item.preferredImageVisibility = .visible
        }
    }

    #if DEBUG
    func menuIconCoverageForTest() -> (total: Int, templated: Int, visible: Int, shortcuts: Bool) {
        let menu = buildMenu()
        let rows = menu.items.filter { !$0.isSeparatorItem }
        let count = rows.filter { $0.image?.isTemplate == true }.count
        let keys = rows.first(where: { $0.action == #selector(openSettings) })?.keyEquivalent == "," &&
            rows.first(where: { $0.action == #selector(quit) })?.keyEquivalent == "q"
        let visible = rows.filter { row in
            guard row.image != nil else { return false }
            if #available(macOS 27.0, *) {
                return row.preferredImageVisibility == .visible
            }
            return true
        }.count
        return (rows.count, count, visible, keys)
    }
    #endif

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        language = SettingsStore.shared.uiLanguage
        // 由 AppKit 根据当前语言、最长标题及快捷键计算宽度。
        menu.minimumWidth = 176
        func item(_ title: String, shortcut: String, icon: String, _ action: Selector) -> NSMenuItem {
            let row = NSMenuItem(title: title, action: action, keyEquivalent: "")
            applyMenuImage(icon, to: row)
            row.target = self
            row.isEnabled = true
            applyShortcut(to: row, display: shortcut)
            return row
        }

        menu.addItem(item(t("全能工具", "All-In-One"), shortcut: shortcutDisplay("allInOne"), icon: "viewfinder", #selector(allInOne)))
        menu.addItem(item(t("区域截图", "Capture Area"), shortcut: shortcutDisplay("area"), icon: "rectangle.dashed", #selector(captureArea)))
        let previous = item(t("上次区域", "Previous Area"), shortcut: shortcutDisplay("previousArea"), icon: "arrow.counterclockwise", #selector(capturePreviousArea))
        previousAreaItem = previous
        menu.addItem(previous)
        menu.addItem(item(t("全屏截图", "Full Screen"), shortcut: shortcutDisplay("fullscreen"), icon: "display", #selector(captureFullscreen)))
        menu.addItem(item(t("窗口截图", "Capture Window"), shortcut: "", icon: "macwindow", #selector(captureWindow)))
        menu.addItem(item(t("滚动截图", "Scroll Capture"), shortcut: shortcutDisplay("scrolling"), icon: "arrow.up.and.down", #selector(scrollingCapture)))
        menu.addItem(item(t("倒计时截图", "Self-Timer"), shortcut: "", icon: "timer", #selector(selfTimer)))
        menu.addItem(item(t("文字识别", "Text (OCR)"), shortcut: shortcutDisplay("ocr"), icon: "text.viewfinder", #selector(captureText)))
        let record = item(t("录屏", "Record Screen"), shortcut: shortcutDisplay("record"), icon: "record.circle", #selector(recordToggle))
        recordItem = record
        menu.addItem(record)
        menu.addItem(.separator())
        menu.addItem(item(t("打开…", "Open..."), shortcut: "⌘O", icon: "folder", #selector(openFile)))
        menu.addItem(item(t("从剪贴板打开", "Open from Clipboard"), shortcut: "", icon: "doc.on.clipboard", #selector(openClipboard)))
        menu.addItem(item(t("贴图到屏幕…", "Pin to the Screen..."), shortcut: "", icon: "pin", #selector(pinFile)))
        menu.addItem(item(t("粘贴贴图", "Pin Clipboard"), shortcut: shortcutDisplay("pinClipboard"), icon: "pin.fill", #selector(pinClipboard)))
        menu.addItem(.separator())
        menu.addItem(item(t("截图历史", "History…"), shortcut: shortcutDisplay("history"), icon: "clock.arrow.circlepath", #selector(history)))
        let restore = item(t("恢复上次截图", "Restore Last Capture"), shortcut: "", icon: "arrow.uturn.backward", #selector(restoreLastCapture))
        restoreItem = restore
        menu.addItem(restore)
        menu.addItem(item(t("隐藏全部卡片", "Hide All Cards"), shortcut: "", icon: "rectangle.stack", #selector(hideAllCards)))
        let desktop = item(t("隐藏桌面图标", "Hide Desktop Icons"), shortcut: "", icon: "eye.slash", #selector(toggleDesktopIcons))
        desktopIconsItem = desktop
        menu.addItem(desktop)
        menu.addItem(.separator())
        menu.addItem(item(t("关于 Shoter…", "About Shoter..."), shortcut: "", icon: "info.circle", #selector(openAbout)))
        let settings = NSMenuItem(title: t("设置…", "Settings..."), action: #selector(openSettings), keyEquivalent: ",")
        settings.keyEquivalentModifierMask = [.command]
        settings.target = self
        applyMenuImage("gearshape", to: settings)
        settings.isEnabled = true
        menu.addItem(settings)
        let quit = NSMenuItem(title: t("退出", "Quit"), action: #selector(quit), keyEquivalent: "q")
        quit.keyEquivalentModifierMask = [.command]
        quit.target = self
        applyMenuImage("power", to: quit)
        quit.isEnabled = true
        menu.addItem(quit)

        return menu
    }

    /// 将设置中保存的快捷键转换成 AppKit 的原生右侧快捷键列。
    /// Carbon 仍负责菜单关闭时的全局触发；菜单跟踪时由 AppKit 接管。
    private func applyShortcut(to item: NSMenuItem, display: String) {
        var modifiers: NSEvent.ModifierFlags = []
        var key = display[...]
        while let first = key.first {
            switch first {
            case "⌃": modifiers.insert(.control)
            case "⌥": modifiers.insert(.option)
            case "⇧": modifiers.insert(.shift)
            case "⌘": modifiers.insert(.command)
            default: break
            }
            guard "⌃⌥⇧⌘".contains(first) else { break }
            key = key.dropFirst()
        }
        let text = String(key)
        let special: [String: String] = [
            "↩": "\r", "⇥": "\t", "Space": " ", "⌫": "\u{0008}", "⌦": "\u{F728}",
            "↑": "\u{F700}", "↓": "\u{F701}", "←": "\u{F702}", "→": "\u{F703}",
            "↖": "\u{F729}", "↘": "\u{F72B}", "⇞": "\u{F72C}", "⇟": "\u{F72D}"
        ]
        let native: String
        if let mapped = special[text] {
            native = mapped
        } else if text.hasPrefix("F"), let number = Int(text.dropFirst()), (1...12).contains(number),
                  let scalar = UnicodeScalar(0xF703 + number) {
            native = String(scalar)
        } else if text.count == 1 {
            native = text.lowercased()
        } else {
            // 不可转换的特殊键仍显示（不会错误地绑定为其他键）。
            item.keyEquivalent = ""
            if !display.isEmpty { item.badge = NSMenuItemBadge(string: display) }
            return
        }
        item.keyEquivalent = native
        item.keyEquivalentModifierMask = modifiers
        item.allowsAutomaticKeyEquivalentLocalization = false
    }

    func menuWillOpen(_ menu: NSMenu) {
        onTrackingChanged?(true)
    }

    func menuDidClose(_ menu: NSMenu) {
        onTrackingChanged?(false)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        previousAreaItem?.isEnabled = SettingsStore.shared.previousArea != nil
        restoreItem?.isEnabled = HistoryStore.shared.lastEntry() != nil
        if let recordItem {
            recordItem.title = isRecording ? t("停止录制", "Stop Recording") : t("录屏", "Record Screen")
            applyMenuImage(isRecording ? "stop.circle" : "record.circle", to: recordItem)
        }
        desktopIconsItem?.state = desktopIconsHidden ? .on : .off
    }

    @objc private func allInOne() { onAllInOne?() }
    @objc private func captureArea() { onCaptureArea?() }
    @objc private func capturePreviousArea() { onCapturePreviousArea?() }
    @objc private func captureFullscreen() { onCaptureFullscreen?() }
    @objc private func captureWindow() { onCaptureWindow?() }
    @objc private func scrollingCapture() { onScrollingCapture?() }
    @objc private func selfTimer() { onSelfTimer?() }
    @objc private func captureText() { onCaptureText?() }
    @objc private func recordToggle() { onRecordToggle?() }
    @objc private func toggleDesktopIcons() { onToggleDesktopIcons?() }
    @objc private func openFile() { onOpenFile?() }
    @objc private func openClipboard() { onOpenClipboard?() }
    @objc private func pinFile() { onPinFile?() }
    @objc private func pinClipboard() { onPinClipboard?() }
    @objc private func history() { onHistory?() }
    @objc private func restoreLastCapture() { onRestoreLastCapture?() }
    @objc private func hideAllCards() { onHideAllCards?() }
    @objc private func openSettings() { onOpenSettings?() }
    @objc private func openAbout() { onOpenAbout?() }
    @objc private func quit() { NSApp.terminate(nil) }
}
