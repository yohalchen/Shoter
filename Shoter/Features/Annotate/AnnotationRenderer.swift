import AppKit
import CoreImage
import Foundation

/// 非破坏性合成渲染：底图 + 打码 + 聚光灯压暗 + 矢量对象 + 背景美化。
/// 画布预览与导出共用 drawAnnotated / drawBackground，保证一致。
///
/// 绘制顺序说明：
/// 1. 底图
/// 2. 打码区域（像素化/模糊，基于底图内容，所以必须在矢量对象之前，
///    否则打码框下方的标注不会被遮住——这是有意的取舍，打码只处理原图）
/// 3. 聚光灯：所有聚光灯区域合并，用 even-odd 路径压暗区域外画面
/// 4. 其余矢量对象按创建顺序绘制（后建的在上层）
enum AnnotationRenderer {

    /// 契约 API：合成最终图片（含背景美化）。
    static func render(base: NSImage, items: [AnnotationItem],
                       background: BackgroundSettings?) -> NSImage {
        let annotated = renderAnnotated(base: base, items: items, useCache: false)
        guard let background, background.hasBackground else {
            return annotated
        }
        let layout = AnnotateBackgroundLayout.layout(imageSize: base.size,
                                                     settings: background)
        let scale = AnnotateImageUtil.scale(of: base)
        return AnnotateImageUtil.makeImage(pointSize: layout.outputSize, scale: scale) { rect in
            drawBackground(settings: background, in: rect)
            drawShadowedImage(annotated,
                              at: layout.imageOrigin,
                              size: base.size,
                              cornerRadius: CGFloat(background.cornerRadius),
                              shadow: CGFloat(background.shadow))
        }
    }

    /// 只合成底图 + 标注（不含背景），尺寸与底图相同、保持像素倍率。
    static func renderAnnotated(base: NSImage, items: [AnnotationItem],
                                useCache: Bool) -> NSImage {
        let scale = AnnotateImageUtil.scale(of: base)
        return AnnotateImageUtil.makeImage(pointSize: base.size, scale: scale) { _ in
            drawAnnotated(base: base, items: items, useCache: useCache)
        }
    }

    /// 在当前图形上下文中绘制底图 + 全部标注。
    /// 调用前上下文须已变换到图片点坐标（原点左下、y 向上、图片区域
    /// 为 (0,0,base.size)）。画布预览直接调用此函数。
    static func drawAnnotated(base: NSImage, items: [AnnotationItem], useCache: Bool) {
        let imageRect = NSRect(origin: .zero, size: base.size)
        base.draw(in: imageRect, from: .zero, operation: .copy, fraction: 1)

        // 打码先行（基于底图像素）。
        for item in items where item.kind == "mosaic" && item.style != "solid" {
            drawMosaic(item: item, base: base, useCache: useCache)
        }

        // 聚光灯合并压暗。
        let spotlights = items.filter { $0.kind == "spotlight" }
        if !spotlights.isEmpty {
            let path = NSBezierPath()
            path.windingRule = .evenOdd
            path.appendRect(imageRect)
            for item in spotlights {
                let r = item.rect.intersection(imageRect)
                if r.width > 1, r.height > 1 {
                    path.appendRoundedRect(r, xRadius: 8, yRadius: 8)
                }
            }
            NSColor.black.withAlphaComponent(0.55).setFill()
            path.fill()
        }

        // 矢量对象按顺序。
        for item in items where item.kind != "mosaic" && item.kind != "spotlight" {
            drawItem(item)
        }

        // Opaque redactions cover overlays and other effects as well as the base image.
        for item in items where item.kind == "mosaic" && item.style == "solid" {
            NSColor.black.setFill()
            item.rect.integral.intersection(imageRect).fill()
        }
    }

    /// 背景填充（渐变或纯色）到指定矩形。
    static func drawBackground(settings: BackgroundSettings, in rect: NSRect) {
        guard let preset = AnnotateBackgroundPresets.preset(id: settings.presetID) else {
            NSColor.white.setFill()
            rect.fill()
            return
        }
        let colors = preset.colors
        if colors.count >= 2,
           let gradient = NSGradient(colors: colors) {
            gradient.draw(in: rect, angle: -45)
        } else {
            (colors.first ?? NSColor.white).setFill()
            rect.fill()
        }
    }

