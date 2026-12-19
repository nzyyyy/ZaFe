import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import Observation
import ScreenCaptureKit
import SwiftUI

struct RecordingClock {
    private(set) var startedAt: CMTime?
    private var pausedAt: CMTime?
    private var discarded = CMTime.zero
    private(set) var latestEnd = CMTime.zero

    mutating func pause(at time: CMTime) { if pausedAt == nil { pausedAt = time } }

    mutating func resume(at time: CMTime) {
        guard let pausedAt else { return }
        if startedAt != nil { discarded = discarded + CMTimeMaximum(.zero, time - pausedAt) }
        self.pausedAt = nil
    }

    mutating func offset(for stamp: CMTime, video: Bool, duration: CMTime) -> CMTime? {
        guard stamp.isNumeric, pausedAt == nil else { return nil }
        if startedAt == nil {
            guard video else { return nil }
            startedAt = stamp
        }
        guard let startedAt else { return nil }
        let offset = startedAt + discarded
        guard stamp >= offset else { return nil }
        latestEnd = CMTimeMaximum(latestEnd, stamp - offset + duration)
        return offset
    }
}

final class ScreenRecordingWriter: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "ZaFe.Recording")
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    private let microphone: AVAssetWriterInput?
    private var clock = RecordingClock()
    private var lastTimes: [SCStreamOutputType: CMTime] = [:]
    private var lastVideoSample: CMSampleBuffer?
    private var finished = false
    private var failure: Error?
    private let interrupted: @Sendable (Error) -> Void

    init(url: URL, width: Int, height: Int, systemAudio: Bool, microphone: Bool,
         interrupted: @escaping @Sendable (Error) -> Void) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoExpectedSourceFrameRateKey: 30,
                                             AVVideoAverageBitRateKey: max(1_000_000, width * height * 5)]
        ])
        audio = systemAudio ? Self.audioInput(channels: 2) : nil
        self.microphone = microphone ? Self.audioInput(channels: 1) : nil
        self.interrupted = interrupted
        super.init()
        for input in [video, audio, self.microphone].compactMap(\.self) {
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw CaptureFailure.recording("无法创建录制轨道。") }
            writer.add(input)
        }
    }

    private static func audioInput(channels: Int) -> AVAssetWriterInput {
        AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 64_000 * channels
        ])
    }

    func setPaused(_ paused: Bool) {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        queue.async { [self] in
            if paused { clock.pause(at: now) } else { clock.resume(at: now) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { interrupted(error) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .screen {
            let attachments = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
            guard attachments?[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        }
        append(sample, of: type)
    }

    func append(_ sample: CMSampleBuffer, of type: SCStreamOutputType) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !finished, failure == nil, sample.isValid, sample.dataReadiness == .ready else { return }
        let input: AVAssetWriterInput?
        switch type {
        case .screen:
            guard sample.imageBuffer != nil else { return }
            input = video
        case .audio: input = audio
        case .microphone: input = microphone
        @unknown default: return
        }
        guard let input else { return }
        let stamp = sample.presentationTimeStamp
        let duration = sample.duration.isNumeric && sample.duration > .zero ? sample.duration : CMTime(value: 1, timescale: 30)
        guard let offset = clock.offset(for: stamp, video: type == .screen, duration: duration) else { return }
        if writer.status == .unknown {
            guard writer.startWriting() else {
                fail(writer.error ?? CaptureFailure.recording("无法开始写入录像。"))
                return
            }
            writer.startSession(atSourceTime: .zero)
        }
        let targetTime = stamp - offset
        guard input.isReadyForMoreMediaData, lastTimes[type].map({ targetTime > $0 }) ?? true else { return }
        guard let adjusted = Self.retimed(sample, subtracting: offset), input.append(adjusted) else {
            fail(writer.error ?? CaptureFailure.recording("无法写入录制片段。"))
            return
        }
        lastTimes[type] = targetTime
        if type == .screen { lastVideoSample = adjusted }
    }

    private func fail(_ error: Error) {
        failure = error
        interrupted(error)
    }

    private static func retimed(_ sample: CMSampleBuffer, subtracting offset: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr,
              count > 0 else { return nil }
        var timing = Array(repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timing, entriesNeededOut: nil) == noErr else {
            return nil
        }
        for index in timing.indices {
            timing[index].presentationTimeStamp = timing[index].presentationTimeStamp - offset
            if timing[index].decodeTimeStamp.isNumeric {
                timing[index].decodeTimeStamp = timing[index].decodeTimeStamp - offset
            }
        }
        var output: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample,
                                                    sampleTimingEntryCount: count, sampleTimingArray: &timing,
                                                    sampleBufferOut: &output) == noErr else { return nil }
        return output
    }

    func finish(minimumDuration: TimeInterval = 0) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                finished = true
                guard writer.status == .writing, let lastVideoSample else {
                    if writer.status == .writing { writer.cancelWriting() }
                    continuation.resume(throwing: failure ?? writer.error ?? CaptureFailure.recording("没有可保存的录制画面。"))
                    return
                }
                let end = CMTimeMaximum(clock.latestEnd, CMTime(seconds: max(0, minimumDuration), preferredTimescale: 60_000))
                let finalFrameTime = end - CMTime(value: 1, timescale: 30)
                let previousFrameTime = lastVideoSample.presentationTimeStamp
                // ScreenCaptureKit may deliver no new image while a selected area is static.
                if video.isReadyForMoreMediaData, finalFrameTime > previousFrameTime,
                   let held = Self.retimed(lastVideoSample, subtracting: previousFrameTime - finalFrameTime) {
                    _ = video.append(held)
                }
                writer.endSession(atSourceTime: end)
                video.markAsFinished()
                audio?.markAsFinished()
                microphone?.markAsFinished()
                writer.finishWriting { [self] in
                    if writer.status == .completed { continuation.resume() }
                    else { continuation.resume(throwing: writer.error ?? CaptureFailure.recording("未能完成录制文件。")) }
                }
            }
        }
    }
}

