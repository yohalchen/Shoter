import AppKit
import SwiftUI

/// Quick Access 悬浮卡片（Phase 1 验收重点，精确实现规格模块 B）：
/// - 默认态：原图 1.2x Aspect Fill 居中裁剪、圆角、无按钮。
/// - 悬停态：毛玻璃模糊 + 自适应蒙层，淡入按钮——
///   左上角圆形关闭 ×、右上角圆形贴图 pin.fill、正中央纵向 Copy/Save 胶囊、
///   右下角圆形编辑 pencil；左下角留白，仅极简尺寸角标。
/// - Copy 真复制、Save 真保存（⌥+Save 弹路径选择）、关闭真关闭；
///   Pin 转桌面贴图、Edit 打开标注编辑器（fileURL 非空时为录屏/GIF 文件卡片，
///   Copy/Save 作用于文件，Edit 打开视频编辑器）。
/// - 卡片主体可拖拽出文件；自动关闭与大小缩放按设置。
struct QuickAccessCardView: View {
    let image: NSImage
    let pixelWidth: Int
    let pixelHeight: Int
    var forceHover: Bool = false
    var fileURL: URL? = nil
    var badgeText: String? = nil
    var onClose: () -> Void
    var onActivity: (() -> Void)? = nil
    var onSaving: ((Bool) -> Void)? = nil
    var onExplicitSave: (() -> Void)? = nil
    var onEdit: (() -> Void)? = nil
    var onPin: (() -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil

    @State private var hovering = false
    @State private var feedback: String?
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var controlScale: CGFloat { min(1.12, max(0.82, Self.cardHeight / Self.baseCardHeight)) }

    // 2026-12-22 用户亲测后要求缩小 30%：320×208 → 224×146，控件等比缩小。
    static let baseCardWidth: CGFloat = 224
    static let baseCardHeight: CGFloat = 146
    static var cardWidth: CGFloat { baseCardWidth * CGFloat(SettingsStore.shared.cardScale) }
    static var cardHeight: CGFloat { baseCardHeight * CGFloat(SettingsStore.shared.cardScale) }
    static let cornerRadius: CGFloat = 12

    private var isHovering: Bool { forceHover || hovering }

    /// 小卡片文案随界面语言（默认中文，设置→通用可切换 English）。
    private func t(_ zh: String, _ en: String) -> String {
        SettingsStore.shared.uiLanguage.text(zh, en)
    }

    var body: some View {
        ZStack {
            // Blur only the overscanned preview. A sharp second layer would bleed through the edges.
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: Self.cardWidth, height: Self.cardHeight)
                .scaleEffect(1.2)
                .blur(radius: isHovering ? 10 * controlScale : 0)
                .clipped()

            if isHovering {
                Color(red: 0.055, green: 0.105, blue: 0.185)
                    .opacity(reduceTransparency ? 0.84 : 0.24)
                    .allowsHitTesting(false)
                controls.transition(.opacity)
            }

            if let feedback {
                Text(feedback)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.black.opacity(0.72)))
                    .transition(.opacity)
            }
        }
        .frame(width: Self.cardWidth, height: Self.cardHeight)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(isHovering ? Color.blue.opacity(0.78) : Color.white.opacity(0.28),
                              lineWidth: isHovering ? 1.8 : 0.5)
                .allowsHitTesting(false)
        )
        .shadow(color: Color.black.opacity(0.35), radius: 18, x: 0, y: 8)
        .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
        .onHover { inside in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                hovering = inside
            }
        }
        .onDrag {
            dragProvider()
        }
    }

    // MARK: - 悬停控件（位置严格按规格）

    private var controls: some View {
        ZStack {
            // 正中央：纵向 Copy / Save 胶囊
            VStack(spacing: 10 * controlScale) {
                capsuleButton(title: copied ? t("已复制", "Copied") : t("复制", "Copy")) {
                    onActivity?()
                    let success = fileURL.map { ImageExporter.copyFileToPasteboard($0) }
                        ?? ImageExporter.copyImageRespectingMode(image)
                    guard success else {
                        showFeedback(t("复制失败，请重试", "Copy failed. Try again."))
                        return
                    }
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
                }
                capsuleButton(title: t("保存", "Save")) {
                    save()
                }
            }

            VStack {
                HStack {
                    circleButton(systemImage: "xmark", help: t("关闭并放弃未保存的截图", "Close and discard unsaved capture")) {
                        onClose()
                    }
                    Spacer()
                    // 右上角：圆形贴图（Phase 3）
                    circleButton(systemImage: "pin.fill", help: t("贴图到屏幕", "Pin to screen")) {
                        onPin?()
                    }
                }
                Spacer()
                HStack(alignment: .bottom) {
                    // 左下角：留白 + 极简尺寸角标
                    Text(badgeText ?? "\(pixelWidth) × \(pixelHeight)")
                        .font(.system(size: 9 * controlScale, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.9))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.black.opacity(0.34)))
                    Spacer()
                    Button { onEdit?() } label: {
                        CardPencil()
                            .fill(.black)
                            .frame(width: 13 * controlScale, height: 13 * controlScale)
                            .frame(width: 24 * controlScale, height: 24 * controlScale)
                    }
                    .buttonStyle(CardActionStyle(opaque: reduceTransparency))
                    .accessibilityLabel(t("编辑", "Edit"))
                    .help(t("编辑", "Edit"))
                }
            }
            .padding(7 * controlScale)
        }
    }

    private func circleButton(systemImage: String, help: String, iconSize: CGFloat = 10, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize * controlScale, weight: .bold))
                .frame(width: 24 * controlScale, height: 24 * controlScale)
        }
        .buttonStyle(CardActionStyle(opaque: reduceTransparency))
        .accessibilityLabel(help)
        .help(help)
    }

    private func capsuleButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13 * controlScale, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 13 * controlScale)
                .frame(minWidth: 58 * controlScale, minHeight: 28 * controlScale)
        }
        .buttonStyle(CardActionStyle(opaque: reduceTransparency))
    }

    // MARK: - 动作

    private func save() {
        onSaving?(true)
        defer { onSaving?(false) }
        if NSEvent.modifierFlags.contains(.option) {
            saveWithPanel()
            return
        }
        do {
            let url: URL
            if let fileURL {
                url = try copyFile(fileURL, to: SettingsStore.shared.saveDirectory)
            } else if SettingsStore.shared.askFileName {
                saveWithPanel()
                return
            } else {
                url = try ImageExporter.saveImage(image, to: SettingsStore.shared.saveDirectory)
            }
            onExplicitSave?()
            showFeedback(t("已保存到 ", "Saved to ") + " \(url.deletingLastPathComponent().lastPathComponent)/\(url.lastPathComponent)")
        } catch {
            showFeedback(t("保存失败：", "Save failed: ") + error.localizedDescription)
        }
    }

    private func saveWithPanel() {
        let panel = NSSavePanel()
        if let fileURL {
            panel.nameFieldStringValue = fileURL.lastPathComponent
        } else {
            panel.nameFieldStringValue = ImageExporter.makeFileName(
                template: SettingsStore.shared.fileNameTemplate,
                appName: "Shoter",
                format: SettingsStore.shared.imageFormat,
                retina: true
            )
        }
        panel.directoryURL = SettingsStore.shared.saveDirectory
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            do {
                if let fileURL {
                    try? FileManager.default.removeItem(at: url)
                    try FileManager.default.copyItem(at: fileURL, to: url)
                } else {
                    let directory = url.deletingLastPathComponent()
                    _ = try ImageExporter.saveImage(image, to: directory, fileName: url.lastPathComponent)
                }
                onExplicitSave?()
                showFeedback(t("已保存", "Saved"))
            } catch {
                showFeedback(t("保存失败：", "Save failed: ") + error.localizedDescription)
            }
        }
    }

    private func showFeedback(_ message: String) {
        withAnimation(.easeInOut(duration: 0.2)) { feedback = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            withAnimation(.easeInOut(duration: 0.25)) { feedback = nil }
        }
    }

    /// 拖拽出临时 PNG 文件（可拖到 Finder、聊天、浏览器等应用）。
    private func dragProvider() -> NSItemProvider {
        onActivity?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { onDragEnded?() }
        if let fileURL, let provider = NSItemProvider(contentsOf: fileURL) {
            provider.suggestedName = fileURL.lastPathComponent
            return provider
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShoterDrag", isDirectory: true)
        if let url = try? ImageExporter.saveImage(image, to: directory),
           let provider = NSItemProvider(contentsOf: url) {
            provider.suggestedName = url.lastPathComponent
            return provider
        }
        return NSItemProvider(object: image)
    }

    private func copyFile(_ source: URL, to directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var destination = directory.appendingPathComponent(source.lastPathComponent)
        if destination.path == source.path {
            return source
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            let stem = source.deletingPathExtension().lastPathComponent
            let ext = source.pathExtension
            var index = 2
            while FileManager.default.fileExists(atPath: destination.path) {
                destination = directory.appendingPathComponent(ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)")
                index += 1
            }
        }
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }
}