    /// 带圆角与投影绘制图片（背景美化中的截图本体）。
    static func drawShadowedImage(_ image: NSImage, at origin: NSPoint, size: NSSize,
                                  cornerRadius: CGFloat, shadow: CGFloat) {
        let rect = NSRect(origin: origin, size: size)
        NSGraphicsContext.saveGraphicsState()
        if shadow > 0 {
            let nsShadow = NSShadow()
            nsShadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            nsShadow.shadowBlurRadius = shadow
            nsShadow.shadowOffset = NSSize(width: 0, height: -shadow * 0.35)
            nsShadow.set()
            // 先用圆角路径填充一次以产生投影，再裁剪绘制图片本体。
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius,
                         yRadius: cornerRadius).fill()
        }
        let clip = NSBezierPath(roundedRect: rect, xRadius: cornerRadius,
                                yRadius: cornerRadius)
        clip.addClip()
        image.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - 单个对象绘制

    static func drawItem(_ item: AnnotationItem) {
        let color = item.color.withAlphaComponent(CGFloat(item.alpha))
        let lineWidth = CGFloat(item.lineWidth)
        switch item.kind {
        case "rect":
            color.setStroke()
            let path = NSBezierPath(roundedRect: item.rect, xRadius: 4, yRadius: 4)
            path.lineWidth = lineWidth
            path.stroke()
        case "filledRect":
            color.setFill()
            NSBezierPath(roundedRect: item.rect, xRadius: 4, yRadius: 4).fill()
        case "ellipse":
            color.setStroke()
            let path = NSBezierPath(ovalIn: item.rect)
            path.lineWidth = lineWidth
            path.stroke()
        case "line":
            guard item.points.count >= 2 else { return }
            color.setStroke()
            let path = NSBezierPath()
            path.move(to: item.points[0].nsPoint)
            path.line(to: item.points[1].nsPoint)
            path.lineWidth = lineWidth
            path.lineCapStyle = .round
            path.stroke()
        case "arrow":
            drawArrow(item: item, color: color)
        case "text":
            drawText(item: item)
        case "counter":
            drawCounter(item: item)
        case "pen", "highlighter":
            drawStroke(item: item, color: color)
        case "image":
            if let image = overlayImage(for: item) {
                image.draw(in: item.rect, from: .zero, operation: .sourceOver, fraction: 1)
            }
        default:
            break
        }
    }

    private static func drawArrow(item: AnnotationItem, color: NSColor) {
        guard item.points.count >= 2 else { return }
        let start = item.points[0].nsPoint
        let end = item.points[1].nsPoint
        let lineWidth = CGFloat(item.lineWidth)
        color.setStroke()
        color.setFill()

        let path = NSBezierPath()
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        path.move(to: start)

        var endDirection: NSPoint
        var startDirection: NSPoint
        if item.style == "curved" {
            // 二次贝塞尔：控制点沿垂直方向偏移，弯曲箭头。
            let mid = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = max(hypot(dx, dy), 1)
            let offset = length * 0.22
            let control = NSPoint(x: mid.x - dy / length * offset,
                                  y: mid.y + dx / length * offset)
            path.curve(to: end, controlPoint1: control, controlPoint2: control)
            endDirection = NSPoint(x: end.x - control.x, y: end.y - control.y)
            startDirection = NSPoint(x: start.x - control.x, y: start.y - control.y)
        } else {
            path.line(to: end)
            endDirection = NSPoint(x: end.x - start.x, y: end.y - start.y)
            startDirection = NSPoint(x: start.x - end.x, y: start.y - end.y)
        }
        path.stroke()

        let headLength = max(12, lineWidth * 4.5)
        drawArrowHead(at: end, direction: endDirection, length: headLength)
        if item.style == "double" {
            drawArrowHead(at: start, direction: startDirection, length: headLength)
        }
    }

