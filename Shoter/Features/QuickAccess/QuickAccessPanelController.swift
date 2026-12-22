import AppKit
import Foundation
import SwiftUI

/// 新截图暂存内存，保存决策只允许执行一次，防止超时和关闭事件重复写盘。
final class PendingScreenshot {
    private var commit: ((Bool) -> Void)?

    init(commit: @escaping (Bool) -> Void) { self.commit = commit }

    func keep(alreadySaved: Bool = false) {
        guard let action = commit else { return }
        commit = nil
        action(alreadySaved)
    }

    func discard() { commit = nil }
}

/// Quick Access 卡片面板管理：不抢焦点的 NSPanel，默认鼠标所在屏幕左下角，
/// 可纵向堆叠。自动关闭/拖拽后关闭/大小缩放按设置。
///
/// 新截图的自动保存、历史记录延迟到保留时写入；点击 × 直接弃置。
/// 自动超时、拖拽、贴图、编辑以及隐藏全部卡片仍保留截图；手动保存后不重复自动保存。
/// 已落盘的录屏/GIF 与从历史恢复的旧截图维持原先可恢复的废纸篓语义。
final class QuickAccessPanelController {
    private struct Card {
        var id: UUID
        var panel: NSPanel
        var pending: PendingScreenshot?
    }

    private var cards: [Card] = []

    /// 卡片编辑/贴图回调（图片卡片与文件卡片共用，fileURL 非空为录屏/GIF）。
    var onEdit: ((NSImage, URL?) -> Void)?
    var onPin: ((NSImage) -> Void)?

    // 卡片外留白给阴影。
    private let shadowPadding: CGFloat = 24
    private let screenMargin: CGFloat = 20
    private let stackGap: CGFloat = 12

    func show(
        image: NSImage,
        pixelWidth: Int,
        pixelHeight: Int,
        forceHover: Bool = false,
        fileURL: URL? = nil,
        badgeText: String? = nil,
        historyEntry: HistoryEntry? = nil,
        savedFileURL: URL? = nil,
        pending: PendingScreenshot? = nil
    ) {
        let id = UUID()
        let panelWidth = QuickAccessCardView.cardWidth + shadowPadding * 2
        let panelHeight = QuickAccessCardView.cardHeight + shadowPadding * 2

        let panel = QuickAccessPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false

        let cardView = QuickAccessCardView(
            image: image,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            forceHover: forceHover,
            fileURL: fileURL,
            badgeText: badgeText,
            onClose: { [weak self] in
                if let pending {
                    // 新截图从未写入历史或自动保存目录，无文件需要删除。
                    pending.discard()
                    self?.close(id: id)
                    return
                }
                self?.deleteAndClose(id: id,
                                     historyEntry: historyEntry,
                                     savedFileURL: savedFileURL,
                                     fileURL: fileURL)
            },
            onExplicitSave: { pending?.keep(alreadySaved: true) },
            onEdit: { [weak self] in
                self?.onEdit?(image, fileURL)
                self?.close(id: id)
            },
            onPin: { [weak self] in
                self?.onPin?(image)
                self?.close(id: id)
            },
            onDragEnded: { [weak self] in
                // 拖拽后自动关闭（设置开启时）；按住 ⌥ 拖拽则保留。
                if SettingsStore.shared.cardCloseAfterDrag,
                   !NSEvent.modifierFlags.contains(.option) {
                    self?.close(id: id)
                }
            }
        )
        let hosting = NSHostingView(rootView: cardView.padding(shadowPadding))
        hosting.frame = NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight)
        panel.contentView = hosting

        cards.append(Card(id: id, panel: panel, pending: pending))
        if SettingsStore.shared.cardAutoCloseEnabled {
            let delay = max(1, SettingsStore.shared.cardAutoCloseDelay)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.close(id: id)
            }
        }
        layout(animated: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            panel.animator().alphaValue = 1
        }
    }

    /// 点 ×：删除该截图关联文件后关卡片。删除范围：
    /// 历史条目（文件+元数据）、After Capture 自动保存文件、文件卡片的录屏/GIF 文件。
    /// 全部移入废纸篓可恢复；任一失败用 HUD 明示，不静默假装删了。
    /// 无关联文件（如 demo 卡片）则只关卡片。
    private func deleteAndClose(id: UUID,
                                historyEntry: HistoryEntry?,
                                savedFileURL: URL?,
                                fileURL: URL?) {
        var targets: [URL] = []
        var failed = false
        if let historyEntry {
            if !HistoryStore.shared.deleteToTrash(entry: historyEntry) {
                failed = true
            }
        }
        // 自动保存文件与文件卡片文件去重（同一路径只删一次），
        // 且不与历史文件重复（历史已在上面处理）。
        for url in [savedFileURL, fileURL].compactMap({ $0 }) {
            if let historyEntry,
               url.path == HistoryStore.shared.fileURL(for: historyEntry).path {
                continue
            }
            if !targets.contains(where: { $0.path == url.path }) {
                targets.append(url)
            }
        }
        for url in targets {
            if !HistoryStore.trashFile(at: url) {
                failed = true
            }
        }
        if historyEntry != nil || !targets.isEmpty {
            HUDPresenter.show(failed
                ? "部分文件删除失败，请到 Finder 手动处理"
                : "已删除截图（移入废纸篓，可恢复）")
        }
        close(id: id)
    }

    func close(id: UUID) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        let card = cards.remove(at: index)
        card.pending?.keep()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            card.panel.animator().alphaValue = 0
        }, completionHandler: {
            card.panel.orderOut(nil)
        })
        layout(animated: true)
    }

    func closeAll() {
        for card in cards {
            card.pending?.keep()
            card.panel.orderOut(nil)
        }
        cards.removeAll()
    }

    /// 从屏幕左下角（或设置里的右下角）向上堆叠。
    private func layout(animated: Bool) {
        let screen = ScreenCaptureService.shared.screenUnderMouse()
        let visible = screen.visibleFrame
        let side = SettingsStore.shared.cardSide

        var y = visible.minY + screenMargin - shadowPadding
        for card in cards {
            let size = card.panel.frame.size
            let x: CGFloat
            switch side {
            case .left:
                x = visible.minX + screenMargin - shadowPadding
            case .right:
                x = visible.maxX - screenMargin - size.width + shadowPadding
            }
            let origin = NSPoint(x: x, y: y)
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.25
                    card.panel.animator().setFrameOrigin(origin)
                }
            } else {
                card.panel.setFrameOrigin(origin)
            }
            y += size.height - shadowPadding * 2 + stackGap
        }
    }
}

private final class QuickAccessPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
