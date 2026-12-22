import AppKit
import Carbon
import Foundation

/// 全局快捷键绑定（Carbon keyCode + modifiers 位掩码 + 显示文本）。
struct HotKeyBinding: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var display: String
}

extension Notification.Name {
    static let shoterHotKeysChanged = Notification.Name("ShoterHotKeysChanged")
    static let shoterSettingsChanged = Notification.Name("ShoterSettingsChanged")
}

/// P2–P4 设置项扩展：设置面板每项都真绑定到这里（UserDefaults 持久化）。
extension SettingsStore {
    private var store: UserDefaults { UserDefaults.standard }

    private func boolValue(_ key: String, _ defaultValue: Bool) -> Bool {
        store.object(forKey: key) == nil ? defaultValue : store.bool(forKey: key)
    }

    private func stringValue(_ key: String, _ defaultValue: String) -> String {
        store.string(forKey: key) ?? defaultValue
    }

    private func doubleValue(_ key: String, _ defaultValue: Double) -> Double {
        store.object(forKey: key) == nil ? defaultValue : store.double(forKey: key)
    }

    private func intValue(_ key: String, _ defaultValue: Int) -> Int {
        store.object(forKey: key) == nil ? defaultValue : store.integer(forKey: key)
    }

    // MARK: - General

    var showMenuBarIcon: Bool {
        get { boolValue("showMenuBarIcon", true) }
        set { store.set(newValue, forKey: "showMenuBarIcon") }
    }

    var hideDesktopIconsOnCapture: Bool {
        get { boolValue("hideDesktopIconsOnCapture", false) }
        set { store.set(newValue, forKey: "hideDesktopIconsOnCapture") }
    }

    var playShutterSound: Bool {
        get { boolValue("playShutterSound", true) }
        set { store.set(newValue, forKey: "playShutterSound") }
    }

    var shutterSoundName: String {
        get { stringValue("shutterSoundName", "Tink") }
        set { store.set(newValue, forKey: "shutterSoundName") }
    }

    var afterCaptureShowCard: Bool {
        get { boolValue("afterCaptureShowCard", true) }
        set { store.set(newValue, forKey: "afterCaptureShowCard") }
    }

    var afterCaptureCopy: Bool {
        get { boolValue("afterCaptureCopy", false) }
        set { store.set(newValue, forKey: "afterCaptureCopy") }
    }

    var afterCaptureSave: Bool {
        get { boolValue("afterCaptureSave", false) }
        set { store.set(newValue, forKey: "afterCaptureSave") }
    }

    var afterCaptureOpenEditor: Bool {
        get { boolValue("afterCaptureOpenEditor", false) }
        set { store.set(newValue, forKey: "afterCaptureOpenEditor") }
    }

    // MARK: - Quick Access

    var cardAutoCloseEnabled: Bool {
        get { boolValue("cardAutoCloseEnabled", false) }
        set { store.set(newValue, forKey: "cardAutoCloseEnabled") }
    }

    var cardAutoCloseDelay: Double {
        get { doubleValue("cardAutoCloseDelay", 6) }
        set { store.set(newValue, forKey: "cardAutoCloseDelay") }
    }

    var cardCloseAfterDrag: Bool {
        get { boolValue("cardCloseAfterDrag", false) }
        set { store.set(newValue, forKey: "cardCloseAfterDrag") }
    }

    var cardScale: Double {
        get { doubleValue("cardScale", 1.0) }
        set { store.set(newValue, forKey: "cardScale") }
    }

    // MARK: - Wallpaper

    var wallpaperMode: String {
        get { stringValue("wallpaperMode", "system") }
        set { store.set(newValue, forKey: "wallpaperMode") }
    }

    var wallpaperColorHex: String {
        get { stringValue("wallpaperColorHex", "#5856D6") }
        set { store.set(newValue, forKey: "wallpaperColorHex") }
    }

    var wallpaperImagePath: String {
        get { stringValue("wallpaperImagePath", "") }
        set { store.set(newValue, forKey: "wallpaperImagePath") }
    }

    // MARK: - Screenshots

    var imageFormat: String {
        get { stringValue("imageFormat", "png") }
        set { store.set(newValue, forKey: "imageFormat") }
    }

    var jpegQuality: Double {
        get { doubleValue("jpegQuality", 0.9) }
        set { store.set(newValue, forKey: "jpegQuality") }
    }

