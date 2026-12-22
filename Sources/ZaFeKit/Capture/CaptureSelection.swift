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
        adjusted(rect, dx: dx * pixel.width, dy: dy * pixel.height, edges: resize ? CGPoint(x: 1, y: 1) : .zero)
    }

    func adjusted(_ rect: CGRect, dx: CGFloat, dy: CGFloat, edges: CGPoint) -> CGRect {
        if edges == .zero {
            return CGRect(x: min(max(0, rect.minX + dx), size.width - rect.width),
                          y: min(max(0, rect.minY + dy), size.height - rect.height),
                          width: rect.width, height: rect.height)
        }
        let left = edges.x < 0 ? max(0, min(rect.minX + dx, rect.maxX - pixel.width)) : rect.minX
        let top = edges.y < 0 ? max(0, min(rect.minY + dy, rect.maxY - pixel.height)) : rect.minY
        let right = edges.x > 0 ? min(size.width, max(rect.maxX + dx, rect.minX + pixel.width)) : rect.maxX
        let bottom = edges.y > 0 ? min(size.height, max(rect.maxY + dy, rect.minY + pixel.height)) : rect.maxY
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

enum CaptureCommand {
    case copy, save, pin, ocr, favorite, record, fullScreen
}

struct RecordingWindow: Sendable {
    let id: CGWindowID
    let processID: pid_t
    let name: String
}

struct CaptureWindow: Sendable {
    let processID: pid_t
    let frame: CGRect
    var isMenuBar = false
    var recordingWindow: RecordingWindow?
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
        // Our own topmost AX element is now the full-screen selection panel.
        guard window.processID != ProcessInfo.processInfo.processIdentifier, AXIsProcessTrusted() else { return [] }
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
    private var snapshot: CGImage?
    private var preview: NSImage?
    private let globalFrame: CGRect
    private let windowRects: [CaptureWindow]
    private var geometry: CaptureGeometry?
    private var hover: CGRect?
    private var hoveredWindow: CaptureWindow?
    private(set) var recordingWindow: RecordingWindow?

    private var hoveredRecordingWindow: RecordingWindow? {
        guard let hoveredWindow, !hoveredWindow.isMenuBar,
              hover == hoveredWindow.frame.offsetBy(dx: -globalFrame.minX, dy: -globalFrame.minY) else { return nil }
        return hoveredWindow.recordingWindow
    }
    private var elementRects: [CGRect] = []
    private var elementIndex = 0
    private let smartSelectionEnabled: Bool
    private var windowOnly = false
    private var useElements: Bool { smartSelectionEnabled && !windowOnly }
    private var hitTestTask: Task<Void, Never>?
    private var dragStart: CGPoint?
    private var dragRect: CGRect?
    private var selectionDrag: (rect: CGRect, edges: CGPoint)?
    private var selection: CGRect? {
        didSet { updateCanvasOutline() }
    }
    private var pendingSelection: CGRect?
    private var copyAfterSnapshot = false
    private var tracking: NSTrackingArea?
    var liquidGlassEnabled = true {
        didSet { toolbar?.liquidGlassEnabled = liquidGlassEnabled }
    }
    private var toolbar: CaptureToolbar?
    var workspaceTheme: WorkspaceTheme = .native {
        didSet {
            toolbar?.workspaceTheme = workspaceTheme
            updateCanvasOutline()
            needsDisplay = true
        }
    }

    private var outlineColor: NSColor { workspaceTheme.palette?.accent ?? .controlAccentColor }

    private func updateCanvasOutline() {
        canvas?.fullScreenOutline = selection == bounds ? outlineColor : nil
    }
    private let captureDate = Date()
    var isCurrentDisplay = false { didSet { needsDisplay = true } }
    var entryHintEnabled = true
    var showsEntryHint: Bool {
        entryHintEnabled && isCurrentDisplay && selection == nil && pendingSelection == nil && dragRect == nil
    }
    private(set) var canvas: CaptureCanvas?
    var onSelection: (() -> Void)?
    var onCancel: (() -> Void)?
    var onCommand: ((CaptureCommand) -> Void)?
    var onHover: (() -> Void)?
    var isSelected: Bool { selection != nil }
    var sourceRect: CGRect? { selection }
    var pixelSize: CGSize? { selection.flatMap { geometry?.pixels(for: $0).size } }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private static let entryHint = NSAttributedString(string: "拖动框选  ·  点击选择高亮区域  ·  Esc 退出", attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
        .foregroundColor: NSColor.white,
    ])

    private static let selectionCursor: NSCursor = {
        let size = CGSize(width: 25, height: 25)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let image = NSImage(size: size, flipped: false) { _ in
            let cross = NSBezierPath()
            cross.move(to: CGPoint(x: 3, y: center.y))
            cross.line(to: CGPoint(x: 22, y: center.y))
            cross.move(to: CGPoint(x: center.x, y: 3))
            cross.line(to: CGPoint(x: center.x, y: 22))
            cross.lineCapStyle = .round
            NSColor.black.setStroke()
            cross.lineWidth = 4
            cross.stroke()
            NSColor.white.setStroke()
            cross.lineWidth = 2
            cross.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: center)
    }()

    init(displayID: CGDirectDisplayID, frame: CGRect, snapshot: CGImage? = nil, windowRects: [CaptureWindow],
         smartSelectionEnabled: Bool = true) {
        self.displayID = displayID
        self.windowRects = windowRects
        self.smartSelectionEnabled = smartSelectionEnabled
        globalFrame = CGDisplayBounds(displayID)
        super.init(frame: CGRect(origin: .zero, size: frame.size))
        setAccessibilityElement(true)
        setAccessibilityLabel("屏幕截图选区")
        setAccessibilityHelp(Self.entryHint.string)
        if let snapshot { installSnapshot(snapshot) }
    }

    required init?(coder: NSCoder) { nil }

    func installSnapshot(_ image: CGImage) {
        snapshot = image
        preview = NSImage(cgImage: image, size: bounds.size)
        geometry = CaptureGeometry(size: bounds.size, pixelWidth: image.width, pixelHeight: image.height)
        if let pendingSelection {
            self.pendingSelection = nil
            select(pendingSelection, windowTarget: recordingWindow)
            if copyAfterSnapshot, isSelected { onCommand?(.copy) }
            copyAfterSnapshot = false
        }
        needsDisplay = true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if selection == nil { addCursorRect(bounds, cursor: Self.selectionCursor) }
    }

    func updateSelectionCursor() {
        guard selection == nil, isCurrentDisplay, let window, window.isVisible,
              bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return }
        Self.selectionCursor.set()
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = selection ?? pendingSelection ?? dragRect ?? hover
        preview?.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let isPreviewing = selection == nil && pendingSelection == nil && dragRect == nil
        if isPreviewing, let active {
            NSColor.black.withAlphaComponent(0.14).setFill()
            active.fill()
        }
        let mask = NSBezierPath(rect: bounds)
        if let active { mask.appendRect(active) }
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.37).setFill()
        mask.fill()
        if let active, selection != bounds {
            outlineColor.setStroke()
            let lineWidth: CGFloat = 3
            let frame = active.insetBy(dx: -0.5, dy: -0.5)
            let outline = NSBezierPath(rect: frame.intersection(bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)))
            outline.lineWidth = lineWidth
            outline.stroke()
        }
        if showsEntryHint { drawEntryHint() }
    }

    private func drawEntryHint() {
        let size = Self.entryHint.size()
        let topInset = window?.screen.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 0
        let width = min(ceil(size.width) + 28, bounds.width - 32)
        guard width > 28 else { return }
        let label = CGRect(x: (bounds.width - width) / 2, y: topInset + 16,
                           width: width, height: ceil(size.height) + 16)
        NSColor.black.withAlphaComponent(0.86).setFill()
        NSBezierPath(roundedRect: label, xRadius: 10, yRadius: 10).fill()
        Self.entryHint.draw(in: label.insetBy(dx: 14, dy: 8))
    }

    private func location(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(bounds.maxX, max(0, point.x)), y: min(bounds.maxY, max(0, point.y)))
    }

    override func mouseMoved(with event: NSEvent) {
        guard pendingSelection == nil, dragStart == nil else { return }
        if selection != nil {
            updateAdjustmentCursor(at: location(event))
            return
        }
        onHover?()
        updateSelectionCursor()
        updateHover(at: location(event))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) {
        guard selection == nil else { return }
        hitTestTask?.cancel()
        hover = nil
        hoveredWindow = nil
        elementRects = []
        needsDisplay = true
    }

    func updateHover(at point: CGPoint) {
        hitTestTask?.cancel()
        let global = CGPoint(x: point.x + globalFrame.minX, y: point.y + globalFrame.minY)
        let window = windowRects.first { $0.frame.contains(global) }
        hoveredWindow = window
        hover = window.map { localRect($0.frame) } ?? bounds
        elementRects = []
        elementIndex = 0
        needsDisplay = true
        guard useElements, let window, !window.isMenuBar else { return }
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
        guard pendingSelection == nil else { return }
        let point = location(event)
        if let selection {
            guard let edges = adjustmentEdges(at: point) else { return }
            toolbar?.closeOptions()
            selectionDrag = (selection, edges)
            dragStart = point
            if edges == .zero, window != nil { NSCursor.closedHand.set() }
            return
        }
        onHover?()
        window?.makeFirstResponder(self)
        if hover == nil { updateHover(at: point) }
        hitTestTask?.cancel()
        dragStart = point
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let end = location(event)
        let dx = end.x - start.x, dy = end.y - start.y
        if let selectionDrag, let geometry {
            guard end != start || selection != selectionDrag.rect else { return }
            select(geometry.adjusted(selectionDrag.rect, dx: dx, dy: dy, edges: selectionDrag.edges))
            return
        }
        guard hypot(dx, dy) >= 3 || dragRect != nil else { return }
        dragRect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        if selectionDrag != nil {
            mouseDragged(with: event)
            selectionDrag = nil
            dragStart = nil
            updateAdjustmentCursor(at: location(event))
            return
        }
        dragStart = nil
        let target = dragRect == nil ? hoveredRecordingWindow : nil
        let rect = dragRect ?? hover
        dragRect = nil
        if let rect { select(rect, windowTarget: target) }
        else { updateHover(at: location(event)) }
    }

    func key(_ event: NSEvent) -> Bool {
        let command = event.modifierFlags.contains(.command)
        let shift = event.modifierFlags.contains(.shift)
        let point = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
        if canvas?.annotationKey(event) == true { return true }
        switch event.keyCode {
        case 53 where event.modifierFlags.intersection([.command, .option, .control]).isEmpty:
            if toolbar?.closeOptions() != true && canvas?.deselectAnnotation() != true { onCancel?() }
        case 48 where selection == nil && smartSelectionEnabled:
            windowOnly.toggle()
            if let point { updateHover(at: point) }
        case 49 where selection != nil && !command:
            toolbar?.closeOptions()
            toolbar?.isHidden.toggle()
        case 36, 76:
            if selection == nil, pendingSelection == nil, let hover { select(hover, windowTarget: hoveredRecordingWindow) }
            if selection != nil { onCommand?(.copy) }
            else if pendingSelection != nil { copyAfterSnapshot = true }
        default:
            switch (command, event.charactersIgnoringModifiers?.lowercased()) {
            case (true, "a"): select(bounds)
            case (true, "c") where selection != nil: onCommand?(.copy)
            case (true, "s") where selection != nil: onCommand?(.save)
            case (true, "t") where selection != nil: onCommand?(.pin)
            case (true, "z") where selection != nil: canvas?.editHistory(redo: shift)
            case (false, "c") where shift && selection != nil: onCommand?(.ocr)
            case (false, "g") where selection != nil: onCommand?(.record)
            default:
                guard let selection, let geometry else { return false }
                let direction: (CGFloat, CGFloat)
                switch event.keyCode {
                case 123: direction = (-1, 0)
                case 124: direction = (1, 0)
                case 125: direction = (0, 1)
                case 126: direction = (0, -1)
                default: return false
                }
                if canvas?.nudgeAnnotation(dx: direction.0 * geometry.pixel.width, dy: direction.1 * geometry.pixel.height) != true {
                    select(geometry.nudged(selection, dx: direction.0, dy: direction.1, resize: shift))
                }
            }
        }
        return true
    }

    func select(_ rect: CGRect, windowTarget: RecordingWindow? = nil) {
        guard selection != rect else {
            if rect == bounds { recordingWindow = windowTarget }
            return
        }
        guard let snapshot, let geometry else {
            recordingWindow = windowTarget
            pendingSelection = rect
            needsDisplay = true
            return
        }
        let pixels = geometry.pixels(for: rect)
        guard pixels.width >= 1, pixels.height >= 1, let image = snapshot.cropping(to: pixels) else { return }
        recordingWindow = windowTarget
        if let canvas, let selection {
            canvas.updateCrop(image, from: selection, to: rect)
            self.selection = rect
            toolbar?.position(over: rect, pixels: pixels.size)
            window?.makeFirstResponder(canvas)
            needsDisplay = true
            return
        }
        let effect = CaptureAnnotationPreferences.current.imageEffect ?? CaptureImageEffect()
        let view = CaptureCanvas(document: MarkupDocument(image: image, imageEffect: effect), directEditing: true)
        view.frame = rect
        view.captureDate = captureDate
        let toolbar = CaptureToolbar(frame: bounds)
        toolbar.liquidGlassEnabled = liquidGlassEnabled
        toolbar.workspaceTheme = workspaceTheme
        toolbar.onCommand = { [weak self] in self?.onCommand?($0) }
        toolbar.onCancel = { [weak self] in self?.onCancel?() }
        addSubview(view)
        addSubview(toolbar)
        self.toolbar = toolbar
        canvas = view
        selection = rect
        window?.invalidateCursorRects(for: self)
        view.toolChanged = { [weak toolbar] in toolbar?.refreshTool() }
        view.defaultSizeChanged = { [weak toolbar] in toolbar?.setDefaultSize($0, for: $1) }
        view.quickRegion = { [weak self, weak view] point in
            guard let self, let view, useElements else { return nil }
            let local = convert(point, from: view)
            let global = CGPoint(x: local.x + globalFrame.minX, y: local.y + globalFrame.minY)
            guard let window = windowRects.first(where: { $0.frame.contains(global) }) else { return nil }
            let hit = AccessibilityHitTest.ancestors(at: global, in: window).first ?? window.frame
            return view.convert(localRect(hit), from: self)
        }
        toolbar.canvas = view
        toolbar.position(over: rect, pixels: pixels.size)
        if CaptureAnnotationPreferences.current.automaticWatermark {
            view.updateWatermark(CaptureAnnotationPreferences.current.watermark, date: captureDate)
        }
        if CaptureAnnotationPreferences.current.rememberScreenshotTool {
            view.tool = CaptureAnnotationPreferences.current.lastTool
        }
        window?.makeFirstResponder(view)
        needsDisplay = true
        onSelection?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if let canvas, hit === canvas || hit === self,
           adjustmentEdges(at: convert(point, from: superview)) != nil { return self }
        guard hit === self, CaptureAnnotationPreferences.current.allowOutside, let canvas,
              let tool = canvas.tool, tool != .autoMosaic else { return hit }
        return canvas
    }

    private func adjustmentEdges(at point: CGPoint) -> CGPoint? {
        let margin: CGFloat = 5
        guard let selection, let canvas, selection.insetBy(dx: -margin, dy: -margin).contains(point) else { return nil }
        func edge(_ value: CGFloat, min: CGFloat, mid: CGFloat, max: CGFloat) -> CGFloat {
            if value <= mid, value <= min + margin { return -1 }
            if value >= mid, value >= max - margin { return 1 }
            return 0
        }
        let edges = CGPoint(x: edge(point.x, min: selection.minX, mid: selection.midX, max: selection.maxX),
                            y: edge(point.y, min: selection.minY, mid: selection.midY, max: selection.maxY))
        guard edges != .zero || canvas.tool == nil else { return nil }
        return edges
    }

    private func updateAdjustmentCursor(at point: CGPoint) {
        guard window != nil, hitTest(convert(point, to: superview)) === self else { return }
        guard let edges = adjustmentEdges(at: point) else { NSCursor.arrow.set(); return }
        let position: NSCursor.FrameResizePosition
        switch (edges.x, edges.y) {
        case (-1, -1): position = .topLeft
        case (0, -1): position = .top
        case (1, -1): position = .topRight
        case (-1, 0): position = .left
        case (1, 0): position = .right
        case (-1, 1): position = .bottomLeft
        case (0, 1): position = .bottom
        case (1, 1): position = .bottomRight
        default: NSCursor.openHand.set(); return
        }
        NSCursor.frameResize(position: position, directions: .all).set()
    }

    func cancelPendingWork() {
        canvas?.cancelPrivacyRecognition()
        toolbar?.closeOptions()
        isCurrentDisplay = false
        hitTestTask?.cancel()
        pendingSelection = nil
        copyAfterSnapshot = false
        onCommand = nil
        onSelection = nil
        onCancel = nil
        onHover = nil
    }
}
