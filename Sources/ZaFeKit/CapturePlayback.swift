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
    var isVisible: Bool { window?.isVisible == true }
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
                RecordingPlaybackControls(playback: playback, position: playback.player.currentTime().seconds,
                                          playing: playback.player.rate != 0)
                    .frame(height: 169)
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
                    playback.start = min(bounded, max(0, playback.end - 0.01))
                    playback.seek(to: playback.start)
                } else if action == "clipEnd" {
                    playback.end = max(bounded, min(playback.duration, playback.start + 0.01))
                    playback.seek(to: playback.end)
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
