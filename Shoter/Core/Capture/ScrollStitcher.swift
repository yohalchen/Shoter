import AppKit
import Foundation
import Vision

/// 滚动长截图拼接。
///
/// 坐标与符号约定（全文件统一）：
/// - 像素行号 r 从图片顶部数起，r = 0 是最上面一行（CGImage 裁剪坐标同此）。
/// - 用户向下滚动 shift 行后，新帧 current 的第 r 行内容，
///   等于上一帧 previous 的第 r + shift 行内容（内容整体上移）。
/// - 新内容只出现在 current 底部 shift 行：current[H-shift ..< H]。
/// - estimateShift 返回正数 = 向下滚动了这么多行；0 = 两帧基本相同；
///   负数 = 向上回滚；nil = 无法可靠确定（重叠太少/画面太单调/匹配不唯一）。
///
/// 算法顺序：
/// 1. 两帧近乎相同直接返回 0；
/// 2. Vision VNTranslationalImageRegistrationRequest 估计平移，
///    其 ty 的符号约定在不同文档/版本间容易记反，所以正负两个候选
///    都用像素差验证，取验证通过且差异最小者——符号对错由数据说了算；
/// 3. Vision 失败或验证不过时，像素行签名匹配兜底：
///    每行抽样灰度签名，搜索使重叠区平均绝对差最小的 shift，
///    并要求最优解明显优于次优解（唯一性），否则返回 nil 宁可跳帧不拼错。
/// 匹配时排除右侧滚动条列与上下各 8% 固定带（固定表头/底栏不参与匹配）。
enum ScrollStitcher {

    /// 拼接结果总像素高度上限，防止无限滚动拼出巨图耗尽内存。
    private static let maxTotalHeight = 30_000
    /// 匹配接受的平均灰度差上限（0-255）。真实截图重叠区像素基本一致，
    /// 文字抗锯齿重绘会带来小差异；超过此值视为匹配不可靠。
    private static let acceptMeanDiff = 14.0

    // MARK: - 对外接口

    /// 估计 current 相对 previous 向下滚动的像素行数。
    /// - Parameter excludeRightPixels: 右侧要排除的像素列数（滚动条）。
    static func estimateShift(previous: CGImage,
                              current: CGImage,
                              excludeRightPixels: Int) -> Int? {
        guard previous.width == current.width,
              previous.width >= 16,
              previous.height >= 64,
              current.height >= 64 else {
            return nil
        }
        let exclude = min(max(0, excludeRightPixels), previous.width / 2)
        guard let prevGray = GrayFrame(cgImage: previous, excludeRightPixels: exclude),
              let currGray = GrayFrame(cgImage: current, excludeRightPixels: exclude) else {
            return nil
        }

        // 1) 近乎相同：没滚动（或滚动后又回到原位）。
        if let diff0 = meanAbsDiff(previous: prevGray, current: currGray, shift: 0,
                                   rowTarget: 160, sampleStride: 2),
           diff0 <= 1.0 {
            return 0
        }

        let minHeight = min(previous.height, current.height)
        let maxShift = maximumShift(height: minHeight)
        guard maxShift >= 1 else { return nil }

        // 2) Vision 平移配准 + 像素验证。
        if let visionShift = visionEstimate(previous: previous,
                                            current: current,
                                            excludeRightPixels: exclude,
                                            prevGray: prevGray,
                                            currGray: currGray,
                                            maxShift: maxShift) {
            return visionShift
        }

        // 3) 像素行签名匹配兜底。
        return pixelEstimate(previous: prevGray,
                             current: currGray,
                             maxShift: maxShift)
    }

    /// 把多帧纵向拼成长图：首帧全高，后续每帧只追加底部新内容条带。
    /// shift 为 0 / 负数 / 无法确定 / 过大的帧会被跳过，且不更新
    /// "上一接受帧"——后续帧继续与最后接受帧比较，滚动量累积后仍可拼上，
    /// 避免一次匹配失败就整段错位。总高超过上限时截断并停止。
    /// - Parameter excludeRightPoints: 右侧排除宽度（点，如滚动条约 16pt）。
    static func stitch(frames: [NSImage], excludeRightPoints: CGFloat) -> NSImage? {
        guard let first = frames.first else { return nil }
        if frames.count == 1 { return first }

        let session = Session()
        for image in frames {
            guard let cg = cgImage(from: image) else { continue }
            session.append(cg, size: image.size, excludeRightPoints: excludeRightPoints)
            if session.isFull { break }
        }
        return session.result()
    }

