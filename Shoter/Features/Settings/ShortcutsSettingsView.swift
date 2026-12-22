import AppKit
import Foundation
import SwiftUI

/// 快捷键面板：搜索过滤全局热键列表，点击「录制」后捕获下一组组合键。
/// 组合键必须含 ⌘ / ⌥ / ⌃ 至少一个；Esc 取消；与其它动作冲突时红字提示且不保存。
/// 保存后 post `.shoterHotKeysChanged`，HotKeyManager 监听并重新注册。
struct ShortcutsSettingsView: View {
    @State private var searchText: String = ""
    /// action -> 当前绑定，初始化时从 SettingsStore 读入，录制成功后同步更新。
    @State private var bindings: [String: HotKeyBinding] = ShortcutsSettingsView.loadBindings()
    /// 正在录制的 action；nil 表示没有在录制。
    @State private var recordingAction: String?
    /// 本地 keyDown 监听器 token，录制结束/面板消失时必须移除。
    @State private var keyMonitor: Any?
    /// 冲突或非法组合的提示（红字显示在对应行下）。
    @State private var errorMessage: String?
    @State private var errorAction: String?

    private static func loadBindings() -> [String: HotKeyBinding] {
        var result: [String: HotKeyBinding] = [:]
        for item in SettingsStore.hotKeyActions {
            result[item.action] = SettingsStore.shared.hotKeyBinding(for: item.action)
        }
        return result
    }

