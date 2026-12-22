import AppKit
import Foundation
import SwiftUI

/// 标注画布（AppKit 高性能矢量画布）。
/// 视图坐标 -> 图片坐标：imagePoint = (viewPoint - pan) / zoom - backgroundOrigin，
/// 其中 backgroundOrigin 是背景美化时图片在输出画布中的原点（无背景时为 0）。
/// 绘制与导出共用 AnnotationRenderer.drawAnnotated，保证预览与导出一致。
final class AnnotateCanvasView: NSView {

    weak var session: AnnotateSession?

    private(set) var zoom: CGFloat = 1
    private var pan: NSPoint = .zero
    var spaceDown: Bool = false {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    private var followsWindow = true
    private var zoomUpdatePending = false
    private static let selectionColor = NSColor(SettingsPalette.accent)
    private static let workspaceWash = NSGradient(
        starting: selectionColor.withAlphaComponent(0.075),
        ending: NSColor(SettingsPalette.pink).withAlphaComponent(0.045)
    )

    // 拖拽状态
    private enum DragMode {
        case none
        case pan(startView: NSPoint, startPan: NSPoint)
        case draw(start: NSPoint)
        case move(itemID: UUID, last: NSPoint, undoPushed: Bool)
        case resize(itemID: UUID, original: AnnotationItem, undoPushed: Bool)
        // 裁剪四角框：拖角 / 拖边 / 拖框内移动（original 为按下时的框）。
        case cropCorner(corner: CropCorner)
        case cropEdge(edge: CropEdge, original: NSRect)
        case cropMove(start: NSPoint, original: NSRect)
    }
    private var dragMode: DragMode = .none
    private var draftItem: AnnotationItem?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    // MARK: - 坐标换算

    private var backgroundOrigin: NSPoint {
        guard let session else { return .zero }
        let layout = AnnotateBackgroundLayout.layout(
            imageSize: session.baseImage.size,
            settings: session.background.hasBackground ? session.background : nil)
        return layout.imageOrigin
    }

    private var outputSize: NSSize {
        guard let session else { return .zero }
        let layout = AnnotateBackgroundLayout.layout(
            imageSize: session.baseImage.size,
            settings: session.background.hasBackground ? session.background : nil)
        return layout.outputSize
    }

    func viewToImage(_ viewPoint: NSPoint) -> NSPoint {
        let origin = backgroundOrigin
        return NSPoint(x: (viewPoint.x - pan.x) / zoom - origin.x,
                       y: (viewPoint.y - pan.y) / zoom - origin.y)
    }

    // MARK: - 缩放 / 平移

    func fitToWindow() {
        let size = outputSize
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else {
            return
        }
        followsWindow = true
        let inset = min(40, min(bounds.width, bounds.height) * 0.08)
        let availableW = max(bounds.width - inset * 2, 50)
        let availableH = max(bounds.height - inset * 2, 50)
        zoom = min(availableW / size.width, availableH / size.height)
        zoom = min(max(zoom, 0.02), 8)
        pan = NSPoint(x: (bounds.width - size.width * zoom) / 2,
                      y: (bounds.height - size.height * zoom) / 2)
        updateZoomLabel()
        needsDisplay = true
    }

    func setZoom(_ newZoom: CGFloat) {
        zoomAround(viewPoint: NSPoint(x: bounds.midX, y: bounds.midY),
                   newZoom: newZoom)
    }

    func zoomBy(factor: CGFloat) {
        setZoom(zoom * factor)
    }

    private func zoomAround(viewPoint: NSPoint, newZoom: CGFloat) {
        followsWindow = false
        let clamped = min(max(newZoom, 0.02), 16)
        // 保持光标下的图片点不动。
        let imagePoint = viewToImage(viewPoint)
        zoom = clamped
        let origin = backgroundOrigin
        pan = NSPoint(x: viewPoint.x - (imagePoint.x + origin.x) * zoom,
                      y: viewPoint.y - (imagePoint.y + origin.y) * zoom)
        updateZoomLabel()
        needsDisplay = true
    }

    private func updateZoomLabel() {
        // SwiftUI 布局期间也可能触发尺寸更新，合并下一轮的百分比刷新。
        guard !zoomUpdatePending else { return }
        zoomUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.zoomUpdatePending = false
            let percent = Int(round(self.zoom * 100))
            if self.session?.zoomPercent != percent {
                self.session?.zoomPercent = percent
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // 滚轮缩放（以光标为中心）。
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        let factor = exp(delta * 0.01)
        zoomAround(viewPoint: convert(event.locationInWindow, from: nil),
                   newZoom: zoom * factor)
    }

    override func magnify(with event: NSEvent) {
        zoomAround(viewPoint: convert(event.locationInWindow, from: nil),
                   newZoom: zoom * (1 + event.magnification))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let oldSize = bounds.size
        super.setFrameSize(newSize)
        guard newSize != oldSize, newSize.width > 100, newSize.height > 100 else { return }
        if followsWindow {
            fitToWindow()
        } else {
            // 手动缩放或平移后，保持视口中心对应的图片位置。
            pan.x += (newSize.width - oldSize.width) / 2
            pan.y += (newSize.height - oldSize.height) / 2
            needsDisplay = true
        }
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let session else { return }
        // 工作区渐变只画在预览层，导出仍使用原图及用户选定的背景。
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.intersection(bounds).fill()
        Self.workspaceWash?.draw(in: bounds, angle: -45)

        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: pan.x, yBy: pan.y)
        transform.scale(by: zoom)
        let origin = backgroundOrigin
        transform.translateX(by: origin.x, yBy: origin.y)
        transform.concat()

        let imageRect = NSRect(origin: .zero, size: session.baseImage.size)
        if session.background.hasBackground {
            let outRect = NSRect(x: -origin.x, y: -origin.y,
                                 width: outputSize.width, height: outputSize.height)
            AnnotationRenderer.drawBackground(settings: session.background, in: outRect)
            // 截图本体：圆角 + 投影 + 裁剪后绘制标注。
            NSGraphicsContext.saveGraphicsState()
            let shadowValue = CGFloat(session.background.shadow)
            if shadowValue > 0 {
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
                shadow.shadowBlurRadius = shadowValue
                shadow.shadowOffset = NSSize(width: 0, height: -shadowValue * 0.35)
                shadow.set()
                NSColor.black.setFill()
                NSBezierPath(roundedRect: imageRect,
                             xRadius: CGFloat(session.background.cornerRadius),
                             yRadius: CGFloat(session.background.cornerRadius)).fill()
            }
            NSBezierPath(roundedRect: imageRect,
                         xRadius: CGFloat(session.background.cornerRadius),
                         yRadius: CGFloat(session.background.cornerRadius)).addClip()
            AnnotationRenderer.drawAnnotated(base: session.baseImage,
                                             items: session.items, useCache: true)
            drawDraftAndSelection(session: session)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            // 无背景：图片带柔和投影居中展示。
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
            shadow.shadowBlurRadius = 18 / zoom
            shadow.shadowOffset = NSSize(width: 0, height: -8 / zoom)
            shadow.set()
            NSColor.white.setFill()
            imageRect.fill()
            NSGraphicsContext.restoreGraphicsState()

            AnnotationRenderer.drawAnnotated(base: session.baseImage,
                                             items: session.items, useCache: true)
            drawDraftAndSelection(session: session)
        }

        if session.tool == .crop, let cropRect = session.cropRect {
            drawCropOverlay(cropRect: cropRect, imageRect: imageRect)
        }

        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawDraftAndSelection(session: AnnotateSession) {
        if let draft = draftItem {
            if draft.kind == "mosaic" || draft.kind == "spotlight" {
                // 拖拽中先画预览框，松手后正式渲染。高亮区域用亮色描边+
                // 轻填充，示意「框内保持明亮、框外变暗」，不要画成黑块。
                if draft.kind == "spotlight" {
                    NSColor.white.withAlphaComponent(0.14).setFill()
                    draft.rect.fill()
                    Self.selectionColor.setStroke()
                } else {
                    NSColor.black.withAlphaComponent(0.35).setFill()
                    draft.rect.fill()
                    NSColor.white.setStroke()
                }
                let border = NSBezierPath(rect: draft.rect)
                border.lineWidth = 1.5 / zoom
                border.setLineDash([6 / zoom, 4 / zoom], count: 2, phase: 0)
                border.stroke()
            } else {
                AnnotationRenderer.drawItem(draft)
            }
        }
        if let selected = session.selectedItem {
            let rect = selected.rect.insetBy(dx: -4 / zoom, dy: -4 / zoom)
            Self.selectionColor.setStroke()
            let border = NSBezierPath(rect: rect)
            border.lineWidth = 1.5 / zoom
            border.setLineDash([6 / zoom, 4 / zoom], count: 2, phase: 0)
            border.stroke()
            // 右下角缩放手柄（y 向上坐标系中为 maxX/minY 角）。
            let handleSize: CGFloat = 10 / zoom
            let handle = NSRect(x: selected.rect.maxX - handleSize / 2,
                                y: selected.rect.minY - handleSize / 2,
                                width: handleSize, height: handleSize)
            NSColor.white.setFill()
            handle.fill()
            Self.selectionColor.setStroke()
            let handlePath = NSBezierPath(rect: handle)
            handlePath.lineWidth = 1.5 / zoom
            handlePath.stroke()
        }
    }

    /// 裁剪四角框：框外压暗 + 三分网格 + 醒目 L 形粗角标与圆形手柄 +
    /// 边中点手柄 + 操作提示。线宽/字号按 zoom 反比，保持屏幕上恒定粗细。
    private func drawCropOverlay(cropRect: NSRect, imageRect: NSRect) {
        // 框外压暗
        let path = NSBezierPath()
        path.windingRule = .evenOdd
        path.appendRect(imageRect)
        path.appendRect(cropRect)
        NSColor.black.withAlphaComponent(0.5).setFill()
        path.fill()

        // 三分网格
        NSColor.white.withAlphaComponent(0.45).setStroke()
        let thirds = NSBezierPath()
        thirds.lineWidth = 1 / zoom
        for i in 1...2 {
            let x = cropRect.minX + cropRect.width * CGFloat(i) / 3
            thirds.move(to: NSPoint(x: x, y: cropRect.minY))
            thirds.line(to: NSPoint(x: x, y: cropRect.maxY))
            let y = cropRect.minY + cropRect.height * CGFloat(i) / 3
            thirds.move(to: NSPoint(x: cropRect.minX, y: y))
            thirds.line(to: NSPoint(x: cropRect.maxX, y: y))
        }
        thirds.stroke()

        // 框线
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: cropRect)
        border.lineWidth = 1.5 / zoom
        border.stroke()

        // 四角 L 形粗角标（强调色，提示可拖动）
        let arm = 24 / zoom
        Self.selectionColor.setStroke()
        for corner in CropCorner.allCases {
            let p = corner.point(in: cropRect)
            let dirX: CGFloat = (corner == .topLeft || corner == .bottomLeft) ? 1 : -1
            let dirY: CGFloat = (corner == .bottomLeft || corner == .bottomRight) ? 1 : -1
            let bracket = NSBezierPath()
            bracket.lineWidth = 4 / zoom
            bracket.lineCapStyle = .round
            bracket.move(to: NSPoint(x: p.x + dirX * arm, y: p.y))
            bracket.line(to: p)
            bracket.line(to: NSPoint(x: p.x, y: p.y + dirY * arm))
            bracket.stroke()
        }

        // 四角圆形手柄 + 边中点手柄（白底强调色描边）
        let handleRadius = 7 / zoom
        var handleCenters = CropCorner.allCases.map { $0.point(in: cropRect) }
        handleCenters += [
            NSPoint(x: cropRect.midX, y: cropRect.maxY),
            NSPoint(x: cropRect.midX, y: cropRect.minY),
            NSPoint(x: cropRect.minX, y: cropRect.midY),
            NSPoint(x: cropRect.maxX, y: cropRect.midY),
        ]
        for center in handleCenters {
            let circle = NSRect(x: center.x - handleRadius, y: center.y - handleRadius,
                                width: handleRadius * 2, height: handleRadius * 2)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: circle).fill()
            Self.selectionColor.setStroke()
            let ring = NSBezierPath(ovalIn: circle)
            ring.lineWidth = 2 / zoom
            ring.stroke()
        }

        drawCropHint(in: cropRect)
    }

