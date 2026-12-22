import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 壁纸面板：隐藏桌面图标与窗口截图时使用的背景来源。
/// 模式 system/color/gradient/custom 真绑定 SettingsStore。
struct WallpaperSettingsView: View {
    @State private var mode: String = SettingsStore.shared.wallpaperMode
    @State private var color: Color = SettingsColorHex.color(
        fromHex: SettingsStore.shared.wallpaperColorHex
    )
    @State private var imagePath: String = SettingsStore.shared.wallpaperImagePath

    var body: some View {
        Form {
            SettingsPageHeader(
                title: "壁纸",
                subtitle: "隐藏桌面图标、窗口截图带背景时使用的背景来源。",
                systemImage: SettingsTab.wallpaper.systemImage
            )

            Section("背景模式") {
                Picker("模式", selection: settingsBinding($mode) {
                    SettingsStore.shared.wallpaperMode = $0
                }) {
                    Text("系统当前壁纸").tag("system")
                    Text("纯色").tag("color")
                    Text("渐变").tag("gradient")
                    Text("自定义图片").tag("custom")
                }
                .pickerStyle(.radioGroup)
                SettingsNote("「系统当前壁纸」跟随 macOS 桌面壁纸；纯色/渐变用下方所选颜色（渐变以该颜色为起点自动生成）；自定义图片用所选文件铺满背景。")
            }

            if mode == "color" || mode == "gradient" {
                Section(mode == "gradient" ? "渐变起始颜色" : "纯色颜色") {
                    HStack {
                        ColorPicker("颜色", selection: settingsBinding($color) {
                            SettingsStore.shared.wallpaperColorHex = SettingsColorHex.hex(from: $0)
                        }, supportsOpacity: false)
                        Spacer()
                        Text(SettingsColorHex.hex(from: color))
                            .font(.system(.body, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    // 预览条：纯色直接平铺，渐变示意由所选色向深色过渡。
                    RoundedRectangle(cornerRadius: 8)
                        .fill(previewFill)
                        .frame(height: 56)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.secondary.opacity(0.3), lineWidth: 0.5)
                        )
                }
            }

            if mode == "custom" {
                Section("自定义图片") {
                    HStack {
                        Text(imagePath.isEmpty ? "尚未选择图片" : imagePath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("选择图片…") { chooseImage() }
                        if !imagePath.isEmpty {
                            Button("清除") {
                                imagePath = ""
                                SettingsStore.shared.wallpaperImagePath = ""
                                SettingsNotifier.postChanged()
                            }
                        }
                    }
                    if let preview = customPreviewImage {
                        Image(nsImage: preview)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(height: 120)
                            .clipped()
                            .cornerRadius(8)
                    } else if !imagePath.isEmpty {
                        SettingsNote("所选文件不存在或无法读取，将回退为系统壁纸。请重新选择图片。")
                    }
                }
            }

            Section("用途说明") {
                SettingsNote("该背景用于两处：一是「截图时隐藏桌面图标」时覆盖桌面图标的壁纸层；二是窗口截图开启「壁纸背景」时垫在窗口四周（见「截图」面板）。修改后立即生效，不需要重启。")
            }
        }
        .settingsFormStyle()
    }

    private var previewFill: LinearGradient {
        if mode == "gradient" {
            return LinearGradient(
                colors: [color, color.opacity(0.45)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        return LinearGradient(colors: [color, color], startPoint: .top, endPoint: .bottom)
    }

    private var customPreviewImage: NSImage? {
        guard !imagePath.isEmpty else { return nil }
        return NSImage(contentsOfFile: imagePath)
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            imagePath = url.path
            SettingsStore.shared.wallpaperImagePath = url.path
            SettingsNotifier.postChanged()
        }
    }
}
