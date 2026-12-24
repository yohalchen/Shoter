import AppKit
import ServiceManagement
import SwiftUI

/// 通用面板：开机自启、菜单栏图标、隐藏桌面图标、快门音效、
/// 默认导出目录、After Capture 动作矩阵。全部真绑定 SettingsStore。
struct GeneralSettingsView: View {
    @State private var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?

    @State private var uiLanguage: String = SettingsStore.shared.uiLanguage.rawValue
    @State private var showMenuBarIcon: Bool = SettingsStore.shared.showMenuBarIcon
    @State private var hideDesktopIcons: Bool = SettingsStore.shared.hideDesktopIconsOnCapture
    @State private var playShutterSound: Bool = SettingsStore.shared.playShutterSound
    @State private var shutterSoundName: String = SettingsStore.shared.shutterSoundName
    @State private var saveDirectoryPath: String = SettingsStore.shared.saveDirectory.path

    @State private var afterShowCard: Bool = SettingsStore.shared.afterCaptureShowCard
    @State private var afterCopy: Bool = SettingsStore.shared.afterCaptureCopy
    @State private var afterSave: Bool = SettingsStore.shared.afterCaptureSave
    @State private var afterOpenEditor: Bool = SettingsStore.shared.afterCaptureOpenEditor

    /// 系统自带提示音（/System/Library/Sounds），用 NSSound 按名播放。
    private let shutterSounds = ["Tink", "Pop", "Glass", "Ping"]

    var body: some View {
        Form {
            SettingsPageHeader(
                title: "通用",
                subtitle: "启动、菜单栏、快门音效与截图后的默认动作。",
                systemImage: SettingsTab.general.systemImage
            )

            Section("界面语言 / Language") {
                Picker("界面语言 / Language", selection: settingsBinding($uiLanguage) {
                    SettingsStore.shared.uiLanguage = UILanguage(rawValue: $0) ?? .zh
                }) {
                    ForEach(UILanguage.allCases) { language in
                        Text(language.title).tag(language.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                SettingsNote("语言切换仅影响菜单栏和悬浮卡片。 / Applies to the menu and floating cards.")
            }

            Section("启动与菜单栏") {
                Toggle("开机自启", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        setLaunchAtLogin(enabled)
                    }
                if let launchError {
                    Text(launchError)
                        .font(.caption)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Toggle("显示菜单栏图标", isOn: settingsBinding($showMenuBarIcon) {
                    SettingsStore.shared.showMenuBarIcon = $0
                })
                SettingsNote("隐藏菜单栏图标后，可用全局快捷键或再次打开 Shoter 进入设置；设置变更会立即生效。")
                Toggle("截图时隐藏桌面图标", isOn: settingsBinding($hideDesktopIcons) {
                    SettingsStore.shared.hideDesktopIconsOnCapture = $0
                })
                SettingsNote("截图/录屏期间用壁纸覆盖桌面图标（不修改 Finder 设置），背景取自「壁纸」面板。")
            }

            Section("快门音效") {
                Toggle("播放快门音效", isOn: settingsBinding($playShutterSound) {
                    SettingsStore.shared.playShutterSound = $0
                })
                HStack {
                    Picker("音效", selection: settingsBinding($shutterSoundName) {
                        SettingsStore.shared.shutterSoundName = $0
                    }) {
                        ForEach(shutterSounds, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    .disabled(!playShutterSound)
                    Button("试听") { previewSound() }
                }
                SettingsNote("试听不受上方开关影响，点一下即可听到当前所选音效。")
            }

            Section("默认导出目录") {
                HStack {
                    Text(saveDirectoryPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("选择…") { chooseSaveDirectory() }
                }
                SettingsNote("截图与录屏默认保存在此。按住 ⌥ 点击卡片上的保存按钮可临时更换位置。")
            }

            Section("截图之后（After Capture）") {
                Toggle("显示悬浮卡片", isOn: settingsBinding($afterShowCard) {
                    SettingsStore.shared.afterCaptureShowCard = $0
                })
                Toggle("复制到剪贴板", isOn: settingsBinding($afterCopy) {
                    SettingsStore.shared.afterCaptureCopy = $0
                })
                Toggle("自动保存到默认目录", isOn: settingsBinding($afterSave) {
                    SettingsStore.shared.afterCaptureSave = $0
                })
                Toggle("直接打开标注编辑器", isOn: settingsBinding($afterOpenEditor) {
                    SettingsStore.shared.afterCaptureOpenEditor = $0
                })
                SettingsNote("卡片点 × 或闲置 1 分钟会放弃未保存的截图。未显示卡片且未打开编辑器时直接记录历史，按设置自动保存。编辑完成或复制后返回卡片。")
            }
        }
        .settingsFormStyle()
        .onAppear {
            // 面板每次出现时与系统/存储对齐（例如用户在系统设置里改了登录项）。
            launchAtLogin = SMAppService.mainApp.status == .enabled
            saveDirectoryPath = SettingsStore.shared.saveDirectory.path
        }
    }

    private func previewSound() {
        NSSound(named: shutterSoundName)?.play()
    }

    private func chooseSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.directoryURL = SettingsStore.shared.saveDirectory
        if panel.runModal() == .OK, let url = panel.url {
            SettingsStore.shared.saveDirectory = url
            saveDirectoryPath = url.path
            SettingsNotifier.postChanged()
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        // onAppear 对齐状态时也会触发 onChange；与系统现状一致则不重复注册。
        let currentlyEnabled = SMAppService.mainApp.status == .enabled
        guard enabled != currentlyEnabled else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchError = nil
            SettingsNotifier.postChanged()
        } catch {
            launchError = "设置开机自启失败：\(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
