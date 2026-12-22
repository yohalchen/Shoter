import AppKit
import Foundation
import SwiftUI

/// 设置窗口控制器（单例复用）。
/// 菜单栏应用没有常规窗口层级，打开时需主动激活 App 并把窗口提到最前。
/// 窗口约 820×560，可缩放；重复 show(tab:) 只切换面板、不新建窗口。
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    private init() {}

    func show(tab: SettingsTab = .general) {
        if let window {
            // 已打开：重建内容以切到指定面板，保留用户当前窗口大小与位置。
            window.contentView = NSHostingView(rootView: SettingsView(selectedTab: tab))
            window.title = "Shoter 设置"
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingView(rootView: SettingsView(selectedTab: tab))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Shoter 设置"
        window.contentView = hosting
        window.minSize = NSSize(width: 720, height: 480)
        // 关窗后保留实例，下次 show 直接复用（单例语义）。
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