enum CaptureFailure: LocalizedError {
    case screenPermission
    case displayUnavailable
    case noShareableWindows
    case emptyClipboard
    case recording(String)
    case export(String)

    var errorDescription: String? {
        switch self {
        case .screenPermission: "请在系统设置中允许 ZaFe 录制屏幕与系统音频，然后重试。"
        case .noShareableWindows: "没有可用的来源窗口。请先打开其他应用的窗口，或将它从最小化状态恢复。"
        case .displayUnavailable: "当前显示器或选区已不可用。"
        case .emptyClipboard: "剪贴板没有可贴出的图片、文字或文件。"
        case .recording(let message), .export(let message): message
        }
    }
}

@MainActor @Observable
final class CaptureRecording {
    enum Phase: String {
        case ready, starting, recording, paused, finishing
    }

    private let displayID: CGDirectDisplayID
    private let sourceRect: CGRect
    private let pixelSize: CGSize
    private let destination: URL
    let nativeControls: Bool
    private(set) var phase: Phase = .ready {
        didSet {
            updateRecorderAppearance()
            if oldValue != phase { updateRecordingClock() }
        }
    }
    var hasUnsavedWork: Bool { phase == .recording || phase == .paused || phase == .finishing }
    var systemAudio = true { didSet { updateRecorderAppearance() } }
    var microphone = false { didSet { updateRecorderAppearance() } }
    var showMouseClicks = false { didSet { updateRecorderAppearance() } }
    var workspaceTheme: WorkspaceTheme = .native {
        didSet {
            workspaceTheme.apply(to: panel)
            updateRecorderAppearance()
        }
    }
    var message: String? { didSet { updateRecorderAppearance() } }
    var completed: ((URL) -> Void)?
    var canceled: (() -> Void)?
    @ObservationIgnored private var stream: SCStream?
    @ObservationIgnored private var writer: ScreenRecordingWriter?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var controlClock: Task<Void, Never>?
    @ObservationIgnored private(set) var panel: NSPanel?
    @ObservationIgnored private weak var nativeBar: NativeRecordingBar?
    @ObservationIgnored private var outline: NSPanel?
    @ObservationIgnored private var elapsedBeforeResume: TimeInterval = 0
    @ObservationIgnored private var resumedAt: Date?

