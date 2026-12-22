import AppKit
import Foundation

enum CardSide: String, CaseIterable, Identifiable {
    case left
    case right
    var id: String { rawValue }
    var title: String { self == .left ? "左下角" : "右下角" }
}

/// 界面语言：默认简体中文，可在设置→通用切换为 English。
/// 当前覆盖菜单栏菜单与 Quick Access 小卡片；编辑器/设置其余界面
/// 仍为中文硬编码，全界面 i18n 待后续（见 HANDOFF_TO_CODEX.md）。
enum UILanguage: String, CaseIterable, Identifiable {
    case zh
    case en
    var id: String { rawValue }
    var title: String { self == .zh ? "简体中文" : "English" }
    /// 按当前语言取文案：zh 中文，en 英文。
    func text(_ zh: String, _ en: String) -> String { self == .zh ? zh : en }
}

/// Phase 1 的本地偏好（UserDefaults）。无账号、无联网、无遥测。
final class SettingsStore {
    static let shared = SettingsStore()
    private let defaults = UserDefaults.standard

    private init() {}

    /// 界面语言，默认简体中文；切换后经 .shoterSettingsChanged 立即重建菜单。
    var uiLanguage: UILanguage {
        get { UILanguage(rawValue: defaults.string(forKey: "uiLanguage") ?? "zh") ?? .zh }
        set { defaults.set(newValue.rawValue, forKey: "uiLanguage") }
    }

    var cardSide: CardSide {
        get { CardSide(rawValue: defaults.string(forKey: "cardSide") ?? "left") ?? .left }
        set { defaults.set(newValue.rawValue, forKey: "cardSide") }
    }

    /// Save 按钮默认保存目录，默认 ~/Pictures/Shoter。
    var saveDirectory: URL {
        get {
            if let path = defaults.string(forKey: "saveDirectoryPath"), !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
            return pictures.appendingPathComponent("Shoter", isDirectory: true)
        }
        set { defaults.set(newValue.path, forKey: "saveDirectoryPath") }
    }

    /// 上次区域截图的矩形（全局 Cocoa 坐标）与显示器 ID，供 Capture Previous Area 使用。
    var previousArea: (rect: NSRect, displayID: CGDirectDisplayID)? {
        get {
            guard let s = defaults.string(forKey: "previousAreaRect") else { return nil }
            let rect = NSRectFromString(s)
            guard rect.width > 1, rect.height > 1 else { return nil }
            let displayID = CGDirectDisplayID(defaults.integer(forKey: "previousAreaDisplayID"))
            return (rect, displayID)
        }
        set {
            if let value = newValue {
                defaults.set(NSStringFromRect(value.rect), forKey: "previousAreaRect")
                defaults.set(Int(value.displayID), forKey: "previousAreaDisplayID")
            } else {
                defaults.removeObject(forKey: "previousAreaRect")
                defaults.removeObject(forKey: "previousAreaDisplayID")
            }
        }
    }

    /// 是否已经向系统请求过屏幕录制权限（避免反复弹窗）。
    var hasRequestedScreenCapture: Bool {
        get { defaults.bool(forKey: "hasRequestedScreenCapture") }
        set { defaults.set(newValue, forKey: "hasRequestedScreenCapture") }
    }
}
