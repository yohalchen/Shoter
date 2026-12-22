import AppKit
import SwiftUI

/// 录屏面板：格式、帧率、质量、HEVC、音频源、录制辅助与倒计时。
/// 麦克风/摄像头/按键 HUD 的权限只读状态并旁注，绝不在此弹窗索取。
struct RecordingSettingsView: View {
    @State private var format: String = SettingsStore.shared.recordingFormat
    @State private var fps: Int = SettingsStore.shared.recordingFPS
    @State private var quality: String = SettingsStore.shared.recordingQuality
    @State private var hevc: Bool = SettingsStore.shared.recordingHEVC

    @State private var systemAudio: Bool = SettingsStore.shared.recordSystemAudio
    @State private var microphone: Bool = SettingsStore.shared.recordMicrophone

    @State private var clickHighlight: Bool = SettingsStore.shared.recordClickHighlight
    @State private var keyHUD: Bool = SettingsStore.shared.recordKeyHUD
    @State private var camera: Bool = SettingsStore.shared.recordCamera

    @State private var countdown: Int = SettingsStore.shared.recordingCountdown

    // 只查状态不请求：打开本面板不会触发任何权限弹窗。
    @State private var microphoneGranted: Bool = PermissionsManager.microphoneGranted
    @State private var cameraGranted: Bool = PermissionsManager.cameraGranted
    @State private var accessibilityGranted: Bool = PermissionsManager.accessibilityGranted

    var body: some View {
        Form {
            SettingsPageHeader(
                title: "录屏",
                subtitle: "录制格式、帧率、音频来源与画面辅助效果。",
                systemImage: SettingsTab.recording.systemImage
            )

            Section("格式与质量") {
                Picker("格式", selection: settingsBinding($format) {
                    SettingsStore.shared.recordingFormat = $0
                }) {
                    Text("MP4 视频").tag("mp4")
                    Text("GIF 动图").tag("gif")
                }
                .pickerStyle(.segmented)

                Picker("帧率", selection: settingsBinding($fps) {
                    SettingsStore.shared.recordingFPS = $0
                }) {
                    Text("15 fps").tag(15)
                    Text("24 fps").tag(24)
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                .pickerStyle(.segmented)
                if format == "gif" {
                    SettingsNote("GIF 录制帧率上限为 15 fps、最长 60 秒，以控制文件体积；上方帧率对 MP4 生效。")
                }

                Picker("质量", selection: settingsBinding($quality) {
                    SettingsStore.shared.recordingQuality = $0
                }) {
                    Text("高").tag("high")
                    Text("中").tag("medium")
                    Text("低").tag("low")
                }
                .pickerStyle(.segmented)

                Toggle("HEVC（H.265）编码", isOn: settingsBinding($hevc) {
                    SettingsStore.shared.recordingHEVC = $0
                })
                .disabled(format == "gif")
                SettingsNote(format == "gif"
                    ? "HEVC 仅用于 MP4；GIF 不使用视频编码。"
                    : "HEVC 体积更小但兼容性略差；关闭时使用 H.264。")
            }

            Section("音频") {
                Toggle("录制系统音频", isOn: settingsBinding($systemAudio) {
                    SettingsStore.shared.recordSystemAudio = $0
                })
                Toggle("录制麦克风", isOn: settingsBinding($microphone) {
                    SettingsStore.shared.recordMicrophone = $0
                })
                if microphone && !microphoneGranted {
                    SettingsNote("麦克风尚未授权：录制时会跳过麦克风声音（不会弹窗）。请到「关于 → 权限诊断」授权后再录。")
                } else {
                    SettingsNote("系统音频为电脑内录声音；麦克风用于旁白，两者可同时开启。")
                }
            }

            Section("录制辅助") {
                Toggle("鼠标点击高亮", isOn: settingsBinding($clickHighlight) {
                    SettingsStore.shared.recordClickHighlight = $0
                })
                Toggle("按键屏显（HUD）", isOn: settingsBinding($keyHUD) {
                    SettingsStore.shared.recordKeyHUD = $0
                })
                if keyHUD && !accessibilityGranted {
                    SettingsNote("按键屏显需要辅助功能权限，当前未授权，录制时不会显示（不会弹窗）。请到「关于 → 权限诊断」授权。")
                }
                Toggle("摄像头画中画", isOn: settingsBinding($camera) {
                    SettingsStore.shared.recordCamera = $0
                })
                if camera && !cameraGranted {
                    SettingsNote("摄像头尚未授权：录制时不会出现画中画（不会弹窗）。请到「关于 → 权限诊断」授权后再录。")
                }
            }

            Section("开始录制") {
                Stepper(
                    value: settingsBinding($countdown) {
                        SettingsStore.shared.recordingCountdown = $0
                    },
                    in: 0...10
                ) {
                    HStack {
                        Text("录制倒计时")
                        Spacer()
                        Text(countdown == 0 ? "关闭" : "\(countdown) 秒")
                            .foregroundColor(.secondary)
                    }
                }
                SettingsNote("倒计时期间可整理窗口；归零后正式开始录制。录制文件保存到「通用」面板的默认导出目录。")
            }
        }
        .settingsFormStyle()
        .onAppear {
            // 仅刷新状态读数，不请求权限。
            microphoneGranted = PermissionsManager.microphoneGranted
            cameraGranted = PermissionsManager.cameraGranted
            accessibilityGranted = PermissionsManager.accessibilityGranted
        }
    }
}
