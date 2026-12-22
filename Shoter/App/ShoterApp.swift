import AppKit

/// Shoter 入口。纯 AppKit 生命周期（LSUIElement 菜单栏常驻），
/// SwiftUI 只用于设置窗口与 Quick Access 卡片内容。
@main
struct ShoterApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        #if DEBUG
        // 仅供截图验收 Dock 图标，正常启动仍为菜单栏应用。
        app.setActivationPolicy(CommandLine.arguments.contains("--demo-dock") ? .regular : .accessory)
        #else
        app.setActivationPolicy(.accessory)
        #endif
        app.run()
    }
}
