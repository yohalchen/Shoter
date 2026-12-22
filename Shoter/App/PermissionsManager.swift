import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Phase 1 权限诊断：只真正需要「屏幕录制」。
/// 全局快捷键用 Carbon RegisterEventHotKey，不需要辅助功能权限，
/// 所以辅助功能在这里仅显示状态、不索取（后续 Phase 需要时再说）。
enum PermissionsManager {
    static var screenCaptureGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    static var accessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    /// 向系统请求屏幕录制权限。系统只会在首次真正弹窗，之后直接返回当前状态。
    @discardableResult
    static func requestScreenCapture() -> Bool {
        SettingsStore.shared.hasRequestedScreenCapture = true
        return CGRequestScreenCaptureAccess()
    }

    static func openScreenCaptureSettings() {
        openPrivacySettings(anchor: "Privacy_ScreenCapture")
    }

    static func openAccessibilitySettings() {
        openPrivacySettings(anchor: "Privacy_Accessibility")
    }

    private static func openPrivacySettings(anchor: String) {
        let urlString = "x-apple.systempreferences:com.apple.preference.security?\(anchor)"
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}
