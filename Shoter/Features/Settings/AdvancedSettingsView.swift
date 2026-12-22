import AppKit
import SwiftUI

/// 高级面板：命名模板、剪贴板模式、历史保留、OCR、All-In-One、
/// 贴图外观、URL Scheme 列表与重置警告。
struct AdvancedSettingsView: View {
    @State private var askFileName: Bool = SettingsStore.shared.askFileName
    @State private var fileNameTemplate: String = SettingsStore.shared.fileNameTemplate
    @State private var retinaSuffix: Bool = SettingsStore.shared.retinaSuffix
    @State private var clipboardMode: String = SettingsStore.shared.clipboardMode
    @State private var historyRetentionDays: Int = SettingsStore.shared.historyRetentionDays

    @State private var ocrLanguages: String = SettingsStore.shared.ocrLanguages
    @State private var ocrKeepLineBreaks: Bool = SettingsStore.shared.ocrKeepLineBreaks
    @State private var ocrDetectLinks: Bool = SettingsStore.shared.ocrDetectLinks

    @State private var allInOneRememberArea: Bool = SettingsStore.shared.allInOneRememberArea
    @State private var pinCornerRadius: Bool = SettingsStore.shared.pinCornerRadius
    @State private var pinShadow: Bool = SettingsStore.shared.pinShadow
    @State private var pinBorder: Bool = SettingsStore.shared.pinBorder

    /// 命名模板实时预览（由 ImageExporter.makeFileName 生成）。
    @State private var fileNamePreview: String = ""
    /// 刚复制的 URL Scheme，用于按钮短暂显示「已复制」。
    @State private var copiedScheme: String?
    @State private var showingResetConfirm: Bool = false
    @State private var resetDoneMessage: String?

    /// 本地 URL Scheme API（供快捷指令 / Raycast 等本地调用，无联网）。
    private let urlSchemes: [(scheme: String, title: String)] = [
        ("shoter://capture-area", "区域截图"),
        ("shoter://capture-fullscreen", "全屏截图"),
        ("shoter://previous-area", "上次区域"),
        ("shoter://ocr", "识别文字（OCR）"),
        ("shoter://scrolling", "滚动长截图"),
        ("shoter://record", "录屏"),
        ("shoter://all-in-one", "All-In-One"),
        ("shoter://pin-clipboard", "贴图剪贴板"),
        ("shoter://history", "截图历史"),
    ]