    private var filteredActions: [(action: String, title: String)] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return SettingsStore.hotKeyActions }
        return SettingsStore.hotKeyActions.filter { item in
            item.title.localizedCaseInsensitiveContains(query)
                || item.action.localizedCaseInsensitiveContains(query)
                || (bindings[item.action]?.display.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        Form {
            SettingsPageHeader(
                title: "快捷键",
                subtitle: "全局快捷键在任何应用中生效。点「录制」后按下新组合键，Esc 取消。",
                systemImage: SettingsTab.shortcuts.systemImage
            )

            Section {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField("搜索快捷键（名称、动作或按键）", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section("全局快捷键") {
                if filteredActions.isEmpty {
                    SettingsNote("没有匹配「\(searchText)」的快捷键。")
                }
                ForEach(filteredActions.indices, id: \.self) { index in
                    let item = filteredActions[index]
                    shortcutRow(action: item.action, title: item.title)
                }
                SettingsNote("组合键必须包含 ⌘、⌥、⌃ 中的至少一个，避免与普通打字冲突。若新组合已被其它动作占用，会提示冲突且不保存。")
            }

            Section("标注工具单键（只读）") {
                annotateKeyRow("选择 / 移动", "V")
                annotateKeyRow("空心矩形", "R")
                annotateKeyRow("实心矩形", "F")
                annotateKeyRow("椭圆 / 圆形", "E")
                annotateKeyRow("直线", "L")
                annotateKeyRow("箭头", "A")
                annotateKeyRow("文本", "T")
                annotateKeyRow("隐私打码", "P")
                annotateKeyRow("高亮区域（聚光灯）", "H")
                annotateKeyRow("步骤序号", "C")
                annotateKeyRow("自由画笔", "D")
                annotateKeyRow("荧光笔", "M")
                annotateKeyRow("裁剪与缩放", "K")
                annotateKeyRow("背景美化", "B")
                SettingsNote("标注窗口内直接按单键切换工具，无需修饰键；这些按键固定，不在此修改。")
            }

            Section("编辑器快捷键（只读）") {
                annotateKeyRow("撤销 / 重做", "⌘Z / ⇧⌘Z")
                annotateKeyRow("复制对象 / 再制", "⌘C / ⌘D")
                annotateKeyRow("删除选中对象", "Delete")
                annotateKeyRow("叠加图片", "⌘I")
                annotateKeyRow("另存为", "⇧⌘S")
                annotateKeyRow("复制合成图", "⇧⌘C")
                annotateKeyRow("线宽增减", "= / -")
                annotateKeyRow("打开设置", "⌘,")
            }
        }
        .settingsFormStyle()
        .onDisappear { stopRecording() }
    }

    // MARK: - 行视图

    @ViewBuilder
    private func shortcutRow(action: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                if recordingAction == action {
                    Text("按下组合键…（Esc 取消）")
                        .foregroundColor(.accentColor)
                        .fontWeight(.medium)
                    Button("取消") { stopRecording() }
                } else {
                    Text(bindings[action]?.display ?? "未设置")
                        .font(.system(.body, design: .monospaced))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Color.secondary.opacity(0.12))
                        )
                    Button("录制") { startRecording(action: action) }
                }
            }
            if errorAction == action, let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func annotateKeyRow(_ title: String, _ keys: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(keys)
                .font(.system(.body, design: .monospaced))
                .foregroundColor(.secondary)
        }
    }

    // MARK: - 录制逻辑

    private func startRecording(action: String) {
        stopRecording()
        errorMessage = nil
        errorAction = nil
        recordingAction = action
        // 本地监听只捕获发给本 App 的 keyDown；录制期间吞掉事件，
        // 避免按键同时触发设置窗口里的其它控件。
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handleKeyEvent(event)
            return nil
        }
    }

    private func stopRecording() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        recordingAction = nil
    }

    private func handleKeyEvent(_ event: NSEvent) {
        guard let action = recordingAction else { return }

        // Esc（keyCode 53）取消录制，不改动原绑定。
        if event.keyCode == 53 {
            stopRecording()
            return
        }

        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.contains(.command) || flags.contains(.option) || flags.contains(.control) else {
            errorAction = action
            errorMessage = "组合键必须包含 ⌘、⌥、⌃ 中的至少一个，请重新按下（Esc 取消）。"
            return
        }

        // Carbon 修饰键位：cmdKey=256, shiftKey=512, optionKey=2048, controlKey=4096。
        var carbonModifiers: UInt32 = 0
        if flags.contains(.command) { carbonModifiers |= 256 }
        if flags.contains(.shift) { carbonModifiers |= 512 }
        if flags.contains(.option) { carbonModifiers |= 2048 }
        if flags.contains(.control) { carbonModifiers |= 4096 }

        let keyCode = UInt32(event.keyCode)
        let display = Self.displayString(flags: flags, event: event)

        // 冲突检测：与其它 action 的 keyCode+modifiers 完全相同则不保存。
        for item in SettingsStore.hotKeyActions where item.action != action {
            let other = bindings[item.action]
                ?? SettingsStore.shared.hotKeyBinding(for: item.action)
            if other.keyCode == keyCode && other.modifiers == carbonModifiers {
                errorAction = action
                errorMessage = "「\(display)」已被「\(item.title)」占用，未保存。请换一组组合键（Esc 取消）。"
                return
            }
        }

        let binding = HotKeyBinding(keyCode: keyCode, modifiers: carbonModifiers, display: display)
        SettingsStore.shared.setHotKeyBinding(binding, for: action)
        bindings[action] = binding
        errorMessage = nil
        errorAction = nil
        stopRecording()
        SettingsNotifier.postHotKeysChanged()
        SettingsNotifier.postChanged()
    }

    /// 拼展示串，顺序按 macOS 习惯：⌃⌥⇧⌘ + 主键，如 ⌥⌘2。
    private static func displayString(flags: NSEvent.ModifierFlags, event: NSEvent) -> String {
        var result = ""
        if flags.contains(.control) { result += "⌃" }
        if flags.contains(.option) { result += "⌥" }
        if flags.contains(.shift) { result += "⇧" }
        if flags.contains(.command) { result += "⌘" }
        result += keyName(for: event)
        return result
    }

    private static func keyName(for event: NSEvent) -> String {
        // 特殊键用符号表示，keyCode 取自 Carbon kVK_* 常量值。
        switch event.keyCode {
        case 36: return "↩"          // Return
        case 48: return "⇥"          // Tab
        case 49: return "Space"      // Space
        case 51: return "⌫"          // Delete
        case 117: return "⌦"         // Forward Delete
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 115: return "↖"         // Home
        case 119: return "↘"         // End
        case 116: return "⇞"         // Page Up
        case 121: return "⇟"         // Page Down
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        default:
            let characters = event.charactersIgnoringModifiers ?? ""
            return characters.isEmpty ? "Key\(event.keyCode)" : characters.uppercased()
        }
    }
}
