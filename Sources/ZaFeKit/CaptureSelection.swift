import AppKit
import ApplicationServices

struct CaptureGeometry {
    let size: CGSize
    let pixelWidth: Int
    let pixelHeight: Int

    var bounds: CGRect { CGRect(origin: .zero, size: size) }
    var pixel: CGSize { CGSize(width: size.width / CGFloat(pixelWidth), height: size.height / CGFloat(pixelHeight)) }

    func pixels(for rect: CGRect) -> CGRect {
        let rect = rect.standardized.intersection(bounds)
        guard !rect.isNull else { return .zero }
        return CGRect(x: rect.minX / pixel.width, y: rect.minY / pixel.height,
                      width: rect.width / pixel.width, height: rect.height / pixel.height).integral
            .intersection(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
    }

    func nudged(_ rect: CGRect, dx: CGFloat, dy: CGFloat, resize: Bool) -> CGRect {
        if resize {
            return CGRect(x: rect.minX, y: rect.minY,
                          width: min(size.width - rect.minX, max(pixel.width, rect.width + dx * pixel.width)),
                          height: min(size.height - rect.minY, max(pixel.height, rect.height + dy * pixel.height)))
        }
        return CGRect(x: min(max(0, rect.minX + dx * pixel.width), size.width - rect.width),
                      y: min(max(0, rect.minY + dy * pixel.height), size.height - rect.height),
                      width: rect.width, height: rect.height)
    }
}

enum CaptureCommand {
    case copy, save, pin, ocr, favorite, record, fullScreen
}

struct CaptureWindow: Sendable {
    let processID: pid_t
    let frame: CGRect
}

@MainActor
final class CapturePanel: NSPanel {
    var captureKey: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !(firstResponder is NSTextView), captureKey?(event) == true { return }
        super.sendEvent(event)
    }
}

enum AccessibilityHitTest {
    static func ancestors(at point: CGPoint, in window: CaptureWindow) -> [CGRect] {
        guard AXIsProcessTrusted() else { return [] }
        // Scope hit-testing to the window owner so the selection overlay cannot intercept it.
        let application = AXUIElementCreateApplication(window.processID)
        AXUIElementSetMessagingTimeout(application, 0.12)
        var candidate: AXUIElement?
        guard AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &candidate) == .success else { return [] }
        var results: [CGRect] = []
        for _ in 0..<8 {
            guard let element = candidate else { break }
            if let box = rectangle(element), box.contains(point) {
                let clipped = box.intersection(window.frame)
                if clipped.width >= 4, clipped.height >= 4, !results.contains(clipped) { results.append(clipped) }
                if clipped == window.frame { break }
            }
            guard let parent = attribute(kAXParentAttribute, in: element), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            candidate = (parent as! AXUIElement)
        }
        return results
    }

    private static func attribute(_ name: String, in element: AXUIElement) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func rectangle(_ element: AXUIElement) -> CGRect? {
        guard let position = attribute(kAXPositionAttribute, in: element), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(kAXSizeAttribute, in: element), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: origin, size: dimensions)
    }
}

@MainActor
final class CaptureSelection: NSView {
    let displayID: CGDirectDisplayID
    let snapshot: CGImage
    private lazy var preview = NSImage(cgImage: snapshot, size: geometry.size)
    private let globalFrame: CGRect
    private let windowRects: [CaptureWindow]
    private let geometry: CaptureGeometry
    private var hover: CGRect?
    private var elementRects: [CGRect] = []
    private var elementIndex = 0
    private var useElements = true
    private var hitTestTask: Task<Void, Never>?
    private var dragStart: CGPoint?
    private var dragRect: CGRect?
    private var selection: CGRect?
    private var tracking: NSTrackingArea?
    private var toolbar: NSStackView?
    private var barBackground: NSVisualEffectView?
    private var info: NSTextField?
    private(set) var canvas: CaptureCanvas?
    var onSelection: (() -> Void)?
    var onCancel: (() -> Void)?
    var onCommand: ((CaptureCommand) -> Void)?
    var onHover: (() -> Void)?
    var isSelected: Bool { selection != nil }
    var sourceRect: CGRect? { selection }
    var pixelSize: CGSize? { selection.map { geometry.pixels(for: $0).size } }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(displayID: CGDirectDisplayID, frame: CGRect, snapshot: CGImage, windowRects: [CaptureWindow]) {
        self.displayID = displayID
        self.snapshot = snapshot
        self.windowRects = windowRects
        globalFrame = CGDisplayBounds(displayID)
        geometry = CaptureGeometry(size: frame.size, pixelWidth: snapshot.width, pixelHeight: snapshot.height)
        super.init(frame: CGRect(origin: .zero, size: frame.size))
        setAccessibilityElement(true)
        setAccessibilityLabel("屏幕截图选区")
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func draw(_ dirtyRect: NSRect) {
        preview.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let active = selection ?? dragRect ?? hover
        let mask = NSBezierPath(rect: bounds)
        if let active { mask.appendRect(active) }
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.37).setFill()
        mask.fill()
        if let active {
            NSColor.controlAccentColor.setStroke()
            let outline = NSBezierPath(rect: active.insetBy(dx: -0.5, dy: -0.5))
            outline.lineWidth = 1.5
            outline.stroke()
        }
    }

