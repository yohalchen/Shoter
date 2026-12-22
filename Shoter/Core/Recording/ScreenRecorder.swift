import AppKit
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

// MARK: - 录制选项

/// 一次录制的全部选项。由协调者从设置组装，或直接用 fromSettings()。
struct RecordingOptions {
    var format: String        // "mp4" / "gif"
    var fps: Int              // MP4 1...60，GIF 实际采样上限 15
    var quality: String       // "high" / "medium" / "low"
    var systemAudio: Bool
    var microphone: Bool
    var hevc: Bool
    var clickHighlight: Bool
    var keyHUD: Bool
    var camera: Bool

    init(
        format: String = "mp4",
        fps: Int = 30,
        quality: String = "high",
        systemAudio: Bool = true,
        microphone: Bool = false,
        hevc: Bool = false,
        clickHighlight: Bool = false,
        keyHUD: Bool = false,
        camera: Bool = false
    ) {
        self.format = format
        self.fps = fps
        self.quality = quality
        self.systemAudio = systemAudio
        self.microphone = microphone
        self.hevc = hevc
        self.clickHighlight = clickHighlight
        self.keyHUD = keyHUD
        self.camera = camera
    }

    static func fromSettings() -> RecordingOptions {
        let settings = SettingsStore.shared
        return RecordingOptions(
            format: settings.recordingFormat,
            fps: settings.recordingFPS,
            quality: settings.recordingQuality,
            systemAudio: settings.recordSystemAudio,
            microphone: settings.recordMicrophone,
            hevc: settings.recordingHEVC,
            clickHighlight: settings.recordClickHighlight,
            keyHUD: settings.recordKeyHUD,
            camera: settings.recordCamera
        )
    }
}

private enum RecorderError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

// MARK: - 录屏器
//
// 管线：SCStream（画面 + 系统音频）→ AVAssetWriter（MP4，H.264/HEVC + AAC）
//       SCStream（画面）→ 帧数组 → GIFEncoder（GIF，≤15fps、≤60 秒/900 帧）
//       AVCaptureSession（麦克风，仅已授权时）→ 第二条 AAC 音频轨
//
// 线程模型：
// - start/stop 可从任意线程调用；覆盖层与 Timer 切到主线程，回调切回主线程。
// - SCStreamOutput 与麦克风回调统一进串行 sampleQueue，writer 的 append
//   只发生在该队列；stop 时先关 acceptingSamples 再用 sampleQueue.sync
//   排空在途帧，然后才 finishWriting，避免并发写 writer。
// - isRecording/isStarting 等状态位用 NSLock 保护。
// - 时间戳一律相对首帧视频 PTS 归零，音频样本复制后改写时间戳再 append。
//
// onError 兼作非致命警告通道（契约要求）：麦克风/摄像头/辅助功能未授权时
// 跳过对应功能并经 onError 提示，录制本身继续；不弹窗索取权限。
final class ScreenRecorder: NSObject {
    static let shared = ScreenRecorder()

    var onFinished: ((URL) -> Void)?
    var onStopped: (() -> Void)?
    var onTick: ((TimeInterval) -> Void)?
    var onError: ((String) -> Void)?

    private let stateLock = NSLock()
    private var _isRecording = false
    private var isStarting = false
    private var isFinishing = false
    private var stopRequested = false
    private var acceptingSamples = false

    var isRecording: Bool {
        stateLock.withLock { _isRecording || isStarting }
    }

    private let sampleQueue = DispatchQueue(label: "com.local.shoter.recorder.samples")
    private let overlays = RecordingOverlays()
    private let ciContext = CIContext()

    // 以下对象在启动阶段创建、停止阶段释放；append 只在 sampleQueue 发生。
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var systemAudioInput: AVAssetWriterInput?
    private var microphoneInput: AVAssetWriterInput?
    private var microphoneSession: AVCaptureSession?
    private var outputURL: URL?
    private var currentFormat = "mp4"
    private var currentFPS = 30
    private var startDate: Date?
    private var tickTimer: Timer?