    var retinaScaleTo1x: Bool {
        get { boolValue("retinaScaleTo1x", false) }
        set { store.set(newValue, forKey: "retinaScaleTo1x") }
    }

    var addBorder: Bool {
        get { boolValue("addBorder", false) }
        set { store.set(newValue, forKey: "addBorder") }
    }

    var showCursorInCapture: Bool {
        get { boolValue("showCursorInCapture", false) }
        set { store.set(newValue, forKey: "showCursorInCapture") }
    }

    var windowCapturePadding: Double {
        get { doubleValue("windowCapturePadding", 0) }
        set { store.set(newValue, forKey: "windowCapturePadding") }
    }

    var windowCaptureShadow: Bool {
        get { boolValue("windowCaptureShadow", false) }
        set { store.set(newValue, forKey: "windowCaptureShadow") }
    }

    var windowCaptureWallpaper: Bool {
        get { boolValue("windowCaptureWallpaper", false) }
        set { store.set(newValue, forKey: "windowCaptureWallpaper") }
    }

    var selfTimerSeconds: Int {
        get { intValue("selfTimerSeconds", 3) }
        set { store.set(newValue, forKey: "selfTimerSeconds") }
    }

    // MARK: - Screen Recording

    var recordingFormat: String {
        get { stringValue("recordingFormat", "mp4") }
        set { store.set(newValue, forKey: "recordingFormat") }
    }

    var recordingFPS: Int {
        get { intValue("recordingFPS", 30) }
        set { store.set(newValue, forKey: "recordingFPS") }
    }

    var recordingQuality: String {
        get { stringValue("recordingQuality", "high") }
        set { store.set(newValue, forKey: "recordingQuality") }
    }

    var recordingHEVC: Bool {
        get { boolValue("recordingHEVC", false) }
        set { store.set(newValue, forKey: "recordingHEVC") }
    }

    var recordSystemAudio: Bool {
        get { boolValue("recordSystemAudio", true) }
        set { store.set(newValue, forKey: "recordSystemAudio") }
    }

    var recordMicrophone: Bool {
        get { boolValue("recordMicrophone", false) }
        set { store.set(newValue, forKey: "recordMicrophone") }
    }

    var recordClickHighlight: Bool {
        get { boolValue("recordClickHighlight", false) }
        set { store.set(newValue, forKey: "recordClickHighlight") }
    }

    var recordKeyHUD: Bool {
        get { boolValue("recordKeyHUD", false) }
        set { store.set(newValue, forKey: "recordKeyHUD") }
    }

    var recordCamera: Bool {
        get { boolValue("recordCamera", false) }
        set { store.set(newValue, forKey: "recordCamera") }
    }

    var recordingCountdown: Int {
        get { intValue("recordingCountdown", 0) }
        set { store.set(newValue, forKey: "recordingCountdown") }
    }

    // MARK: - Annotate

    var annotateDefaultColorHex: String {
        get { stringValue("annotateDefaultColorHex", "#FF3B30") }
        set { store.set(newValue, forKey: "annotateDefaultColorHex") }
    }

    var mosaicStyle: String {
        get { stringValue("mosaicStyle", "pixelate") }
        set { store.set(newValue, forKey: "mosaicStyle") }
    }

    var mosaicStrength: Double {
        get { doubleValue("mosaicStrength", 12) }
        set { store.set(newValue, forKey: "mosaicStrength") }
    }

    var keepProjectFile: Bool {
        get { boolValue("keepProjectFile", false) }
        set { store.set(newValue, forKey: "keepProjectFile") }
    }

    var smoothPen: Bool {
        get { boolValue("smoothPen", true) }
        set { store.set(newValue, forKey: "smoothPen") }
    }

    // MARK: - Advanced

    var fileNameTemplate: String {
        get { stringValue("fileNameTemplate", "Shoter {date} {time}") }
        set { store.set(newValue, forKey: "fileNameTemplate") }
    }

    var askFileName: Bool {
        get { boolValue("askFileName", false) }
        set { store.set(newValue, forKey: "askFileName") }
    }

    var retinaSuffix: Bool {
        get { boolValue("retinaSuffix", false) }
        set { store.set(newValue, forKey: "retinaSuffix") }
    }