    private static func drawArrowHead(at tip: NSPoint, direction: NSPoint, length: CGFloat) {
        let len = max(hypot(direction.x, direction.y), 0.001)
        let ux = direction.x / len
        let uy = direction.y / len
        let spread: CGFloat = 0.42 // 箭头张角（弧度）
        let cosA = cos(spread)
        let sinA = sin(spread)
        // 两个翼点：方向向量反向并左右旋转 spread。
        let left = NSPoint(x: tip.x - length * (ux * cosA - uy * sinA),
                           y: tip.y - length * (uy * cosA + ux * sinA))
        let right = NSPoint(x: tip.x - length * (ux * cosA + uy * sinA),
                            y: tip.y - length * (uy * cosA - ux * sinA))
        let head = NSBezierPath()
        head.move(to: tip)
        head.line(to: left)
        head.line(to: right)
        head.close()
        head.fill()
    }

    private static func drawText(item: AnnotationItem) {
        guard !item.text.isEmpty else { return }
        if item.style == "label" {
            item.color.setFill()
            let radius = min(item.rect.height / 2, item.fontSize * 0.8)
            NSBezierPath(roundedRect: item.rect, xRadius: radius, yRadius: radius).fill()
        }
        let inset = item.textPadding
        (item.text as NSString).draw(with: item.rect.insetBy(dx: inset.width, dy: inset.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: item.textAttributes)
    }

    private static func drawCounter(item: AnnotationItem) {
        item.color.setFill()
        NSBezierPath(ovalIn: item.rect).fill()
        NSColor.white.setStroke()
        let ring = NSBezierPath(ovalIn: item.rect.insetBy(dx: 1, dy: 1))
        ring.lineWidth = 2
        ring.stroke()
        let fontSize = max(10, item.rect.height * 0.52)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: fontSize),
            .foregroundColor: NSColor.white,
        ]
        let label = "\(item.number)" as NSString
        let size = label.size(withAttributes: attrs)
        label.draw(at: NSPoint(x: item.rect.midX - size.width / 2,
                               y: item.rect.midY - size.height / 2),
                   withAttributes: attrs)
    }

    private static func drawStroke(item: AnnotationItem, color: NSColor) {
        guard item.points.count >= 2 else {
            if let p = item.points.first {
                color.setFill()
                let r = CGFloat(item.lineWidth) / 2
                NSBezierPath(ovalIn: NSRect(x: CGFloat(p.x) - r, y: CGFloat(p.y) - r,
                                            width: r * 2, height: r * 2)).fill()
            }
            return
        }
        color.setStroke()
        let path = NSBezierPath()
        path.lineWidth = CGFloat(item.lineWidth)
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        let pts = item.points.map { $0.nsPoint }
        path.move(to: pts[0])
        if item.style == "smooth", pts.count >= 3 {
            // Catmull-Rom 转三次贝塞尔平滑。
            for i in 0..<(pts.count - 1) {
                let p0 = i > 0 ? pts[i - 1] : pts[i]
                let p1 = pts[i]
                let p2 = pts[i + 1]
                let p3 = i + 2 < pts.count ? pts[i + 2] : p2
                let c1 = NSPoint(x: p1.x + (p2.x - p0.x) / 6,
                                 y: p1.y + (p2.y - p0.y) / 6)
                let c2 = NSPoint(x: p2.x - (p3.x - p1.x) / 6,
                                 y: p2.y - (p3.y - p1.y) / 6)
                path.curve(to: p2, controlPoint1: c1, controlPoint2: c2)
            }
        } else {
            for p in pts.dropFirst() {
                path.line(to: p)
            }
        }
        path.stroke()
    }

    // MARK: - 打码（CoreImage）

    /// 打码预览缓存：画布拖拽时避免每帧跑 CoreImage。
    /// 底图变化（裁剪/旋转/翻转）时由会话调用 invalidateMosaicCache。
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let mosaicCache = makeCache()
    private static let overlayCache = makeCache()

    private static func makeCache() -> NSCache<NSString, NSImage> {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }

    private static func cost(_ image: NSImage) -> Int {
        guard let rep = image.representations.first else { return 1 }
        return max(1, rep.pixelsWide * rep.pixelsHigh * 4)
    }

    static func invalidateMosaicCache() {
        mosaicCache.removeAllObjects()
    }

    private static func overlayImage(for item: AnnotationItem) -> NSImage? {
        guard let data = item.imageData else { return nil }
        let key = "\(item.id)|\(data.hashValue)" as NSString
        if let cached = overlayCache.object(forKey: key) {
            return cached
        }
        guard let image = NSImage(data: data) else {
            return nil
        }
        overlayCache.setObject(image, forKey: key, cost: cost(image))
        return image
    }

    private static func drawMosaic(item: AnnotationItem, base: NSImage, useCache: Bool) {
        let bounds = NSRect(origin: .zero, size: base.size)
        let rect = item.rect.intersection(bounds)
        guard rect.width > 1, rect.height > 1 else { return }
        let key = "\(item.id.uuidString)|\(rect)|\(item.style)|\(item.strength)|\(ObjectIdentifier(base))" as NSString
        if useCache, let cached = mosaicCache.object(forKey: key) {
            cached.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
            return
        }
        guard let processed = processedMosaicImage(item: item, base: base, rect: rect) else {
            // 处理失败时退化为不透明灰块，保证隐私内容不外露。
            NSColor.darkGray.setFill()
            rect.fill()
            return
        }
        if useCache {
            mosaicCache.setObject(processed, forKey: key, cost: cost(processed))
        }
        processed.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
    }

    /// 裁剪底图区域后做 CIPixellate / CIGaussianBlur，返回区域大小的图片。
    private static func processedMosaicImage(item: AnnotationItem, base: NSImage,
                                             rect: NSRect) -> NSImage? {
        let scale = AnnotateImageUtil.scale(of: base)
        // 先把区域单独画成位图（保持像素倍率），再交给 CoreImage。
        let region = AnnotateImageUtil.makeImage(pointSize: rect.size, scale: scale) { _ in
            base.draw(in: NSRect(x: -rect.minX, y: -rect.minY,
                                 width: base.size.width, height: base.size.height),
                      from: .zero, operation: .copy, fraction: 1)
        }
        guard let cgImage = region.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let input = CIImage(cgImage: cgImage)
        let strength = CGFloat(max(2, item.strength)) * scale
        let output: CIImage?
        if item.style == "blur" {
            // 高斯模糊边缘会变透明，先 clamp 再裁回原范围。
            let clamped = input.clampedToExtent()
            output = clamped.applyingFilter("CIGaussianBlur",
                                            parameters: [kCIInputRadiusKey: strength])
                .cropped(to: input.extent)
        } else {
            // 像素马赛克：块边长 = strength（像素）。
            output = input.clampedToExtent().applyingFilter("CIPixellate",
                                          parameters: [kCIInputScaleKey: strength,
                                                       kCIInputCenterKey: CIVector(x: strength / 2, y: strength / 2)])
                .cropped(to: input.extent)
        }
        guard let output else { return nil }
        guard let resultCG = context.createCGImage(output, from: input.extent) else {
            return nil
        }
        return NSImage(cgImage: resultCG, size: rect.size)
    }
}


extension AnnotationItem {
    var textPadding: NSSize {
        style == "label" ? NSSize(width: fontSize * 0.55, height: fontSize * 0.18) : .zero
    }

    var textAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.boldSystemFont(ofSize: fontSize),
         .foregroundColor: style == "label" ? NSColor.white : color]
    }

    // Keep the top left fixed in the image's bottom-up coordinate system.
    mutating func layoutText(topLeft: NSPoint, image: NSSize) {
        let pad = textPadding
        let limit = max(fontSize, image.width - 2 * pad.width)
        let string = (text.isEmpty ? " " : text) as NSString
        let measured = string.boundingRect(with: NSSize(width: limit, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: textAttributes)
        let width = min(limit, max(fontSize * 0.55, ceil(measured.width) + 2)) + 2 * pad.width
        let height = ceil(measured.height) + 2 * pad.height + 1
        rect = NSRect(x: max(0, min(image.width - width, topLeft.x)),
                      y: max(0, min(image.height, topLeft.y) - height),
                      width: width, height: height)
    }
}
