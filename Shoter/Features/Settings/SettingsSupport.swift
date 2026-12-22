import AppKit
import Foundation
import SwiftUI

/// 设置变更通知的统一出口。
/// 任何面板改动 SettingsStore 后都经这里 post `.shoterSettingsChanged`，
/// AppDelegate 据此刷新菜单栏图标显隐等运行时状态。
enum SettingsNotifier {
    static func postChanged() {
        NotificationCenter.default.post(name: .shoterSettingsChanged, object: nil)
    }

    static func postHotKeysChanged() {
        NotificationCenter.default.post(name: .shoterHotKeysChanged, object: nil)
    }
}

/// 把面板内的 `@State` 镜像绑定到 SettingsStore：
/// 读走本地 State（保证 SwiftUI 立即刷新），写时同步落盘并广播设置变更。
/// SettingsStore 不是 ObservableObject，所以不能直接把它的属性做成 Binding，
/// 否则控件会因为没有状态变化而弹回旧值。
func settingsBinding<Value>(
    _ state: Binding<Value>,
    apply: @escaping (Value) -> Void
) -> Binding<Value> {
    Binding(
        get: { state.wrappedValue },
        set: { newValue in
            state.wrappedValue = newValue
            apply(newValue)
            SettingsNotifier.postChanged()
        }
    )
}

/// Color 与 "#RRGGBB" 十六进制字符串互转，供壁纸颜色、标注默认色等设置使用。
/// 命名加 Settings 前缀，避免与其它模块的颜色工具符号冲突。
enum SettingsColorHex {
    /// 解析 "#RRGGBB" / "RRGGBB"；格式不合法时回退到品牌靛蓝 #5856D6。
    static func color(fromHex hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else {
            return Color(red: 0x58 / 255.0, green: 0x56 / 255.0, blue: 0xD6 / 255.0)
        }
        return Color(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }

    /// 转成 "#RRGGBB"（大写）。经 NSColor 转到 sRGB 色彩空间再取分量，
    /// 避免 ColorPicker 给出的非 sRGB 颜色分量失真。
    static func hex(from color: Color) -> String {
        let nsColor = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)
        let red = Int((nsColor.redComponent * 255).rounded())
        let green = Int((nsColor.greenComponent * 255).rounded())
        let blue = Int((nsColor.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}

enum SettingsPalette {
    static let accent = Color(red: 0.49, green: 0.21, blue: 0.90)
    static let pink = Color(red: 0.99, green: 0.18, blue: 0.69)
    static let wash = LinearGradient(colors: [accent.opacity(0.12), .clear, pink.opacity(0.08)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
    static let lens = LinearGradient(colors: [Color(red: 0.67, green: 0.43, blue: 1),
                                               accent, pink],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct SettingsAppIcon: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
            .shadow(color: SettingsPalette.accent.opacity(0.22), radius: 4, y: 2)
            .accessibilityHidden(true)
    }
}

/// 面板顶部的标题 + 一句说明，9 个面板共用，保证视觉一致。
struct SettingsPageHeader: View {
    let title: String
    let subtitle: String
    let systemImage: String

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(SettingsPalette.lens)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.86), .white.opacity(0.08)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
                }
                .shadow(color: SettingsPalette.accent.opacity(0.24), radius: 4, y: 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.vertical, 7)
        .listRowBackground(SettingsPalette.wash)
    }
}

/// Form 内的灰色小字说明行。
struct SettingsNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 标签在左、当前值在右的一行（滑杆/步进器上方展示数值用）。
struct SettingsValueRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .font(.system(.body, design: .monospaced))
        }
    }
}

/// 权限状态圆点 + 已授权/未授权文字，权限页与关于页摘要共用。
struct SettingsPermissionDot: View {
    let granted: Bool

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(granted ? Color.green : Color.orange)
                .frame(width: 10, height: 10)
            Text(granted ? "已授权" : "未授权")
                .foregroundColor(granted ? .green : .orange)
                .fontWeight(.medium)
        }
    }
}

extension View {
    /// 设置面板统一的 Form 样式：分组卡片 + 占满详情区。
    func settingsFormStyle() -> some View {
        self
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
