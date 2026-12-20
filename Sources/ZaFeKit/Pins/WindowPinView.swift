import AppKit
import CoreImage
import ScreenCaptureKit

struct WindowPinSettings {
    static let rates = [1, 5, 15, 30]
    var fps = 5
    var visible = true
    var effectiveFPS: Int { visible ? fps : 1 }

    func configuration(size: CGSize) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let scale = min(2, 1920 / max(size.width, size.height))
        config.width = max(2, Int(size.width * scale))
        config.height = max(2, Int(size.height * scale))
        config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(effectiveFPS))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.ignoreShadowsSingleWindow = true
        config.preservesAspectRatio = true
        config.showsCursor = false
        return config
    }
}

@MainActor
final class WindowPinView: NSView, @preconcurrency SCStreamOutput, SCStreamDelegate {
    private(set) var size: CGSize
    private(set) var appName = ""
    private(set) var sourceTitle = ""
    private(set) var iconPNG = ""
    var changeSource: (() -> Void)?
    var sourceChanged: (() -> Void)?
    var freeze: ((CGImage) -> Void)?
    private var filter: SCContentFilter
    private var settings = WindowPinSettings()
    private var stream: SCStream?
    private var lastFrame: CVPixelBuffer?
    private let picture = CALayer()
    private lazy var recovery = NSStackView(views: [
        NSButton(title: "重试", target: self, action: #selector(retryStream)),
        NSButton(title: "更换窗口", target: self, action: #selector(switchSource))
    ])

    @objc private func retryStream() { start() }
    private let badge = NSTextField(labelWithString: "正在连接…")

    convenience init(source: WindowPinSource) {
        self.init(size: source.window.frame.size, filter: SCContentFilter(desktopIndependentWindow: source.window))
        identify(source)
    }

    private func identify(_ source: WindowPinSource) {
        appName = source.app
        sourceTitle = source.title
        iconPNG = source.iconPNG
        setAccessibilityLabel("窗口画中画 · " + appName)
        sourceChanged?()
    }

    func replaceSource(_ source: WindowPinSource) {
        stop()
        lastFrame = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = nil
        CATransaction.commit()
        size = source.window.frame.size
        filter = SCContentFilter(desktopIndependentWindow: source.window)
        identify(source)
        start()
    }

    init(size: CGSize, filter: SCContentFilter) {
        self.size = size
        self.filter = filter
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(picture)
        badge.isSelectable = false
        badge.textColor = .white
        badge.backgroundColor = .black.withAlphaComponent(0.8)
        badge.drawsBackground = true
        badge.alignment = .center
        badge.lineBreakMode = .byTruncatingTail
        addSubview(badge)
        recovery.isHidden = true
        addSubview(recovery)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        CATransaction.commit()
        let size = recovery.fittingSize
        recovery.frame = CGRect(x: max(0, (bounds.width - size.width) / 2), y: 26,
                                width: min(bounds.width, size.width), height: size.height)
        badge.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 22)
    }

    private func status(_ message: String) {
        recovery.isHidden = true
        setAccessibilityElement(true)
        badge.stringValue = message
        badge.isHidden = message.isEmpty
        setAccessibilityValue(message.isEmpty ? "实时" : message)
    }

    func start() {
        guard stream == nil else { return }
        settings.visible = window?.occlusionState.contains(.visible) ?? true
        toolTip = nil
        status("正在连接…")
        let capture = SCStream(filter: filter, configuration: settings.configuration(size: size), delegate: self)
        stream = capture
        do {
            // SCStreamOutput is main-actor isolated because delivery is explicitly on .main.
            try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
            capture.startCapture(completionHandler: completion(for: capture))
        } catch { failed(error) }
    }

    func stop() {
        let capture = stream
        stream = nil
        capture?.stopCapture(completionHandler: nil)
    }

    private func failed(_ error: Error) {
        stop()
        status("画面已停止 · 来源已关闭或无法捕获")
        recovery.isHidden = false
        setAccessibilityElement(false)
        toolTip = error.localizedDescription
        needsLayout = true
    }

    private nonisolated func completion(for stream: SCStream) -> @Sendable (Error?) -> Void {
        let id = ObjectIdentifier(stream)
        return { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                guard let self, self.stream.map(ObjectIdentifier.init) == id else { return }
                self.failed(error)
            }
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        completion(for: stream)(error)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard self.stream === stream, type == .screen,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, let state = SCFrameStatus(rawValue: raw) else { return }
        receive(state, buffer: sample.imageBuffer)
    }

    func receive(_ state: SCFrameStatus, buffer: CVPixelBuffer?) {
        switch state {
        case .complete, .started:
            guard let buffer, let surface = CVPixelBufferGetIOSurface(buffer) else {
                status("来源画面不可用")
                return
            }
            lastFrame = buffer
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.contents = surface.takeUnretainedValue()
            CATransaction.commit()
            if !badge.isHidden { status("") }
        case .idle: break
        case .suspended: status("来源已暂停")
        case .blank: status("来源画面不可用")
        case .stopped:
            stop()
            status("画面已停止")
        @unknown default: break
        }
    }

    func setVisible(_ visible: Bool) {
        guard visible != settings.visible else { return }
        settings.visible = visible
        updateRate()
    }

    private func updateRate() {
        guard let stream else { return }
        stream.updateConfiguration(settings.configuration(size: size), completionHandler: completion(for: stream))
    }

    func addControls(to menu: NSMenu) {
        menu.addItem(withTitle: "切换来源窗口…", action: #selector(switchSource), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let pause = menu.addItem(withTitle: stream == nil ? "继续画中画" : "暂停画中画",
                                 action: #selector(togglePlayback), keyEquivalent: "")
        pause.target = self
        let rates = NSMenu()
        for value in WindowPinSettings.rates {
            let item = rates.addItem(withTitle: "\(value) FPS", action: #selector(changeRate(_:)), keyEquivalent: "")
            item.target = self
            item.tag = value
            item.state = value == settings.fps ? .on : .off
        }
        menu.addItem(withTitle: "刷新帧率", action: nil, keyEquivalent: "").submenu = rates
        let still = menu.addItem(withTitle: "冻结为静态贴图", action: lastFrame == nil ? nil : #selector(freezeFrame), keyEquivalent: "")
        still.target = self
    }

    @objc private func switchSource() { changeSource?() }

    @objc private func changeRate(_ item: NSMenuItem) {
        settings.fps = item.tag
        updateRate()
    }

    @objc private func togglePlayback() {
        if stream == nil { start() }
        else {
            stop()
            status("已暂停")
        }
    }

    func dockThumbnail() -> NSImage? {
        guard let lastFrame else { return nil }
        let frame = CIImage(cvPixelBuffer: lastFrame)
        let scale = min(1, 256 / max(frame.extent.width, frame.extent.height))
        let image = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let still = CIContext().createCGImage(image, from: image.extent.integral) else { return nil }
        return NSImage(cgImage: still, size: .zero)
    }

    @objc func freezeFrame() {
        guard let lastFrame else { return }
        let image = CIImage(cvPixelBuffer: lastFrame)
        if let still = CIContext().createCGImage(image, from: image.extent) {
            freeze?(still)
        } else { status("无法冻结当前画面") }
    }
}