private struct CardPencil: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 1, y: 19))
        path.addLine(to: CGPoint(x: 2.5, y: 13.5))
        path.addLine(to: CGPoint(x: 6.5, y: 17.5))
        path.closeSubpath()
        path.move(to: CGPoint(x: 3.4, y: 12))
        path.addLine(to: CGPoint(x: 12, y: 3.4))
        path.addLine(to: CGPoint(x: 16.6, y: 8))
        path.addLine(to: CGPoint(x: 8, y: 16.6))
        path.closeSubpath()
        path.move(to: CGPoint(x: 13.2, y: 2.2))
        path.addQuadCurve(to: CGPoint(x: 17.8, y: 6.8), control: CGPoint(x: 20.5, y: -0.5))
        path.closeSubpath()
        return path.applying(CGAffineTransform(scaleX: rect.width / 20, y: rect.height / 20))
    }
}

private struct CardActionStyle: ButtonStyle {
    let opaque: Bool
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.black.opacity(0.94))
            .background {
                Capsule()
                    .fill(Color.white.opacity(opaque || hovered ? 0.98 : 0.80))
                    .overlay(Capsule().fill(Color.black.opacity(configuration.isPressed ? 0.15 : 0)))
                    .overlay(Capsule().strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.14), radius: 1.5, y: 0.75)
            }
            .contentShape(Capsule())
            .onHover { hovered = $0 }
    }
}