    /// 每个捕获流程独占，按顺序提交。仅保留上一接受帧和独立的新内容条带。
    final class Session {
        private var previous: CGImage?
        private var strips: [CGImage] = []
        private var height = 0
        private var pointSize = CGSize.zero
        private var failed = false
        var isFull: Bool { failed || height >= maxTotalHeight }

        func append(_ frame: CGImage, size: CGSize, excludeRightPoints: CGFloat) {
            guard !isFull else { return }
            guard let previous else {
                self.previous = frame
                pointSize = size
                height = frame.height
                strips.append(frame)
                return
            }
            let scale = CGFloat(frame.width) / max(1, pointSize.width)
            guard frame.width == previous.width, frame.height == previous.height,
                  let shift = ScrollStitcher.estimateShift(previous: previous, current: frame,
                      excludeRightPixels: Int((excludeRightPoints * scale).rounded())),
                  shift > 0, shift < frame.height else { return }

            // cropping 会持有原图，独立绘制以便下一帧到达后释放旧帧。
            let rows = min(shift, maxTotalHeight - height)
            let crop = CGRect(x: 0, y: frame.height - shift, width: frame.width, height: rows)
            guard let region = frame.cropping(to: crop),
                  let context = CGContext(data: nil, width: frame.width, height: rows,
                      bitsPerComponent: 8, bytesPerRow: frame.width * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                failed = true
                return
            }
            context.draw(region, in: CGRect(origin: .zero, size: crop.size))
            guard let strip = context.makeImage() else {
                failed = true
                return
            }
            strips.append(strip)
            height += rows
            self.previous = frame
        }

        func result() -> NSImage? {
            guard !failed, let first = strips.first else { return nil }
            if strips.count == 1 { return NSImage(cgImage: first, size: pointSize) }
            return ScrollStitcher.render(strips: strips, width: first.width, totalHeight: height,
                pointWidth: pointSize.width,
                pointHeight: pointSize.height * CGFloat(height) / CGFloat(first.height))
        }
    }

    // MARK: - Vision 配准

    private static func visionEstimate(previous: CGImage,
                                       current: CGImage,
                                       excludeRightPixels: Int,
                                       prevGray: GrayFrame,
                                       currGray: GrayFrame,
                                       maxShift: Int) -> Int? {
        // 裁掉右侧滚动条列再配准，避免滚动条滑块位置干扰平移估计。
        let usableWidth = previous.width - excludeRightPixels
        guard usableWidth >= 16,
              let prevCrop = previous.cropping(to: CGRect(x: 0, y: 0,
                                                           width: usableWidth,
                                                           height: previous.height)),
              let currCrop = current.cropping(to: CGRect(x: 0, y: 0,
                                                          width: usableWidth,
                                                          height: current.height)) else {
            return nil
        }

        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: currCrop,
                                                              options: [:])
        let handler = VNImageRequestHandler(cgImage: prevCrop, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first
                as? VNImageTranslationAlignmentObservation else { return nil }
        let transform = observation.alignmentTransform

        // 纯垂直滚动时横向平移应接近 0；横移过大说明配准不可信。
        guard abs(transform.tx) <= max(10, CGFloat(previous.width) * 0.06) else {
            return nil
        }

        // ty 符号约定不靠记忆：正负候选都拿像素差验证。
        var candidates: [Int] = []
        for value in [Int(transform.ty.rounded()), Int((-transform.ty).rounded())] {
            if value != 0, abs(value) <= maxShift, !candidates.contains(value) {
                candidates.append(value)
            }
        }

        var best: (shift: Int, diff: Double)?
        for candidate in candidates {
            guard let diff = meanAbsDiff(previous: prevGray, current: currGray,
                                         shift: candidate,
                                         rowTarget: 160, sampleStride: 2) else {
                continue
            }
            if best == nil || diff < best!.diff {
                best = (candidate, diff)
            }
        }
        guard let best = best, best.diff <= acceptMeanDiff else { return nil }
        return best.shift
    }

