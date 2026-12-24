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

/// 关闭卡片只释放待保存内容。已保存的文件和历史与卡片生命周期独立。
final class QuickAccessPanelController {
    static let idleSeconds: TimeInterval = 60
    private struct Card {
        var id: UUID
        var panel: NSPanel
        var expiry: DispatchSourceTimer?
        var pending: PendingScreenshot?
    }

    private var cards: [Card] = []

    /// 卡片编辑/贴图回调（图片卡片与文件卡片共用，fileURL 非空为录屏/GIF）。
    var onEdit: ((NSImage, URL?, EditedCapture?) -> Void)?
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
        layers: EditedCapture? = nil,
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
            onClose: { [weak self] in self?.close(id: id) },
            onActivity: { [weak self] in self?.resetExpiry(id: id) },
            onSaving: { [weak self] saving in self?.resetExpiry(id: id, paused: saving) },
            onExplicitSave: { pending?.keep(alreadySaved: true) },
            onEdit: { [weak self] in
                self?.onEdit?(image, fileURL, layers)
                self?.close(id: id)
            },
            onPin: { [weak self] in
                pending?.keep()
                self?.onPin?(image)
                self?.close(id: id)
            },
            onDragEnded: { [weak self] in
                // 拖拽后自动关闭（设置开启时）；按住 ⌥ 拖拽则保留。
                if SettingsStore.shared.cardCloseAfterDrag,
                   !NSEvent.modifierFlags.contains(.option) {
                    pending?.keep()
                    self?.close(id: id)
                }
            }
        )
        let hosting = NSHostingView(rootView: cardView.padding(shadowPadding))
        hosting.frame = NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight)
        panel.contentView = hosting

        cards.append(Card(id: id, panel: panel, pending: pending))
        resetExpiry(id: id)
        layout(animated: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            panel.animator().alphaValue = 1
        }
    }

    private func resetExpiry(id: UUID, paused: Bool = false) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[index].expiry?.cancel()
        cards[index].expiry = nil
        guard !paused else { return }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        let deadline = DispatchTime.now() + Self.idleSeconds
        timer.schedule(deadline: deadline, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            // Dispatch timers may wake early. Never shorten the user's idle interval.
            if DispatchTime.now() < deadline {
                self?.cards.first(where: { $0.id == id })?.expiry?.schedule(deadline: deadline)
                return
            }
            self?.close(id: id)
        }
        cards[index].expiry = timer
        timer.resume()
    }

    func close(id: UUID) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        let card = cards.remove(at: index)
        #if DEBUG
        onTestClose?(id, ProcessInfo.processInfo.systemUptime)
        #endif
        card.expiry?.cancel()
        card.pending?.discard()
        let panel = card.panel
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
        })
        layout(animated: true)
    }

    func closeAll() {
        for card in cards {
            card.expiry?.cancel()
            card.pending?.discard()
            card.panel.orderOut(nil)
        }
        cards.removeAll()
    }

    #if DEBUG
    private var onTestClose: ((UUID, TimeInterval) -> Void)?

    /// Exercise real main-queue timers and a private pasteboard without touching the user's clipboard.
    @MainActor
    func testCardLifecycle() async {
        let image = DemoImageFactory.makeDemoImage()
        var commits = 0
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); closeAll() }
        let session = AnnotateSession(image: image, sourceName: "card-test", background: BackgroundSettings.none)
        var closed = false
        session.closeWindow = { closed = true }
        session.onDone = { [weak self] output in
            self?.show(image: output.composite, pixelWidth: 960, pixelHeight: 540, layers: output,
                       pending: PendingScreenshot { _ in commits += 1 })
        }
        var start = [UUID: TimeInterval]()
        var elapsed = [UUID: TimeInterval]()
        onTestClose = { id, now in
            guard let origin = start[id] else { return }
            elapsed[id] = now - origin
            NSLog("card closed at %.3f seconds idle", now - origin)
        }
        defer { onTestClose = nil }
        let initial = ProcessInfo.processInfo.systemUptime
        session.copyComposite(pasteboard: board)
        guard closed, cards.count == 1, board.data(forType: .png) != nil,
              board.types?.contains(.fileURL) == false, NSImage(pasteboard: board) != nil else {
            NSLog("FAIL card-copy-return")
            return
        }
        NSLog("PASS card-copy-return PNG, no file URL")
        show(image: image, pixelWidth: 960, pixelHeight: 540,
             pending: PendingScreenshot { _ in commits += 1 })
        let first = cards[0].id
        start[first] = initial
        let second = cards[1].id
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        start[second] = ProcessInfo.processInfo.systemUptime
        resetExpiry(id: second)
        for _ in 0..<78 {
            if elapsed.count == 2 { break }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        let success = elapsed.count == 2 && elapsed.values.allSatisfy { (60..<63).contains($0) }
            && cards.isEmpty && commits == 0 && board.data(forType: .png) != nil
        NSLog("\(success ? "PASS" : "FAIL") card-idle-60 remaining=\(cards.count) commits=\(commits)")
    }
    #endif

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
