import AppKit
import Foundation

// MARK: - 坐标系约定（渲染与画布必须一致）
//
// 所有 AnnotationItem 的坐标都使用「图片点坐标」：
// - 原点在底图左下角，x 向右、y 向上（AppKit 原生方向，画布 NSView 不翻转）。
// - 图片区域为 (0, 0, base.size.width, base.size.height)，单位是 point。
// - 导出渲染时按底图实际像素 / point 尺寸的比例放大位图上下文，
//   因此 Retina 截图（像素为 point 的 2 倍）导出的合成图保持原始像素数。
// - 背景美化时，输出画布比图片大一圈，图片在输出中的原点由
//   AnnotateBackgroundLayout 计算，画布预览与导出共用同一套布局。

/// 背景美化设置（契约类型）。presetID == "none" 表示无背景。
struct BackgroundSettings: Codable, Equatable {
    var presetID: String
    var padding: Double
    var cornerRadius: Double
    var shadow: Double
    var aspect: String // "original" / "1:1" / "16:9" / "4:3" / "3:2"

    static let none = BackgroundSettings(presetID: "none", padding: 48,
                                         cornerRadius: 12, shadow: 24, aspect: "original")

    var hasBackground: Bool { presetID != "none" }
}

/// Codable 的点（NSPoint 本身不是 Codable）。
struct AnnotatePoint: Codable, Equatable {
    var x: Double
    var y: Double

    init(_ point: NSPoint) {
        x = Double(point.x)
        y = Double(point.y)
    }

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    var nsPoint: NSPoint { NSPoint(x: x, y: y) }
}

/// 一个非破坏性标注对象。kind 取值：
/// rect（空心矩形）/ filledRect（实心矩形）/ ellipse / line / arrow /
/// text / mosaic（打码）/ spotlight（聚光灯）/ counter（步骤序号）/
/// pen（自由画笔）/ highlighter（荧光笔）/ image（叠加图片）。
/// 区域类对象用 x/y/width/height；线条类用 points（line/arrow 为起止两点，
/// pen/highlighter 为轨迹点列），rect 字段同步保存其包围盒供命中测试。
struct AnnotationItem: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var kind: String
    var x: Double = 0
    var y: Double = 0
    var width: Double = 0
    var height: Double = 0
    var points: [AnnotatePoint] = []
    var colorHex: String = "#FF3B30"
    var lineWidth: Double = 4
    var alpha: Double = 1
    /// 样式子类型：arrow = standard/double/curved；mosaic = pixelate/blur/solid；
    /// pen = smooth/raw；text = label/plain。
    var style: String = ""
    var text: String = ""
    var fontSize: Double = 28
    var number: Int = 0
    /// 打码强度（像素块边长或模糊半径，图片点坐标）。
    var strength: Double = 12
    /// 叠加图片的 PNG 数据（kind == image 时）。
    var imageData: Data? = nil

    var rect: NSRect {
        get { NSRect(x: x, y: y, width: width, height: height) }
        set {
            x = Double(newValue.origin.x)
            y = Double(newValue.origin.y)
            width = Double(newValue.width)
            height = Double(newValue.height)
        }
    }

    var color: NSColor { AnnotateColor.nsColor(hex: colorHex) }

    /// 是否为用 points 描述轨迹的对象。
    var usesPoints: Bool {
        kind == "line" || kind == "arrow" || kind == "pen" || kind == "highlighter"
    }

    /// 平移（移动对象 / 裁剪后坐标同步）。
    mutating func translate(dx: CGFloat, dy: CGFloat) {
        x += Double(dx)
        y += Double(dy)
        points = points.map { AnnotatePoint(x: $0.x + Double(dx), y: $0.y + Double(dy)) }
    }

    var isFrameShape: Bool { ["rect", "filledRect", "ellipse"].contains(kind) }
    var usesStroke: Bool { ["rect", "ellipse", "line", "arrow", "pen", "highlighter"].contains(kind) }

    /// 按包围盒缩放（选择工具拖拽缩放手柄时）：把旧包围盒映射到新包围盒。
    mutating func rescale(from oldRect: NSRect, to newRect: NSRect) {
        guard oldRect.width > 0.5, oldRect.height > 0.5 else {
            rect = newRect
            return
        }
        let sx = newRect.width / oldRect.width
        let sy = newRect.height / oldRect.height
        points = points.map { p in
            AnnotatePoint(x: Double(newRect.minX + (CGFloat(p.x) - oldRect.minX) * sx),
                          y: Double(newRect.minY + (CGFloat(p.y) - oldRect.minY) * sy))
        }
        rect = newRect
        if kind == "text" {
            fontSize = max(8, fontSize * Double(sy))
        }
    }

    /// 重新计算 points 对象的包围盒（含线宽余量）。
    mutating func updateBoundsFromPoints() {
        guard let first = points.first else { return }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let pad = max(lineWidth, 6)
        rect = NSRect(x: minX - pad, y: minY - pad,
                      width: (maxX - minX) + pad * 2,
                      height: (maxY - minY) + pad * 2)
    }
}