    // MARK: - 像素行签名匹配

    private static func pixelEstimate(previous: GrayFrame,
                                      current: GrayFrame,
                                      maxShift: Int) -> Int? {
        // 粗搜：正负两个方向都搜（回滚要能报负数，让 stitch 跳过而不是误拼）。
        var scored: [(shift: Int, diff: Double)] = []
        scored.reserveCapacity(maxShift * 2)
        for shift in 1...maxShift {
            if let diff = meanAbsDiff(previous: previous, current: current, shift: shift,
                                      rowTarget: 110, sampleStride: 3) {
                scored.append((shift, diff))
            }
            if let diff = meanAbsDiff(previous: previous, current: current, shift: -shift,
                                      rowTarget: 110, sampleStride: 3) {
                scored.append((-shift, diff))
            }
        }
        guard let best = scored.min(by: { $0.diff < $1.diff }) else { return nil }
        guard best.diff <= acceptMeanDiff else { return nil }

        // 唯一性：次优解（排除最优 ±3 行邻域）必须明显更差，
        // 否则画面太单调/周期性太强（如整页空白、等距横线），宁可返回 nil。
        let secondBest = scored
            .filter { abs($0.shift - best.shift) > 3 }
            .map { $0.diff }
            .min() ?? Double.greatestFiniteMagnitude
        let unique = best.diff <= 4.0 || secondBest >= best.diff * 1.4 + 2.0
        guard unique else { return nil }

        // 精修：最优 ±2 行内用全行、全抽样点复算，锁定精确行数。
        var refined = best
        for candidate in (best.shift - 2)...(best.shift + 2) {
            guard candidate != 0, abs(candidate) <= maxShift else { continue }
            // 不跨符号精修，避免把回滚误修成下滚（反之亦然）。
            guard (candidate > 0) == (best.shift > 0) else { continue }
            if let diff = meanAbsDiff(previous: previous, current: current, shift: candidate,
                                      rowTarget: Int.max, sampleStride: 1),
               diff < refined.diff {
                refined = (candidate, diff)
            }
        }
        guard refined.diff <= acceptMeanDiff + 2 else { return nil }
        return refined.shift
    }

    /// 最大可接受 shift：至少保留约 1/10 高度（且不少于 40 行）重叠，
    /// 且不超过帧高的 88%——重叠太少时匹配与验证都不可靠。
    private static func maximumShift(height: Int) -> Int {
        let minOverlap = max(40, height / 10)
        return min(Int(Double(height) * 0.88), height - minOverlap)
    }

    // MARK: - 灰度行签名与差异

    /// 一帧的灰度行签名：每行在可用宽度内均匀抽样 sampleCount 个灰度值。
    private struct GrayFrame {
        var width: Int
        var height: Int
        var sampleCount: Int
        /// 行优先平铺：rows[r * sampleCount + i]。
        var rows: [UInt8]

        init?(cgImage: CGImage, excludeRightPixels: Int) {
            let width = cgImage.width
            let height = cgImage.height
            guard width > 0, height > 0 else { return nil }
            let usableWidth = max(8, width - excludeRightPixels)
            let sampleCount = min(96, usableWidth)

            guard let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let data = context.data else {
                return nil
            }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)

