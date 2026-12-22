import AppKit
import AVFoundation
import AVKit
import Foundation
import UniformTypeIdentifiers

// MARK: - 轻量视频编辑器
//
// 功能（全部真可用）：
// - AVPlayerView 播放/暂停，时间轴滑杆拖动定位，当前/总时长显示。
// - 入点/出点裁剪（预览播放到出点自动停）。
// - 分割点把保留范围切成片段列表，可逐个删除/恢复片段；
//   导出时用 AVMutableComposition 按顺序拼接保留片段（视频轨 + 全部音频轨）。
// - 导出 MP4：AVAssetExportSession 最高质量，保存面板选路径，带进度。
// - 导出当前帧 PNG：AVAssetImageGenerator 零容差取帧，保存面板选路径。
// - 快捷键：空格播放/暂停，←/→ 前后 5 秒（⇧ 为 1 秒），I/O 设入/出点，
//   ⌘B 添加分割点，⌘E 导出 MP4，⇧⌘E 导出当前帧。
// 缩放关键帧（Zoom）未实现，界面上明确注明，不放假按钮。

/// 带键盘处理回调的编辑器窗口。
private final class VideoEditorWindow: NSWindow {
    var keyHandler: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true {
            return
        }
        super.keyDown(with: event)
    }
}

final class VideoEditorWindowController: NSObject {
    static let shared = VideoEditorWindowController()

    private struct Segment {
        var start: Double
        var end: Double
        var duration: Double { end - start }
    }

    private var window: VideoEditorWindow?
    private var playerView: AVPlayerView?
    private var player: AVPlayer?
    private var asset: AVURLAsset?
    private var sourceURL: URL?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    private var playButton: NSButton?
    private var slider: NSSlider?
    private var currentTimeLabel: NSTextField?
    private var durationLabel: NSTextField?
    private var rangeLabel: NSTextField?
    private var statusLabel: NSTextField?
    private var tableView: NSTableView?
    private var exportButton: NSButton?
    private var exportFrameButton: NSButton?
    private var progressIndicator: NSProgressIndicator?

    private var durationSeconds: Double = 0
    private var inPoint: Double = 0
    private var outPoint: Double = 0
    private var splitPoints: [Double] = []
    private var deletedSegmentIndexes: Set<Int> = []
    private var isScrubbing = false
    private var scrubEndWorkItem: DispatchWorkItem?

    private var exportSession: AVAssetExportSession?
    private var exportProgressTimer: Timer?

    private override init() {
        super.init()
    }

    // MARK: - 打开

