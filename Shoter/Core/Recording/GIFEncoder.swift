import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// GIF 编码（ImageIO / CGImageDestination）。全部本地完成，无第三方依赖。
///
/// 约定：
/// - 无限循环（loop count = 0）。
/// - 录屏采用采集时间差，静态图片序列每帧延迟 = 1 / fps；fps 会被夹到 1...30，避免写出 0 延迟的帧
///   （部分播放器会把过小延迟强制改成 0.1 秒，画面反而变慢）。
/// - 帧尺寸以第一帧为准；调用方（ScreenRecorder）已把宽度限制在 1280 以内，
///   这里不再缩放，避免重复处理。
enum GIFEncoder {

    /// 把一组帧编码成 GIF 数据。没有可用帧时返回 nil。
    static func makeGIFData(frames: [NSImage], fps: Double) -> Data? {
        let cgFrames = cgImages(from: frames)
        guard !cgFrames.isEmpty else { return nil }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.gif.identifier as CFString,
            cgFrames.count,
            nil
        ) else {
            return nil
        }
        addFrames(cgFrames, fps: fps, to: destination)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// 仅保存无损压缩的像素与重建参数，避免持有数百个全尺寸位图。
    struct Frame {
        let pixels: NSData
        let width: Int
        let height: Int
        let stride: Int
        let info: CGBitmapInfo
        let space: CGColorSpace
        let time: Double

        init?(_ image: CGImage, time: Double) {
            guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
                  let colorSpace = image.colorSpace,
                  let raw = image.dataProvider?.data,
                  let compressed = try? (raw as NSData).compressed(using: .lz4) else { return nil }
            pixels = compressed
            width = image.width
            height = image.height
            stride = image.bytesPerRow
            info = image.bitmapInfo
            space = colorSpace
            self.time = time
        }

        func decode() -> CGImage? {
            guard let raw = try? pixels.decompressed(using: .lz4),
                  let provider = CGDataProvider(data: raw as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: stride, space: space, bitmapInfo: info, provider: provider,
                           decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }

    static func writeGIF(frames: [Frame], fps: Double, duration: Double, to url: URL) throws {
        guard !frames.isEmpty else {
            throw NSError(
                domain: "Shoter.GIFEncoder",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "没有可编码的 GIF 帧"]
            )
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.gif.identifier as CFString,
            frames.count,
            nil
        ) else {
            throw NSError(
                domain: "Shoter.GIFEncoder",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "无法创建 GIF 文件：\(url.lastPathComponent)"]
            )
        }
        setLoop(on: destination)
        for (index, frame) in frames.enumerated() {
            let next = index + 1 < frames.count ? frames[index + 1].time : duration
            let delay = next > frame.time ? next - frame.time : 1 / max(1, fps)
            try autoreleasepool {
                guard let cg = frame.decode() else {
                    throw NSError(domain: "Shoter.GIFEncoder", code: 4,
                                  userInfo: [NSLocalizedDescriptionKey: "无法读取 GIF 缓存帧"])
                }
                add(cg, delay: delay, to: destination)
            }
        }
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(
                domain: "Shoter.GIFEncoder",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "GIF 编码失败"]
            )
        }
    }

    // MARK: - 内部

    private static func cgImages(from frames: [NSImage]) -> [CGImage] {
        frames.compactMap { image in
            image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }

    private static func addFrames(_ cgFrames: [CGImage], fps: Double, to destination: CGImageDestination) {
        let clampedFPS = min(max(fps, 1), 30)
        let delay = 1.0 / clampedFPS

        setLoop(on: destination)
        for frame in cgFrames { add(frame, delay: delay, to: destination) }
    }

    private static func setLoop(on destination: CGImageDestination) {
        let globalGIFProperties = [kCGImagePropertyGIFLoopCount: 0]
        let globalProperties = [kCGImagePropertyGIFDictionary: globalGIFProperties]
        CGImageDestinationSetProperties(destination, globalProperties as CFDictionary)

    }

    private static func add(_ frame: CGImage, delay: Double, to destination: CGImageDestination) {
        // 每帧属性：帧延迟。同时写 DelayTime 与 UnclampedDelayTime，
        // 让不同播放器读到的延迟一致。
        let frameGIFProperties = [
            kCGImagePropertyGIFDelayTime: delay,
            kCGImagePropertyGIFUnclampedDelayTime: delay
        ]
        let frameProperties = [kCGImagePropertyGIFDictionary: frameGIFProperties]
        CGImageDestinationAddImage(destination, frame, frameProperties as CFDictionary)
    }
}