    // 只在 sampleQueue 上访问（启动时在 stream 启动前重置）。
    private var firstFramePTS: CMTime?
    private var lastGIFFramePTS: CMTime?
    private var gifFrames: [GIFEncoder.Frame] = []
    private var gifCapReached = false

    private override init() {
        super.init()
    }

    // MARK: - 启动入口

    /// 录制一块显示器的区域或全屏。area 为全局 Cocoa 坐标，nil 表示全屏。
    func start(area: NSRect?, screen: NSScreen, options: RecordingOptions) {
        guard beginStarting() else {
            reportError("录制正在启动、进行或保存中，请稍后再试")
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.launchDisplay(area: area, screen: screen, options: options)
            } catch {
                self.failStart(error)
            }
        }
    }

    /// 录制单个窗口（跟随窗口内容，覆盖层不会出现在成片里，见 launchWindow 注释）。
    func startWindow(windowID: CGWindowID, options: RecordingOptions) {
        guard beginStarting() else {
            reportError("录制正在启动、进行或保存中，请稍后再试")
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.launchWindow(windowID: windowID, options: options)
            } catch {
                self.failStart(error)
            }
        }
    }

    /// 停止录制。MP4 会 finishWriting 后回调 onFinished；
    /// GIF 会先编码再回调。启动过程中调用 stop 会在启动完成后立即停止。
    func stop() {
        stateLock.lock()
        if isStarting {
            stopRequested = true
            stateLock.unlock()
            return
        }
        guard _isRecording else {
            stateLock.unlock()
            return
        }
        _isRecording = false
        isFinishing = true
        acceptingSamples = false
        stateLock.unlock()

        runOnMainSync {
            self.tickTimer?.invalidate()
            self.tickTimer = nil
            self.overlays.stop()
            self.onStopped?()
        }

        let duration = startDate.map { Date().timeIntervalSince($0) } ?? 0
        let stream = self.stream
        let microphoneSession = self.microphoneSession
        Task { [weak self] in
            if let stream {
                try? await stream.stopCapture()
            }
            microphoneSession?.stopRunning()
            self?.finishRecording(stoppedDuration: duration)
        }
    }

    // MARK: - 启动：显示器 / 区域

    private func launchDisplay(area: NSRect?, screen: NSScreen, options: RecordingOptions) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displayID = ScreenCaptureService.shared.displayID(for: screen)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw RecorderError.message("找不到要录制的显示器")
        }

        let targetRect = area?.intersection(screen.frame) ?? screen.frame
        guard targetRect.width >= 16, targetRect.height >= 16 else {
            throw RecorderError.message("录制区域太小")
        }
        let scale = screen.backingScaleFactor
        let pixelSize = recordingPixelSize(
            pointWidth: targetRect.width,
            pointHeight: targetRect.height,
            scale: scale,
            options: options
        )

        // 先启动覆盖层拿到其窗口 ID，再建 filter：
        // filter 排除 Shoter 自身窗口（菜单/设置等不进画面），但保留覆盖层
        // 窗口，使点击波纹/按键 HUD/摄像头画中画能被录到。录制开始后新建的
        // 自身窗口（如波纹、HUD 首次出现）不在排除列表里，天然会被录到；
        // 代价是录制中打开的 Shoter 菜单也会入镜，靠用户避开或事后裁剪。
        let overlayResult = startOverlays(options: options)
        let ownWindows = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == Bundle.main.bundleIdentifier
                && !overlayResult.windowIDs.contains($0.windowID)
        }
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)

        let config = makeStreamConfiguration(pixelSize: pixelSize, options: options)
        if area != nil {
            // sourceRect 用显示器本地坐标、原点左上（Quartz 风格），
            // 与全局 Cocoa 坐标之间需要翻转 Y。
            config.sourceRect = CGRect(
                x: targetRect.minX - screen.frame.minX,
                y: screen.frame.maxY - targetRect.maxY,
                width: targetRect.width,
                height: targetRect.height
            )
        }

        let appName = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Shoter"
        try await launchCommon(
            filter: filter,
            config: config,
            pixelSize: pixelSize,
            appName: appName,
            options: options,
            warnings: overlayResult.warnings
        )
    }

    // MARK: - 启动：单窗口

    private func launchWindow(windowID: CGWindowID, options: RecordingOptions) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
            throw RecorderError.message("找不到要录制的窗口")
        }

        // SCWindow.frame 是 Quartz 坐标（主屏左上原点），换算中心点找所在屏幕取缩放。
        let primaryHeight = NSScreen.screens.first?.frame.height ?? window.frame.height
        let cocoaCenter = NSPoint(
            x: window.frame.midX,
            y: primaryHeight - window.frame.midY
        )
        let screen = NSScreen.screens.first { NSMouseInRect(cocoaCenter, $0.frame, false) }
            ?? NSScreen.main
        let scale = screen?.backingScaleFactor ?? 2
        let pixelSize = recordingPixelSize(
            pointWidth: window.frame.width,
            pointHeight: window.frame.height,
            scale: scale,
            options: options
        )

        // 单窗口 filter 只捕获该窗口本身，覆盖层（独立窗口）不会出现在成片里；
        // 仍按选项启动覆盖层供用户在屏幕上看到提示，成片无覆盖层属已知取舍。
        let overlayResult = startOverlays(options: options)
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = makeStreamConfiguration(pixelSize: pixelSize, options: options)
        config.ignoreShadowsSingleWindow = true

        let appName = window.owningApplication?.applicationName ?? "Shoter"
        try await launchCommon(
            filter: filter,
            config: config,
            pixelSize: pixelSize,
            appName: appName,
            options: options,
            warnings: overlayResult.warnings
        )
    }

    // MARK: - 启动：公共管线

    private func launchCommon(
        filter: SCContentFilter,
        config: SCStreamConfiguration,
        pixelSize: (width: Int, height: Int),
        appName: String,
        options: RecordingOptions,
        warnings: [String]
    ) async throws {
        var warnings = warnings
        let format = options.format.lowercased() == "gif" ? "gif" : "mp4"
        let fps = format == "gif"
            ? min(max(options.fps, 1), 15)
            : min(max(options.fps, 1), 60)
        currentFormat = format
        currentFPS = fps
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))

        let url = try makeOutputURL(format: format, appName: appName)
        outputURL = url

        if format == "mp4" {
            try setUpWriter(
                url: url,
                pixelSize: pixelSize,
                fps: fps,
                options: options,
                warnings: &warnings
            )
        } else if options.microphone {
            warnings.append("GIF 不支持音频，已忽略麦克风设置")
        }

        // 重置采样状态（stream 尚未启动，无并发访问）。
        firstFramePTS = nil
        lastGIFFramePTS = nil
        gifFrames = []
        gifCapReached = false
        setAcceptingSamples(true)

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        if config.capturesAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
        }
        self.stream = stream

        try await stream.startCapture()

        // 麦克风会话在画面启动后开始采集，早期样本会在首帧 PTS 确定前被丢弃。
        // 与启动流程串行，避免立即停止时后台任务又重新开启麦克风。
        microphoneSession?.startRunning()

        runOnMainSync {
            self.stateLock.lock()
            self._isRecording = true
            self.isStarting = false
            let shouldStopImmediately = self.stopRequested
            self.stopRequested = false
            self.stateLock.unlock()
            self.startDate = Date()
            self.startTickTimer()
            self.onTick?(0)
            if shouldStopImmediately { self.stop() }
        }
        for warning in warnings {
            reportError(warning)
        }
    }

    /// 创建 AVAssetWriter 与各条轨道。麦克风仅在已授权且设备可用时加轨，
    /// 否则跳过并追加警告（不弹窗）。
    private func setUpWriter(
        url: URL,
        pixelSize: (width: Int, height: Int),
        fps: Int,
        options: RecordingOptions,
        warnings: inout [String]
    ) throws {
        let writer = try AVAssetWriter(url: url, fileType: .mp4)

        let bitrate = videoBitrate(
            width: pixelSize.width,
            height: pixelSize.height,
            fps: fps,
            quality: options.quality,
            hevc: options.hevc
        )
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: fps * 2
        ]
        if !options.hevc {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: options.hevc ? AVVideoCodecType.hevc.rawValue : AVVideoCodecType.h264.rawValue,
            AVVideoWidthKey: pixelSize.width,
            AVVideoHeightKey: pixelSize.height,
            AVVideoCompressionPropertiesKey: compression
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else {
            throw RecorderError.message("无法创建视频轨道")
        }
        writer.add(videoInput)

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: pixelSize.width,
                kCVPixelBufferHeightKey as String: pixelSize.height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ]
        )

        var systemAudioInput: AVAssetWriterInput?
        if options.systemAudio {
            let input = makeAudioInput()
            if writer.canAdd(input) {
                writer.add(input)
                systemAudioInput = input
            } else {
                warnings.append("无法创建系统音频轨道，本次录制无系统声音")
            }
        }

        var microphoneInput: AVAssetWriterInput?
        var microphoneSession: AVCaptureSession?
        if options.microphone {
            if !PermissionsManager.microphoneGranted {
                warnings.append("麦克风未授权，已跳过麦克风录制（可在设置中授权）")
            } else if let session = prepareMicrophoneSession() {
                let input = makeAudioInput()
                if writer.canAdd(input) {
                    writer.add(input)
                    microphoneInput = input
                    microphoneSession = session
                } else {
                    warnings.append("无法创建麦克风轨道，本次录制无麦克风声音")
                }
            } else {
                warnings.append("麦克风不可用，已跳过麦克风录制")
            }
        }

        guard writer.startWriting() else {
            throw RecorderError.message("无法开始写入文件：\(writer.error?.localizedDescription ?? "未知错误")")
        }
        // 会话起始时间用 .zero，样本时间戳在 append 前相对首帧归零。
        writer.startSession(atSourceTime: .zero)

        self.writer = writer
        self.videoInput = videoInput
        self.pixelBufferAdaptor = adaptor
        self.systemAudioInput = systemAudioInput
        self.microphoneInput = microphoneInput
        self.microphoneSession = microphoneSession
    }

    private func makeAudioInput() -> AVAssetWriterInput {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128000
        ]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        return input
    }

    /// 麦克风采集会话：只在已授权时调用，因此不会触发权限弹窗。
    private func prepareMicrophoneSession() -> AVCaptureSession? {
        guard let device = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device) else {
            return nil
        }
        let session = AVCaptureSession()
        session.beginConfiguration()
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            return nil
        }
        session.addInput(input)
        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: sampleQueue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return nil
        }
        session.addOutput(output)
        session.commitConfiguration()
        return session
    }

    // MARK: - 配置与尺寸

    private func makeStreamConfiguration(
        pixelSize: (width: Int, height: Int),
        options: RecordingOptions
    ) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = pixelSize.width
        config.height = pixelSize.height
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = true
        config.queueDepth = 5
        let format = options.format.lowercased() == "gif" ? "gif" : "mp4"
        if format == "mp4" && options.systemAudio {
            config.capturesAudio = true
            config.sampleRate = 48000
            config.channelCount = 2
            // 不录 Shoter 自身发出的声音，避免快门音等混入。
            config.excludesCurrentProcessAudio = true
        }
        return config
    }

    /// 点尺寸 × 缩放 → 像素尺寸。H.264/HEVC 要求偶数边长；
    /// GIF 按质量限制宽度（high 1280 / medium 960 / low 640）等比缩放。
    private func recordingPixelSize(
        pointWidth: CGFloat,
        pointHeight: CGFloat,
        scale: CGFloat,
        options: RecordingOptions
    ) -> (width: Int, height: Int) {
        var width = pointWidth * scale
        var height = pointHeight * scale
        if options.format.lowercased() == "gif" {
            let maxWidth: CGFloat
            switch options.quality.lowercased() {
            case "medium": maxWidth = 960
            case "low": maxWidth = 640
            default: maxWidth = 1280
            }
            if width > maxWidth {
                let ratio = maxWidth / width
                width *= ratio
                height *= ratio
            }
        }
        let evenWidth = max(2, Int(width.rounded()) / 2 * 2)
        let evenHeight = max(2, Int(height.rounded()) / 2 * 2)
        return (evenWidth, evenHeight)
    }

    /// 质量 → 平均码率：按每像素每帧比特数估算，HEVC 约省 35%。
    /// 例：1920×1080@30 high ≈ 12 Mbps，medium ≈ 6.2 Mbps，low ≈ 3.1 Mbps。
    private func videoBitrate(width: Int, height: Int, fps: Int, quality: String, hevc: Bool) -> Int {
        let bitsPerPixelPerFrame: Double
        switch quality.lowercased() {
        case "medium": bitsPerPixelPerFrame = 0.10
        case "low": bitsPerPixelPerFrame = 0.05
        default: bitsPerPixelPerFrame = 0.19
        }
        var bitrate = Double(width * height * fps) * bitsPerPixelPerFrame
        if hevc {
            bitrate *= 0.65
        }
        return Int(min(max(bitrate, 500_000), 50_000_000))
    }

    /// 输出文件：SettingsStore.saveDirectory + 命名模板，扩展名 mp4/gif，
    /// 同名自动加序号。
    private func makeOutputURL(format: String, appName: String) throws -> URL {
        let directory = SettingsStore.shared.saveDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var fileName = ImageExporter.makeFileName(
            template: SettingsStore.shared.fileNameTemplate,
            appName: appName,
            format: format,
            retina: SettingsStore.shared.retinaSuffix
        )
        // 防御：若命名结果扩展名不是目标格式，修正为目标扩展名。
        let expectedSuffix = ".\(format)"
        if !fileName.lowercased().hasSuffix(expectedSuffix) {
            let knownSuffixes = [".png", ".jpg", ".jpeg", ".tiff", ".mp4", ".gif", ".mov"]
            if let suffix = knownSuffixes.first(where: { fileName.lowercased().hasSuffix($0) }) {
                fileName = String(fileName.dropLast(suffix.count)) + expectedSuffix
            } else {
                fileName += expectedSuffix
            }
        }
        var url = directory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: url.path) {
            let stem = (fileName as NSString).deletingPathExtension
            var index = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = directory.appendingPathComponent("\(stem) \(index)\(expectedSuffix)")
                index += 1
            }
        }
        return url
    }

    // MARK: - 覆盖层与计时

    /// 在主线程启动覆盖层，返回其窗口 ID 与权限类警告（不弹窗）。
    private func startOverlays(options: RecordingOptions) -> (windowIDs: [CGWindowID], warnings: [String]) {
        var warnings: [String] = []
        if (options.clickHighlight || options.keyHUD) && !PermissionsManager.accessibilityGranted {
            warnings.append("点击高亮/按键 HUD 需要辅助功能权限，未授权时不会显示（可在设置中授权）")
        }
        var result: (windowIDs: [CGWindowID], cameraStarted: Bool) = ([], true)
        runOnMainSync {
            result = self.overlays.start(
                clickHighlightEnabled: options.clickHighlight,
                keyHUDEnabled: options.keyHUD,
                cameraEnabled: options.camera
            )
        }
        if options.camera && !result.cameraStarted {
            warnings.append("摄像头未授权或不可用，已跳过摄像头画中画（可在设置中授权）")
        }
        return (result.windowIDs, warnings)
    }

    private func startTickTimer() {
        tickTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let startDate = self.startDate else { return }
            let elapsed = Date().timeIntervalSince(startDate)
            if self.currentFormat == "gif", elapsed >= 60 {
                self.stop()
                return
            }
            self.onTick?(elapsed)
        }
        tickTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: - 结束与清理

    /// stream 与麦克风都停掉后调用：排空采样队列，再收尾文件。
    private func finishRecording(stoppedDuration: TimeInterval) {
        sampleQueue.sync {}
        setAcceptingSamples(false)

        guard let url = outputURL else {
            cleanupAfterRecording()
            reportError("录制文件路径丢失")
            return
        }

        if currentFormat == "gif" {
            let frames = sampleQueue.sync { self.gifFrames }
            let fps = Double(currentFPS)
            let duration = min(60, stoppedDuration)
            defer { cleanupAfterRecording() }
            guard !frames.isEmpty else {
                reportError("没有录到任何画面，GIF 未生成")
                return
            }
            do {
                try GIFEncoder.writeGIF(frames: frames, fps: fps, duration: duration, to: url)
                reportFinished(url)
            } catch {
                reportError("GIF 编码失败：\(error.localizedDescription)")
            }
            return
        }

        guard let writer else {
            cleanupAfterRecording()
            reportError("录制写入器丢失")
            return
        }
        videoInput?.markAsFinished()
        systemAudioInput?.markAsFinished()
        microphoneInput?.markAsFinished()
        writer.finishWriting { [weak self] in
            guard let self else { return }
            let status = writer.status
            let failure = writer.error?.localizedDescription
            self.cleanupAfterRecording()
            if status == .completed {
                self.reportFinished(url)
            } else {
                self.reportError("录制文件写入失败：\(failure ?? "未知错误")")
            }
        }
    }

    private func cleanupAfterRecording() {
        sampleQueue.sync {}
        stream = nil
        writer = nil
        videoInput = nil
        pixelBufferAdaptor = nil
        systemAudioInput = nil
        microphoneInput = nil
        microphoneSession = nil
        outputURL = nil
        startDate = nil
        sampleQueue.sync {
            self.firstFramePTS = nil
            self.lastGIFFramePTS = nil
            self.gifFrames = []
            self.gifCapReached = false
        }
        stateLock.lock()
        isFinishing = false
        stateLock.unlock()
    }

    private func failStart(_ error: Error) {
        stateLock.lock()
        _isRecording = false
        isFinishing = true
        isStarting = false
        stopRequested = false
        acceptingSamples = false
        stateLock.unlock()

        runOnMainSync {
            self.tickTimer?.invalidate()
            self.tickTimer = nil
            self.overlays.stop()
        }
        microphoneSession?.stopRunning()
        // 删除可能已创建的半成品文件，避免留下无法播放的空文件。
        if let url = outputURL {
            try? FileManager.default.removeItem(at: url)
        }
        cleanupAfterRecording()
        reportError("无法开始录制：\(error.localizedDescription)")
    }

    // MARK: - 状态与回调小工具

    private func beginStarting() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !_isRecording, !isStarting, !isFinishing else { return false }
        isStarting = true
        stopRequested = false
        return true
    }

    private func setAcceptingSamples(_ value: Bool) {
        stateLock.lock()
        acceptingSamples = value
        stateLock.unlock()
    }

    private var isAcceptingSamples: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return acceptingSamples
    }

    private func reportError(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onError?(message)
        }
    }

    private func reportFinished(_ url: URL) {
        DispatchQueue.main.async { [weak self] in
            self?.onFinished?(url)
        }
    }

    private func runOnMainSync(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.sync(execute: block)
        }
    }
}