    var clipboardMode: String {
        get { stringValue("clipboardMode", "both") }
        set { store.set(newValue, forKey: "clipboardMode") }
    }

    var historyRetentionDays: Int {
        get { intValue("historyRetentionDays", 30) }
        set { store.set(newValue, forKey: "historyRetentionDays") }
    }

    var ocrLanguages: String {
        get { stringValue("ocrLanguages", "zh-Hans,en-US") }
        set { store.set(newValue, forKey: "ocrLanguages") }
    }

    var ocrKeepLineBreaks: Bool {
        get { boolValue("ocrKeepLineBreaks", true) }
        set { store.set(newValue, forKey: "ocrKeepLineBreaks") }
    }

    var ocrDetectLinks: Bool {
        get { boolValue("ocrDetectLinks", true) }
        set { store.set(newValue, forKey: "ocrDetectLinks") }
    }

    var allInOneRememberArea: Bool {
        get { boolValue("allInOneRememberArea", true) }
        set { store.set(newValue, forKey: "allInOneRememberArea") }
    }

    var pinCornerRadius: Bool {
        get { boolValue("pinCornerRadius", true) }
        set { store.set(newValue, forKey: "pinCornerRadius") }
    }

    var pinShadow: Bool {
        get { boolValue("pinShadow", true) }
        set { store.set(newValue, forKey: "pinShadow") }
    }

    var pinBorder: Bool {
        get { boolValue("pinBorder", false) }
        set { store.set(newValue, forKey: "pinBorder") }
    }

    var fileCounter: Int {
        get { intValue("fileCounter", 0) }
        set { store.set(newValue, forKey: "fileCounter") }
    }

    // MARK: - 全局快捷键

    static let hotKeyActions: [(action: String, title: String)] = [
        ("fullscreen", "全屏截图"),
        ("area", "区域截图"),
        ("previousArea", "上次区域截图"),
        ("ocr", "截图识别文字 (OCR)"),
        ("scrolling", "滚动长截图"),
        ("record", "录屏开始/停止"),
        ("allInOne", "All-In-One"),
        ("pinClipboard", "贴图（剪贴板）"),
        ("history", "截图历史"),
    ]

    private static func defaultHotKeyBinding(for action: String) -> HotKeyBinding {
        let modifiers = UInt32(optionKey | cmdKey)
        switch action {
        case "fullscreen":
            return HotKeyBinding(keyCode: UInt32(kVK_ANSI_1), modifiers: modifiers, display: "⌥⌘1")
        case "previousArea":
            return HotKeyBinding(keyCode: UInt32(kVK_ANSI_3), modifiers: modifiers, display: "⌥⌘3")
        case "ocr":
            return HotKeyBinding(keyCode: UInt32(kVK_ANSI_T), modifiers: modifiers, display: "⌥⌘T")
        case "scrolling":
            return HotKeyBinding(keyCode: UInt32(kVK_ANSI_L), modifiers: modifiers, display: "⌥⌘L")
        case "record":
            return HotKeyBinding(keyCode: UInt32(kVK_ANSI_R), modifiers: modifiers, display: "⌥⌘R")
        case "allInOne":
            return HotKeyBinding(keyCode: UInt32(kVK_ANSI_A), modifiers: modifiers, display: "⌥⌘A")
        case "pinClipboard":
            return HotKeyBinding(keyCode: UInt32(kVK_ANSI_P), modifiers: modifiers, display: "⌥⌘P")
        case "history":
            return HotKeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: modifiers, display: "⌥⌘H")
        default:
            return HotKeyBinding(keyCode: UInt32(kVK_ANSI_2), modifiers: modifiers, display: "⌥⌘2")
        }
    }

    func hotKeyBinding(for action: String) -> HotKeyBinding {
        if let data = store.data(forKey: "hotkey.\(action)"),
           let binding = try? JSONDecoder().decode(HotKeyBinding.self, from: data) {
            return binding
        }
        return SettingsStore.defaultHotKeyBinding(for: action)
    }

    func setHotKeyBinding(_ binding: HotKeyBinding, for action: String) {
        if let data = try? JSONEncoder().encode(binding) {
            store.set(data, forKey: "hotkey.\(action)")
        }
    }

    func resetWarningFlags() {
        store.removeObject(forKey: "hasRequestedScreenCapture")
    }
}