    func open(url: URL) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.open(url: url)
            }
            return
        }
        if window == nil {
            buildWindow()
        }
        load(url: url)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func load(url: URL) {
        tearDownPlayer()
        sourceURL = url
        durationSeconds = 0
        inPoint = 0
        outPoint = 0
        splitPoints = []
        deletedSegmentIndexes = []

        let asset = AVURLAsset(url: url)
        self.asset = asset
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        self.player = player
        playerView?.player = player
        window?.title = "视频编辑 — \(url.lastPathComponent)"

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            self?.handlePlaybackTime(CMTimeGetSeconds(time))
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            self?.updatePlayButton()
        }

        slider?.minValue = 0
        slider?.maxValue = 1
        slider?.doubleValue = 0
        currentTimeLabel?.stringValue = Self.formatTime(0)
        durationLabel?.stringValue = Self.formatTime(0)
        setStatus("正在载入…")
        refreshSegments()
        updatePlayButton()

        Task { [weak self] in
            let duration = try? await asset.load(.duration)
            let seconds = duration.map { CMTimeGetSeconds($0) } ?? 0
            await MainActor.run {
                guard let self, self.sourceURL == url else { return }
                guard seconds.isFinite, seconds > 0 else {
                    self.setStatus("无法读取视频时长，文件可能已损坏")
                    return
                }
                self.durationSeconds = seconds
                self.outPoint = seconds
                self.slider?.maxValue = seconds
                self.durationLabel?.stringValue = Self.formatTime(seconds)
                self.setStatus("就绪：空格播放/暂停，I/O 设入出点，⌘B 分割，⌘E 导出")
                self.refreshSegments()
            }
        }
    }

    private func tearDownPlayer() {
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player?.pause()
        player = nil
        playerView?.player = nil
    }

    // MARK: - 界面构建

    private func buildWindow() {
        let window = VideoEditorWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "视频编辑"
        window.minSize = NSSize(width: 860, height: 560)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.keyHandler = { [weak self] event in
            self?.handleKey(event) ?? false
        }
        self.window = window

        let playerView = AVPlayerView()
        playerView.controlsStyle = .none
        playerView.videoGravity = .resizeAspect
        playerView.setContentHuggingPriority(.defaultLow, for: .vertical)
        self.playerView = playerView

        let currentLabel = NSTextField(labelWithString: "00:00.0")
        currentLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        self.currentTimeLabel = currentLabel

        let durationLabel = NSTextField(labelWithString: "00:00.0")
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        self.durationLabel = durationLabel

        let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: self, action: #selector(sliderChanged(_:)))
        slider.isContinuous = true
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        self.slider = slider

        let timelineRow = NSStackView(views: [currentLabel, slider, durationLabel])
        timelineRow.orientation = .horizontal
        timelineRow.spacing = 8
        timelineRow.alignment = .centerY

        let playButton = makeButton(title: "播放", symbol: "play.fill", action: #selector(togglePlayPause))
        self.playButton = playButton
        let controlsRow = NSStackView(views: [
            playButton,
            makeButton(title: "设入点 (I)", symbol: "arrow.right.to.line", action: #selector(setInPoint)),
            makeButton(title: "设出点 (O)", symbol: "arrow.left.to.line", action: #selector(setOutPoint)),
            makeButton(title: "清除入出点", symbol: "xmark.circle", action: #selector(clearRange)),
            makeButton(title: "添加分割点", symbol: "scissors", action: #selector(addSplitPoint),
                       keyEquivalent: "b", modifiers: .command),
            makeButton(title: "删除/恢复选中片段", symbol: "trash", action: #selector(toggleSelectedSegment)),
            makeButton(title: "清除分割", symbol: "arrow.uturn.backward", action: #selector(clearSplits))
        ])
        controlsRow.orientation = .horizontal
        controlsRow.spacing = 8

        let rangeLabel = NSTextField(labelWithString: "")
        rangeLabel.font = .systemFont(ofSize: 12)
        rangeLabel.textColor = .secondaryLabelColor
        self.rangeLabel = rangeLabel

        let tableView = NSTableView()
        tableView.dataSource = self
        tableView.delegate = self
        tableView.allowsMultipleSelection = false
        tableView.usesAlternatingRowBackgroundColors = true
        let columns: [(identifier: String, title: String, width: CGFloat)] = [
            ("index", "片段", 70),
            ("range", "时间范围", 260),
            ("state", "状态", 120)
        ]
        for column in columns {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.identifier))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableView.addTableColumn(tableColumn)
        }
        self.tableView = tableView
        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.heightAnchor.constraint(equalToConstant: 96).isActive = true

        let exportButton = makeButton(title: "导出 MP4", symbol: "square.and.arrow.up",
                                      action: #selector(exportMP4),
                                      keyEquivalent: "e", modifiers: .command)
        self.exportButton = exportButton
        let exportFrameButton = makeButton(title: "导出当前帧 PNG", symbol: "photo",
                                           action: #selector(exportCurrentFrame),
                                           keyEquivalent: "e", modifiers: [.command, .shift])
        self.exportFrameButton = exportFrameButton

        let progress = NSProgressIndicator()
        progress.style = .bar
        progress.minValue = 0
        progress.maxValue = 100
        progress.isHidden = true
        progress.widthAnchor.constraint(equalToConstant: 160).isActive = true
        self.progressIndicator = progress

        let noteLabel = NSTextField(labelWithString: "缩放关键帧（Zoom）暂未提供")
        noteLabel.font = .systemFont(ofSize: 11)
        noteLabel.textColor = .tertiaryLabelColor

        let exportRow = NSStackView(views: [exportButton, exportFrameButton, progress, noteLabel])
        exportRow.orientation = .horizontal
        exportRow.spacing = 8
        exportRow.alignment = .centerY

        let statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        self.statusLabel = statusLabel

        let stack = NSStackView(views: [
            playerView, timelineRow, controlsRow, rangeLabel, scrollView, exportRow, statusLabel
        ])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false

        let contentView = NSView()
        contentView.addSubview(stack)
        window.contentView = contentView
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16)
        ])
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        playerView.heightAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
    }

    private func makeButton(
        title: String,
        symbol: String,
        action: Selector,
        keyEquivalent: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            button.image = image
            button.imagePosition = .imageLeading
        }
        if !keyEquivalent.isEmpty {
            button.keyEquivalent = keyEquivalent
            button.keyEquivalentModifierMask = modifiers
        }
        return button
    }

    // MARK: - 播放控制

    private var currentSeconds: Double {
        guard let player else { return 0 }
        let seconds = CMTimeGetSeconds(player.currentTime())
        return seconds.isFinite ? seconds : 0
    }

    @objc private func togglePlayPause() {
        guard let player else { return }
        if player.rate != 0 {
            player.pause()
        } else {
            // 已播到出点或片尾时，从入点重新播放。
            if currentSeconds >= outPoint - 0.05 || currentSeconds >= durationSeconds - 0.05 {
                seek(toSeconds: inPoint)
            }
            player.play()
        }
        updatePlayButton()
    }

    private func updatePlayButton() {
        let isPlaying = (player?.rate ?? 0) != 0
        playButton?.title = isPlaying ? "暂停" : "播放"
        playButton?.image = NSImage(
            systemSymbolName: isPlaying ? "pause.fill" : "play.fill",
            accessibilityDescription: isPlaying ? "暂停" : "播放"
        )
    }

    private func handlePlaybackTime(_ seconds: Double) {
        guard seconds.isFinite else { return }
        if !isScrubbing {
            slider?.doubleValue = seconds
            currentTimeLabel?.stringValue = Self.formatTime(seconds)
        }
        // 预览时播到出点自动停，方便确认裁剪范围。
        if let player, player.rate != 0,
           outPoint > 0, outPoint < durationSeconds - 0.01,
           seconds >= outPoint {
            player.pause()
            seek(toSeconds: outPoint)
            updatePlayButton()
        }
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        isScrubbing = true
        currentTimeLabel?.stringValue = Self.formatTime(sender.doubleValue)
        seek(toSeconds: sender.doubleValue)
        scrubEndWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.isScrubbing = false
        }
        scrubEndWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: workItem)
    }

    private func seek(toSeconds seconds: Double) {
        guard let player else { return }
        let clamped = min(max(seconds, 0), max(durationSeconds, 0))
        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.05, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 49: // 空格
            togglePlayPause()
            return true
        case 123: // ←
            seek(toSeconds: currentSeconds - (event.modifierFlags.contains(.shift) ? 1 : 5))
            return true
        case 124: // →
            seek(toSeconds: currentSeconds + (event.modifierFlags.contains(.shift) ? 1 : 5))
            return true
        case 34: // I
            setInPoint()
            return true
        case 31: // O
            setOutPoint()
            return true
        default:
            return false
        }
    }

    // MARK: - 入出点与分割

    private var segments: [Segment] {
        guard outPoint > inPoint else { return [] }
        let boundaries = [inPoint]
            + splitPoints.filter { $0 > inPoint && $0 < outPoint }.sorted()
            + [outPoint]
        var result: [Segment] = []
        for index in 0..<(boundaries.count - 1) {
            result.append(Segment(start: boundaries[index], end: boundaries[index + 1]))
        }
        return result
    }

    private var keptSegments: [Segment] {
        segments.enumerated().compactMap { index, segment in
            deletedSegmentIndexes.contains(index) ? nil : segment
        }
    }

    @objc private func setInPoint() {
        guard durationSeconds > 0 else { return }
        inPoint = min(currentSeconds, max(outPoint - 0.1, 0))
        deletedSegmentIndexes = []
        refreshSegments()
        setStatus("入点已设为 \(Self.formatTime(inPoint))")
    }

    @objc private func setOutPoint() {
        guard durationSeconds > 0 else { return }
        outPoint = max(currentSeconds, min(inPoint + 0.1, durationSeconds))
        deletedSegmentIndexes = []
        refreshSegments()
        setStatus("出点已设为 \(Self.formatTime(outPoint))")
    }

    @objc private func clearRange() {
        inPoint = 0
        outPoint = durationSeconds
        deletedSegmentIndexes = []
        refreshSegments()
        setStatus("已清除入出点，保留整段视频")
    }

    @objc private func addSplitPoint() {
        let time = currentSeconds
        guard time > inPoint + 0.05, time < outPoint - 0.05 else {
            setStatus("分割点必须位于入点与出点之间")
            return
        }
        guard !splitPoints.contains(where: { abs($0 - time) < 0.05 }) else {
            setStatus("该位置附近已有分割点")
            return
        }
        splitPoints.append(time)
        splitPoints.sort()
        deletedSegmentIndexes = []
        refreshSegments()
        setStatus("已在 \(Self.formatTime(time)) 添加分割点，共 \(segments.count) 个片段")
    }

    @objc private func clearSplits() {
        splitPoints = []
        deletedSegmentIndexes = []
        refreshSegments()
        setStatus("已清除全部分割点")
    }

    @objc private func toggleSelectedSegment() {
        guard let tableView, tableView.selectedRow >= 0 else {
            setStatus("请先在片段列表中选中一个片段")
            return
        }
        let index = tableView.selectedRow
        if deletedSegmentIndexes.contains(index) {
            deletedSegmentIndexes.remove(index)
        } else {
            guard keptSegments.count > 1 else {
                setStatus("至少需要保留一个片段")
                return
            }
            deletedSegmentIndexes.insert(index)
        }
        refreshSegments()
    }

    private func refreshSegments() {
        tableView?.reloadData()
        let keptDuration = keptSegments.reduce(0) { $0 + $1.duration }
        rangeLabel?.stringValue = "入点 \(Self.formatTime(inPoint)) · 出点 \(Self.formatTime(outPoint))"
            + " · 片段 \(segments.count) 个（删除 \(deletedSegmentIndexes.count) 个）"
            + " · 导出时长 \(Self.formatTime(keptDuration))"
    }

    // MARK: - 导出 MP4

    @objc private func exportMP4() {
        guard let asset, let sourceURL, durationSeconds > 0 else {
            setStatus("视频尚未载入完成")
            return
        }
        guard exportSession == nil else {
            setStatus("正在导出中，请稍候")
            return
        }
        guard !keptSegments.isEmpty else {
            setStatus("没有可导出的片段")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.directoryURL = sourceURL.deletingLastPathComponent()
        let stem = (sourceURL.lastPathComponent as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(stem) 已剪辑.mp4"
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.startExport(asset: asset, to: url)
        }
    }

    private func startExport(asset: AVURLAsset, to url: URL) {
        let segments = keptSegments
        setStatus("正在准备导出…")
        Task { [weak self] in
            do {
                let composition = try await Self.buildComposition(asset: asset, segments: segments)
                await MainActor.run {
                    self?.runExportSession(composition: composition, to: url)
                }
            } catch {
                await MainActor.run {
                    self?.setStatus("导出失败：\(error.localizedDescription)")
                }
            }
        }
    }

    /// 把保留片段按顺序拼进 AVMutableComposition（视频轨 + 全部音频轨）。
    private static func buildComposition(
        asset: AVURLAsset,
        segments: [Segment]
    ) async throws -> AVMutableComposition {
        let tracks = try await asset.load(.tracks)
        guard let sourceVideo = tracks.first(where: { $0.mediaType == .video }) else {
            throw NSError(
                domain: "Shoter.VideoEditor",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "视频文件没有视频轨道"]
            )
        }
        let sourceAudios = tracks.filter { $0.mediaType == .audio }

        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw NSError(
                domain: "Shoter.VideoEditor",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "无法创建合成视频轨道"]
            )
        }
        compositionVideo.preferredTransform = sourceVideo.preferredTransform
        let compositionAudios = sourceAudios.compactMap { _ in
            composition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
            )
        }

        var cursor = CMTime.zero
        for segment in segments {
            let range = CMTimeRange(
                start: CMTime(seconds: segment.start, preferredTimescale: 600),
                duration: CMTime(seconds: segment.duration, preferredTimescale: 600)
            )
            try compositionVideo.insertTimeRange(range, of: sourceVideo, at: cursor)
            for (sourceAudio, compositionAudio) in zip(sourceAudios, compositionAudios) {
                // 某条音频轨在该时间段无数据时跳过，不让整次导出失败。
                try? compositionAudio.insertTimeRange(range, of: sourceAudio, at: cursor)
            }
            cursor = CMTimeAdd(cursor, range.duration)
        }
        return composition
    }

    private func runExportSession(composition: AVMutableComposition, to url: URL) {
        guard let session = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            setStatus("无法创建导出会话")
            return
        }
        // 保存面板已确认覆盖，导出前需先删掉旧文件，否则导出会失败。
        try? FileManager.default.removeItem(at: url)
        session.outputURL = url
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        exportSession = session

        exportButton?.isEnabled = false
        exportFrameButton?.isEnabled = false
        progressIndicator?.isHidden = false
        progressIndicator?.doubleValue = 0
        setStatus("正在导出 MP4… 0%")

        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, let exportSession = self.exportSession else { return }
            let percent = Int(exportSession.progress * 100)
            self.progressIndicator?.doubleValue = Double(percent)
            self.setStatus("正在导出 MP4… \(percent)%")
        }
        exportProgressTimer = timer
        RunLoop.main.add(timer, forMode: .common)

        session.exportAsynchronously { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.exportProgressTimer?.invalidate()
                self.exportProgressTimer = nil
                self.exportButton?.isEnabled = true
                self.exportFrameButton?.isEnabled = true
                self.progressIndicator?.isHidden = true
                let status = session.status
                let failure = session.error?.localizedDescription
                self.exportSession = nil
                switch status {
                case .completed:
                    self.setStatus("已导出到 \(url.path)")
                case .cancelled:
                    self.setStatus("导出已取消")
                default:
                    self.setStatus("导出失败：\(failure ?? "未知错误")")
                }
            }
        }
    }

    // MARK: - 导出当前帧

    @objc private func exportCurrentFrame() {
        guard let asset, let sourceURL, durationSeconds > 0 else {
            setStatus("视频尚未载入完成")
            return
        }
        let time = CMTime(seconds: currentSeconds, preferredTimescale: 600)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.directoryURL = sourceURL.deletingLastPathComponent()
        let stem = (sourceURL.lastPathComponent as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(stem) 帧 \(Self.formatTime(currentSeconds).replacingOccurrences(of: ":", with: ".")).png"
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            generator.generateCGImageAsynchronously(for: time) { cgImage, _, error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard let cgImage else {
                        self.setStatus("导出当前帧失败：\(error?.localizedDescription ?? "未知错误")")
                        return
                    }
                    let rep = NSBitmapImageRep(cgImage: cgImage)
                    guard let data = rep.representation(using: .png, properties: [:]) else {
                        self.setStatus("导出当前帧失败：无法编码 PNG")
                        return
                    }
                    do {
                        try data.write(to: url, options: .atomic)
                        self.setStatus("当前帧已导出到 \(url.path)")
                    } catch {
                        self.setStatus("导出当前帧失败：\(error.localizedDescription)")
                    }
                }
            }
        }
    }

    // MARK: - 小工具

    private func setStatus(_ text: String) {
        statusLabel?.stringValue = text
    }

    static func formatTime(_ seconds: Double) -> String {
        let clamped = max(seconds, 0)
        let totalTenths = Int((clamped * 10).rounded())
        let tenths = totalTenths % 10
        let totalSeconds = totalTenths / 10
        let secs = totalSeconds % 60
        let minutes = (totalSeconds / 60) % 60
        let hours = totalSeconds / 3600
        if hours > 0 {
            return String(format: "%d:%02d:%02d.%d", hours, minutes, secs, tenths)
        }
        return String(format: "%02d:%02d.%d", minutes, secs, tenths)
    }
}

// MARK: - NSWindowDelegate

extension VideoEditorWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        exportSession?.cancelExport()
        exportProgressTimer?.invalidate()
        exportProgressTimer = nil
        tearDownPlayer()
    }
}

// MARK: - 片段列表

extension VideoEditorWindowController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        segments.count
    }

    func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard let tableColumn, row < segments.count else { return nil }
        let identifier = tableColumn.identifier
        let cell: NSTextField
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField {
            cell = reused
        } else {
            cell = NSTextField(labelWithString: "")
            cell.identifier = identifier
            cell.font = .systemFont(ofSize: 12)
        }
        let segment = segments[row]
        let isDeleted = deletedSegmentIndexes.contains(row)
        switch identifier.rawValue {
        case "index":
            cell.stringValue = "片段 \(row + 1)"
        case "range":
            cell.stringValue = "\(Self.formatTime(segment.start)) – \(Self.formatTime(segment.end))"
                + "（\(Self.formatTime(segment.duration))）"
        case "state":
            cell.stringValue = isDeleted ? "已删除" : "保留"
        default:
            cell.stringValue = ""
        }
        cell.textColor = isDeleted ? .tertiaryLabelColor : .labelColor
        return cell
    }
}