// MARK: - SCStream 样本处理（全部在 sampleQueue 上）

extension ScreenRecorder: SCStreamOutput, SCStreamDelegate {

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard isAcceptingSamples, stream === self.stream, CMSampleBufferIsValid(sampleBuffer) else { return }
        switch type {
        case .screen:
            handleVideoSample(sampleBuffer)
        case .audio:
            appendAudio(sampleBuffer, to: systemAudioInput)
        @unknown default:
            // 麦克风走 AVCaptureSession，不使用 SCStream 的麦克风输出
            //（该输出类型 macOS 15 才有，部署目标 14 不能引用）。
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // 用户主动 stop 时 isRecording 已先置 false，这里只处理异常中断：
        // 提示后走正常 stop 流程把已录部分收尾成可播放文件。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRecording, self.stream === stream else { return }
            self.reportError("录制中断：\(error.localizedDescription)，正在保存已录部分")
            self.stop()
        }
    }

    private func handleVideoSample(_ sampleBuffer: CMSampleBuffer) {
        // 只处理完整帧，跳过 idle/blank 等状态帧，避免重复帧撑大文件。
        guard frameStatus(of: sampleBuffer) == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if firstFramePTS == nil {
            firstFramePTS = pts
        }
        guard let firstFramePTS else { return }
        let relativePTS = CMTimeSubtract(pts, firstFramePTS)
        guard relativePTS >= .zero else { return }

        if currentFormat == "gif" {
            handleGIFFrame(pixelBuffer: pixelBuffer, pts: pts, relativePTS: relativePTS)
        } else {
            guard let videoInput, let pixelBufferAdaptor,
                  videoInput.isReadyForMoreMediaData else {
                return // 编码跟不上时丢帧，保实时性
            }
            pixelBufferAdaptor.append(pixelBuffer, withPresentationTime: relativePTS)
        }
    }

    private func handleGIFFrame(pixelBuffer: CVPixelBuffer, pts: CMTime, relativePTS: CMTime) {
        // 上限：900 帧或 60 秒，先到为准；到限自动停止并编码。
        if gifFrames.count >= 900 || CMTimeGetSeconds(relativePTS) >= 60 {
            if !gifCapReached {
                gifCapReached = true
                DispatchQueue.main.async { [weak self] in
                    self?.stop()
                }
            }
            return
        }
        // 按目标帧率采样（currentFPS 对 GIF 已夹到 ≤15）。
        if let lastGIFFramePTS {
            let interval = CMTimeGetSeconds(CMTimeSubtract(pts, lastGIFFramePTS))
            if interval < 1.0 / Double(currentFPS) - 0.001 {
                return
            }
        }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent,
                format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()),
              let frame = GIFEncoder.Frame(cgImage, time: CMTimeGetSeconds(relativePTS)) else {
            if !gifCapReached {
                gifCapReached = true
                reportError("GIF 帧缓存失败，正在保存已录部分")
                DispatchQueue.main.async { [weak self] in self?.stop() }
            }
            return
        }
        lastGIFFramePTS = pts
        gifFrames.append(frame)
    }

    /// 音频样本（系统音频与麦克风共用）：相对首帧归零后 append。
    /// 首帧视频到达前的音频直接丢弃（通常只有几十毫秒）。
    fileprivate func appendAudio(_ sampleBuffer: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard isAcceptingSamples,
              let input,
              let firstFramePTS,
              input.isReadyForMoreMediaData else {
            return
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let relativePTS = CMTimeSubtract(pts, firstFramePTS)
        guard relativePTS >= .zero,
              let retimed = retimedSampleBuffer(sampleBuffer, presentationTime: relativePTS) else {
            return
        }
        input.append(retimed)
    }

    private func retimedSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        presentationTime: CMTime
    ) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(
            duration: CMSampleBufferGetDuration(sampleBuffer),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &copy
        )
        guard status == noErr else { return nil }
        return copy
    }

    private func frameStatus(of sampleBuffer: CMSampleBuffer) -> SCFrameStatus? {
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer,
                createIfNecessary: false
              ) as? [[SCStreamFrameInfo: Any]],
              let attachments = attachmentsArray.first,
              let statusRawValue = attachments[SCStreamFrameInfo.status] as? Int else {
            return nil
        }
        return SCFrameStatus(rawValue: statusRawValue)
    }
}

// MARK: - 麦克风样本（与系统音频同进 sampleQueue，第二条音频轨）

extension ScreenRecorder: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard output is AVCaptureAudioDataOutput else { return }
        appendAudio(sampleBuffer, to: microphoneInput)
    }
}