    /// 裁剪框内顶部操作提示胶囊。
    private func drawCropHint(in cropRect: NSRect) {
        let text = "拖动四角裁剪 · 拖动框内移动 · Enter 应用 · Esc 取消"
        let fontSize = 13 / zoom
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let padX = 12 / zoom
        let padY = 6 / zoom
        let pillSize = NSSize(width: textSize.width + padX * 2,
                              height: textSize.height + padY * 2)
        // 框太窄时不画提示，避免溢出遮挡画面。
        guard pillSize.width < cropRect.width - 16 / zoom,
              pillSize.height < cropRect.height / 3 else { return }
        let pill = NSRect(x: cropRect.midX - pillSize.width / 2,
                          y: cropRect.maxY - pillSize.height - 12 / zoom,
                          width: pillSize.width, height: pillSize.height)
        NSColor.black.withAlphaComponent(0.62).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2,
                     yRadius: pill.height / 2).fill()
        (text as NSString).draw(
            at: NSPoint(x: pill.minX + padX, y: pill.minY + padY),
            withAttributes: attrs)
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        guard let session else { return }
        window?.makeFirstResponder(self)
        let viewPoint = convert(event.locationInWindow, from: nil)
        let point = viewToImage(viewPoint)

        if spaceDown || event.buttonNumber == 2 {
            dragMode = .pan(startView: viewPoint, startPan: pan)
            NSCursor.closedHand.set()
            return
        }