    init(displayID: CGDirectDisplayID, rect: CGRect, pixelSize: CGSize, directory: URL,
         native: Bool = false) {
        self.displayID = displayID
        sourceRect = rect
        self.pixelSize = pixelSize
        destination = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
        nativeControls = native
    }

    func show(near frame: CGRect) {
        let outline = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        outline.isOpaque = false
        outline.backgroundColor = .clear
        outline.hasShadow = false
        outline.ignoresMouseEvents = true
        outline.hidesOnDeactivate = false
        outline.level = .floating
        outline.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let border = NSView(frame: CGRect(origin: .zero, size: frame.size))
        border.wantsLayer = true
        border.layer?.borderWidth = 2
        border.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor
        outline.contentView = border
        self.outline = outline
        outline.orderFrontRegardless()

        let size = RecordingBar.size
        let windowFrame = CGRect(x: frame.minX, y: frame.minY - size.height - 5, width: size.width, height: size.height)
        let panel = CapturePanel(contentRect: PinShelf.visibleFrame(windowFrame), styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        if nativeControls {
            let bar = NativeRecordingBar(frame: CGRect(origin: .zero, size: size))
            bar.onCancel = { [weak self] in self?.cancel() }
            bar.onStart = { [weak self] in self?.start() }
            bar.onPause = { [weak self] in self?.togglePause() }
            bar.onStop = { [weak self] in self?.finish() }
            bar.onSystemAudio = { [weak self] value in
                guard let self, phase == .ready else { return }
                systemAudio = value
            }
            bar.onMicrophone = { [weak self] value in
                guard let self, phase == .ready else { return }
                microphone = value
            }
            bar.onShowMouseClicks = { [weak self] value in
                guard let self, phase == .ready else { return }
                showMouseClicks = value
            }
            bar.autoresizingMask = [.width, .height]
            panel.contentView = bar
            nativeBar = bar
        } else {
            let view = NSHostingView(rootView: RecordingBar(recording: self))
            let web = CaptureWebControls(.recording, frame: CGRect(origin: .zero, size: size), fallback: view)
            web.onAction = { [weak self] action, value in
                guard let self else { return }
                switch action {
                case "start": start()
                case "cancel": cancel()
                case "pause": togglePause()
                case "stop": finish()
                case "systemAudio" where phase == .ready: systemAudio = value == "true"
                case "microphone" where phase == .ready: microphone = value == "true"
                case "showMouseClicks" where phase == .ready: showMouseClicks = value == "true"
                default: break
                }
            }
            panel.contentView = web
        }
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.captureKey = { [weak self] event in
            guard event.keyCode == 53, self?.phase == .ready else { return false }
            self?.cancel()
            return true
        }
        self.panel = panel
        workspaceTheme.apply(to: panel)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(nil)
        updateRecorderAppearance()
    }

    func elapsed(at date: Date) -> TimeInterval { elapsedBeforeResume + (resumedAt.map { date.timeIntervalSince($0) } ?? 0) }

    private func updateRecorderAppearance() {
        let seconds = max(0, Int(elapsed(at: .now)))
        let clock = String(format: "%02d:%02d", seconds / 60, seconds % 60)
        if let web = panel?.contentView as? CaptureWebControls {
            web.update([
                "theme": workspaceTheme.rawValue, "phase": phase.rawValue, "systemAudio": systemAudio,
                "microphone": microphone, "showMouseClicks": showMouseClicks,
                "clock": clock, "message": message ?? ""
            ])
        } else {
            nativeBar?.update(theme: workspaceTheme, phase: phase, systemAudio: systemAudio,
                              microphone: microphone, showMouseClicks: showMouseClicks,
                              clock: clock, message: message ?? "")
        }
    }

    private func updateRecordingClock() {
        controlClock?.cancel()
        controlClock = nil
        guard phase == .recording else { return }
        controlClock = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                self?.updateRecorderAppearance()
            }
        }
    }

    func start() {
        guard phase == .ready else { return }
        panel?.makeFirstResponder(nil)
        phase = .starting
        message = nil
        work = Task { [weak self] in
            guard let self else { return }
            do {
                if microphone {
                    let allowed = await AVCaptureDevice.requestAccess(for: .audio)
                    guard allowed else { throw CaptureFailure.recording("麦克风访问未获允许。可关闭麦克风继续录制。") }
                }
                try Task.checkCancellation()
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                try Task.checkCancellation()
                guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureFailure.displayUnavailable }
                let pid = ProcessInfo.processInfo.processIdentifier
                let ownApps = content.applications.filter { $0.processID == pid }
                let filter = ownApps.isEmpty
                    ? SCContentFilter(display: display, excludingWindows: content.windows.filter { $0.owningApplication?.processID == pid })
                    : SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
                let configuration = SCStreamConfiguration()
                configuration.sourceRect = sourceRect
                configuration.width = max(2, Int(pixelSize.width) / 2 * 2)
                configuration.height = max(2, Int(pixelSize.height) / 2 * 2)
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                configuration.queueDepth = 5
                configuration.pixelFormat = kCVPixelFormatType_32BGRA
                configuration.showsCursor = true
                configuration.showMouseClicks = showMouseClicks
                configuration.capturesAudio = systemAudio
                configuration.excludesCurrentProcessAudio = true
                configuration.sampleRate = 48_000
                configuration.channelCount = 2
                configuration.captureMicrophone = microphone
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let writer = try ScreenRecordingWriter(url: destination, width: configuration.width, height: configuration.height,
                                                        systemAudio: systemAudio, microphone: microphone) { [weak self] error in
                    Task { @MainActor [weak self] in self?.interrupted(error) }
                }
                let stream = SCStream(filter: filter, configuration: configuration, delegate: writer)
                try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writer.queue)
                if systemAudio { try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writer.queue) }
                if microphone { try stream.addStreamOutput(writer, type: .microphone, sampleHandlerQueue: writer.queue) }
                try await stream.startCapture()
                if Task.isCancelled {
                    try? await stream.stopCapture()
                    try? await writer.finish()
                    try? FileManager.default.removeItem(at: destination)
                    return
                }
                self.stream = stream
                self.writer = writer
                resumedAt = .now
                phase = .recording
            } catch {
                try? FileManager.default.removeItem(at: destination)
                if !Task.isCancelled {
                    message = error.localizedDescription
                    phase = .ready
                }
            }
        }
    }

    func togglePause() {
        switch phase {
        case .recording:
            elapsedBeforeResume = elapsed(at: .now)
            resumedAt = nil
            writer?.setPaused(true)
            phase = .paused
        case .paused:
            resumedAt = .now
            writer?.setPaused(false)
            phase = .recording
        default: break
        }
    }

    func finish() {
        guard phase == .recording || phase == .paused, let writer else { return }
        elapsedBeforeResume = elapsed(at: .now)
        resumedAt = nil
        panel?.makeFirstResponder(nil)
        phase = .finishing
        work = Task { [self] in
            try? await stream?.stopCapture()
            do {
                try await writer.finish(minimumDuration: elapsedBeforeResume)
                self.writer = nil
                stream = nil
                panel?.orderOut(nil)
                panel = nil
                outline?.orderOut(nil)
                outline = nil
                completed?(destination)
            } catch {
                self.writer = nil
                stream = nil
                try? FileManager.default.removeItem(at: destination)
                elapsedBeforeResume = 0
                message = error.localizedDescription
                phase = .ready
            }
        }
    }

    private func interrupted(_ error: Error) {
        message = error.localizedDescription
        finish()
    }

    func cancel() {
        guard phase == .ready || phase == .starting else { return }
        work?.cancel()
        panel?.orderOut(nil)
        panel = nil
        outline?.orderOut(nil)
        outline = nil
        canceled?()
    }

    func stop() {
        controlClock?.cancel()
        panel?.orderOut(nil)
        outline?.orderOut(nil)
        completed = nil
        canceled = nil
        work?.cancel()
        if phase == .recording || phase == .paused { finish() }
        try? FileManager.default.removeItem(at: destination)
    }
}