// MARK: - 颜色工具（避免给 NSColor 加扩展，防止与其它模块重名）

enum AnnotateColor {
    static func nsColor(hex: String) -> NSColor {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else {
            return NSColor.systemRed
        }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                       green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255,
                       alpha: 1)
    }

    static func hex(from color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else { return "#FF3B30" }
        let r = Int(round(rgb.redComponent * 255))
        let g = Int(round(rgb.greenComponent * 255))
        let b = Int(round(rgb.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// 工具栏预设色板（12 色）。
    static let paletteHex: [String] = [
        "#FF3B30", "#FF9500", "#FFCC00", "#34C759",
        "#00C7BE", "#0EA5E9", "#5856D6", "#AF52DE",
        "#FF2D55", "#000000", "#8E8E93", "#FFFFFF",
    ]
}

// MARK: - 工具

enum AnnotateTool: String, CaseIterable {
    case select
    case rect
    case filledRect
    case ellipse
    case line
    case arrow
    case text
    case mosaic
    case spotlight
    case counter
    case pen
    case highlighter
    case crop

    var drawsFrame: Bool { self == .rect || self == .filledRect || self == .ellipse }

    var title: String {
        switch self {
        case .select: return "选择/移动"
        case .rect: return "空心矩形"
        case .filledRect: return "实心矩形"
        case .ellipse: return "椭圆"
        case .line: return "直线"
        case .arrow: return "箭头"
        case .text: return "文本"
        case .mosaic: return "隐私打码"
        case .spotlight: return "高亮区域"
        case .counter: return "步骤序号"
        case .pen: return "自由画笔"
        case .highlighter: return "荧光笔"
        case .crop: return "裁剪"
        }
    }

    var shortcut: String {
        switch self {
        case .select: return "V"
        case .rect: return "R"
        case .filledRect: return "F"
        case .ellipse: return "E"
        case .line: return "L"
        case .arrow: return "A"
        case .text: return "T"
        case .mosaic: return "P"
        case .spotlight: return "H"
        case .counter: return "C"
        case .pen: return "D"
        case .highlighter: return "M"
        case .crop: return "K"
        }
    }

    var symbolName: String {
        switch self {
        case .select: return "cursorarrow"
        case .rect: return "rectangle"
        case .filledRect: return "rectangle.fill"
        case .ellipse: return "circle"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .text: return "textformat"
        case .mosaic: return "checkerboard.rectangle"
        case .spotlight: return "flashlight.on.fill"
        case .counter: return "1.circle.fill"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .crop: return "crop"
        }
    }

    /// 顶部工具栏的 12 个标注工具（裁剪单独放在左侧操作组）。
    static let toolbarTools: [AnnotateTool] = [
        .select, .rect, .filledRect, .ellipse, .line, .arrow,
        .text, .mosaic, .spotlight, .counter, .pen, .highlighter,
    ]
}

// MARK: - 背景预设

struct AnnotateBackgroundPreset: Identifiable {
    var id: String
    var name: String
    /// 1 个颜色 = 纯色；2 个以上 = 对角渐变。
    var colorsHex: [String]

    var colors: [NSColor] { colorsHex.map { AnnotateColor.nsColor(hex: $0) } }
}

enum AnnotateBackgroundPresets {
    static let all: [AnnotateBackgroundPreset] = [
        AnnotateBackgroundPreset(id: "indigo", name: "靛蓝渐变", colorsHex: ["#5856D6", "#0EA5E9"]),
        AnnotateBackgroundPreset(id: "sunset", name: "落日", colorsHex: ["#FF9500", "#FF2D55"]),
        AnnotateBackgroundPreset(id: "ocean", name: "海洋", colorsHex: ["#0EA5E9", "#34C759"]),
        AnnotateBackgroundPreset(id: "grape", name: "葡萄", colorsHex: ["#AF52DE", "#5856D6"]),
        AnnotateBackgroundPreset(id: "peach", name: "蜜桃", colorsHex: ["#FFCC99", "#FF8FA3"]),
        AnnotateBackgroundPreset(id: "mint", name: "薄荷", colorsHex: ["#A7F3D0", "#6EE7B7"]),
        AnnotateBackgroundPreset(id: "sky", name: "晴空", colorsHex: ["#BFDBFE", "#93C5FD"]),
        AnnotateBackgroundPreset(id: "rose", name: "玫瑰", colorsHex: ["#FBCFE8", "#F9A8D4"]),
        AnnotateBackgroundPreset(id: "night", name: "夜幕", colorsHex: ["#1E293B", "#0F172A"]),
        AnnotateBackgroundPreset(id: "graphite", name: "石墨", colorsHex: ["#3A3A3C", "#1C1C1E"]),
        AnnotateBackgroundPreset(id: "paper", name: "纸白", colorsHex: ["#F5F5F7"]),
        AnnotateBackgroundPreset(id: "sand", name: "暖沙", colorsHex: ["#E8DCC8"]),
        AnnotateBackgroundPreset(id: "slate", name: "岩灰", colorsHex: ["#64748B"]),
        AnnotateBackgroundPreset(id: "forest", name: "森林", colorsHex: ["#166534", "#052E16"]),
        AnnotateBackgroundPreset(id: "candy", name: "糖果", colorsHex: ["#F472B6", "#A78BFA", "#60A5FA"]),
        AnnotateBackgroundPreset(id: "lemon", name: "柠檬", colorsHex: ["#FDE68A", "#F59E0B"]),
    ]

    static func preset(id: String) -> AnnotateBackgroundPreset? {
        all.first { $0.id == id }
    }
}

/// 背景美化布局：给定图片尺寸与设置，算出输出尺寸与图片在输出中的原点。
/// 画布预览与导出渲染共用，保证所见即所得。
enum AnnotateBackgroundLayout {
    static func layout(imageSize: NSSize, settings: BackgroundSettings?)
        -> (outputSize: NSSize, imageOrigin: NSPoint) {
        guard let settings, settings.hasBackground else {
            return (imageSize, .zero)
        }
        let padding = CGFloat(max(0, settings.padding))
        var outW = imageSize.width + padding * 2
        var outH = imageSize.height + padding * 2
        if let ratio = aspectRatio(settings.aspect) {
            // 只扩大画布、不裁剪图片，图片居中。
            if outW / outH < ratio {
                outW = outH * ratio
            } else {
                outH = outW / ratio
            }
        }
        let origin = NSPoint(x: (outW - imageSize.width) / 2,
                             y: (outH - imageSize.height) / 2)
        return (NSSize(width: outW, height: outH), origin)
    }

    static func aspectRatio(_ aspect: String) -> CGFloat? {
        switch aspect {
        case "1:1": return 1
        case "16:9": return 16.0 / 9.0
        case "4:3": return 4.0 / 3.0
        case "3:2": return 3.0 / 2.0
        default: return nil
        }
    }
}

// MARK: - 底图工具

enum AnnotateImageUtil {
    /// 底图的像素尺寸与缩放倍率（Retina 截图通常为 2）。
    static func pixelSize(of image: NSImage) -> NSSize {
        var best: NSSize? = nil
        for rep in image.representations {
            if let bitmap = rep as? NSBitmapImageRep, bitmap.pixelsWide > 0 {
                let size = NSSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
                if best == nil || size.width > (best?.width ?? 0) {
                    best = size
                }
            }
        }
        if let best, best.width > 0, best.height > 0 {
            return best
        }
        return image.size
    }

    static func scale(of image: NSImage) -> CGFloat {
        guard image.size.width > 0 else { return 1 }
        let s = pixelSize(of: image).width / image.size.width
        return min(max(s, 1), 4)
    }

    /// 创建一张指定 point 尺寸、按 scale 放大像素的位图并在其中绘制。
    /// 绘制坐标为 point 坐标、原点左下、y 向上。
    static func makeImage(pointSize: NSSize, scale: CGFloat,
                          draw: (NSRect) -> Void) -> NSImage {
        let pixelW = max(1, Int(round(pointSize.width * scale)))
        let pixelH = max(1, Int(round(pointSize.height * scale)))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0) else {
            return NSImage(size: pointSize)
        }
        // 先以物理像素建立位图上下文，避免点尺寸和手动缩放重复生效。
        let image = NSImage(size: pointSize)
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            let transform = NSAffineTransform()
            transform.scale(by: scale)
            transform.concat()
            draw(NSRect(origin: .zero, size: pointSize))
            context.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()
        }
        rep.size = pointSize
        image.addRepresentation(rep)
        return image
    }

    /// 按图片点坐标裁剪底图（rect 原点左下）。保持像素倍率。
    static func cropped(_ image: NSImage, to rect: NSRect) -> NSImage {
        let bounds = NSRect(origin: .zero, size: image.size)
        let clipped = rect.intersection(bounds)
        guard clipped.width > 1, clipped.height > 1 else { return image }
        let scale = scale(of: image)
        return makeImage(pointSize: clipped.size, scale: scale) { _ in
            image.draw(in: NSRect(x: -clipped.minX, y: -clipped.minY,
                                  width: image.size.width, height: image.size.height),
                       from: .zero, operation: .copy, fraction: 1)
        }
    }

    /// 旋转 90°（顺时针）/ 水平翻转 / 垂直翻转底图。保持像素倍率。
    static func transformed(_ image: NSImage, mode: String) -> NSImage {
        let w = image.size.width
        let h = image.size.height
        let scale = scale(of: image)
        switch mode {
        case "rotateCW":
            return makeImage(pointSize: NSSize(width: h, height: w), scale: scale) { _ in
                let t = NSAffineTransform()
                // 顺时针 90°：(x, y) -> (y, w - x)
                t.translateX(by: 0, yBy: w)
                t.rotate(byDegrees: -90)
                t.concat()
                image.draw(in: NSRect(x: 0, y: 0, width: w, height: h),
                           from: .zero, operation: .copy, fraction: 1)
            }
        case "flipH":
            return makeImage(pointSize: image.size, scale: scale) { _ in
                let t = NSAffineTransform()
                t.translateX(by: w, yBy: 0)
                t.scaleX(by: -1, yBy: 1)
                t.concat()
                image.draw(in: NSRect(x: 0, y: 0, width: w, height: h),
                           from: .zero, operation: .copy, fraction: 1)
            }
        case "flipV":
            return makeImage(pointSize: image.size, scale: scale) { _ in
                let t = NSAffineTransform()
                t.translateX(by: 0, yBy: h)
                t.scaleX(by: 1, yBy: -1)
                t.concat()
                image.draw(in: NSRect(x: 0, y: 0, width: w, height: h),
                           from: .zero, operation: .copy, fraction: 1)
            }
        default:
            return image
        }
    }
}

