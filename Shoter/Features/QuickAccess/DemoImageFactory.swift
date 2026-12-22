import AppKit
import Foundation

#if DEBUG
/// DEBUG 验收用示例图：程序化生成的渐变 + 几何图形 + 文字，
/// 这样在屏幕录制权限授予前也能验收卡片 1.2x 放大、悬停模糊与按钮位置。
enum DemoImageFactory {
    static func makeDemoImage() -> NSImage {
        let size = NSSize(width: 960, height: 540)
        let image = NSImage(size: size)
        image.lockFocus()

        // 靛蓝 -> 青色渐变背景
        let gradient = NSGradient(colors: [
            NSColor(calibratedRed: 0x58 / 255.0, green: 0x56 / 255.0, blue: 0xD6 / 255.0, alpha: 1),
            NSColor(calibratedRed: 0x0E / 255.0, green: 0xA5 / 255.0, blue: 0xE9 / 255.0, alpha: 1),
        ])
        gradient?.draw(in: NSRect(origin: .zero, size: size), angle: -35)

        // 半透明圆与取景框，方便看出 1.2x 裁剪与模糊效果
        NSColor.white.withAlphaComponent(0.22).setFill()
        NSBezierPath(ovalIn: NSRect(x: 620, y: 260, width: 300, height: 300)).fill()
        NSColor.white.withAlphaComponent(0.16).setFill()
        NSBezierPath(ovalIn: NSRect(x: 60, y: 40, width: 200, height: 200)).fill()

        NSColor.white.withAlphaComponent(0.9).setStroke()
        let frame = NSBezierPath(roundedRect: NSRect(x: 330, y: 150, width: 300, height: 240), xRadius: 24, yRadius: 24)
        frame.lineWidth = 6
        frame.stroke()
        NSBezierPath(ovalIn: NSRect(x: 430, y: 220, width: 100, height: 100)).stroke()

        let title = "Shoter Demo"
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 54, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        (title as NSString).draw(at: NSPoint(x: 64, y: 420), withAttributes: titleAttributes)

        let subtitle = "960 × 540 · Quick Access 1.2x preview"
        let subtitleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 26, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.85),
        ]
        (subtitle as NSString).draw(at: NSPoint(x: 66, y: 372), withAttributes: subtitleAttributes)

        image.unlockFocus()
        return image
    }
}
#endif
