import AppKit
import SwiftUI

/// Quick Access 面板：卡片位置、大小、自动关闭与拖拽后行为。
struct QuickAccessSettingsView: View {
    @State private var cardSide: CardSide = SettingsStore.shared.cardSide
    @State private var cardScale: Double = SettingsStore.shared.cardScale
    @State private var closeAfterDrag: Bool = SettingsStore.shared.cardCloseAfterDrag

    var body: some View {
        Form {
            SettingsPageHeader(
                title: "悬浮卡片",
                subtitle: "截图/录屏完成后悬浮卡片的出现位置、大小与关闭方式。",
                systemImage: SettingsTab.quickAccess.systemImage
            )

            Section("位置") {
                Picker("出现位置", selection: settingsBinding($cardSide) {
                    SettingsStore.shared.cardSide = $0
                }) {
                    ForEach(CardSide.allCases) { side in
                        Text(side.title).tag(side)
                    }
                }
                .pickerStyle(.segmented)
                SettingsNote("卡片贴在屏幕底部对应一侧，多张卡片纵向堆叠；不抢占当前应用的输入焦点。")
            }

            Section("卡片大小") {
                SettingsValueRow(
                    title: "缩放比例",
                    value: String(format: "%.2f×", cardScale)
                )
                Slider(
                    value: settingsBinding($cardScale) {
                        SettingsStore.shared.cardScale = $0
                    },
                    in: 0.7...1.4,
                    step: 0.05
                ) {
                    Text("卡片大小")
                } minimumValueLabel: {
                    Text("小").font(.caption).foregroundColor(.secondary)
                } maximumValueLabel: {
                    Text("大").font(.caption).foregroundColor(.secondary)
                }
                SettingsNote("1.00× 为默认大小；预览图始终以 1.2× 放大居中裁剪，悬停时显示操作按钮。")
            }

            Section("自动关闭") {
                SettingsNote("每张卡片闲置 1 分钟后关闭，未保存的截图会被放弃。复制、保存或拖拽会重新计时。关闭卡片不会删除已经保存的文件。")
            }

            Section("拖拽") {
                Toggle("拖拽后关闭卡片", isOn: settingsBinding($closeAfterDrag) {
                    SettingsStore.shared.cardCloseAfterDrag = $0
                })
                SettingsNote("把卡片拖到微信、Slack、Finder 等应用后自动关闭；关闭此项则拖拽后卡片保留。")
            }
        }
        .settingsFormStyle()
    }
}
