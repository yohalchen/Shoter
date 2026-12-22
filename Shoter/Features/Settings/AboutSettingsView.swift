import AppKit
import SwiftUI

/// 关于页：版本（读 Bundle）、Bundle ID、功能说明、
/// 权限诊断摘要与进入权限页的入口、URL Scheme 概览。
struct AboutSettingsView: View {
    /// 由 SettingsView 注入：切到非侧边栏的权限诊断内容页。
    var onOpenPermissions: (() -> Void)? = nil

    // 只读状态，打开本页不触发任何权限弹窗。
    @State private var screenCaptureGranted: Bool = PermissionsManager.screenCaptureGranted
    @State private var accessibilityGranted: Bool = PermissionsManager.accessibilityGranted
    @State private var microphoneGranted: Bool = PermissionsManager.microphoneGranted
    @State private var cameraGranted: Bool = PermissionsManager.cameraGranted

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.4.1"
    }

    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    private var bundleID: String {
        Bundle.main.bundleIdentifier ?? "com.local.shoter"
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    SettingsAppIcon(size: 76)
                    Text("Shoter")
                        .font(.title.bold())
                    Text("版本 \(version)（构建 \(build)）")
                        .foregroundColor(.secondary)
                    Text("Bundle ID：\(bundleID)（Developer By YOHAL）")
                        .font(.system(.body, design: .monospaced))
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.center)
                    Link("官网 · yohal.cn/software/shoter",
                         destination: URL(string: "https://yohal.cn/software/shoter")!)
                        .font(.callout)
                    Text("完全本地的截图、标注与录屏工具：无账号、无云上传、无遥测，所有处理都在本机离线完成。")
                        .multilineTextAlignment(.center)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section("功能概览") {
                featureRow("camera.viewfinder", "截图", "区域 / 全屏 / 窗口 / 上次区域 / 定时，Quick Access 悬浮卡片")
                featureRow("pencil.tip.crop.circle", "标注", "12 项工具、背景美化、隐私打码、.shoter 工程文件")
                featureRow("text.viewfinder", "OCR 与长截图", "离线识别文字与二维码、滚动拼接长图")
                featureRow("record.circle", "录屏", "MP4（H.264/HEVC）与 GIF、系统音频与麦克风、轻量剪辑")
                featureRow("pin", "贴图与历史", "桌面置顶贴图、本地截图历史浏览器")
            }

            Section("权限诊断摘要") {
                permissionSummaryRow("屏幕录制", granted: screenCaptureGranted)
                permissionSummaryRow("辅助功能", granted: accessibilityGranted)
                permissionSummaryRow("麦克风", granted: microphoneGranted)
                permissionSummaryRow("摄像头", granted: cameraGranted)
                HStack {
                    Button("打开权限诊断页") { onOpenPermissions?() }
                    Spacer()
                    Button("刷新状态") { refreshPermissions() }
                }
                SettingsNote("这里只显示状态、不会弹窗索取；请求权限或跳转系统设置请进入权限诊断页操作。")
            }

            Section("URL Scheme") {
                Text("shoter://capture-area · shoter://ocr · shoter://record · shoter://all-in-one 等，完整列表与复制按钮在「高级」面板。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .settingsFormStyle()
        .onAppear { refreshPermissions() }
    }

    private func featureRow(_ systemImage: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundColor(Color(red: 0x58 / 255.0, green: 0x56 / 255.0, blue: 0xD6 / 255.0))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    private func permissionSummaryRow(_ title: String, granted: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            SettingsPermissionDot(granted: granted)
        }
    }

    private func refreshPermissions() {
        screenCaptureGranted = PermissionsManager.screenCaptureGranted
        accessibilityGranted = PermissionsManager.accessibilityGranted
        microphoneGranted = PermissionsManager.microphoneGranted
        cameraGranted = PermissionsManager.cameraGranted
    }
}
