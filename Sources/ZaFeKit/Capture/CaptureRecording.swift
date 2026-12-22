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

    private let windowTarget: RecordingWindow?
    private(set) var recordsWindow: Bool
    enum WindowVisibility {
        case visible, hiddenWhileRecording, hiddenWhilePaused

        mutating func update(visible: Bool, paused: Bool) -> Bool {
            guard visible != (self == .visible) else { return paused }
            if visible {
                let stayPaused = self == .hiddenWhilePaused
                self = .visible
                return stayPaused
            }
            self = paused ? .hiddenWhilePaused : .hiddenWhileRecording
            return true
        }

        var hint: String? {
            switch self {
            case .visible: nil
            case .hiddenWhileRecording: "窗口不可见，恢复后将继续录制"
            case .hiddenWhilePaused: "请先恢复窗口"
            }
        }
    }

    private var visibility = WindowVisibility.visible
    @ObservationIgnored private var windowMonitor: Task<Void, Never>?
    @ObservationIgnored private var pointerMonitor: Task<Void, Never>?
    private let displayID: CGDirectDisplayID
    private let sourceRect: CGRect
    private let pixelSize: CGSize
    private let destination: URL
    private(set) var phase: Phase = .ready {
        didSet {
            updateRecorderAppearance()
            if oldValue != phase { updateRecordingClock() }
        }
    }
    var hasUnsavedWork: Bool { phase == .recording || phase == .paused || phase == .finishing }
    var systemAudio = true { didSet { updateRecorderAppearance() } }
    var microphone = false { didSet { updateRecorderAppearance() } }
    var showsCursor = true { didSet { updateRecorderAppearance() } }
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

    init(displayID: CGDirectDisplayID, rect: CGRect, pixelSize: CGSize, directory: URL, windowTarget: RecordingWindow? = nil) {
        self.windowTarget = windowTarget
        recordsWindow = windowTarget != nil
        self.displayID = displayID
        sourceRect = rect
        self.pixelSize = pixelSize
        destination = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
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
        if !recordsWindow { outline.orderFrontRegardless() }

        let bar = NativeRecordingBar(frame: .zero)
        bar.onWindowMode = { [weak self] enabled in
            guard let self, phase == .ready, windowTarget != nil else { return }
            recordsWindow = enabled
            if enabled { self.outline?.orderOut(nil) } else { self.outline?.orderFrontRegardless() }
            message = nil
        }
        bar.setWindowTarget(windowTarget)
        let size = bar.intrinsicContentSize
        let windowFrame = CGRect(x: frame.minX, y: frame.minY - size.height - 5, width: size.width, height: size.height)
        let panel = CapturePanel(contentRect: PinShelf.visibleFrame(windowFrame, minimumHeight: 0), styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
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
            if !value && AVCaptureDevice.authorizationStatus(for: .audio) == .denied { message = nil }
        }
        bar.onShowsCursor = { [weak self] value in
            guard let self, phase == .ready else { return }
            showsCursor = value
        }
        bar.onShowMouseClicks = { [weak self] value in
            guard let self, phase == .ready else { return }
            showMouseClicks = value
        }
        bar.autoresizingMask = [.width, .height]
        panel.contentView = bar
        nativeBar = bar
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
        guard let nativeBar, let panel else { return }
        nativeBar.update(theme: workspaceTheme, phase: phase, systemAudio: systemAudio,
                         microphone: microphone, showsCursor: showsCursor, showMouseClicks: showMouseClicks,
                         clock: clock, message: visibility.hint ?? message ?? "",
                         recordsWindow: recordsWindow, windowUnavailable: visibility != .visible)
        let size = nativeBar.intrinsicContentSize
        guard size != panel.frame.size else { return }
        let frame = CGRect(x: panel.frame.minX, y: panel.frame.maxY - size.height, width: size.width, height: size.height)
        panel.setFrame(PinShelf.visibleFrame(frame, minimumHeight: 0), display: true)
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

    var excludedWindowNumbers: [Int] {
        [panel, outline].compactMap { $0?.windowNumber }
    }

    @ObservationIgnored private var screenshotHint: Task<Void, Never>?

    func explainScreenshotUnavailable() {
        guard message == nil || screenshotHint != nil else { return }
        screenshotHint?.cancel()
        let hint = phase == .ready ? "请先关闭录屏准备窗口再截图" : "录屏结束后可截图"
        message = hint
        screenshotHint = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if self?.message == hint { self?.message = nil }
            self?.screenshotHint = nil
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
                    guard allowed else { throw CaptureFailure.recording("麦克风未获授权。请取消勾选麦克风继续，或在系统设置中允许访问。") }
                }
                try Task.checkCancellation()
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                try Task.checkCancellation()
                let configuration = SCStreamConfiguration()
                let filter: SCContentFilter
                let size: CGSize
                if recordsWindow {
                    guard let windowTarget, let window = content.windows.first(where: {
                        $0.windowID == windowTarget.id && $0.owningApplication?.processID == windowTarget.processID
                    }), window.isOnScreen, !window.frame.isEmpty else {
                        throw CaptureFailure.recording("目标窗口不可用，请恢复窗口或重新选择。")
                    }
                    filter = SCContentFilter(desktopIndependentWindow: window)
                    configuration.ignoreShadowsSingleWindow = true
                    configuration.scalesToFit = true
                    configuration.preservesAspectRatio = true
                    let scale = CGFloat(filter.pointPixelScale)
                    size = CGSize(width: window.frame.width * scale, height: window.frame.height * scale)
                } else {
                    guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                        throw CaptureFailure.displayUnavailable
                    }
                    let excluded = excludedWindowNumbers
                    filter = SCContentFilter(display: display, excludingWindows: content.windows.filter {
                        excluded.contains(Int($0.windowID))
                    })
                    configuration.sourceRect = sourceRect
                    size = pixelSize
                }
                configuration.width = max(2, Int(size.width) / 2 * 2)
                configuration.height = max(2, Int(size.height) / 2 * 2)
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                configuration.queueDepth = 5
                configuration.pixelFormat = kCVPixelFormatType_32BGRA
                applyPointerOptions(to: configuration, hitWindow: nil)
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
                if recordsWindow, let windowTarget {
                    monitor(windowTarget)
                    if showsCursor || showMouseClicks { monitorPointer(stream, configuration: configuration) }
                }
            } catch {
                try? FileManager.default.removeItem(at: destination)
                if !Task.isCancelled {
                    message = error.localizedDescription
                    phase = .ready
                }
            }
        }
    }

    @discardableResult
    func applyPointerOptions(to configuration: SCStreamConfiguration, hitWindow: Int?) -> Bool {
        let allowed = !recordsWindow || (hitWindow != nil && hitWindow == windowTarget.map { Int($0.id) })
        let cursor = allowed && showsCursor
        let clicks = allowed && showMouseClicks
        guard configuration.showsCursor != cursor || configuration.showMouseClicks != clicks else { return false }
        configuration.showsCursor = cursor
        configuration.showMouseClicks = clicks
        return true
    }

    private func monitorPointer(_ stream: SCStream, configuration: SCStreamConfiguration) {
        pointerMonitor = Task { [weak self] in
            while !Task.isCancelled, let self {
                // A stationary pointer can be covered when another window moves in front.
                let hit = phase == .recording
                    ? NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) : nil
                if applyPointerOptions(to: configuration, hitWindow: hit) {
                    do { try await stream.updateConfiguration(configuration) }
                    catch {
                        if !Task.isCancelled { interrupted(error) }
                        return
                    }
                    continue
                }
                do { try await Task.sleep(for: .milliseconds(33)) }
                catch { return }
            }
        }
    }

    private func monitor(_ target: RecordingWindow) {
        windowMonitor = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                do { try await Task.sleep(for: .milliseconds(400)) }
                catch { return }
                guard let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, target.id) as? [[String: Any]] else { continue }
                guard let window = info.first, window[kCGWindowOwnerPID as String] as? pid_t == target.processID else {
                    self?.finish()
                    return
                }
                self?.updateWindowVisibility(window[kCGWindowIsOnscreen as String] as? Bool == true)
            }
        }
    }

    private func updateWindowVisibility(_ visible: Bool) {
        guard visible != (visibility == .visible) else { return }
        let paused = visibility.update(visible: visible, paused: phase == .paused)
        if paused != (phase == .paused) { setPaused(paused) }
        else { updateRecorderAppearance() }
    }

    func togglePause() {
        guard visibility == .visible, phase == .recording || phase == .paused else { return }
        setPaused(phase == .recording)
    }

    private func setPaused(_ paused: Bool) {
        if paused {
            elapsedBeforeResume = elapsed(at: .now)
            resumedAt = nil
            writer?.setPaused(true)
            phase = .paused
        } else {
            resumedAt = .now
            writer?.setPaused(false)
            phase = .recording
        }
    }

    func finish() {
        guard phase == .recording || phase == .paused, let writer else { return }
        elapsedBeforeResume = elapsed(at: .now)
        resumedAt = nil
        panel?.makeFirstResponder(nil)
        pointerMonitor?.cancel()
        pointerMonitor = nil
        windowMonitor?.cancel()
        windowMonitor = nil
        visibility = .visible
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
    var onWindowMode: ((Bool) -> Void)?
    var onSystemAudio: ((Bool) -> Void)?
    var onMicrophone: ((Bool) -> Void)?
    var onShowsCursor: ((Bool) -> Void)?
    var onShowMouseClicks: ((Bool) -> Void)?

    private let mode = NSSegmentedControl(labels: ["仅此窗口", "固定区域"], trackingMode: .selectOne, target: nil, action: nil)
    private let sourceIcon = NSImageView()
    private let sourceName = NSTextField(labelWithString: "")
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let systemAudioToggle = NSButton(checkboxWithTitle: "系统声音", target: nil, action: nil)
    private let microphoneToggle = NSButton(checkboxWithTitle: "麦克风", target: nil, action: nil)
    private let cursorToggle = NSButton(checkboxWithTitle: "显示指针", target: nil, action: nil)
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
    private let toggleTitles = ["系统声音", "麦克风", "显示指针", "显示点击"]
    private var toggles: [NSButton] { [systemAudioToggle, microphoneToggle, cursorToggle, showMouseClicksToggle] }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        mode.target = self
        mode.action = #selector(changeRecordingMode)
        mode.setAccessibilityLabel("录制范围")
        mode.controlSize = .small
        sourceName.font = .systemFont(ofSize: 12)
        sourceName.lineBreakMode = .byTruncatingMiddle
        sourceName.maximumNumberOfLines = 1
        sourceIcon.imageScaling = .scaleProportionallyUpOrDown
        sourceIcon.setAccessibilityElement(false)
        iconView.image = FoldIcon.image("record.circle", size: 16)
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
        for (index, toggle) in toggles.enumerated() {
            addSubview(toggle)
            toggle.tag = index
            toggle.target = self
            toggle.action = #selector(toggleOption(_:))
            toggle.controlSize = .small
            toggle.setAccessibilityLabel(toggleTitles[index])
        }
        for view in [mode, sourceIcon, sourceName, iconView, titleLabel,
                     dot, clockLabel, cancelButton, startButton, pauseButton, stopButton, messageLabel] as [NSView] {
            addSubview(view)
        }
        applyTheme()
        update(theme: .native, phase: .ready, systemAudio: true, microphone: false,
               showMouseClicks: false, clock: "00:00", message: "")
    }

    required init?(coder: NSCoder) { nil }

    func setWindowTarget(_ target: RecordingWindow?) {
        guard let target else { return }
        sourceIcon.image = NSRunningApplication(processIdentifier: target.processID)?.icon
        sourceName.stringValue = target.name
        sourceName.toolTip = target.name
    }

    @objc private func changeRecordingMode() {
        onWindowMode?(mode.selectedSegment == 0)
    }

    func update(theme: WorkspaceTheme, phase: CaptureRecording.Phase, systemAudio: Bool, microphone: Bool,
                showsCursor: Bool = true, showMouseClicks: Bool, clock: String, message: String,
                recordsWindow: Bool = false, windowUnavailable: Bool = false) {
        let themeChanged = self.theme != theme
        self.theme = theme
        systemAudioToggle.state = systemAudio ? .on : .off
        microphoneToggle.state = microphone ? .on : .off
        cursorToggle.state = showsCursor ? .on : .off
        showMouseClicksToggle.state = showMouseClicks ? .on : .off
        clockLabel.stringValue = clock
        messageLabel.stringValue = message
        messageLabel.toolTip = message.isEmpty ? nil : message
        messageLabel.isHidden = message.isEmpty
        let preparing = phase == .ready || phase == .starting
        let busy = phase == .starting || phase == .finishing
        mode.isHidden = !preparing || sourceName.stringValue.isEmpty
        mode.selectedSegment = recordsWindow ? 0 : 1
        mode.isEnabled = !busy
        sourceName.isHidden = !recordsWindow
        sourceIcon.isHidden = !recordsWindow || sourceIcon.image == nil
        titleLabel.isHidden = phase == .ready
        if preparing {
            titleLabel.stringValue = "正在启动…"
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
            pauseButton.isEnabled = !busy && !windowUnavailable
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
        sourceName.textColor = theme.nsInk
        titleLabel.textColor = theme.nsInk
        clockLabel.textColor = theme.nsInk
        messageLabel.textColor = theme.nsDanger
        iconView.contentTintColor = theme.nsAccent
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
        case 2: onShowsCursor?(value)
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
        shape.lineWidth = 1
        shape.stroke()
    }

    private var leadingViews: [NSView] {
        iconView.isHidden ? [dot, titleLabel, clockLabel]
            : [iconView, titleLabel].filter { !$0.isHidden } + toggles
    }

    private var actions: [CaptureBarButton] {
        iconView.isHidden ? [pauseButton, stopButton] : [cancelButton, startButton]
    }

    private func size(of view: NSView) -> CGSize {
        if view === dot { return CGSize(width: 8, height: 8) }
        if view === iconView { return CGSize(width: 16, height: 16) }
        let size = view.fittingSize
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    private var sourceRowHeight: CGFloat { mode.isHidden && sourceName.isHidden ? 0 : 32 }

    override var intrinsicContentSize: NSSize {
        let leading = leadingViews.reduce(CGFloat(0)) { $0 + size(of: $1).width + 8 }
        let actionWidth = actions.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width }
        let width = 12 + leading + 12 + actionWidth + 8 + 10
        var height: CGFloat = 48 + sourceRowHeight
        if !messageLabel.isHidden {
            let rect = CGRect(x: 0, y: 0, width: width - 24, height: 36)
            height += 5 + ceil(messageLabel.cell?.cellSize(forBounds: rect).height ?? 16)
        }
        return CGSize(width: width, height: height)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 12
        for view in leadingViews {
            let size = size(of: view)
            view.frame = CGRect(x: x, y: floor(24 - size.height / 2), width: size.width, height: size.height)
            x += size.width + 8
        }
        var right = bounds.width - 10
        for button in actions.reversed() {
            let size = button.intrinsicContentSize
            button.frame = CGRect(x: right - size.width, y: 10, width: size.width, height: size.height)
            right = button.frame.minX - 8
        }
        var sourceX: CGFloat = 12
        if !mode.isHidden {
            let size = mode.fittingSize
            mode.frame = CGRect(x: sourceX, y: floor(58 - size.height / 2), width: size.width, height: size.height)
            sourceX = mode.frame.maxX + 12
        }
        if !sourceIcon.isHidden {
            sourceIcon.frame = CGRect(x: sourceX, y: 50, width: 16, height: 16)
            sourceX += 22
        }
        sourceName.frame = CGRect(x: sourceX, y: 50, width: max(0, bounds.width - sourceX - 12), height: 18)
        messageLabel.frame = CGRect(x: 12, y: 43 + sourceRowHeight, width: max(0, bounds.width - 24),
                                    height: max(0, bounds.height - 53 - sourceRowHeight))
    }
}