        switch session.tool {
        case .select:
            // 先看是否点中选中对象的缩放手柄。
            if let selected = session.selectedItem {
                let handleTolerance = 10 / zoom
                let handlePoint = NSPoint(x: selected.rect.maxX, y: selected.rect.minY)
                if abs(point.x - handlePoint.x) <= handleTolerance,
                   abs(point.y - handlePoint.y) <= handleTolerance {
                    dragMode = .resize(itemID: selected.id, original: selected,
                                       undoPushed: false)
                    return
                }
            }
            if let hit = hitTest(point: point, session: session) {
                if event.clickCount == 2, hit.kind == "text" {
                    session.selectedID = hit.id
                    session.editText(item: hit)
                    return
                }
                session.selectedID = hit.id
                dragMode = .move(itemID: hit.id, last: point, undoPushed: false)
                needsDisplay = true
            } else {
                session.selectedID = nil
                // 选择工具拖拽空白处平移画布。
                dragMode = .pan(startView: viewPoint, startPan: pan)
                needsDisplay = true
            }
        case .text:
            session.placeText(at: point)
        case .counter:
            session.placeCounter(at: point)
        case .crop:
            // 四角框交互：先判四角，再判四边，再判框内移动；框外点击不重画区域。
            if session.cropRect == nil {
                session.beginCrop()
            }
            guard let rect = session.cropRect else { return }
            let cornerTolerance = 16 / zoom
            if let corner = CropCorner.allCases.first(where: {
                let p = $0.point(in: rect)
                return abs(point.x - p.x) <= cornerTolerance
                    && abs(point.y - p.y) <= cornerTolerance
            }) {
                dragMode = .cropCorner(corner: corner)
            } else if let edge = cropEdgeHit(point: point, rect: rect) {
                dragMode = .cropEdge(edge: edge, original: rect)
            } else if rect.contains(point) {
                dragMode = .cropMove(start: point, original: rect)
                NSCursor.closedHand.set()
            } else {
                dragMode = .none
            }
            needsDisplay = true
        default:
            draftItem = makeDraftItem(tool: session.tool, at: point, session: session)
            dragMode = .draw(start: point)
            needsDisplay = true
        }
    }

    /// 中键拖拽平移。
    override func otherMouseDown(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)
        dragMode = .pan(startView: viewPoint, startPan: pan)
        NSCursor.closedHand.set()
    }

    override func otherMouseDragged(with event: NSEvent) {
        mouseDragged(with: event)
    }

    override func otherMouseUp(with event: NSEvent) {
        dragMode = .none
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let session else { return }
        let viewPoint = convert(event.locationInWindow, from: nil)
        let point = viewToImage(viewPoint)
        let shift = event.modifierFlags.contains(.shift)

        switch dragMode {
        case .none:
            break
        case .pan(let startView, let startPan):
            followsWindow = false
            pan = NSPoint(x: startPan.x + viewPoint.x - startView.x,
                          y: startPan.y + viewPoint.y - startView.y)
            needsDisplay = true
        case .draw(let start):
            updateDraft(from: start, to: point, shift: shift, session: session)
            needsDisplay = true
        case .move(let itemID, let last, let undoPushed):
            if let index = session.items.firstIndex(where: { $0.id == itemID }) {
                if !undoPushed {
                    session.pushUndo()
                    dragMode = .move(itemID: itemID, last: point, undoPushed: true)
                } else {
                    dragMode = .move(itemID: itemID, last: point, undoPushed: true)
                }
                session.items[index].translate(dx: point.x - last.x, dy: point.y - last.y)
                needsDisplay = true
            }
        case .resize(let itemID, let original, let undoPushed):
            if let index = session.items.firstIndex(where: { $0.id == itemID }) {
                if !undoPushed {
                    session.pushUndo()
                    dragMode = .resize(itemID: itemID, original: original, undoPushed: true)
                }
                // 手柄在右下角：左上角（minX/maxY）固定。
                var newRect = NSRect(x: original.rect.minX,
                                     y: min(point.y, original.rect.maxY - 8),
                                     width: max(point.x - original.rect.minX, 8),
                                     height: 0)
                newRect.size.height = original.rect.maxY - newRect.minY
                if shift, original.rect.height > 0 {
                    // Shift 保持宽高比。
                    let ratio = original.rect.width / original.rect.height
                    newRect.size.height = newRect.width / ratio
                    newRect.origin.y = original.rect.maxY - newRect.height
                }
                var item = original
                item.rescale(from: original.rect, to: newRect)
                session.items[index] = item
                needsDisplay = true
            }
        case .cropCorner(let corner):
            if let rect = session.cropRect {
                let bounds = NSRect(origin: .zero, size: session.baseImage.size)
                session.cropRect = CropGeometry.dragCorner(
                    rect: rect, corner: corner, to: point,
                    bounds: bounds, aspect: session.cropAspect)
                session.hasCropRect = true
            }
            needsDisplay = true
        case .cropEdge(let edge, let original):
            let bounds = NSRect(origin: .zero, size: session.baseImage.size)
            session.cropRect = CropGeometry.dragEdge(
                rect: original, edge: edge, to: point,
                bounds: bounds, aspect: session.cropAspect)
            session.hasCropRect = true
            needsDisplay = true
        case .cropMove(let start, let original):
            let bounds = NSRect(origin: .zero, size: session.baseImage.size)
            session.cropRect = CropGeometry.move(
                rect: original, dx: point.x - start.x, dy: point.y - start.y,
                bounds: bounds)
            session.hasCropRect = true
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let session else { return }
        if case .draw = dragMode, let draft = draftItem {
            if isDraftValid(draft) {
                session.addItem(draft)
            }
            draftItem = nil
        }
        dragMode = .none
        needsDisplay = true
    }

    private func isDraftValid(_ item: AnnotationItem) -> Bool {
        switch item.kind {
        case "pen", "highlighter":
            return item.points.count >= 2
        case "line", "arrow":
            guard item.points.count >= 2 else { return false }
            let a = item.points[0]
            let b = item.points[1]
            return hypot(b.x - a.x, b.y - a.y) > 4
        default:
            return item.rect.width > 4 && item.rect.height > 4
        }
    }

    private func makeDraftItem(tool: AnnotateTool, at point: NSPoint,
                               session: AnnotateSession) -> AnnotationItem {
        var item = AnnotationItem(kind: tool.rawValue == "filledRect" ? "filledRect" : tool.rawValue)
        item.colorHex = session.colorHex
        item.lineWidth = session.lineWidth
        item.rect = NSRect(origin: point, size: .zero)
        switch tool {
        case .arrow:
            item.style = session.arrowStyle
            item.points = [AnnotatePoint(point), AnnotatePoint(point)]
        case .line:
            item.points = [AnnotatePoint(point), AnnotatePoint(point)]
        case .pen:
            item.style = SettingsStore.shared.smoothPen ? "smooth" : "raw"
            item.points = [AnnotatePoint(point)]
        case .highlighter:
            item.style = "raw"
            item.alpha = 0.35
            item.lineWidth = max(session.lineWidth * 3.5, 12)
            item.points = [AnnotatePoint(point)]
        case .mosaic:
            item.style = session.mosaicMode
            item.strength = session.mosaicStrength
        default:
            break
        }
        return item
    }

    private func updateDraft(from start: NSPoint, to point: NSPoint,
                             shift: Bool, session: AnnotateSession) {
        guard var draft = draftItem else { return }
        switch draft.kind {
        case "pen":
            draft.points.append(AnnotatePoint(point))
            draft.updateBoundsFromPoints()
        case "highlighter":
            if shift {
                // Shift 拉直线。
                if draft.points.count >= 2 {
                    draft.points[1] = AnnotatePoint(point)
                } else {
                    draft.points.append(AnnotatePoint(point))
                }
            } else {
                draft.points.append(AnnotatePoint(point))
            }
            draft.updateBoundsFromPoints()
        case "line", "arrow":
            var end = point
            if shift {
                // Shift 吸附 45°。
                let dx = point.x - start.x
                let dy = point.y - start.y
                let angle = atan2(dy, dx)
                let snapped = (angle / (CGFloat.pi / 4)).rounded() * (CGFloat.pi / 4)
                let length = hypot(dx, dy)
                end = NSPoint(x: start.x + cos(snapped) * length,
                              y: start.y + sin(snapped) * length)
            }
            draft.points = [AnnotatePoint(start), AnnotatePoint(end)]
            draft.updateBoundsFromPoints()
        default:
            var rect = NSRect(x: min(start.x, point.x), y: min(start.y, point.y),
                              width: abs(point.x - start.x),
                              height: abs(point.y - start.y))
            if shift, draft.kind == "rect" || draft.kind == "filledRect"
                || draft.kind == "ellipse" {
                let side = max(rect.width, rect.height)
                rect.size = NSSize(width: side, height: side)
                if point.x < start.x { rect.origin.x = start.x - side }
                if point.y < start.y { rect.origin.y = start.y - side }
            }
            draft.rect = rect
        }
        draftItem = draft
    }

    /// 裁剪边命中：点在某条边附近（容差按 zoom 反比）且投影落在边段内。
    private func cropEdgeHit(point: NSPoint, rect: NSRect) -> CropEdge? {
        let tolerance = 10 / zoom
        let withinX = point.x >= rect.minX - tolerance && point.x <= rect.maxX + tolerance
        let withinY = point.y >= rect.minY - tolerance && point.y <= rect.maxY + tolerance
        if withinY, abs(point.x - rect.minX) <= tolerance { return .left }
        if withinY, abs(point.x - rect.maxX) <= tolerance { return .right }
        if withinX, abs(point.y - rect.maxY) <= tolerance { return .top }
        if withinX, abs(point.y - rect.minY) <= tolerance { return .bottom }
        return nil
    }

    // MARK: - 命中测试

    private func hitTest(point: NSPoint, session: AnnotateSession) -> AnnotationItem? {
        // 先测矢量对象，再测打码/聚光灯（后者面积大，容易挡住下层对象）。
        let ordered = Array(session.items.reversed())
        for item in ordered where item.kind != "spotlight" && item.kind != "mosaic" {
            if hits(item: item, point: point) { return item }
        }
        for item in ordered where item.kind == "spotlight" || item.kind == "mosaic" {
            if hits(item: item, point: point) { return item }
        }
        return nil
    }

    private func hits(item: AnnotationItem, point: NSPoint) -> Bool {
        let tolerance = max(8 / zoom, CGFloat(item.lineWidth))
        switch item.kind {
        case "line", "arrow":
            guard item.points.count >= 2 else { return false }
            return distance(point, toSegment: item.points[0].nsPoint,
                            item.points[1].nsPoint) <= tolerance
        case "pen", "highlighter":
            guard item.points.count >= 2 else { return false }
            for i in 0..<(item.points.count - 1) {
                if distance(point, toSegment: item.points[i].nsPoint,
                            item.points[i + 1].nsPoint) <= tolerance {
                    return true
                }
            }
            return false
        case "ellipse", "counter":
            let rx = item.rect.width / 2
            let ry = item.rect.height / 2
            guard rx > 0, ry > 0 else { return false }
            let dx = (point.x - item.rect.midX) / rx
            let dy = (point.y - item.rect.midY) / ry
            return dx * dx + dy * dy <= 1.2
        default:
            return item.rect.insetBy(dx: -tolerance / 2, dy: -tolerance / 2)
                .contains(point)
        }
    }

    private func distance(_ p: NSPoint, toSegment a: NSPoint, _ b: NSPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        if lengthSquared == 0 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        var t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared
        t = min(max(t, 0), 1)
        let projection = NSPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(p.x - projection.x, p.y - projection.y)
    }

    // MARK: - 光标

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let session else { return }
        let cursor: NSCursor
        if spaceDown {
            cursor = .openHand
        } else if session.tool == .select {
            cursor = .arrow
        } else {
            cursor = .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
        // 裁剪框内显示抓手光标，提示可拖动移动整框。
        if session.tool == .crop, let rect = session.cropRect {
            let origin = backgroundOrigin
            let viewRect = NSRect(
                x: pan.x + (rect.minX + origin.x) * zoom,
                y: pan.y + (rect.minY + origin.y) * zoom,
                width: rect.width * zoom,
                height: rect.height * zoom)
            addCursorRect(viewRect.intersection(bounds), cursor: .openHand)
        }
    }
}
