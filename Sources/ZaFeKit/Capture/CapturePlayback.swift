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
    let coversFullDuration: Bool

    init(start: Double, end: Double, duration: Double) throws {
        guard start.isFinite, end.isFinite, duration.isFinite,
              start >= 0, end <= duration, end - start >= 0.01 else {
            throw CaptureFailure.export("请选择至少 0.01 秒的有效片段。")
        }
        coversFullDuration = start == 0 && end == duration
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
    var trimming = false
    @ObservationIgnored lazy var videoLayer = AVPlayerLayer(player: player)
    @ObservationIgnored lazy var pip = AVPictureInPictureController(playerLayer: videoLayer)
    var start = 0.0
    var end = 0.0
    var format: RecordingFormat = .mp4
    var workspaceTheme: WorkspaceTheme = .native { didSet { workspaceTheme.apply(to: window, opaque: true) } }
    var message: String?
    private(set) var exportSucceeded = false
    private(set) var exporting = false
    private(set) var lastExport: URL?
    private var fullExports = Set<URL>()
    var needsOriginal: Bool { !fullExports.contains { $0.isLocalItem(.typeRegular) } }
    private var keepSource = false
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    var onClose: (() -> Void)?
    var onFavorite: ((URL) -> Void)?
    init(source: URL) {
        self.source = source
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
        player.pause()
        seek(to: start)
    }

    func setClipEnd(_ value: Double) {
        guard value.isFinite, duration >= 0.01 else { return }
        end = min(max(value, start + 0.01), duration)
        player.pause()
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
        } catch { exportSucceeded = false; message = error.localizedDescription }
    }

    func write(_ destination: URL, clip: RecordingClip, format: RecordingFormat) {
        guard !exporting, destination.standardizedFileURL != source.standardizedFileURL else {
            message = "请选择其他导出位置"
            return
        }
        exporting = true
        exportSucceeded = false
        message = nil
        let source = source
        exportTask = Task { [weak self] in
            do {
                try await RecordingExport.write(source: source, destination: destination, clip: clip, format: format)
                if clip.coversFullDuration && format == .mp4 {
                    self?.fullExports.insert(destination)
                } else {
                    self?.fullExports.remove(destination)
                }
                self?.lastExport = destination
                self?.exportSucceeded = true
                self?.message = "已导出 \(destination.lastPathComponent)"
            } catch {
                self?.message = error.localizedDescription
            }
            self?.exporting = false
        }
    }

    func favorite() { if let lastExport { onFavorite?(lastExport) } }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !exporting else { message = "正在导出，请完成后再关闭"; return false }
        guard needsOriginal else { return true }
        guard sender.attachedSheet == nil else { return false }
        let alert = NSAlert()
        alert.messageText = "要保留完整录屏吗？"
        alert.informativeText = lastExport == nil
            ? "这段录屏尚未导出。删除原片后将无法恢复。"
            : "未找到完整的 MP4 导出。删除原片后只保留已导出的文件，无法再从原片裁剪。"
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "保留到下次启动")
        alert.addButton(withTitle: "删除原片").hasDestructiveAction = true
        alert.beginSheetModal(for: sender) { [weak self, weak sender] result in
            if result == .alertSecondButtonReturn { self?.keepSource = true }
            if result == .alertSecondButtonReturn || result == .alertThirdButtonReturn { sender?.close() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        stop()
        onClose?()
    }

    func stop() {
        prepareTask?.cancel()
        exportTask?.cancel()
        player.pause()
        pip?.stopPictureInPicture()
        player.replaceCurrentItem(with: nil)
        window?.orderOut(nil)
        window = nil
        if !keepSource, source.isLocalItem(.typeRegular) { try? FileManager.default.removeItem(at: source) }
    }
}

private struct RecordingPlaybackView: View {
    let playback: RecordingPlayback

    var body: some View {
        VStack(spacing: 0) {
            RecordingPlayerView(playback: playback)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .padding(15)
                .background(playback.workspaceTheme.surface)
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let position = playback.player.currentTime().seconds
                let playing = playback.player.rate != 0
                RecordingPlaybackNativeControls(playback: playback, position: position, playing: playing)
                    .frame(height: 92 + (playback.trimming ? 62 : 0) + (playback.message == nil ? 0 : 24))
            }
        }
        .workspaceTheme(playback.workspaceTheme)
    }
}

private struct RecordingPlayerView: NSViewRepresentable {
    let playback: RecordingPlayback

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = playback.videoLayer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

@MainActor
final class ClipTrack: NSView {
    var theme: WorkspaceTheme = .native
    var duration = 0.0
    var start = 0.0
    var end = 0.0
    var position = 0.0
    var onChange: ((Bool, Double) -> Void)?
    private var movingStart = false
    private var offset: CGFloat = 0
    private let grip: CGFloat = 12
    private var span: CGFloat { max(1, bounds.width - 2 * grip) }
    private func x(_ time: Double) -> CGFloat { grip + span * time / max(duration, 0.01) }

