import AppKit
import SwiftUI

/// 权限诊断页（非侧边栏内容页，从「关于」进入或 show(tab: .permissions)）。
/// 四项权限：状态圆点 + 说明 + 请求/打开系统设置/刷新。
/// 打开本页只查状态；只有用户点「请求权限」才真正请求，绝不自动弹窗。
struct PermissionsSettingsView: View {
    @State private var screenCaptureGranted: Bool = PermissionsManager.screenCaptureGranted
    @State private var accessibilityGranted: Bool = PermissionsManager.accessibilityGranted
    @State private var microphoneGranted: Bool = PermissionsManager.microphoneGranted
    @State private var cameraGranted: Bool = PermissionsManager.cameraGranted

    var body: some View {
        Form {
            SettingsPageHeader(
                title: "权限诊断",
                subtitle: "逐项查看授权状态。只有点击「请求权限」时才会向系统申请。",
                systemImage: SettingsTab.permissions.systemImage
            )

            Section("屏幕录制（截图与录屏必需）") {
                statusRow(
                    title: "屏幕录制",
                    granted: screenCaptureGranted,
                    detail: "区域/全屏/窗口截图、滚动长截图与录屏都需要此权限。授权后如未生效，请退出并重新打开 Shoter。"
                )
                HStack {
                    Button("请求权限") {
                        PermissionsManager.requestScreenCapture()
                        refresh()
                    }
                    Button("打开系统设置") {
                        PermissionsManager.openScreenCaptureSettings()
                    }
                    Spacer()
                }
            }

            Section("辅助功能（自动滚动与按键屏显）") {
                statusRow(
                    title: "辅助功能",
                    granted: accessibilityGranted,
                    detail: "滚动长截图的自动滚动、录屏按键 HUD 需要此权限。全局快捷键不需要辅助功能，未授权不影响截图本身。"
                )
                HStack {
                    Button("请求权限") {
                        PermissionsManager.requestAccessibility()
                        refresh()
                    }
                    Button("打开系统设置") {
                        PermissionsManager.openAccessibilitySettings()
                    }
                    Spacer()
                }
            }

            Section("麦克风（录屏旁白，可选）") {
                statusRow(
                    title: "麦克风",
                    granted: microphoneGranted,
                    detail: "仅在录屏开启「录制麦克风」时使用。未授权时录屏会跳过麦克风声音，不会中途弹窗。"
                )
                HStack {
                    Button("请求权限") {
                        PermissionsManager.requestMicrophone { _ in
                            DispatchQueue.main.async { refresh() }
                        }
                    }
                    Button("打开系统设置") {
                        PermissionsManager.openMicrophoneSettings()
                    }
                    Spacer()
                }
            }

            Section("摄像头（录屏画中画，可选）") {
                statusRow(
                    title: "摄像头",
                    granted: cameraGranted,
                    detail: "仅在录屏开启「摄像头画中画」时使用。未授权时录屏不显示画中画，不会中途弹窗。"
                )
                HStack {
                    Button("请求权限") {
                        PermissionsManager.requestCamera { _ in
                            DispatchQueue.main.async { refresh() }
                        }
                    }
                    Button("打开系统设置") {
                        PermissionsManager.openCameraSettings()
                    }
                    Spacer()
                }
            }

            Section {
                HStack {
                    SettingsNote("在系统设置里改完授权后，回到这里点「刷新状态」确认。")
                    Spacer()
                    Button("刷新状态") { refresh() }
                }
            }
        }
        .settingsFormStyle()
        .onAppear { refresh() }
    }

    private func statusRow(title: String, granted: Bool, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title)
                Spacer()
                SettingsPermissionDot(granted: granted)
            }
            Text(detail)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 只读刷新四项状态，不请求任何权限。
    private func refresh() {
        screenCaptureGranted = PermissionsManager.screenCaptureGranted
        accessibilityGranted = PermissionsManager.accessibilityGranted
        microphoneGranted = PermissionsManager.microphoneGranted
        cameraGranted = PermissionsManager.cameraGranted
    }
}
