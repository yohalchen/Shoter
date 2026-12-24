import AppKit
import SwiftUI

/// 标注面板：默认颜色、打码样式与强度、工程文件保留、画笔平滑。
struct AnnotateSettingsView: View {
    @State private var defaultColor: Color = SettingsColorHex.color(
        fromHex: SettingsStore.shared.annotateDefaultColorHex
    )
    @State private var mosaicStyle: String = SettingsStore.shared.mosaicStyle
    @State private var mosaicStrength: Double = SettingsStore.shared.mosaicStrength
    @State private var keepProjectFile: Bool = SettingsStore.shared.keepProjectFile
    @State private var smoothPen: Bool = SettingsStore.shared.smoothPen

    var body: some View {
        Form {
            SettingsPageHeader(
                title: "标注",
                subtitle: "标注编辑器的默认颜色、打码效果与工程文件选项。",
                systemImage: SettingsTab.annotate.systemImage
            )

            Section("默认颜色") {
                HStack {
                    ColorPicker("标注默认颜色", selection: settingsBinding($defaultColor) {
                        SettingsStore.shared.annotateDefaultColorHex = SettingsColorHex.hex(from: $0)
                    }, supportsOpacity: false)
                    Spacer()
                    Text(SettingsColorHex.hex(from: defaultColor))
                        .font(.system(.body, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                SettingsNote("新打开标注编辑器时矩形、箭头、文本等工具的初始颜色；在编辑器内改色只影响当前图片。")
            }

            Section("隐私打码") {
                Picker("打码样式", selection: settingsBinding($mosaicStyle) {
                    SettingsStore.shared.mosaicStyle = $0
                }) {
                    Text("像素马赛克").tag("pixelate")
                    Text("高斯模糊").tag("blur")
                    Text("纯色遮挡").tag("solid")
                }
                .pickerStyle(.segmented)

                SettingsValueRow(
                    title: "打码强度",
                    value: "\(Int(mosaicStrength.rounded()))"
                )
                Slider(
                    value: settingsBinding($mosaicStrength) {
                        SettingsStore.shared.mosaicStrength = $0
                    },
                    in: 2...48,
                    step: 1
                ) {
                    Text("打码强度")
                } minimumValueLabel: {
                    Text("弱").font(.caption).foregroundColor(.secondary)
                } maximumValueLabel: {
                    Text("强").font(.caption).foregroundColor(.secondary)
                }
                .disabled(mosaicStyle == "solid")
                SettingsNote("马赛克与模糊用于弱化细节。敏感内容建议用纯色遮挡，检查导出图片后再分享。工程文件保留原图。")
            }

            Section("工程与画笔") {
                Toggle("保留 .shoter 工程文件", isOn: settingsBinding($keepProjectFile) {
                    SettingsStore.shared.keepProjectFile = $0
                })
                SettingsNote("保存标注结果时同时保留可二次编辑的工程文件（原图 + 矢量图层），之后可重新打开修改。")
                Toggle("画笔自动平滑", isOn: settingsBinding($smoothPen) {
                    SettingsStore.shared.smoothPen = $0
                })
                SettingsNote("自由画笔与荧光笔的路径做曲线平滑，手绘线条不锯齿；关闭则按原始轨迹绘制。")
            }
        }
        .settingsFormStyle()
    }
}