// MARK: - 裁剪四角框几何（纯函数，画布交互与自测共用）
//
// 裁剪交互（0.4.1 起）：选中裁剪工具即显示四角框，拖角调整大小
// （对角固定）、拖框内移动整框、拖边调整单边；不再从空白拖出区域。
// 坐标为图片点坐标、原点左下、y 向上：top = maxY 一侧。

enum CropCorner: CaseIterable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    /// 该角在矩形上的点。
    func point(in rect: NSRect) -> NSPoint {
        switch self {
        case .topLeft: return NSPoint(x: rect.minX, y: rect.maxY)
        case .topRight: return NSPoint(x: rect.maxX, y: rect.maxY)
        case .bottomLeft: return NSPoint(x: rect.minX, y: rect.minY)
        case .bottomRight: return NSPoint(x: rect.maxX, y: rect.minY)
        }
    }

    /// 对角（拖角时固定不动的锚点）。
    var opposite: CropCorner {
        switch self {
        case .topLeft: return .bottomRight
        case .topRight: return .bottomLeft
        case .bottomLeft: return .topRight
        case .bottomRight: return .topLeft
        }
    }
}

enum CropEdge: CaseIterable {
    case left
    case right
    case top
    case bottom
}

enum CropGeometry {
    /// 裁剪框最小边长（图片点坐标）。
    static let minSize: CGFloat = 24