            // CGContext 内存首行是图片顶行，与本文件行号约定一致。
            var rows = [UInt8](repeating: 0, count: height * sampleCount)
            for r in 0..<height {
                let rowBase = r * width * 4
                for i in 0..<sampleCount {
                    let x = min(usableWidth - 1,
                                Int((Double(i) + 0.5) * Double(usableWidth) / Double(sampleCount)))
                    let offset = rowBase + x * 4
                    let red = Int(pixels[offset])
                    let green = Int(pixels[offset + 1])
                    let blue = Int(pixels[offset + 2])
                    rows[r * sampleCount + i] = UInt8((red * 299 + green * 587 + blue * 114) / 1000)
                }
            }
            self.width = width
            self.height = height
            self.sampleCount = sampleCount
            self.rows = rows
        }
    }

    /// 按 shift 对齐后重叠区的平均绝对灰度差（0-255），越小越像同一内容。
    /// 对齐关系：current 第 r 行 ↔ previous 第 r + shift 行。
    /// 排除上下各 8% 固定带：固定表头/底栏在两帧中位置不变，
    /// 若参与匹配会把最优 shift 拉向 0。shift 很大、重叠很小时
    /// 固定带自适应缩小，保证至少有可比行。
    private static func meanAbsDiff(previous: GrayFrame,
                                    current: GrayFrame,
                                    shift: Int,
                                    rowTarget: Int,
                                    sampleStride: Int) -> Double? {
        // current 行号 r 的合法范围（不含固定带时）。
        var rStart = max(0, -shift)
        var rEnd = min(current.height, previous.height - shift)
        guard rEnd > rStart else { return nil }

        let minHeight = min(previous.height, current.height)
        var band = Int(Double(minHeight) * 0.08)
        // 固定带不能吃掉全部重叠：至少留 32 行可比（重叠本身更小时全留）。
        let overlap = rEnd - rStart
        if overlap - band * 2 < min(32, overlap) {
            band = max(0, (overlap - min(32, overlap)) / 2)
        }
        rStart += band
        rEnd -= band
        guard rEnd - rStart >= 8 else { return nil }

        let rowStep = rowTarget >= (rEnd - rStart)
            ? 1
            : max(1, (rEnd - rStart) / rowTarget)
        let sampleCount = min(previous.sampleCount, current.sampleCount)
        let stride = max(1, sampleStride)

        var total = 0
        var count = 0
        var r = rStart
        while r < rEnd {
            let prevBase = (r + shift) * previous.sampleCount
            let currBase = r * current.sampleCount
            var i = 0
            while i < sampleCount {
                total += abs(Int(previous.rows[prevBase + i]) - Int(current.rows[currBase + i]))
                count += 1
                i += stride
            }
            r += rowStep
        }
        guard count > 0 else { return nil }
        return Double(total) / Double(count)
    }

    // MARK: - 渲染拼接结果

    private static func render(strips: [CGImage],
                               width: Int,
                               totalHeight: Int,
                               pointWidth: CGFloat,
                               pointHeight: CGFloat) -> NSImage? {
        guard width > 0, totalHeight > 0,
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: totalHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        // 白底：条带若有透明像素，避免预乘后变黑。
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: totalHeight))

        // CGContext 原点在左下：从顶部往下排条带时，
        // 第 k 条带的绘制矩形 y = totalHeight - 已排高度 - 本条高度。
        // context.draw 会把 CGImage 正向画入矩形（图顶对矩形顶），无需翻转。
        var placedFromTop = 0
        for strip in strips {
            let stripHeight = strip.height
            let rect = CGRect(x: 0,
                              y: totalHeight - placedFromTop - stripHeight,
                              width: width,
                              height: stripHeight)
            context.draw(strip, in: rect)
            placedFromTop += stripHeight
        }

        guard let result = context.makeImage() else { return nil }
        return NSImage(cgImage: result,
                       size: NSSize(width: pointWidth, height: pointHeight))
    }

    // MARK: - NSImage → CGImage

    private static func cgImage(from image: NSImage) -> CGImage? {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cgImage
        }
        var pixelWidth = Int(image.size.width.rounded())
        var pixelHeight = Int(image.size.height.rounded())
        for rep in image.representations {
            pixelWidth = max(pixelWidth, rep.pixelsWide)
            pixelHeight = max(pixelHeight, rep.pixelsHigh)
        }
        guard pixelWidth > 0, pixelHeight > 0,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: pixelWidth,
                  pixelsHigh: pixelHeight,
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              ) else {
            return nil
        }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: image.size.width, height: image.size.height))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}
