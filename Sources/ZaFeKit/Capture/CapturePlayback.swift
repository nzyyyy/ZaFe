import AppKit
@preconcurrency import AVFoundation
import AVKit
import CWebP
import Darwin
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum RecordingFormat: String, CaseIterable, Identifiable {
    case mp4, gif, webp
    var id: Self { self }
    var fileType: UTType {
        switch self {
        case .mp4: .mpeg4Movie
        case .gif: .gif
        case .webp: .webP
        }
    }
}

struct RecordingClip {
    let range: CMTimeRange

    init(start: Double, end: Double, duration: Double) throws {
        guard start.isFinite, end.isFinite, duration.isFinite,
              start >= 0, end <= duration, end - start >= 0.01 else {
            throw CaptureFailure.export("请选择至少 0.01 秒的有效片段。")
        }
        let time = CMTime(seconds: start, preferredTimescale: 60_000)
        range = CMTimeRange(start: time, end: CMTime(seconds: end, preferredTimescale: 60_000))
    }
}

enum RecordingExport {
    static func write(source: URL, destination: URL, clip: RecordingClip, format: RecordingFormat) async throws {
        let work = Task.detached(priority: .userInitiated) {
            let temporary = destination.deletingLastPathComponent()
                .appendingPathComponent(".ZaFe-\(UUID().uuidString)").appendingPathExtension(format.rawValue)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try Task.checkCancellation()
            let asset = AVURLAsset(url: source)
            switch format {
            case .mp4:
                guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
                    throw CaptureFailure.export("无法创建 MP4 导出任务。")
                }
                export.timeRange = clip.range
                export.audioMix = try await audioMix(for: asset)
                export.shouldOptimizeForNetworkUse = true
                try await export.export(to: temporary, as: .mp4)
            case .gif, .webp:
                try await animation(asset: asset, destination: temporary, clip: clip, format: format)
            }
            try Task.checkCancellation()
            guard rename(temporary.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    static func audioMix(for asset: AVAsset) async throws -> AVAudioMix? {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard tracks.count > 1 else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(1 / Float(tracks.count), at: .zero)
            return parameters
        }
        return mix
    }

    private static func animation(asset: AVAsset, destination: URL, clip: RecordingClip, format: RecordingFormat) async throws {
        let length = clip.range.duration.seconds
        let count = max(1, Int(min(900, ceil(length * 15))))
        let step = length / Double(count)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        generator.requestedTimeToleranceBefore = CMTime(seconds: step / 2, preferredTimescale: 60_000)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        let gif = format == .gif ? CGImageDestinationCreateWithURL(destination as CFURL, UTType.gif.identifier as CFString, count, nil) : nil
        if format == .gif && gif == nil { throw CaptureFailure.export("无法创建 GIF 导出文件。") }
        if let gif {
            CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        }
        var webp: AnimatedWebP?
        for index in 0..<count {
            try Task.checkCancellation()
            let time = clip.range.start + CMTime(seconds: Double(index) * step, preferredTimescale: 60_000)
            let image = try await generator.image(at: time).image
            if let gif {
                CGImageDestinationAddImage(gif, image, [
                    kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: step]
                ] as CFDictionary)
            } else {
                if webp == nil { webp = try AnimatedWebP(width: image.width, height: image.height) }
                try webp?.append(image, milliseconds: Int32(clamping: Int((Double(index) * step * 1000).rounded())))
            }
        }
        if let gif {
            guard CGImageDestinationFinalize(gif) else { throw CaptureFailure.export("GIF 编码失败。") }
        } else if let webp {
            try webp.finalize(milliseconds: Int32(clamping: Int((length * 1000).rounded()))).write(to: destination)
        }
    }
}

private final class AnimatedWebP {
    private let encoder: OpaquePointer
    private let width: Int
    private let height: Int

    init(width: Int, height: Int) throws {
        self.width = width
        self.height = height
        var options = WebPAnimEncoderOptions()
        guard WebPAnimEncoderOptionsInit(&options) != 0,
              let encoder = WebPAnimEncoderNew(Int32(width), Int32(height), &options) else {
            throw CaptureFailure.export("无法初始化 WebP 编码器。")
        }
        self.encoder = encoder
    }