    /// 初始裁剪框：图片内缩约 8%（四角易拖），比例锁定时居中适配。
    static func initialRect(imageSize: NSSize, aspect: String) -> NSRect {
        let bounds = NSRect(origin: .zero, size: imageSize)
        let insetX = imageSize.width * 0.08
        let insetY = imageSize.height * 0.08
        var rect = bounds.insetBy(dx: insetX, dy: insetY)
        if rect.width < minSize || rect.height < minSize {
            rect = bounds
        }
        if let ratio = AnnotateBackgroundLayout.aspectRatio(aspect) {
            rect = fitAspect(rect, ratio: ratio, in: bounds)
        }
        return rect
    }

    /// 把矩形调整为指定宽高比（保持中心，钳制在 bounds 内）。
    static func fitAspect(_ rect: NSRect, ratio: CGFloat, in bounds: NSRect) -> NSRect {
        var width = rect.width
        var height = width / ratio
        if height > rect.height {
            height = rect.height
            width = height * ratio
        }
        var result = NSRect(x: rect.midX - width / 2, y: rect.midY - height / 2,
                            width: width, height: height)
        result = clamp(result, in: bounds)
        return result
    }

    /// 钳制矩形完全落在 bounds 内（尺寸不变，只移位置；超大则缩小）。
    static func clamp(_ rect: NSRect, in bounds: NSRect) -> NSRect {
        var result = rect
        result.size.width = min(result.width, bounds.width)
        result.size.height = min(result.height, bounds.height)
        result.origin.x = min(max(result.minX, bounds.minX), bounds.maxX - result.width)
        result.origin.y = min(max(result.minY, bounds.minY), bounds.maxY - result.height)
        return result
    }