@MainActor
final class NativeRecordingBar: NSView {
    var onCancel: (() -> Void)?
    var onStart: (() -> Void)?
    var onPause: (() -> Void)?
    var onStop: (() -> Void)?
    var onSystemAudio: ((Bool) -> Void)?
    var onMicrophone: ((Bool) -> Void)?
    var onShowMouseClicks: ((Bool) -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let systemAudioToggle = NSButton(checkboxWithTitle: "系统声音", target: nil, action: nil)
    private let microphoneToggle = NSButton(checkboxWithTitle: "麦克风", target: nil, action: nil)
    private let showMouseClicksToggle = NSButton(checkboxWithTitle: "显示点击", target: nil, action: nil)
    private let dot = NSView()
    private let clockLabel = NSTextField(labelWithString: "00:00")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var cancelButton = CaptureBarButton(title: "取消") { [weak self] in self?.onCancel?() }
    private lazy var startButton = CaptureBarButton(title: "开始录屏", symbol: "record.circle", prominent: true) {
        [weak self] in self?.onStart?()
    }
    private lazy var pauseButton = CaptureBarButton(title: "暂停", symbol: "pause.fill") { [weak self] in self?.onPause?() }
    private lazy var stopButton = CaptureBarButton(title: "停止", symbol: "stop.fill", prominent: true) {
        [weak self] in self?.onStop?()
    }
    private var theme: WorkspaceTheme = .native
    private var phase: CaptureRecording.Phase = .ready
    private let toggleTitles = ["系统声音", "麦克风", "显示点击"]

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .semibold))
        iconView.image?.isTemplate = true
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityElement(false)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        clockLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        clockLabel.setAccessibilityLabel("录制时长")
        messageLabel.font = .systemFont(ofSize: 11)
        messageLabel.maximumNumberOfLines = 2
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.isHidden = true
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = NSColor(srgbRed: 0xd3 / 255, green: 0x4c / 255, blue: 0x62 / 255, alpha: 1).cgColor
        let toggles = [systemAudioToggle, microphoneToggle, showMouseClicksToggle]
        for (index, toggle) in toggles.enumerated() {
            toggle.tag = index
            toggle.target = self
            toggle.action = #selector(toggleOption(_:))
            toggle.controlSize = .small
            toggle.setAccessibilityLabel(toggleTitles[index])
        }
        for view in [iconView, titleLabel, systemAudioToggle, microphoneToggle, showMouseClicksToggle,
                     dot, clockLabel, cancelButton, startButton, pauseButton, stopButton, messageLabel] as [NSView] {
            addSubview(view)
        }
        applyTheme()
        update(theme: .native, phase: .ready, systemAudio: true, microphone: false,
               showMouseClicks: false, clock: "00:00", message: "")
    }

    required init?(coder: NSCoder) { nil }

    func update(theme: WorkspaceTheme, phase: CaptureRecording.Phase, systemAudio: Bool, microphone: Bool,
                showMouseClicks: Bool, clock: String, message: String) {
        let themeChanged = self.theme != theme
        self.theme = theme
        self.phase = phase
        systemAudioToggle.state = systemAudio ? .on : .off
        microphoneToggle.state = microphone ? .on : .off
        showMouseClicksToggle.state = showMouseClicks ? .on : .off
        clockLabel.stringValue = clock
        messageLabel.stringValue = message
        messageLabel.isHidden = message.isEmpty
        let preparing = phase == .ready || phase == .starting
        let busy = phase == .starting || phase == .finishing
        let toggles = [systemAudioToggle, microphoneToggle, showMouseClicksToggle]
        if preparing {
            titleLabel.stringValue = phase == .starting ? "正在启动…" : "录屏选项"
            cancelButton.setTitle("取消")
            startButton.setTitle("开始录屏", symbol: "record.circle")
            cancelButton.isEnabled = !busy
            startButton.isEnabled = !busy
            for toggle in toggles {
                toggle.isHidden = false
                toggle.isEnabled = !busy
                toggle.alphaValue = busy ? 0.54 : 1
            }
            iconView.isHidden = false
            cancelButton.isHidden = false
            startButton.isHidden = false
            dot.isHidden = true
            clockLabel.isHidden = true
            pauseButton.isHidden = true
            stopButton.isHidden = true
        } else {
            titleLabel.stringValue = phase == .finishing ? "正在保存…" : phase == .paused ? "已暂停" : "录制中"
            let paused = phase == .paused
            pauseButton.setTitle(paused ? "继续" : "暂停", symbol: paused ? "play.fill" : "pause.fill")
            stopButton.setTitle("停止", symbol: "stop.fill")
            pauseButton.isEnabled = !busy
            stopButton.isEnabled = !busy
            for toggle in toggles { toggle.isHidden = true }
            iconView.isHidden = true
            cancelButton.isHidden = true
            startButton.isHidden = true
            dot.isHidden = false
            clockLabel.isHidden = false
            pauseButton.isHidden = false
            stopButton.isHidden = false
        }
        if themeChanged { applyTheme() }
        needsLayout = true
        needsDisplay = true
    }

    private func applyTheme() {
        titleLabel.textColor = theme.nsInk
        clockLabel.textColor = theme.nsInk
        messageLabel.textColor = theme.nsDanger
        iconView.contentTintColor = theme.nsAccent
        let toggles = [systemAudioToggle, microphoneToggle, showMouseClicksToggle]
        for (index, toggle) in toggles.enumerated() {
            toggle.attributedTitle = NSAttributedString(
                string: toggleTitles[index],
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: theme.nsMuted]
            )
            toggle.contentTintColor = theme.nsAccent
        }
        for button in [cancelButton, startButton, pauseButton, stopButton] {
            button.workspaceTheme = theme
        }
        needsDisplay = true
    }

    @objc private func toggleOption(_ sender: NSButton) {
        let value = sender.state == .on
        switch sender.tag {
        case 0: onSystemAudio?(value)
        case 1: onMicrophone?(value)
        default: onShowMouseClicks?(value)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: theme.panelRadius, yRadius: theme.panelRadius)
        let fill = theme.palette?.surface ?? NSColor.windowBackgroundColor.withAlphaComponent(0.95)
        fill.setFill()
        shape.fill()
        let border = theme.palette?.line ?? NSColor.white.withAlphaComponent(0.55)
        border.setStroke()
        shape.lineWidth = theme == .deco || theme == .comic ? 2 : 1
        shape.stroke()
    }

    override func layout() {
        super.layout()
        let rowHeight: CGFloat = 28
        let rowY: CGFloat = messageLabel.isHidden ? floor((bounds.height - rowHeight) / 2) : 8
        let right = bounds.width - 8
        let preparing = phase == .ready || phase == .starting
        if preparing {
            var x: CGFloat = 8
            iconView.frame = CGRect(x: x, y: rowY + (rowHeight - 16) / 2, width: 16, height: 16)
            x += 16 + 7
            let titleWidth = min(ceil(titleLabel.intrinsicContentSize.width) + 8, 130)
            titleLabel.frame = CGRect(x: x, y: rowY + (rowHeight - 18) / 2, width: titleWidth, height: 18)
            x += titleWidth + 7
            for toggle in [systemAudioToggle, microphoneToggle, showMouseClicksToggle] where !toggle.isHidden {
                let size = toggle.fittingSize
                let height = max(18, size.height)
                toggle.frame = CGRect(x: x, y: rowY + (rowHeight - height) / 2, width: ceil(size.width), height: height)
                x += ceil(size.width) + 7
            }
            let startWidth = startButton.intrinsicContentSize.width
            startButton.frame = CGRect(x: right - startWidth, y: rowY, width: startWidth, height: rowHeight)
            let cancelWidth = cancelButton.intrinsicContentSize.width
            cancelButton.frame = CGRect(x: startButton.frame.minX - 7 - cancelWidth, y: rowY,
                                        width: cancelWidth, height: rowHeight)
        } else {
            var x: CGFloat = 8
            dot.frame = CGRect(x: x, y: rowY + (rowHeight - 8) / 2, width: 8, height: 8)
            x += 8 + 7
            let titleWidth = min(ceil(titleLabel.intrinsicContentSize.width) + 8, 130)
            titleLabel.frame = CGRect(x: x, y: rowY + (rowHeight - 18) / 2, width: titleWidth, height: 18)
            x += titleWidth + 7
            let clockWidth = ceil(clockLabel.intrinsicContentSize.width)
            clockLabel.frame = CGRect(x: x, y: rowY + (rowHeight - 16) / 2, width: clockWidth, height: 16)
            let stopWidth = stopButton.intrinsicContentSize.width
            stopButton.frame = CGRect(x: right - stopWidth, y: rowY, width: stopWidth, height: rowHeight)
            let pauseWidth = pauseButton.intrinsicContentSize.width
            pauseButton.frame = CGRect(x: stopButton.frame.minX - 7 - pauseWidth, y: rowY,
                                       width: pauseWidth, height: rowHeight)
        }
        messageLabel.frame = CGRect(x: 8, y: rowY + rowHeight + 4,
                                    width: max(0, bounds.width - 16),
                                    height: max(0, bounds.height - (rowY + rowHeight + 4) - 6))
    }
}