    deinit { WebPAnimEncoderDelete(encoder) }

    func append(_ image: CGImage, milliseconds: Int32) throws {
        var picture = WebPPicture()
        var configuration = WebPConfig()
        guard WebPPictureInit(&picture) != 0, WebPConfigInit(&configuration) != 0 else {
            throw CaptureFailure.export("无法配置 WebP 编码器。")
        }
        defer { WebPPictureFree(&picture) }
        configuration.quality = 80
        picture.width = Int32(width)
        picture.height = Int32(height)
        picture.use_argb = 1
        let stride = width * 4
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
              let bytes = context.data else { throw CaptureFailure.export("无法读取 WebP 帧的像素。") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard WebPPictureImportBGRX(&picture, bytes.assumingMemoryBound(to: UInt8.self), Int32(stride)) != 0,
              WebPAnimEncoderAdd(encoder, &picture, milliseconds, &configuration) != 0 else {
            throw CaptureFailure.export("WebP 帧编码失败。")
        }
    }

    func finalize(milliseconds: Int32) throws -> Data {
        var output = WebPData()
        WebPDataInit(&output)
        defer { WebPDataClear(&output) }
        guard WebPAnimEncoderAdd(encoder, nil, milliseconds, nil) != 0,
              WebPAnimEncoderAssemble(encoder, &output) != 0, let bytes = output.bytes else {
            throw CaptureFailure.export("WebP 文件输出失败。")
        }
        return Data(bytes: bytes, count: output.size)
    }
}

@MainActor @Observable
final class RecordingPlayback: NSObject, NSWindowDelegate {
    let source: URL
    let player: AVPlayer
    private(set) var duration = 0.0
    var start = 0.0
    var end = 0.0
    var format: RecordingFormat = .mp4
    var workspaceTheme: WorkspaceTheme = .native { didSet { workspaceTheme.apply(to: window, opaque: true) } }
    var message: String?
    private(set) var exporting = false
    private(set) var lastExport: URL?
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    var onClose: (() -> Void)?
    var onFavorite: ((URL) -> Void)?
    let nativeControls: Bool

    init(source: URL, native: Bool = false) {
        self.source = source
        nativeControls = native
        player = AVPlayer(url: source)
        super.init()
    }

