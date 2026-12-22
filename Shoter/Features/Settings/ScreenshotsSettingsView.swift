import AppKit
import SwiftUI

/// 截图面板：输出格式与质量、Retina 缩放、边框、鼠标指针、
/// 窗口截图 padding/阴影/壁纸背景、定时秒数。
struct ScreenshotsSettingsView: View {
    @State private var imageFormat: String = SettingsStore.shared.imageFormat
    @State private var jpegQuality: Double = SettingsStore.shared.jpegQuality
    @State private var retinaScaleTo1x: Bool = SettingsStore.shared.retinaScaleTo1x
    @State private var addBorder: Bool = SettingsStore.shared.addBorder
    @State private var showCursor: Bool = SettingsStore.shared.showCursorInCapture

    @State private var windowPadding: Double = SettingsStore.shared.windowCapturePadding
    @State private var windowShadow: Bool = SettingsStore.shared.windowCaptureShadow
    @State private var windowWallpaper: Bool = SettingsStore.shared.windowCaptureWallpaper

    @State private var selfTimerSeconds: Int = SettingsStore.shared.selfTimerSeconds

    var body: some View {
        Form {
            SettingsPageHeader(
                title: "截图",
                subtitle: "截图的输出格式、尺寸处理与窗口截图外观。",
                systemImage: SettingsTab.screenshots.systemImage
            )

            Section("输出格式") {
                Picker("格式", selection: settingsBinding($imageFormat) {
                    SettingsStore.shared.imageFormat = $0
                }) {
                    Text("PNG（无损）").tag("png")
                    Text("JPG（体积小）").tag("jpg")
                    Text("TIFF").tag("tiff")
                }
                .pickerStyle(.segmented)

                SettingsValueRow(
                    title: "JPEG 质量",
                    value: "\(Int((jpegQuality * 100).rounded()))%"
                )
                Slider(
                    value: settingsBinding($jpegQuality) {
                        SettingsStore.shared.jpegQuality = $0
                    },
                    in: 0.1...1.0,
                    step: 0.05
                ) {
                    Text("JPEG 质量")
                } minimumValueLabel: {
                    Text("小").font(.caption).foregroundColor(.secondary)
                } maximumValueLabel: {
                    Text("清晰").font(.caption).foregroundColor(.secondary)
                }
                .disabled(imageFormat != "jpg")
                SettingsNote(imageFormat == "jpg"
                    ? "质量越高越清晰、文件越大；90% 适合大多数场景。"
                    : "JPEG 质量仅在格式为 JPG 时生效。")
            }

            Section("尺寸与画面") {
                Toggle("Retina 缩放到 1x", isOn: settingsBinding($retinaScaleTo1x) {
                    SettingsStore.shared.retinaScaleTo1x = $0
                })
                SettingsNote("把 Retina 截图的像素尺寸减半，文件更小、贴进文档时大小更合适；关闭则保留原始像素。")
                Toggle("添加 1px 边框", isOn: settingsBinding($addBorder) {
                    SettingsStore.shared.addBorder = $0
                })
                Toggle("显示鼠标指针", isOn: settingsBinding($showCursor) {
                    SettingsStore.shared.showCursorInCapture = $0
                })
            }

            Section("窗口截图") {
                SettingsValueRow(
                    title: "四周留白（Padding）",
                    value: "\(Int(windowPadding.rounded())) pt"
                )
                Slider(
                    value: settingsBinding($windowPadding) {
                        SettingsStore.shared.windowCapturePadding = $0
                    },
                    in: 0...120,
                    step: 4
                ) {
                    Text("窗口截图留白")
                } minimumValueLabel: {
                    Text("0").font(.caption).foregroundColor(.secondary)
                } maximumValueLabel: {
                    Text("120").font(.caption).foregroundColor(.secondary)
                }
                Toggle("窗口阴影", isOn: settingsBinding($windowShadow) {
                    SettingsStore.shared.windowCaptureShadow = $0
                })
                Toggle("壁纸背景", isOn: settingsBinding($windowWallpaper) {
                    SettingsStore.shared.windowCaptureWallpaper = $0
                })
                SettingsNote("留白区域垫上「壁纸」面板所选背景；关闭壁纸背景且留白为 0 时，窗口外为透明。按住 ⇧ 截图可临时切换透明背景。")
                Button("恢复窗口截图默认") {
                    windowPadding = 0
                    windowShadow = false
                    windowWallpaper = false
                    SettingsStore.shared.windowCapturePadding = 0
                    SettingsStore.shared.windowCaptureShadow = false
                    SettingsStore.shared.windowCaptureWallpaper = false
                    SettingsNotifier.postChanged()
                }
            }

            Section("定时截图") {
                Stepper(
                    value: settingsBinding($selfTimerSeconds) {
                        SettingsStore.shared.selfTimerSeconds = $0
                    },
                    in: 0...30
                ) {
                    HStack {
                        Text("倒计时")
                        Spacer()
                        Text(selfTimerSeconds == 0 ? "关闭" : "\(selfTimerSeconds) 秒")
                            .foregroundColor(.secondary)
                    }
                }
                SettingsNote("定时截图触发后先显示倒计时 HUD，方便打开菜单或悬停状态再截。")
            }
        }
        .settingsFormStyle()
    }
}