    /// 拖角：对角固定，目标点钳制在图片边界内并保证最小尺寸；
    /// 比例锁定时以拖动方向的宽高推导另一边，保持比例。
    static func dragCorner(rect: NSRect, corner: CropCorner, to point: NSPoint,
                           bounds: NSRect, aspect: String, minSize: CGFloat = CropGeometry.minSize) -> NSRect {
        let anchor = corner.opposite.point(in: rect)
        let clampedPoint = NSPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX),
            y: min(max(point.y, bounds.minY), bounds.maxY))
        // 拖动角相对锚点的方向（决定框在锚点的哪一侧）。
        let signX: CGFloat = corner == .topRight || corner == .bottomRight ? 1 : -1
        let signY: CGFloat = corner == .topLeft || corner == .topRight ? 1 : -1
        var width = max((clampedPoint.x - anchor.x) * signX, minSize)
        var height = max((clampedPoint.y - anchor.y) * signY, minSize)
        if let ratio = AnnotateBackgroundLayout.aspectRatio(aspect) {
            // 比例锁定：取能同时容纳拖动位置的较小一边推导。
            if width / ratio <= height {
                height = width / ratio
            } else {
                width = height * ratio
            }
            // 推导后仍须落在 bounds 内：按锚点到边界的可用空间等比缩小。
            let availableW = signX > 0 ? bounds.maxX - anchor.x : anchor.x - bounds.minX
            let availableH = signY > 0 ? bounds.maxY - anchor.y : anchor.y - bounds.minY
            let scale = min(1, availableW / width, availableH / height)
            width = max(width * scale, min(minSize, availableW))
            height = width / ratio
        } else {
            // 自由比例：宽高分别钳制到锚点与边界之间。
            let availableW = signX > 0 ? bounds.maxX - anchor.x : anchor.x - bounds.minX
            let availableH = signY > 0 ? bounds.maxY - anchor.y : anchor.y - bounds.minY
            width = min(width, availableW)
            height = min(height, availableH)
        }
        let origin = NSPoint(x: signX > 0 ? anchor.x : anchor.x - width,
                             y: signY > 0 ? anchor.y : anchor.y - height)
        return NSRect(origin: origin, size: NSSize(width: width, height: height))
    }

    /// 拖边：只调整该边，比例锁定时另一维居中跟随。
    static func dragEdge(rect: NSRect, edge: CropEdge, to point: NSPoint,
                         bounds: NSRect, aspect: String, minSize: CGFloat = CropGeometry.minSize) -> NSRect {
        var result = rect
        switch edge {
        case .left:
            let newMinX = min(max(point.x, bounds.minX), rect.maxX - minSize)
            result.origin.x = newMinX
            result.size.width = rect.maxX - newMinX
        case .right:
            let newMaxX = max(min(point.x, bounds.maxX), rect.minX + minSize)
            result.size.width = newMaxX - rect.minX
        case .bottom:
            let newMinY = min(max(point.y, bounds.minY), rect.maxY - minSize)
            result.origin.y = newMinY
            result.size.height = rect.maxY - newMinY
        case .top:
            let newMaxY = max(min(point.y, bounds.maxY), rect.minY + minSize)
            result.size.height = newMaxY - rect.minY
        }
        if let ratio = AnnotateBackgroundLayout.aspectRatio(aspect) {
            if edge == .left || edge == .right {
                let height = result.width / ratio
                result.origin.y = rect.midY - height / 2
                result.size.height = height
            } else {
                let width = result.height * ratio
                result.origin.x = rect.midX - width / 2
                result.size.width = width
            }
            result = clamp(result, in: bounds)
        }
        return result
    }

    /// 拖框内移动整框（尺寸不变，钳制在 bounds 内）。
    static func move(rect: NSRect, dx: CGFloat, dy: CGFloat, bounds: NSRect) -> NSRect {
        clamp(rect.offsetBy(dx: dx, dy: dy), in: bounds)
    }
}
