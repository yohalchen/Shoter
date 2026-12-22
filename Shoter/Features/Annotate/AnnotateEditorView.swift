import AppKit
import SwiftUI

/// 顶部标注工具、左侧图像操作、右侧背景检查器。面板切换时保留同一个画布。
struct AnnotateEditorView: View {
    @ObservedObject var session: AnnotateSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            topToolbar
            Divider()
            optionsBar
                .background(.thinMaterial)
            Divider()
            HStack(spacing: 0) {
                imageTools
                Divider()
                AnnotateCanvasRepresentable(session: session)
                    .frame(minWidth: 420, minHeight: 300)
                    .overlay(alignment: .bottom) {
                        if let feedback = session.feedback {
                            Text(feedback)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(.black.opacity(0.78), in: Capsule())
                                .padding(.bottom, 14)
                                .allowsHitTesting(false)
                        }
                    }
                if session.showBackgroundPanel {
                    Divider()
                    backgroundPanel
                }
            }
            Divider()
            bottomBar
        }
        .frame(minWidth: 820, minHeight: 580)
        .background(SettingsPalette.wash)
        .tint(SettingsPalette.accent)
    }

    private var topToolbar: some View {
        HStack(spacing: 4) {
            ForEach(AnnotateTool.toolbarTools, id: \.self) { tool in
                if tool == .rect || tool == .text || tool == .pen {
                    Divider().frame(height: 26).padding(.horizontal, 3)
                }
                toolButton(tool: tool)
            }
            Spacer(minLength: 6)
            iconButton(symbol: "arrow.uturn.backward", help: "撤销 (⌘Z)",
                       disabled: !session.canUndo) { session.undo() }
            iconButton(symbol: "arrow.uturn.forward", help: "重做 (⇧⌘Z)",
                       disabled: !session.canRedo) { session.redo() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var imageTools: some View {
        VStack(spacing: 7) {
            toolButton(tool: .crop)
            iconButton(symbol: "rotate.right", title: "旋转", help: "顺时针旋转 90°") {
                session.transformBase(mode: "rotateCW")
            }
            iconButton(symbol: "arrow.left.and.right", title: "水平翻转", help: "水平翻转") {
                session.transformBase(mode: "flipH")
            }
            iconButton(symbol: "arrow.up.and.down", title: "垂直翻转", help: "垂直翻转") {
                session.transformBase(mode: "flipV")
            }
            Divider().frame(width: 34).padding(.vertical, 3)
            iconButton(symbol: "photo.badge.plus", title: "叠图", help: "叠加图片 (⌘I)") {
                session.importOverlayImage()
            }
            iconButton(symbol: "rectangle.on.rectangle.angled", title: "背景",
                       help: "背景美化 (B)", selected: session.showBackgroundPanel) {
                session.showBackgroundPanel.toggle()
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .frame(width: 72)
    }

    private func toolButton(tool: AnnotateTool) -> some View {
        iconButton(symbol: tool.symbolName, title: tool.compactTitle,
                   help: "\(tool.title) (\(tool.shortcut))", selected: session.tool == tool,
                   flexible: tool != .crop) {
            session.selectTool(tool)
        }
    }

    private func iconButton(symbol: String, title: String? = nil, help: String,
                            selected: Bool = false, disabled: Bool = false,
                            flexible: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: title == nil ? 14 : 16, weight: .semibold))
                    .frame(height: 18)
                if let title {
                    Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                }
            }
            .frame(minWidth: flexible ? 43 : (title == nil ? 32 : 58),
                   maxWidth: flexible ? 66 : (title == nil ? 32 : 58),
                   minHeight: title == nil ? 32 : 46)
        }
        .buttonStyle(EditorButtonStyle(selected: selected))
        .disabled(disabled)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(help)
    }

    /// 顶部「颜色」切换按钮：当前颜色圆点 + 文字 + 展开箭头。
    private var colorToggleButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                session.showColorBar.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(Color(nsColor: AnnotateColor.nsColor(hex: session.colorHex)))
                    .frame(width: 14, height: 14)
                    .overlay(Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 0.5))
                Text("颜色")
                    .font(.system(size: 12, weight: .medium))
                Image(systemName: session.showColorBar ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
        }
        .buttonStyle(EditorButtonStyle(selected: session.showColorBar))
        .accessibilityValue(session.showColorBar ? "展开" : "收起")
        .help(session.showColorBar ? "收起色彩选择" : "展开色彩选择（色板/取色/线宽）")
    }

    // MARK: - 工具选项行（色彩栏默认隐藏 + 上下文选项常显）

    private var optionsBar: some View {
        VStack(spacing: 0) {
            contextualBar
            if session.showColorBar {
                Divider()
                colorBar.transition(.opacity)
            }
        }
    }

    /// 色彩选择行：预设色板 + 自定义取色 + 线宽。默认隐藏，
    /// 点顶部「颜色」按钮手动展开，再点收起。
    private var colorBar: some View {
        HStack(spacing: 8) {
            // 颜色预设色板
            ForEach(AnnotateColor.paletteHex, id: \.self) { hex in
                Button {
                    session.applyColorToSelected(hex)
                } label: {
                    Circle()
                        .fill(Color(nsColor: AnnotateColor.nsColor(hex: hex)))
                        .frame(width: 19, height: 19)
                        .overlay(
                            Circle().stroke(Color.secondary.opacity(0.42), lineWidth: 0.6)
                        )
                        .overlay(
                            Circle().stroke(SettingsPalette.accent, lineWidth: 2)
                                .padding(-2.5)
                                .opacity(session.colorHex.uppercased() == hex ? 1 : 0)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("颜色 \(hex)")
                .accessibilityAddTraits(session.colorHex.uppercased() == hex ? .isSelected : [])
                .help("颜色 \(hex)")
            }
            // 自定义颜色（系统取色面板）
            ColorPicker("自定义颜色", selection: customColorBinding)
                .labelsHidden()
                .frame(width: 34)
                .help("自定义颜色")

            Divider().frame(height: 22)

            Text("线宽")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            Slider(value: $session.lineWidth, in: 1...40, step: 1)
                .frame(width: 110)
                .accessibilityLabel("线宽")
            Text("\(Int(session.lineWidth))")
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 22, alignment: .leading)
                .help("线宽（= / - 增减）")

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// 上下文选项 slim 行：裁剪比例/应用、箭头样式、打码模式、提示等。
    /// 不随色彩栏隐藏，保证裁剪应用等按钮始终可达。
    private var contextualBar: some View {
        HStack(spacing: 8) {
            colorToggleButton
            Divider().frame(height: 17).padding(.horizontal, 3)
            contextualOptions
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(minHeight: 30)
    }

    private var customColorBinding: Binding<Color> {
        Binding(
            get: { Color(nsColor: AnnotateColor.nsColor(hex: session.colorHex)) },
            set: { session.colorHex = AnnotateColor.hex(from: NSColor($0)) }
        )
    }

    @ViewBuilder
    private var contextualOptions: some View {
        switch session.tool {
        case .arrow:
            Picker("箭头样式", selection: $session.arrowStyle) {
                Text("标准").tag("standard")
                Text("双箭头").tag("double")
                Text("弯曲").tag("curved")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 200)
        case .mosaic:
            Picker("打码模式", selection: $session.mosaicMode) {
                Text("像素马赛克").tag("pixelate")
                Text("高斯模糊").tag("blur")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)
            Text("强度")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            Slider(value: $session.mosaicStrength, in: 2...48, step: 1)
                .frame(width: 110)
            Text("\(Int(session.mosaicStrength))")
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 24, alignment: .leading)
        case .text:
            Text("字号")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            Slider(value: $session.textFontSize, in: 12...96, step: 1)
                .frame(width: 110)
            Text("\(Int(session.textFontSize))")
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 26, alignment: .leading)
            Toggle("底色标签", isOn: $session.textLabelStyle)
                .toggleStyle(.switch)
                .font(.system(size: 12))
            hintText("点击画布输入文本，双击已有文本可编辑")
        case .counter:
            Text("下一个序号 \(session.nextCounter)")
                .font(.system(size: 12))
            Stepper("", value: $session.nextCounter, in: 1...999)
                .labelsHidden()
            Button("重置") { session.resetCounter() }
                .font(.system(size: 12))
            hintText("点击画布放置，自动递增")
        case .pen:
            Toggle("路径平滑", isOn: smoothPenBinding)
                .toggleStyle(.switch)
                .font(.system(size: 12))
        case .highlighter:
            hintText("半透明荧光笔，按住 Shift 拉直线")
        case .spotlight:
            hintText("拖拽框出高亮区域，可框多个，其他区域自动变暗")
        case .crop:
            Picker("比例", selection: $session.cropAspect) {
                Text("自由").tag("free")
                Text("1:1").tag("1:1")
                Text("16:9").tag("16:9")
                Text("4:3").tag("4:3")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
            Button("应用裁剪") { session.applyCrop() }
                .buttonStyle(.borderedProminent)
                .disabled(!session.hasCropRect)
                .keyboardShortcut(.return, modifiers: [])
            Button("取消") { session.cancelCrop() }
            hintText("拖动边角调整，回车应用，Esc 取消")
        case .select:
            Button("复制标注 ⌘D") { session.duplicateSelected() }
                .disabled(session.selectedID == nil)
                .font(.system(size: 12))
            Button("删除") { session.deleteSelected() }
                .disabled(session.selectedID == nil)
                .font(.system(size: 12))
            hintText("拖拽移动，右下角手柄缩放，空白处拖拽平移")
        default:
            hintText("拖拽绘制，按住 Shift 约束形状")
        }
    }

    private func hintText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundColor(.secondary)
    }

    private var smoothPenBinding: Binding<Bool> {
        Binding(
            get: { SettingsStore.shared.smoothPen },
            set: { newValue in
                SettingsStore.shared.smoothPen = newValue
                session.objectWillChange.send()
            }
        )
    }

    // MARK: - 背景美化面板

    private var backgroundPanel: some View {
        VStack(spacing: 0) {
            HStack {
                Label("背景美化", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                iconButton(symbol: "xmark", help: "收起背景面板") {
                    session.showBackgroundPanel = false
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    Picker("画幅", selection: backgroundAspectBinding) {
                        Text("原始比例").tag("original")
                        Text("1:1").tag("1:1")
                        Text("16:9").tag("16:9")
                        Text("4:3").tag("4:3")
                        Text("3:2").tag("3:2")
                    }
                    backgroundSlider(title: "边距", value: backgroundBinding(\.padding), range: 0...240)
                    backgroundSlider(title: "圆角", value: backgroundBinding(\.cornerRadius), range: 0...60)
                    backgroundSlider(title: "阴影", value: backgroundBinding(\.shadow), range: 0...80)
                    Button {
                        session.autoBalanceBackground()
                    } label: {
                        Label("自动平衡", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                    }
                    .help("将边距设为图片短边的 8% 并居中")
                    Divider()
                    Text("背景预设").font(.subheadline.bold())
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 12) {
                        backgroundPresetSwatch(id: "none", name: "无背景", colors: [])
                        ForEach(AnnotateBackgroundPresets.all) { preset in
                            backgroundPresetSwatch(id: preset.id, name: preset.name, colors: preset.colors)
                        }
                    }
                }
                .padding(14)
            }
        }
        .frame(width: 222)
        .background(.thinMaterial)
    }

    private func backgroundPresetSwatch(id: String, name: String,
                                        colors: [NSColor]) -> some View {
        Button {
            session.setBackgroundPreset(id)
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    if colors.isEmpty {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color.secondary.opacity(0.15))
                        Image(systemName: "slash.circle")
                            .foregroundColor(.secondary)
                    } else if colors.count >= 2 {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(LinearGradient(
                                colors: colors.map { Color(nsColor: $0) },
                                startPoint: .topLeading, endPoint: .bottomTrailing))
                    } else {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color(nsColor: colors[0]))
                    }
                }
                .frame(width: 50, height: 34)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(session.background.presetID == id
                                ? SettingsPalette.accent : Color.secondary.opacity(0.35),
                                lineWidth: session.background.presetID == id ? 2.5 : 0.5)
                )
                Text(name)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(session.background.presetID == id ? .isSelected : [])
        .help(name)
    }

    private func backgroundSlider(title: String, value: Binding<Double>,
                                  range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value.wrappedValue))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            Slider(value: value, in: range, step: 1)
                .accessibilityLabel(title)
        }
    }

    private func backgroundBinding(_ keyPath: WritableKeyPath<BackgroundSettings, Double>)
        -> Binding<Double> {
        Binding(
            get: { session.background[keyPath: keyPath] },
            set: { newValue in
                var updated = session.background
                updated[keyPath: keyPath] = newValue
                session.background = updated
                if keyPath == \BackgroundSettings.padding, updated.hasBackground {
                    session.canvas?.fitToWindow()
                }
            }
        )
    }

    private var backgroundAspectBinding: Binding<String> {
        Binding(
            get: { session.background.aspect },
            set: { newValue in
                var updated = session.background
                updated.aspect = newValue
                session.background = updated
                session.canvas?.fitToWindow()
            }
        )
    }

    // MARK: - 底部导出栏

    private var bottomBar: some View {
        HStack(spacing: 10) {
            // 左下角缩放
            Button {
                session.canvas?.zoomBy(factor: 0.8)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("缩小")
            .help("缩小")
            Menu {
                Button("适应窗口") { session.canvas?.fitToWindow() }
                Button("100%") { session.canvas?.setZoom(1) }
                Button("50%") { session.canvas?.setZoom(0.5) }
                Button("200%") { session.canvas?.setZoom(2) }
            } label: {
                Text("\(session.zoomPercent)%")
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 52)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Button {
                session.canvas?.zoomBy(factor: 1.25)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("放大")
            .help("放大")
            Text("\(Int(session.baseImage.size.width)) × \(Int(session.baseImage.size.height))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary)

            Spacer()

            // 拖拽时才生成合成图文件。
            HStack(spacing: 6) {
                Image(systemName: "hand.draw")
                Text("拖出图片")
                    .font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(Capsule().fill(SettingsPalette.wash))
            .overlay(Capsule().stroke(SettingsPalette.accent.opacity(0.50), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .onDrag {
                if let url = session.dragFileURL(),
                   let provider = NSItemProvider(contentsOf: url) {
                    provider.suggestedName = url.lastPathComponent
                    return provider
                }
                return NSItemProvider(object: session.compositeImage())
            }
            .help("按住拖拽，把合成图拖到其它应用")

            Spacer()

            bottomButton(symbol: "square.and.arrow.up", title: "分享", help: "系统分享") {
                session.shareComposite()
            }
            bottomButton(symbol: "pin.fill", title: "贴图", help: "贴图到屏幕") {
                session.pinComposite()
            }
            bottomButton(symbol: "doc.on.doc", title: "复制", help: "复制合成图") {
                session.copyComposite()
            }
            bottomButton(symbol: "square.and.arrow.down", title: "另存为",
                         help: "另存为（⇧⌘S）") {
                session.saveAs()
            }
            bottomButton(symbol: "folder.badge.plus", title: "工程",
                         help: "保存 .shoter 工程包") {
                session.saveProject()
            }
            Button {
                session.done()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark")
                    Text("完成")
                }
                .font(.system(size: 13, weight: .bold))
                .frame(width: 82, height: 34)
            }
            .buttonStyle(EditorButtonStyle(selected: true))
            .help("完成并关闭编辑器")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func bottomButton(symbol: String, title: String, help: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: 14))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .frame(width: 48, height: 40)
        }
        .buttonStyle(EditorButtonStyle())
        .help(help)
    }
}

private extension AnnotateTool {
    var compactTitle: String {
        switch self {
        case .select: return "选择"
        case .rect: return "矩形"
        case .filledRect: return "填充"
        case .mosaic: return "打码"
        case .spotlight: return "高亮"
        case .counter: return "序号"
        case .pen: return "画笔"
        default: return title
        }
    }
}

private struct EditorButtonStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    init(selected: Bool = false) {
        self.selected = selected
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return configuration.label
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background {
                if selected {
                    shape.fill(SettingsPalette.lens)
                        .overlay(shape.fill(Color.black.opacity(0.09)))
                        .overlay(shape.strokeBorder(.white.opacity(0.46), lineWidth: 1))
                        .shadow(color: SettingsPalette.accent.opacity(0.26), radius: 4, y: 2)
                } else if hovered && enabled {
                    shape.fill(SettingsPalette.accent.opacity(0.12))
                }
            }
            .contentShape(shape)
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.32)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .onHover { hovered = $0 }
    }
}

// MARK: - 画布桥接

struct AnnotateCanvasRepresentable: NSViewRepresentable {
    let session: AnnotateSession

    func makeNSView(context: Context) -> AnnotateCanvasView {
        let canvas = AnnotateCanvasView()
        canvas.wantsLayer = true
        canvas.clipsToBounds = true
        canvas.session = session
        session.canvas = canvas
        return canvas
    }

    func updateNSView(_ canvas: AnnotateCanvasView, context: Context) {
        canvas.session = session
        session.canvas = canvas
        canvas.needsDisplay = true
        canvas.window?.invalidateCursorRects(for: canvas)
    }
}
