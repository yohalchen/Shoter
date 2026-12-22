import AppKit
import Foundation

/// 隐藏桌面图标：在桌面图标层级之上（kCGDesktopIconWindowLevel + 1）
/// 每块屏幕覆盖一张只显示壁纸的窗口，鼠标穿透。
/// 不修改 Finder plist、不重启 Finder，无闪烁、无副作用；
/// 关掉覆盖窗口图标立即回来。
///
/// 注意：覆盖窗口 ignoresMouseEvents，桌面区域的点击仍会穿透到
/// Finder 桌面（图标看不见但仍可点选/右键），这是规格要求的取舍。
final class DesktopIconHider {
    static let shared = DesktopIconHider()

    private(set) var isHidden: Bool = false
    private var windows: [NSWindow] = []

    private init() {
        // 显示器插拔 / 分辨率变化时，若正处于隐藏状态则按新屏幕重建覆盖。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func toggle() {
        setHidden(!isHidden)
    }

    func setHidden(_ hidden: Bool) {
        if hidden {
            // 每次开启都重建，确保壁纸设置（模式/颜色/图片）取最新值。
            rebuildWindows()
            isHidden = true
        } else {
            removeWindows()
            isHidden = false
        }
    }

    // MARK: - 窗口管理

    @objc private func screenParametersChanged() {
        guard isHidden else { return }
        // 屏幕参数通知到达时 NSScreen.screens 可能尚未完全更新，延后一拍重建。
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isHidden else { return }
            self.rebuildWindows()
        }
    }

    private func rebuildWindows() {
        removeWindows()
        let level = NSWindow.Level(
            rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
        )
        for screen in NSScreen.screens {
            let window = DesktopCoverWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.level = level
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            // 覆盖整块屏幕（含菜单栏下方区域），与桌面图标层范围一致。
            window.setFrame(screen.frame, display: false)

            let view = DesktopCoverView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.autoresizingMask = [.width, .height]
            view.coverAppearance = makeAppearance(for: screen)
            window.contentView = view

            window.orderFrontRegardless()
            windows.append(window)
        }
    }

    private func removeWindows() {
        for window in windows {
            window.orderOut(nil)
        }
        windows.removeAll()
    }

    // MARK: - 壁纸外观（SettingsStore.wallpaperMode）

    /// 覆盖窗口的外观：壁纸图 / 纯色 / 渐变。
    enum AppearanceBox {
        case image(NSImage)
        case color(NSColor)
        case gradient(NSColor, NSColor)
    }

    private func makeAppearance(for screen: NSScreen) -> AppearanceBox {
        let settings = SettingsStore.shared
        switch settings.wallpaperMode {
        case "color":
            return .color(color(fromHex: settings.wallpaperColorHex) ?? .systemIndigo)
        case "gradient":
            let base = color(fromHex: settings.wallpaperColorHex) ?? .systemIndigo
            return .gradient(base, base.blended(withFraction: 0.45, of: .black) ?? base)
        case "custom":
            let path = settings.wallpaperImagePath
            if !path.isEmpty, let image = NSImage(contentsOfFile: path) {
                return .image(image)
            }
            return systemWallpaper(for: screen)
        default: // "system"
            return systemWallpaper(for: screen)
        }
    }

    /// 系统当前壁纸：NSWorkspace.desktopImageURL(for:)。
    /// 取不到（个别动态壁纸）时回退到设置颜色，保证桌面不露图标。
    private func systemWallpaper(for screen: NSScreen) -> AppearanceBox {
        if let url = NSWorkspace.shared.desktopImageURL(for: screen),
           let image = NSImage(contentsOf: url) {
            return .image(image)
        }
        let fallback = color(fromHex: SettingsStore.shared.wallpaperColorHex) ?? .systemIndigo
        return .color(fallback)
    }

    /// 解析 "#RRGGBB" / "RRGGBB" / "#RGB" 十六进制颜色。
    private func color(fromHex hex: String) -> NSColor? {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 {
            text = text.map { "\($0)\($0)" }.joined()
        }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                       green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

/// 永不成为 key/main 的桌面覆盖窗口。
private final class DesktopCoverWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 绘制壁纸的覆盖视图：图片按 aspect-fill 居中裁剪铺满，
/// 与系统壁纸默认的填充方式一致。
private final class DesktopCoverView: NSView {
    var coverAppearance: DesktopIconHider.AppearanceBox = .color(.systemIndigo)

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        switch coverAppearance {
        case .color(let color):
            color.setFill()
            bounds.fill()
        case .gradient(let start, let end):
            let gradient = NSGradient(starting: start, ending: end)
            gradient?.draw(in: bounds, angle: -45)
        case .image(let image):
            drawAspectFill(image)
        }
    }

    private func drawAspectFill(_ image: NSImage) {
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else {
            NSColor.systemIndigo.setFill()
            bounds.fill()
            return
        }
        let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let drawnSize = NSSize(width: imageSize.width * scale,
                               height: imageSize.height * scale)
        let drawnRect = NSRect(
            x: bounds.midX - drawnSize.width / 2,
            y: bounds.midY - drawnSize.height / 2,
            width: drawnSize.width,
            height: drawnSize.height
        )
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: drawnRect,
                   from: NSRect(origin: .zero, size: imageSize),
                   operation: .copy,
                   fraction: 1)
    }
}
