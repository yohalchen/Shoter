import AppKit
import Carbon
import Foundation

/// 全局快捷键（Carbon RegisterEventHotKey，无第三方库，不需要辅助功能权限）。
/// 绑定来自 SettingsStore，可在设置里改键，改后通知重注册。
/// 默认：⌥⌘1 全屏、⌥⌘2 区域、⌥⌘3 上次区域、⌥⌘T OCR、⌥⌘L 滚动、
/// ⌥⌘R 录屏、⌥⌘A All-In-One、⌥⌘P 贴图、⌥⌘H 历史。
/// （规格的 ⌘1/⌘2/⌘V 与常用键冲突，⌘V 不能做全局热键，故用 ⌥⌘ 组合。）
final class HotKeyManager {
    /// 回调参数为 action 字符串（见 SettingsStore.hotKeyActions）。
    var onAction: ((String) -> Void)?

    private var hotKeyRefs: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    private var actionByID: [UInt32: String] = [:]
    private var observer: NSObjectProtocol?
    private var menuTracking = false

    func register() {
        if eventHandler == nil {
            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            let selfPointer = Unmanaged.passUnretained(self).toOpaque()
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, userData -> OSStatus in
                    guard let event, let userData else { return noErr }
                    var hotKeyID = EventHotKeyID()
                    let status = GetEventParameter(
                        event,
                        EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID),
                        nil,
                        MemoryLayout<EventHotKeyID>.size,
                        nil,
                        &hotKeyID
                    )
                    guard status == noErr else { return status }
                    let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                    if let action = manager.actionByID[hotKeyID.id] {
                        DispatchQueue.main.async { manager.onAction?(action) }
                    }
                    return noErr
                },
                1,
                &eventType,
                selfPointer,
                &eventHandler
            )
        }

        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: .shoterHotKeysChanged, object: nil, queue: .main
            ) { [weak self] _ in
                self?.register()
            }
        }

        // 菜单打开时原生 keyEquivalent 接管，关闭后恢复全局热键。
        unregisterBindings()
        guard !menuTracking else { return }

        for (index, item) in SettingsStore.hotKeyActions.enumerated() {
            let binding = SettingsStore.shared.hotKeyBinding(for: item.action)
            let id = UInt32(index + 1)
            actionByID[id] = item.action
            let hotKeyID = EventHotKeyID(signature: OSType(0x5348_4F54), id: id) // "SHOT"
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                binding.keyCode,
                binding.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeyRefs.append(ref)
            } else {
                NSLog("Shoter: hot key registration failed for \(item.action), status \(status)")
            }
        }
    }
    private func unregisterBindings() {
        for ref in hotKeyRefs { UnregisterEventHotKey(ref) }
        hotKeyRefs.removeAll()
        actionByID.removeAll()
    }

    func setMenuTracking(_ tracking: Bool) {
        guard menuTracking != tracking else { return }
        menuTracking = tracking
        if tracking { unregisterBindings() } else { register() }
    }
}