    var body: some View {
        Form {
            SettingsPageHeader(
                title: "高级",
                subtitle: "文件命名、剪贴板、历史、OCR 与本地 URL Scheme。",
                systemImage: SettingsTab.advanced.systemImage
            )

            Section("文件命名") {
                Toggle("每次保存询问文件名", isOn: settingsBinding($askFileName) {
                    SettingsStore.shared.askFileName = $0
                })
                HStack {
                    Text("命名模板")
                    Spacer()
                    TextField("Shoter {date} {time}", text: settingsBinding($fileNameTemplate) {
                        SettingsStore.shared.fileNameTemplate = $0
                    })
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .multilineTextAlignment(.trailing)
                }
                SettingsNote("可用变量：{date} 日期、{time} 时间、{app} 前台应用名、{counter} 递增计数。模板为空时使用默认命名。")
                HStack {
                    Text("预览")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(fileNamePreview.isEmpty ? "—" : fileNamePreview)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Toggle("Retina 添加 @2x 后缀", isOn: settingsBinding($retinaSuffix) {
                    SettingsStore.shared.retinaSuffix = $0
                })
            }

            Section("剪贴板") {
                Picker("复制模式", selection: settingsBinding($clipboardMode) {
                    SettingsStore.shared.clipboardMode = $0
                }) {
                    Text("文件与图片").tag("both")
                    Text("仅图片").tag("image")
                    Text("仅文件").tag("file")
                }
                .pickerStyle(.segmented)
                SettingsNote("「文件与图片」粘贴到聊天软件是图片、粘贴到 Finder 是文件；仅图片不生成临时文件；仅文件适合需要原文件的场景。")
            }

            Section("历史记录") {
                Picker("保留时长", selection: settingsBinding($historyRetentionDays) {
                    SettingsStore.shared.historyRetentionDays = $0
                }) {
                    Text("3 天").tag(3)
                    Text("7 天").tag(7)
                    Text("30 天").tag(30)
                    Text("永久").tag(0)
                }
                .pickerStyle(.segmented)
                SettingsNote("超期的历史截图会被自动清理；已另行保存到导出目录的文件不受影响。")
            }

            Section("OCR 文字识别") {
                HStack {
                    Text("识别语言")
                    Spacer()
                    TextField("zh-Hans,en-US", text: settingsBinding($ocrLanguages) {
                        SettingsStore.shared.ocrLanguages = $0
                    })
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .multilineTextAlignment(.trailing)
                }
                SettingsNote("逗号分隔的语言代码，如 zh-Hans（简体中文）、zh-Hant（繁体中文）、en-US（英文）、ja-JP（日文）。识别完全在本机离线完成。")
                Toggle("保留换行", isOn: settingsBinding($ocrKeepLineBreaks) {
                    SettingsStore.shared.ocrKeepLineBreaks = $0
                })
                Toggle("识别链接与二维码", isOn: settingsBinding($ocrDetectLinks) {
                    SettingsStore.shared.ocrDetectLinks = $0
                })
            }

            Section("All-In-One 与贴图") {
                Toggle("All-In-One 记住上次选区", isOn: settingsBinding($allInOneRememberArea) {
                    SettingsStore.shared.allInOneRememberArea = $0
                })
                Toggle("贴图圆角", isOn: settingsBinding($pinCornerRadius) {
                    SettingsStore.shared.pinCornerRadius = $0
                })
                Toggle("贴图阴影", isOn: settingsBinding($pinShadow) {
                    SettingsStore.shared.pinShadow = $0
                })
                Toggle("贴图边框", isOn: settingsBinding($pinBorder) {
                    SettingsStore.shared.pinBorder = $0
                })
            }

            Section("URL Scheme（本地调用）") {
                ForEach(urlSchemes.indices, id: \.self) { index in
                    let item = urlSchemes[index]
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.scheme)
                                .font(.system(.body, design: .monospaced))
                            Text(item.title)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(copiedScheme == item.scheme ? "已复制" : "复制") {
                            copyScheme(item.scheme)
                        }
                    }
                }
                SettingsNote("可在「快捷指令」、Raycast、Alfred 或终端 open 命令中调用，例如 open \"shoter://capture-area\"。仅本机触发，不联网。")
            }

            Section("重置") {
                Button("重置所有警告提示…", role: .destructive) {
                    showingResetConfirm = true
                }
                if let resetDoneMessage {
                    Text(resetDoneMessage)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SettingsNote("清除「已请求过权限」等提示标记，之后相关引导会重新出现；不会改变系统里已授予/拒绝的权限状态，也不会删除截图与设置。")
            }
        }
        .settingsFormStyle()
        .onAppear { refreshPreview() }
        .onChange(of: fileNameTemplate) { _, _ in refreshPreview() }
        .onChange(of: retinaSuffix) { _, _ in refreshPreview() }
        .confirmationDialog(
            "重置所有警告提示？",
            isPresented: $showingResetConfirm,
            titleVisibility: .visible
        ) {
            Button("重置", role: .destructive) { resetWarnings() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清除权限请求等提示标记，引导弹窗会重新出现。已授予的系统权限与现有设置不受影响。")
        }
    }

    /// 用契约的 ImageExporter.makeFileName 生成预览，
    /// 格式与 @2x 后缀跟随当前设置，{app} 以 Shoter 为例。
    private func refreshPreview() {
        let template = fileNameTemplate.trimmingCharacters(in: .whitespaces)
        fileNamePreview = ImageExporter.makeFileName(
            template: template.isEmpty ? "Shoter {date} {time}" : template,
            appName: "Shoter",
            format: SettingsStore.shared.imageFormat,
            retina: retinaSuffix,
            preview: true
        )
    }

    private func copyScheme(_ scheme: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(scheme, forType: .string)
        copiedScheme = scheme
    }

    private func resetWarnings() {
        // 清除已知的提示标记键；hasRequestedScreenCapture 经 SettingsStore 同步。
        SettingsStore.shared.hasRequestedScreenCapture = false
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "hasRequestedScreenCapture")
        SettingsNotifier.postChanged()
        resetDoneMessage = "已重置：权限等引导提示将在下次需要时重新出现。"
    }
}