    private func location(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(bounds.maxX, max(0, point.x)), y: min(bounds.maxY, max(0, point.y)))
    }

    override func mouseMoved(with event: NSEvent) {
        guard selection == nil, dragStart == nil else { return }
        onHover?()
        updateHover(at: location(event))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) {
        guard selection == nil else { return }
        hitTestTask?.cancel()
        hover = nil
        elementRects = []
        needsDisplay = true
    }

    func updateHover(at point: CGPoint) {
        hitTestTask?.cancel()
        let global = CGPoint(x: point.x + globalFrame.minX, y: point.y + globalFrame.minY)
        let window = windowRects.first { $0.frame.contains(global) }
        hover = window.map { localRect($0.frame) }
        elementRects = []
        elementIndex = 0
        needsDisplay = true
        guard useElements, let window else { return }
        hitTestTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled else { return }
            let detected = await Task.detached { AccessibilityHitTest.ancestors(at: global, in: window) }.value
            guard !Task.isCancelled, let self, selection == nil, dragStart == nil else { return }
            elementRects = detected.map(localRect).filter { !$0.isEmpty && !$0.isNull }
            if let window = hover, !elementRects.contains(window) { elementRects.append(window) }
            if let first = elementRects.first { hover = first }
            needsDisplay = true
        }
    }

    private func localRect(_ rect: CGRect) -> CGRect {
        rect.offsetBy(dx: -globalFrame.minX, dy: -globalFrame.minY).intersection(bounds)
    }

    override func scrollWheel(with event: NSEvent) {
        guard selection == nil, elementRects.count > 1, abs(event.scrollingDeltaY) > 0.5,
              event.momentumPhase.isEmpty else { return }
        elementIndex = min(elementRects.count - 1, max(0, elementIndex + (event.scrollingDeltaY > 0 ? 1 : -1)))
        hover = elementRects[elementIndex]
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard selection == nil else { return }
        onHover?()
        window?.makeFirstResponder(self)
        hitTestTask?.cancel()
        dragStart = location(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let end = location(event)
        guard hypot(end.x - start.x, end.y - start.y) >= 3 || dragRect != nil else { return }
        dragRect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        let rect = dragRect ?? hover
        dragRect = nil
        if let rect { select(rect) }
        else { updateHover(at: location(event)) }
    }

    func key(_ event: NSEvent) -> Bool {
        let command = event.modifierFlags.contains(.command)
        let shift = event.modifierFlags.contains(.shift)
        let point = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
        switch event.keyCode {
        case 53 where event.modifierFlags.intersection([.command, .option, .control]).isEmpty:
            onCancel?()
        case 48 where selection == nil:
            useElements.toggle()
            if let point { updateHover(at: point) }
        case 36, 76:
            if selection == nil, let hover { select(hover) }
            if selection != nil { onCommand?(.copy) }
        default:
            switch (command, event.charactersIgnoringModifiers?.lowercased()) {
            case (true, "a"):
                if let canvas, !canvas.words.isEmpty { canvas.selectAllText() }
                else { select(bounds) }
            case (true, "c") where selection != nil: onCommand?(.copy)
            case (true, "s") where selection != nil: onCommand?(.save)
            case (true, "t") where selection != nil: onCommand?(.pin)
            case (true, "z") where selection != nil: canvas?.editHistory(redo: shift)
            case (false, "c") where shift && selection != nil: onCommand?(.ocr)
            case (false, "g") where selection != nil: onCommand?(.record)
            default:
                guard let selection else { return false }
                let direction: (CGFloat, CGFloat)
                switch event.keyCode {
                case 123: direction = (-1, 0)
                case 124: direction = (1, 0)
                case 125: direction = (0, 1)
                case 126: direction = (0, -1)
                default: return false
                }
                select(geometry.nudged(selection, dx: direction.0, dy: direction.1, resize: shift))
            }
        }
        return true
    }

    func select(_ rect: CGRect) {
        let pixels = geometry.pixels(for: rect)
        guard pixels.width >= 1, pixels.height >= 1, let image = snapshot.cropping(to: pixels) else { return }
        let first = selection == nil
        let marks = canvas?.document.marks ?? []
        let oldTool = canvas?.tool
        let oldColor = canvas?.color ?? 0
        canvas?.removeFromSuperview()
        let view = CaptureCanvas(document: MarkupDocument(image: image, marks: marks))
        view.frame = rect
        view.tool = oldTool
        view.color = oldColor
        addSubview(view, positioned: .below, relativeTo: barBackground)
        canvas = view
        selection = rect
        if toolbar == nil { installToolbar() }
        info?.stringValue = "\(Int(pixels.width)) × \(Int(pixels.height))"
        layoutToolbar(for: rect)
        window?.makeFirstResponder(view)
        needsDisplay = true
        if first { onSelection?() }
    }

    private func installToolbar() {
        let stack = NSStackView()
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 7, bottom: 4, right: 7)
        stack.addArrangedSubview(captureButton("选择标注", symbol: "cursorarrow") { [weak self] in
            self?.canvas?.tool = nil
            self?.canvas?.words = []
        })
        for tool in MarkupTool.allCases {
            stack.addArrangedSubview(captureButton(tool.title, symbol: tool.icon) { [weak self] in
                self?.canvas?.tool = tool
                self?.canvas?.words = []
            })
        }
        let colors = NSPopUpButton(frame: .zero, pullsDown: false)
        colors.addItems(withTitles: ["红", "黄", "绿", "蓝", "白", "黑"])
        colors.setAccessibilityLabel("标注颜色")
        colors.target = self
        colors.action = #selector(changeColor(_:))
        stack.addArrangedSubview(colors)
        stack.addArrangedSubview(captureButton("撤销", symbol: "arrow.uturn.backward") { [weak self] in self?.canvas?.editHistory(redo: false) })
        stack.addArrangedSubview(captureButton("重做", symbol: "arrow.uturn.forward") { [weak self] in self?.canvas?.editHistory(redo: true) })
        for (title, icon, action) in [
            ("复制", "document.on.document", CaptureCommand.copy), ("保存", "square.and.arrow.down", .save),
            ("贴图", "pin", .pin), ("识别文字", "text.viewfinder", .ocr), ("收藏", "star", .favorite),
            ("录屏", "record.circle", .record), ("全屏", "arrow.up.left.and.arrow.down.right", .fullScreen)
        ] {
            stack.addArrangedSubview(captureButton(title, symbol: icon) { [weak self] in self?.onCommand?(action) })
        }
        stack.addArrangedSubview(captureButton("退出截图", symbol: "xmark") { [weak self] in self?.onCancel?() })
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        stack.addArrangedSubview(label)
        info = label
        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.blendingMode = .withinWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 8
        background.addSubview(stack)
        addSubview(background)
        toolbar = stack
        barBackground = background
    }

    @objc private func changeColor(_ sender: NSPopUpButton) { canvas?.color = max(0, sender.indexOfSelectedItem) }

    private func layoutToolbar(for rect: CGRect) {
        guard let toolbar, let barBackground else { return }
        let size = toolbar.fittingSize
        let x = max(6, min(rect.maxX - size.width, bounds.maxX - size.width - 6))
        let y = rect.maxY + size.height + 8 < bounds.maxY ? rect.maxY + 5 : max(6, rect.minY - size.height - 5)
        barBackground.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        toolbar.frame = barBackground.bounds
    }

    func cancelPendingWork() {
        hitTestTask?.cancel()
        onCommand = nil
        onSelection = nil
        onCancel = nil
        onHover = nil
    }
}