    override func draw(_ dirtyRect: NSRect) {
        let track = bounds.insetBy(dx: 0, dy: 5)
        theme.nsLine.setFill()
        NSBezierPath(roundedRect: track, xRadius: 5, yRadius: 5).fill()
        let left = x(start), right = x(end)
        theme.nsSelection.setFill()
        NSRect(x: left, y: track.minY, width: right - left, height: track.height).fill()
        theme.nsAccent.setFill()
        for edge in [left - grip, right] {
            let rect = NSRect(x: edge, y: 2, width: grip, height: bounds.height - 4)
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            theme.nsOnAccent.setFill()
            rect.insetBy(dx: 5, dy: 6).fill()
            theme.nsAccent.setFill()
        }
        theme.nsInk.setFill()
        NSRect(x: x(position) - 0.75, y: 0, width: 1.5, height: bounds.height).fill()
    }

    override func mouseDown(with event: NSEvent) {
        _ = window?.makeFirstResponder(nil)
        let point = convert(event.locationInWindow, from: nil).x
        movingStart = point < (x(start) + x(end)) / 2
        let delta = point - x(movingStart ? start : end)
        offset = abs(delta) <= grip ? delta : 0
        if offset == 0 { mouseDragged(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil).x
        onChange?(movingStart, (point - offset - grip) / span * duration)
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
    private let statusHeight: CGFloat = 46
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
    var onTrim: (() -> Void)?
    var onReset: (() -> Void)?
    var onVolume: ((Double) -> Void)?
    var onPip: (() -> Void)?
    private let track = ClipTrack()
    private let startField = NSTextField()
    private let endField = NSTextField()
    private let rangeSeparator = NSTextField(labelWithString: "–")
    private let selectionLabel = NSTextField(labelWithString: "")
    private let currentLabel = NSTextField(labelWithString: "")
    private let totalLabel = NSTextField(labelWithString: "")
    private lazy var positionSlider = makeSlider(tag: 0, label: "播放位置")
    private lazy var volume = makeSlider(tag: 1, label: "音量")
    private let speaker = NSImageView(image: FoldIcon.image("speaker.wave.2"))
    private let route = AVRoutePickerView()
    private lazy var pipButton = iconButton("画中画", "pip", #selector(togglePip))
    private lazy var fullScreen = iconButton("切换全屏", "arrow.up.left.and.arrow.down.right", #selector(toggleScreen))
    private lazy var trim = CaptureBarButton(title: "裁剪", symbol: "scissors") { [weak self] in
        self?.finishTimeEditing()
        self?.onTrim?()
    }
    private lazy var reset = CaptureBarButton(title: "重置") { [weak self] in
        self?.finishTimeEditing()
        self?.onReset?()
    }

    private func finishTimeEditing() {
        if startField.currentEditor() != nil || endField.currentEditor() != nil {
            _ = window?.makeFirstResponder(nil)
        }
    }
    private var trimming = false

    private func iconButton(_ label: String, _ icon: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: FoldIcon.image(icon), target: self, action: action)
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    @objc private func toggleScreen() { window?.toggleFullScreen(nil) }
    @objc private func togglePip() { onPip?() }

    static func seconds(_ input: String) -> Double? {
        let parts = input.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard let last = parts.last, let seconds = Double(last), seconds.isFinite, seconds >= 0 else { return nil }
        if parts.count == 1 { return seconds }
        guard parts.count == 2, let minutes = Int(parts[0]), minutes >= 0, seconds < 60 else { return nil }
        return Double(minutes) * 60 + seconds
    }

    @objc private func editTime(_ sender: NSTextField) {
        let first = sender === startField
        guard let value = Self.seconds(sender.stringValue) else {
            sender.stringValue = CaptureTimeFormat.precise(first ? track.start : track.end)
            NSSound.beep()
            return
        }
        if first { onClipStart?(value) } else { onClipEnd?(value) }
    }

    private let messageLabel = NSTextField(labelWithString: "")
    private lazy var revealButton: NSButton = {
        let button = NSButton(title: "在 Finder 中显示", target: self, action: #selector(reveal))
        button.isBordered = false
        button.font = .systemFont(ofSize: 11)
        button.isHidden = true
        return button
    }()
    var exportedURL: URL?
    @objc private func reveal() {
        if let exportedURL { NSWorkspace.shared.activateFileViewerSelecting([exportedURL]) }
    }
    private let formatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private lazy var favoriteButton = iconButton("收藏导出文件", "star", #selector(favoriteExport))
    @objc private func favoriteExport() { onFavorite?() }
    private lazy var exportButton = CaptureBarButton(title: "导出…", symbol: "square.and.arrow.up", prominent: true) {
        [weak self] in
        self?.finishTimeEditing()
        self?.onExport?()
    }
    private var theme: WorkspaceTheme = .native

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        playButton.keyEquivalent = " "
        playButton.keyEquivalentModifierMask = []
        for label in [currentLabel, totalLabel, selectionLabel, startField, endField] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.alignment = .center
        }
        for (field, title) in [(startField, "裁剪起点"), (endField, "裁剪终点")] {
            field.setAccessibilityLabel(title)
            field.toolTip = title + "（分:秒或秒数）"
            field.target = self
            field.action = #selector(editTime(_:))
            field.cell?.sendsActionOnEndEditing = true
            field.bezelStyle = .roundedBezel
            field.contentType = .zafeAnnotation
        }
        track.onChange = { [weak self] first, time in
            if first { self?.onClipStart?(time) } else { self?.onClipEnd?(time) }
        }
        volume.doubleValue = 1
        speaker.toolTip = "音量"
        messageLabel.font = .systemFont(ofSize: 11)
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.isHidden = true
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        formatPopup.addItems(withTitles: ["MP4", "GIF", "WebP"])
        formatPopup.target = self
        formatPopup.action = #selector(formatChanged)
        formatPopup.controlSize = .small
        formatPopup.setAccessibilityLabel("导出格式")
        for view in [playButton, currentLabel, positionSlider, totalLabel, speaker, volume, route, pipButton, fullScreen,
                     trim, reset, track, startField, rangeSeparator, endField, selectionLabel,
                     messageLabel, revealButton, formatPopup, favoriteButton, exportButton] as [NSView] {
            addSubview(view)
        }
        applyTheme()
    }

    required init?(coder: NSCoder) { nil }

    func update(theme: WorkspaceTheme, duration: Double, position: Double, playing: Bool,
                start: Double, end: Double, format: RecordingFormat, exporting: Bool,
                hasExport: Bool, message: String, trimming: Bool = false) {
        let themeChanged = self.theme != theme
        self.theme = theme
        let unavailable = duration < 0.01
        let current = position.isFinite ? min(max(position, 0), max(0, duration)) : 0
        self.trimming = trimming
        playButton.setTitle(playing ? "暂停" : "播放", symbol: playing ? "pause.fill" : "play.fill")
        playButton.isEnabled = !unavailable
        currentLabel.stringValue = CaptureTimeFormat.precise(current)
        totalLabel.stringValue = CaptureTimeFormat.precise(duration)
        positionSlider.maxValue = max(duration, 0.01)
        if !positionSlider.isTracking { positionSlider.doubleValue = current }
        positionSlider.isEnabled = !unavailable
        trim.isEnabled = !unavailable
        trim.setTitle(trimming ? "完成" : "裁剪", symbol: trimming ? "checkmark" : "scissors")
        for view in [track, reset, startField, rangeSeparator, endField] as [NSView] { view.isHidden = !trimming }
        track.duration = duration
        track.start = start
        track.end = end
        track.position = current
        track.needsDisplay = true
        if startField.currentEditor() == nil { startField.stringValue = CaptureTimeFormat.precise(start) }
        if endField.currentEditor() == nil { endField.stringValue = CaptureTimeFormat.precise(end) }
        selectionLabel.isHidden = !trimming && start == 0 && end == duration
        selectionLabel.stringValue = (trimming ? "已选 " : "已裁剪 ") + CaptureTimeFormat.precise(end - start)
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
        revealButton.isHidden = exportedURL == nil
        revealButton.toolTip = exportedURL?.lastPathComponent
        revealButton.contentTintColor = theme.nsAccent
        messageLabel.isHidden = message.isEmpty || exportedURL != nil
        messageLabel.textColor = exporting ? theme.nsMuted : theme.nsDanger
        needsLayout = true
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
        rangeSeparator.textColor = theme.nsMuted
        currentLabel.textColor = theme.nsMuted
        totalLabel.textColor = theme.nsMuted
        selectionLabel.textColor = theme.nsAccent
        track.theme = theme
        positionSlider.trackFillColor = theme.nsAccent
        volume.trackFillColor = theme.nsAccent
        speaker.contentTintColor = theme.nsMuted
        pipButton.contentTintColor = theme.nsInk
        fullScreen.contentTintColor = theme.nsInk
        trim.workspaceTheme = theme
        reset.workspaceTheme = theme
        playButton.workspaceTheme = theme
        favoriteButton.contentTintColor = theme.nsInk
        exportButton.workspaceTheme = theme
        needsDisplay = true
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        if sender.tag == 0 { onSeek?(sender.doubleValue) } else { onVolume?(sender.doubleValue) }
    }

    func connect(_ playback: RecordingPlayback) {
        route.player = playback.player
        pipButton.isEnabled = playback.pip != nil
        onPip = { [weak playback] in
            guard let pip = playback?.pip else { return }
            if pip.isPictureInPictureActive { pip.stopPictureInPicture() }
            else if pip.isPictureInPicturePossible { pip.startPictureInPicture() }
        }
        onVolume = { [weak playback] in playback?.player.volume = Float($0) }
        onTrim = { [weak playback] in playback?.trimming.toggle() }
        onReset = { [weak playback] in
            guard let playback else { return }
            playback.start = 0
            playback.end = playback.duration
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
        let statusY = max(0, bounds.height - statusHeight)
        theme.nsSurface.setFill()
        NSRect(x: 0, y: statusY, width: bounds.width, height: statusHeight).fill()
        let separator = theme.nsLine
        separator.setFill()
        NSRect(x: 0, y: statusY - 1, width: bounds.width, height: 1).fill()
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let statusY = max(0, bounds.height - statusHeight)
        let rowY: CGFloat = 9
        let playSize = playButton.intrinsicContentSize
        playButton.frame = CGRect(x: 13, y: rowY, width: playSize.width, height: 28)
        let timeWidth: CGFloat = track.duration >= 6000 ? 69 : 60
        fullScreen.frame = CGRect(x: width - 39, y: rowY, width: 28, height: 28)
        pipButton.frame = fullScreen.frame.offsetBy(dx: -30, dy: 0)
        route.frame = pipButton.frame.offsetBy(dx: -30, dy: 0)
        let volumeWidth: CGFloat = width < 540 ? 42 : 74
        volume.frame = CGRect(x: route.frame.minX - volumeWidth - 4, y: 12, width: volumeWidth, height: 22)
        speaker.frame = CGRect(x: volume.frame.minX - 19, y: 15, width: 16, height: 16)
        currentLabel.frame = CGRect(x: playButton.frame.maxX + 2, y: 15, width: timeWidth, height: 16)
        totalLabel.frame = CGRect(x: speaker.frame.minX - timeWidth - 2, y: 15, width: timeWidth, height: 16)
        positionSlider.frame = CGRect(x: currentLabel.frame.maxX, y: 12,
                                      width: max(1, totalLabel.frame.minX - currentLabel.frame.maxX), height: 22)
        track.frame = CGRect(x: 13, y: 44, width: width - 26, height: 28)
        startField.frame = CGRect(x: 13, y: 77, width: 79, height: 23)
        rangeSeparator.frame = CGRect(x: 95, y: 79, width: 14, height: 18)
        endField.frame = CGRect(x: 110, y: 77, width: 79, height: 23)
        reset.frame = CGRect(x: width - 67, y: 74, width: 54, height: 28)
        trim.frame = CGRect(x: 13, y: statusY + 9, width: trim.intrinsicContentSize.width, height: 28)
        selectionLabel.frame = CGRect(x: trimming ? 195 : trim.frame.maxX + 3, y: trimming ? 80 : statusY + 15,
                                      width: 106, height: 16)
        let exportWidth = exportButton.intrinsicContentSize.width
        exportButton.frame = CGRect(x: width - 13 - exportWidth, y: statusY + (statusHeight - 28) / 2,
                                    width: exportWidth, height: 28)
        var rightEdge = exportButton.frame.minX - 7
        if !favoriteButton.isHidden {
            let favoriteWidth: CGFloat = 28
            favoriteButton.frame = CGRect(x: rightEdge - favoriteWidth, y: exportButton.frame.minY,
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
        messageLabel.frame = CGRect(x: 13, y: statusY - 22, width: width - 26, height: 18)
        revealButton.frame = CGRect(x: 13, y: statusY - 24, width: 110, height: 22)
    }
}

private struct RecordingPlaybackNativeControls: NSViewRepresentable {
    let playback: RecordingPlayback
    let position: Double
    let playing: Bool

    func makeNSView(context: Context) -> NativePlaybackBar {
        let bar = NativePlaybackBar(frame: .zero)
        bar.connect(playback)
        bar.onPlayPause = { [weak playback] in
            guard let playback else { return }
            if playback.player.rate == 0 {
                if playback.player.currentTime().seconds >= playback.duration { playback.seek(to: 0) }
                playback.player.play()
            } else { playback.player.pause() }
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
        bar.exportedURL = playback.exportSucceeded ? playback.lastExport : nil
        bar.update(theme: playback.workspaceTheme, duration: playback.duration, position: position,
                   playing: playing, start: playback.start, end: playback.end, format: playback.format,
                   exporting: playback.exporting, hasExport: playback.lastExport != nil,
                   message: playback.message ?? "", trimming: playback.trimming)
    }
}