private struct RecordingBar: View {
    static let size = CGSize(width: 600, height: 82)
    @Bindable var recording: CaptureRecording
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let theme = recording.workspaceTheme
        let busy = recording.phase == .starting || recording.phase == .finishing
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                switch recording.phase {
                case .ready, .starting:
                    Image(systemName: "record.circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.accent)
                        .accessibilityHidden(true)
                    Text(recording.phase == .starting ? "正在启动…" : "录屏选项")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    option("系统声音", $recording.systemAudio, theme: theme, disabled: busy)
                    option("麦克风", $recording.microphone, theme: theme, disabled: busy)
                    option("显示点击", $recording.showMouseClicks, theme: theme, disabled: busy)
                    Spacer(minLength: 0)
                    Button("取消") { recording.cancel() }
                        .buttonStyle(CaptureControlButtonStyle())
                        .disabled(busy)
                    Button("开始录屏") { recording.start() }
                        .buttonStyle(CaptureControlButtonStyle(prominent: true))
                        .disabled(busy)
                case .recording, .paused, .finishing:
                    Circle()
                        .fill(Color(nsColor: NSColor(srgbRed: 0xd3 / 255, green: 0x4c / 255, blue: 0x62 / 255, alpha: 1)))
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(recording.phase == .finishing ? "正在保存…" : recording.phase == .paused ? "已暂停" : "录制中")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = max(0, Int(recording.elapsed(at: context.date)))
                        Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
                            .font(.system(size: 12, design: .monospaced))
                            .monospacedDigit()
                            .accessibilityLabel("已录制 \(seconds / 60) 分 \(seconds % 60) 秒")
                    }
                    Spacer(minLength: 0)
                    Button(recording.phase == .paused ? "继续" : "暂停") { recording.togglePause() }
                        .buttonStyle(CaptureControlButtonStyle())
                        .disabled(busy)
                    Button("停止") { recording.finish() }
                        .buttonStyle(CaptureControlButtonStyle(prominent: true))
                        .disabled(busy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let message = recording.message, !message.isEmpty {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.dangerColor)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(message)
            }
        }
        .foregroundStyle(theme.ink)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)
        .background(theme == .native
                    ? AnyShapeStyle(reduceTransparency ? AnyShapeStyle(theme.canvas) : AnyShapeStyle(.regularMaterial))
                    : AnyShapeStyle(theme.surface),
                    in: RoundedRectangle(cornerRadius: theme.panelRadius))
        .overlay {
            RoundedRectangle(cornerRadius: theme.panelRadius)
                .strokeBorder(theme == .native ? Color.white.opacity(0.55) : theme.line,
                              lineWidth: theme == .deco || theme == .comic ? 2 : 1)
                .allowsHitTesting(false)
        }
        .workspaceTheme(theme)
    }

    private func option(_ title: String, _ value: Binding<Bool>, theme: WorkspaceTheme, disabled: Bool) -> some View {
        let radius: CGFloat = theme == .native ? 999 : 5
        return Toggle(title, isOn: value)
            .toggleStyle(.checkbox)
            .font(.system(size: 11))
            .foregroundStyle(theme.muted)
            .tint(theme.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(theme.palette.map { Color(nsColor: $0.control) } ?? Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius).strokeBorder(theme.line, lineWidth: 1)
            }
            .opacity(disabled ? 0.54 : 1)
            .disabled(disabled)
            .accessibilityLabel(title)
    }
}