    func show() {
        let view = NSHostingView(rootView: RecordingPlaybackView(playback: self))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 528),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.minSize = CGSize(width: 435, height: 360)
        window.title = "录屏回放"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = view
        workspaceTheme.apply(to: window, opaque: true)
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        self.window = window
        prepareTask = Task { [weak self] in
            guard let self, let item = player.currentItem else { return }
            do {
                let duration = try await item.asset.load(.duration).seconds
                let audio = try await RecordingExport.audioMix(for: item.asset)
                guard !Task.isCancelled else { return }
                guard duration.isFinite, duration >= 0.01 else { throw CaptureFailure.recording("录制太短，无法回放。") }
                self.duration = duration
                end = duration
                item.audioMix = audio
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    func seek(to value: Double) {
        player.seek(to: CMTime(seconds: value, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setClipStart(_ value: Double) {
        guard value.isFinite, duration >= 0.01 else { return }
        start = min(max(0, value), end - 0.01)
        seek(to: start)
    }

    func setClipEnd(_ value: Double) {
        guard value.isFinite, duration >= 0.01 else { return }
        end = min(max(value, start + 0.01), duration)
        seek(to: end)
    }

    func export() {
        guard let window, !exporting else { return }
        do {
            let range = try RecordingClip(start: start, end: end, duration: duration)
            let format = format
            let panel = NSSavePanel()
            panel.allowedContentTypes = [format.fileType]
            panel.nameFieldStringValue = "ZaFe 录屏.\(format.rawValue)"
            panel.beginSheetModal(for: window) { [weak self] result in
                MainActor.assumeIsolated {
                    guard let self, result == .OK, let destination = panel.url else { return }
                    self.write(destination, clip: range, format: format)
                }
            }
        } catch { message = error.localizedDescription }
    }

    private func write(_ destination: URL, clip: RecordingClip, format: RecordingFormat) {
        exporting = true
        message = nil
        let source = source
        exportTask = Task { [weak self] in
            do {
                try await RecordingExport.write(source: source, destination: destination, clip: clip, format: format)
                self?.lastExport = destination
                self?.message = "已导出 \(destination.lastPathComponent)"
            } catch {
                self?.message = error.localizedDescription
            }
            self?.exporting = false
        }
    }

    func favorite() { if let lastExport { onFavorite?(lastExport) } }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !exporting else { return false }
        guard lastExport == nil else { return true }
        return RecordingPlayback.confirmDiscard()
    }

    static func confirmDiscard() -> Bool {
        let alert = NSAlert()
        alert.messageText = "放弃未保存的录屏？"
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "放弃")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        stop()
        onClose?()
    }

    func stop() {
        prepareTask?.cancel()
        exportTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        window?.orderOut(nil)
        window = nil
        try? FileManager.default.removeItem(at: source)
    }
}

private struct RecordingPlaybackView: View {
    let playback: RecordingPlayback

    var body: some View {
        VStack(spacing: 0) {
            RecordingPlayerView(player: playback.player)
                .background(.black)
                .padding(15)
                .background(playback.workspaceTheme.surface)
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let position = playback.player.currentTime().seconds
                let playing = playback.player.rate != 0
                if playback.nativeControls {
                    RecordingPlaybackNativeControls(playback: playback, position: position, playing: playing)
                        .frame(height: 169)
                } else {
                    RecordingPlaybackControls(playback: playback, position: position, playing: playing)
                        .frame(height: 169)
                }
            }
        }
        .workspaceTheme(playback.workspaceTheme)
    }
}

private struct RecordingPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

private struct RecordingPlaybackControls: NSViewRepresentable {
    let playback: RecordingPlayback
    let position: Double
    let playing: Bool

    func makeNSView(context: Context) -> CaptureWebControls {
        let fallback = NSHostingView(rootView: RecordingPlaybackFallback(playback: playback))
        let web = CaptureWebControls(.playback, frame: .zero, fallback: fallback)
        web.onAction = { [weak playback] action, value in
            guard let playback else { return }
            switch action {
            case "play":
                if playback.player.rate == 0 { playback.player.play() }
                else { playback.player.pause() }
            case "durationPosition", "clipStart", "clipEnd":
                guard let seconds = Double(value), seconds.isFinite, playback.duration >= 0.01 else { return }
                let bounded = min(max(seconds, 0), playback.duration)
                if action == "clipStart" {
                    playback.setClipStart(bounded)
                } else if action == "clipEnd" {
                    playback.setClipEnd(bounded)
                } else { playback.seek(to: bounded) }
            case "format":
                if let format = RecordingFormat(rawValue: value) { playback.format = format }
            case "export": playback.export()
            case "favorite": playback.favorite()
            default: break
            }
        }
        return web
    }

    func updateNSView(_ web: CaptureWebControls, context: Context) {
        web.update([
            "theme": playback.workspaceTheme.rawValue, "duration": playback.duration,
            "durationPosition": position.isFinite ? position : 0, "playing": playing,
            "clipStart": playback.start, "clipEnd": playback.end, "format": playback.format.rawValue,
            "exporting": playback.exporting, "hasExport": playback.lastExport != nil, "message": playback.message ?? ""
        ])
    }
}

@MainActor
final class CapturePlaybackSlider: NSSlider {
    private(set) var isTracking = false

    override func mouseDown(with event: NSEvent) {
        isTracking = true
        super.mouseDown(with: event)
        isTracking = false
    }
}

@MainActor
final class NativePlaybackBar: NSView {
    var onPlayPause: (() -> Void)?
    var onSeek: ((Double) -> Void)?
    var onClipStart: ((Double) -> Void)?
    var onClipEnd: ((Double) -> Void)?
    var onFormat: ((RecordingFormat) -> Void)?
    var onExport: (() -> Void)?
    var onFavorite: (() -> Void)?

    private lazy var playButton = CaptureBarButton(title: "播放", symbol: "play.fill") { [weak self] in
        self?.onPlayPause?()
    }
    private let clockLabel = NSTextField(labelWithString: "00:00 / 00:00")
    private let positionLabel = NSTextField(labelWithString: "播放位置")
    private let startLabel = NSTextField(labelWithString: "裁剪起点")
    private let endLabel = NSTextField(labelWithString: "裁剪终点")
    private let positionOutput = NSTextField(labelWithString: "00:00")
    private let startOutput = NSTextField(labelWithString: "00:00")
    private let endOutput = NSTextField(labelWithString: "00:00")
    private lazy var positionSlider: CapturePlaybackSlider = makeSlider(tag: 0, label: "播放位置")
    private lazy var startSlider: CapturePlaybackSlider = makeSlider(tag: 1, label: "裁剪起点")
    private lazy var endSlider: CapturePlaybackSlider = makeSlider(tag: 2, label: "裁剪终点")
    private let messageLabel = NSTextField(labelWithString: "")
    private let formatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private lazy var favoriteButton = CaptureBarButton(title: "收藏导出文件", symbol: "star") { [weak self] in
        self?.onFavorite?()
    }
    private lazy var exportButton = CaptureBarButton(title: "导出…", symbol: "square.and.arrow.up", prominent: true) {
        [weak self] in self?.onExport?()
    }
    private var theme: WorkspaceTheme = .native

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clockLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        for label in [positionLabel, startLabel, endLabel] {
            label.font = .systemFont(ofSize: 11)
            label.lineBreakMode = .byTruncatingTail
        }
        for output in [positionOutput, startOutput, endOutput] {
            output.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            output.alignment = .right
            output.lineBreakMode = .byClipping
        }
        messageLabel.font = .systemFont(ofSize: 11)
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.isHidden = true
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        formatPopup.addItems(withTitles: ["MP4", "GIF", "WebP"])
        formatPopup.target = self
        formatPopup.action = #selector(formatChanged)
        formatPopup.controlSize = .small
        formatPopup.setAccessibilityLabel("导出格式")
        for view in [playButton, clockLabel, positionLabel, startLabel, endLabel,
                     positionSlider, startSlider, endSlider, positionOutput, startOutput, endOutput,
                     messageLabel, formatPopup, favoriteButton, exportButton] as [NSView] {
            addSubview(view)
        }
        applyTheme()
    }

    required init?(coder: NSCoder) { nil }

    func update(theme: WorkspaceTheme, duration: Double, position: Double, playing: Bool,
                start: Double, end: Double, format: RecordingFormat, exporting: Bool,
                hasExport: Bool, message: String) {
        let themeChanged = self.theme != theme
        self.theme = theme
        let unavailable = duration < 0.01
        let current = position.isFinite ? min(max(position, 0), max(0, duration)) : 0
        let time = CaptureTimeFormat.clock(current)
        let total = CaptureTimeFormat.clock(duration)
        let clock = "\(time) / \(total)"
        let relayout = themeChanged || clock.count != clockLabel.stringValue.count
            || favoriteButton.isHidden == hasExport || exportButton.title != (exporting ? "正在导出…" : "导出…")
        playButton.setTitle(playing ? "暂停" : "播放", symbol: playing ? "pause.fill" : "play.fill")
        if playButton.isEnabled == unavailable { playButton.isEnabled = !unavailable }
        if clockLabel.stringValue != clock { clockLabel.stringValue = clock }
        let maxValue = max(duration, 0.01)
        for (slider, value) in [(positionSlider, current), (startSlider, start), (endSlider, end)] {
            if slider.maxValue != maxValue { slider.maxValue = maxValue }
            if !slider.isTracking && slider.doubleValue != value { slider.doubleValue = value }
            if slider.isEnabled == unavailable { slider.isEnabled = !unavailable }
        }
        for (label, text) in [(positionOutput, time), (startOutput, CaptureTimeFormat.precise(start)),
                              (endOutput, CaptureTimeFormat.precise(end))] where label.stringValue != text {
            label.stringValue = text
        }
        if messageLabel.stringValue != message {
            messageLabel.stringValue = message
            messageLabel.toolTip = message.isEmpty ? nil : message
            messageLabel.isHidden = message.isEmpty
        }
        let formatIndex = RecordingFormat.allCases.firstIndex(of: format) ?? 0
        if formatPopup.indexOfSelectedItem != formatIndex { formatPopup.selectItem(at: formatIndex) }
        if favoriteButton.isHidden == hasExport { favoriteButton.isHidden = !hasExport }
        exportButton.setTitle(exporting ? "正在导出…" : "导出…", symbol: "square.and.arrow.up")
        if exportButton.isEnabled == (unavailable || exporting) { exportButton.isEnabled = !unavailable && !exporting }
        if themeChanged { applyTheme() }
        if relayout { needsLayout = true }
    }

    private func makeSlider(tag: Int, label: String) -> CapturePlaybackSlider {
        let slider = CapturePlaybackSlider(value: 0, minValue: 0, maxValue: 1, target: self, action: #selector(sliderChanged(_:)))
        slider.tag = tag
        slider.isContinuous = true
        slider.controlSize = .small
        slider.setAccessibilityLabel(label)
        return slider
    }

    private func applyTheme() {
        clockLabel.textColor = theme.nsMuted
        messageLabel.textColor = theme.nsMuted
        for label in [positionLabel, startLabel, endLabel, positionOutput, startOutput, endOutput] {
            label.textColor = theme.nsMuted
        }
        for slider in [positionSlider, startSlider, endSlider] {
            slider.trackFillColor = theme.nsAccent
        }
        playButton.workspaceTheme = theme
        favoriteButton.workspaceTheme = theme
        exportButton.workspaceTheme = theme
        needsDisplay = true
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        switch sender.tag {
        case 0: onSeek?(sender.doubleValue)
        case 1: onClipStart?(sender.doubleValue)
        default: onClipEnd?(sender.doubleValue)
        }
    }

    @objc private func formatChanged() {
        let index = formatPopup.indexOfSelectedItem
        guard RecordingFormat.allCases.indices.contains(index) else { return }
        onFormat?(RecordingFormat.allCases[index])
    }

    override func draw(_ dirtyRect: NSRect) {
        theme.nsCanvas.setFill()
        bounds.fill()
        let statusHeight: CGFloat = 34
        let statusY = max(0, bounds.height - statusHeight)
        theme.nsSurface.setFill()
        NSRect(x: 0, y: statusY, width: bounds.width, height: statusHeight).fill()
        let separator = theme == .comic || theme == .geometry ? theme.nsInk : theme.nsLine
        separator.setFill()
        NSRect(x: 0, y: statusY - 1, width: bounds.width, height: 1).fill()
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let statusHeight: CGFloat = 34
        let statusY = max(0, bounds.height - statusHeight)
        let rowY: CGFloat = 9
        let playSize = playButton.intrinsicContentSize
        playButton.frame = CGRect(x: 13, y: rowY, width: playSize.width, height: 28)
        let clockWidth = ceil(clockLabel.intrinsicContentSize.width)
        clockLabel.frame = CGRect(x: playButton.frame.maxX + 7, y: rowY + (28 - 16) / 2,
                                  width: clockWidth, height: 16)
        let labelWidth: CGFloat = 61
        let outputWidth: CGFloat = 54
        let sliderX = 13 + labelWidth + 6
        let outputX = width - 13 - outputWidth
        let sliderWidth = max(20, outputX - 6 - sliderX)
        let rows: [(NSTextField, CapturePlaybackSlider, NSTextField)] = [
            (positionLabel, positionSlider, positionOutput),
            (startLabel, startSlider, startOutput),
            (endLabel, endSlider, endOutput),
        ]
        var y = rowY + 28 + 6
        for (label, slider, output) in rows {
            label.frame = CGRect(x: 13, y: y + (22 - 16) / 2, width: labelWidth, height: 16)
            slider.frame = CGRect(x: sliderX, y: y, width: sliderWidth, height: 22)
            output.frame = CGRect(x: outputX, y: y + (22 - 16) / 2, width: outputWidth, height: 16)
            y += 22 + 6
        }
        let exportWidth = exportButton.intrinsicContentSize.width
        exportButton.frame = CGRect(x: width - 13 - exportWidth, y: statusY + (statusHeight - 28) / 2,
                                    width: exportWidth, height: 28)
        var rightEdge = exportButton.frame.minX - 7
        if !favoriteButton.isHidden {
            let favoriteWidth = favoriteButton.intrinsicContentSize.width
            favoriteButton.frame = CGRect(x: rightEdge - favoriteWidth, y: statusY + 3,
                                          width: favoriteWidth, height: 28)
            rightEdge = favoriteButton.frame.minX - 7
        } else {
            favoriteButton.frame = .zero
        }
        let popupSize = formatPopup.fittingSize
        let popupWidth = max(70, ceil(popupSize.width))
        let popupHeight = max(24, ceil(popupSize.height))
        formatPopup.frame = CGRect(x: rightEdge - popupWidth, y: statusY + (statusHeight - popupHeight) / 2,
                                   width: popupWidth, height: popupHeight)
        messageLabel.frame = CGRect(x: 13, y: statusY + (statusHeight - 16) / 2,
                                    width: max(0, formatPopup.frame.minX - 7 - 13), height: 16)
    }
}

private struct RecordingPlaybackNativeControls: NSViewRepresentable {
    let playback: RecordingPlayback
    let position: Double
    let playing: Bool

    func makeNSView(context: Context) -> NativePlaybackBar {
        let bar = NativePlaybackBar(frame: .zero)
        bar.onPlayPause = { [weak playback] in
            guard let playback else { return }
            if playback.player.rate == 0 { playback.player.play() }
            else { playback.player.pause() }
        }
        bar.onSeek = { [weak playback] value in
            guard let playback, value.isFinite, playback.duration >= 0.01 else { return }
            playback.seek(to: min(max(value, 0), playback.duration))
        }
        bar.onClipStart = { [weak playback] value in playback?.setClipStart(value) }
        bar.onClipEnd = { [weak playback] value in playback?.setClipEnd(value) }
        bar.onFormat = { [weak playback] format in playback?.format = format }
        bar.onExport = { [weak playback] in playback?.export() }
        bar.onFavorite = { [weak playback] in playback?.favorite() }
        return bar
    }

    func updateNSView(_ bar: NativePlaybackBar, context: Context) {
        bar.update(theme: playback.workspaceTheme, duration: playback.duration, position: position,
                   playing: playing, start: playback.start, end: playback.end, format: playback.format,
                   exporting: playback.exporting, hasExport: playback.lastExport != nil,
                   message: playback.message ?? "")
    }
}

private struct RecordingPlaybackFallback: View {
    @Bindable var playback: RecordingPlayback

    var body: some View {
        let theme = playback.workspaceTheme
        VStack(alignment: .leading, spacing: 12) {
            if playback.duration >= 0.01 {
                HStack {
                    Text("开始").frame(width: 36, alignment: .leading)
                    Slider(value: Binding(get: { playback.start }, set: {
                        playback.start = min($0, max(0, playback.end - 0.01))
                        playback.seek(to: playback.start)
                    }), in: 0...playback.duration).accessibilityLabel("剪辑开始")
                    stamp(playback.start)
                }
                HStack {
                    Text("结束").frame(width: 36, alignment: .leading)
                    Slider(value: Binding(get: { playback.end }, set: {
                        playback.end = max($0, min(playback.duration, playback.start + 0.01))
                        playback.seek(to: playback.end)
                    }), in: 0...playback.duration).accessibilityLabel("剪辑结束")
                    stamp(playback.end)
                }
            }
            HStack(spacing: 12) {
                Picker("格式", selection: $playback.format) {
                    ForEach(RecordingFormat.allCases) { format in Text(format.rawValue.uppercased()).tag(format) }
                }.fixedSize()
                if playback.exporting { ProgressView().controlSize(.small) }
                if let message = playback.message { Text(message).font(.caption).lineLimit(2) }
                Spacer()
                if playback.lastExport != nil { Button("收藏导出文件") { playback.favorite() } }
                Button("导出…") { playback.export() }
                    .buttonStyle(.borderedProminent)
                    .disabled(playback.duration < 0.01 || playback.exporting)
            }
        }
        .padding(16)
        .background(theme.canvas)
        .workspaceTheme(theme)
    }

    private func stamp(_ seconds: Double) -> some View {
        Text(String(format: "%05.2f s", seconds)).monospacedDigit().frame(width: 68, alignment: .trailing)
    }
}
