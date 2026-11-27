import AppKit
import ImageIO
import UniformTypeIdentifiers
import Vision

enum MarkupTool: String, CaseIterable, Codable {
    case rectangle, ellipse, arrow, pencil, highlight, text, number, mosaic

    var title: String {
        switch self {
        case .rectangle: "矩形"
        case .ellipse: "椭圆"
        case .arrow: "箭头"
        case .pencil: "画笔"
        case .highlight: "荧光笔"
        case .text: "文字"
        case .number: "序号"
        case .mosaic: "马赛克"
        }
    }

    var icon: String {
        switch self {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .arrow: "arrow.up.right"
        case .pencil: "pencil"
        case .highlight: "highlighter"
        case .text: "textformat"
        case .number: "1.circle"
        case .mosaic: "square.grid.3x3.fill"
        }
    }
}

enum HighlightShape: String, Codable, CaseIterable {
    case line, rectangle

    var title: String { self == .line ? "直线" : "矩形" }
}

struct CaptureMark: Codable, Equatable {
    var tool: MarkupTool
    var points: [CGPoint]
    var text = ""
    var color = 0
    var relativeSize: CGFloat? = nil
    var rotation: CGFloat? = nil
    var highlightShape: HighlightShape? = nil

    func configuredSize(in bounds: CGRect) -> CGFloat? {
        relativeSize.map { $0 * min(bounds.width, bounds.height) }
    }

    var box: CGRect {
        guard let first = points.first else { return .zero }
        let last = points.last ?? first
        return CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                      width: abs(first.x - last.x), height: abs(first.y - last.y))
    }

    func canEdit(with tool: MarkupTool, highlightShape: HighlightShape) -> Bool {
        switch (self.tool, tool) {
        case (.pencil, _): false
        case (.highlight, .highlight): self.highlightShape == highlightShape
        case (.rectangle, .ellipse), (.ellipse, .rectangle): true
        default: self.tool == tool
        }
    }
}

@MainActor
final class MarkupDocument {
    let image: CGImage
    private(set) var marks: [CaptureMark]
    private lazy var preview = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
    private lazy var mosaicPreview = makeMosaicPreview()
    private var undoStack: [[CaptureMark]] = []
    private var redoStack: [[CaptureMark]] = []

    init(image: CGImage, marks: [CaptureMark] = []) {
        self.image = image
        self.marks = marks
    }

    func replaceMarks(_ newValue: [CaptureMark]) {
        guard marks != newValue else { return }
        undoStack.append(marks)
        redoStack.removeAll()
        marks = newValue
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(marks)
        marks = previous
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(marks)
        marks = next
    }

    func png() throws -> Data {
        guard !marks.isEmpty else { return try Self.png(image) }
        let size = CGSize(width: image.width, height: image.height)
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw LibraryError.invalidImage
        }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw(in: CGRect(origin: .zero, size: size), marks: marks)
        NSGraphicsContext.restoreGraphicsState()
        guard let rendered = context.makeImage() else { throw LibraryError.invalidImage }
        return try Self.png(rendered)
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw LibraryError.invalidImage
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw LibraryError.invalidImage }
        return data as Data
    }

    static func decode(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0,
              width <= 16_384, height <= 16_384, width * height <= 64_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height)
              ] as CFDictionary) else { throw LibraryError.invalidImage }
        return image
    }

    static let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .white, .black]

    func draw(in bounds: CGRect, marks: [CaptureMark]) {
        preview.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        for mark in marks where !mark.points.isEmpty {
            let layout = CaptureMarkLayout(mark, in: bounds)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current?.cgContext.concatenate(layout.transform)
            let color = Self.colors[min(max(0, mark.color), Self.colors.count - 1)]
            color.setStroke()
            color.setFill()
            let path: NSBezierPath
            switch mark.tool {
            case .rectangle:
                path = NSBezierPath(rect: layout.frame)
            case .ellipse:
                path = NSBezierPath(ovalIn: layout.frame)
            case .arrow, .pencil:
                path = layout.linePath()
            case .highlight:
                if mark.highlightShape == .rectangle {
                    color.withAlphaComponent(0.35).setFill()
                    NSBezierPath(rect: layout.frame).fill()
                    continue
                }
                color.withAlphaComponent(0.35).setStroke()
                path = layout.linePath()
            case .text, .number:
                Self.drawLabel(layout, color: color)
                continue
            case .mosaic:
                drawMosaic(in: layout.frame, bounds: bounds)
                continue
            }
            path.lineWidth = layout.stroke
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
        }
    }

    private static func drawLabel(_ layout: CaptureMarkLayout, color: NSColor) {
        guard let font = layout.font else { return }
        let isNumber = layout.mark.tool == .number
        let label = NSAttributedString(string: layout.mark.text, attributes: [.font: font, .foregroundColor: isNumber ? NSColor.white : color])
        if isNumber {
            NSBezierPath(ovalIn: layout.frame).fill()
            label.draw(at: CGPoint(x: layout.frame.midX - layout.labelSize.width / 2,
                                   y: layout.frame.midY - layout.labelSize.height / 2))
        } else {
            label.draw(at: layout.frame.origin)
        }
    }

    private func drawMosaic(in box: CGRect, bounds: CGRect) {
        guard box.width > 1, box.height > 1, let mosaicPreview, let graphics = NSGraphicsContext.current else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: box).addClip()
        graphics.imageInterpolation = .none
        mosaicPreview.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func makeMosaicPreview() -> NSImage? {
        let width = max(1, image.width / 14), height = max(1, image.height / 14)
        guard let reduced = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        reduced.interpolationQuality = .medium
        reduced.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = reduced.makeImage() else { return nil }
        return NSImage(cgImage: pixels, size: CGSize(width: width, height: height))
    }
}

struct CaptureWord: Sendable {
    let text: String
    let box: CGRect
    let line: Int
}

enum CaptureOCR {
    static func recognize(_ image: CGImage) async throws -> [CaptureWord] {
        let work = Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = true
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).enumerated().flatMap { line, observation -> [CaptureWord] in
                guard let text = observation.topCandidates(1).first else { return [] }
                let string = text.string
                guard !string.isEmpty else { return [] }
                let box = observation.boundingBox
                let fallback = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
                var ranges: [Range<String.Index>] = []
                string.enumerateSubstrings(in: string.startIndex..<string.endIndex, options: .byWords) { _, range, _, _ in
                    ranges.append(range)
                }
                guard !ranges.isEmpty else { return [CaptureWord(text: string, box: fallback, line: line)] }
                return ranges.indices.map { index in
                    let range = ranges[index]
                    let lower = index == 0 ? string.startIndex : range.lowerBound
                    let upper = index + 1 < ranges.count ? ranges[index + 1].lowerBound : string.endIndex
                    let box = (try? text.boundingBox(for: range)).map { result in
                        let rect = result.boundingBox
                        return CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
                    } ?? fallback
                    return CaptureWord(text: String(string[lower..<upper]), box: box, line: line)
                }
            }
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    static func text(_ words: ArraySlice<CaptureWord>) -> String {
        var previous: CaptureWord?
        var text = ""
        for word in words {
            if let previous {
                if previous.line != word.line { text += "\n" }
            }
            text += word.text
            previous = word
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
private final class CaptureTextEditor: NSTextView {
    var markedTextChanged: (() -> Void)?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        markedTextChanged?()
    }
}

@MainActor
final class CaptureCanvas: NSView, NSTextViewDelegate {
    let document: MarkupDocument
    private let directEditing: Bool
    var tool: MarkupTool? {
        didSet {
            if tool != oldValue {
                finishTextEditing()
                if directEditing {
                    selectedMark = nil
                    hoveredMark = nil
                }
            }
            toolChanged?()
        }
    }
    var highlightShape: HighlightShape = .line {
        didSet {
            if oldValue != highlightShape {
                selectedMark = nil
                hoveredMark = nil
            }
        }
    }
    var toolSize: CGFloat?
    var toolChanged: (() -> Void)?
    var color = 0
    var changed: (() -> Void)?
    var copyText: ((String) -> Void)?
    var words: [CaptureWord] = [] { didSet { textRange = nil; needsDisplay = true } }
    private var start: CGPoint?
    private var pending: CaptureMark?
    private var moving: Int?
    private var drag: CaptureMarkDrag = .move
    private var draggedHandle: CGPoint?
    private var tracking: NSTrackingArea?
    private(set) var hoveredMark: Int? {
        didSet { if hoveredMark != oldValue { needsDisplay = true } }
    }
    private var textAnchor: Int?
    private var textRange: ClosedRange<Int>?
    private var textEdit: (mark: CaptureMark, index: Int?, editor: NSTextView)?
    private(set) var selectedMark: Int? {
        didSet {
            if selectedMark != oldValue { toolChanged?(); needsDisplay = true }
        }
    }
    var selectedAnnotation: CaptureMark? {
        guard let selectedMark, document.marks.indices.contains(selectedMark), words.isEmpty else { return nil }
        return document.marks[selectedMark]
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(document: MarkupDocument, directEditing: Bool = false) {
        self.document = document
        self.directEditing = directEditing
        super.init(frame: .zero)
        setAccessibilityRole(.image)
        setAccessibilityLabel("图像标注与文字选择")
    }

    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutTextEditor()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard directEditing else { return }
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate,
                                                        .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { updatePointer(with: event) }
    override func mouseMoved(with event: NSEvent) { updatePointer(with: event) }
    override func cursorUpdate(with event: NSEvent) { updatePointer(with: event) }
    override func mouseExited(with event: NSEvent) { hoveredMark = nil }

    override func draw(_ dirtyRect: NSRect) {
        var marks = document.marks
        if let pending {
            if let moving, marks.indices.contains(moving) { marks[moving] = pending }
            else if moving == nil { marks.append(pending) }
        }
        if let index = textEdit?.index, marks.indices.contains(index) { marks.remove(at: index) }
        document.draw(in: bounds, marks: marks)
        for (index, word) in words.enumerated() {
            let box = scaled(word.box)
            NSColor.controlAccentColor.withAlphaComponent(textRange?.contains(index) == true ? 0.40 : 0.11).setFill()
            NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2).fill()
        }
        if textEdit == nil, words.isEmpty, let hoveredMark, hoveredMark != selectedMark, marks.indices.contains(hoveredMark) {
            drawHover(for: CaptureMarkLayout(marks[hoveredMark], in: bounds))
        }
        if textEdit == nil, words.isEmpty, let selectedMark, marks.indices.contains(selectedMark) {
            drawHandles(for: CaptureMarkLayout(marks[selectedMark], in: bounds))
        }
    }

    private func scaled(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX * bounds.width, y: box.minY * bounds.height,
               width: box.width * bounds.width, height: box.height * bounds.height)
    }

    private func drawHover(for layout: CaptureMarkLayout) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current?.cgContext.concatenate(layout.transform)
        let accent = NSColor.controlAccentColor
        if layout.isLine {
            let path = layout.linePath()
            path.lineWidth = layout.stroke + 4
            path.lineCapStyle = .round
            accent.withAlphaComponent(0.48).setStroke()
            path.stroke()
        } else {
            let path = layout.mark.tool == .ellipse ? NSBezierPath(ovalIn: layout.frame) : NSBezierPath(rect: layout.frame)
            accent.withAlphaComponent(0.10).setFill()
            path.fill()
            accent.setStroke()
            path.lineWidth = 2
            path.stroke()
        }
    }

    private func drawHandles(for layout: CaptureMarkLayout) {
        NSColor.controlAccentColor.setStroke()
        if !layout.isLine {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.concatenate(layout.transform)
            NSBezierPath(rect: layout.frame).stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
        for (handle, point) in layout.handles {
            let rect = CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9)
            let path: NSBezierPath
            switch handle {
            case .bend, .rotate: path = NSBezierPath(ovalIn: rect)
            default: path = NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1)
            }
            if case .rotate = handle {
                let stem = NSBezierPath()
                let y = point.applying(layout.transform.inverted()).y < layout.center.y ? layout.frame.minY : layout.frame.maxY
                stem.move(to: CGPoint(x: layout.frame.midX, y: y).applying(layout.transform))
                stem.line(to: point)
                stem.stroke()
            }
            NSColor.white.setFill()
            path.fill()
            path.stroke()
        }
    }

    private func point(_ event: NSEvent) -> CGPoint {
        let position = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(1, max(0, position.x / max(1, bounds.width))),
                       y: min(1, max(0, position.y / max(1, bounds.height))))
    }

    private func wordIndex(at point: CGPoint, nearest: Bool) -> Int? {
        if let hit = words.firstIndex(where: { $0.box.insetBy(dx: -0.003, dy: -0.003).contains(point) }) { return hit }
        guard nearest else { return nil }
        return words.indices.min { left, right in
            let a = words[left].box, b = words[right].box
            return hypot(point.x - a.midX, point.y - a.midY) < hypot(point.x - b.midX, point.y - b.midY)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        finishTextEditing()
        let point = point(event)
        if !words.isEmpty {
            textAnchor = wordIndex(at: point, nearest: false)
            textRange = textAnchor.map { $0...$0 }
            needsDisplay = true
            return
        }
        if (directEditing || tool == nil), beginEditing(with: event) { return }
        selectedMark = nil
        guard let tool else { return }
        let relativeSize = toolSize.map { $0 / max(1, min(bounds.width, bounds.height)) }
        if tool == .text {
            let mark = CaptureMark(tool: .text, points: [point], color: color, relativeSize: relativeSize)
            editText(mark)
        } else if tool == .number {
            let lastNumber = document.marks.filter { $0.tool == .number }.compactMap { Int($0.text) }.max() ?? 0
            let mark = CaptureMark(tool: tool, points: [point], text: String(lastNumber + 1), color: color,
                                   relativeSize: relativeSize)
            commit(document.marks + [mark])
            if directEditing { selectedMark = document.marks.count - 1 }
        } else {
            pending = CaptureMark(tool: tool, points: [point, point], color: color, relativeSize: relativeSize,
                                  highlightShape: tool == .highlight && directEditing ? highlightShape : nil)
        }
        needsDisplay = true
    }

    private func canEdit(_ mark: CaptureMark) -> Bool {
        guard !mark.points.isEmpty else { return false }
        guard directEditing else { return true }
        return tool.map { mark.canEdit(with: $0, highlightShape: highlightShape) } ?? false
    }

    private func annotation(at position: CGPoint) -> Int? {
        document.marks.indices.reversed().first { index in
            let mark = document.marks[index]
            return canEdit(mark) && CaptureMarkLayout(mark, in: bounds).contains(position)
        }
    }

    private func selectedHandle(at position: CGPoint) -> (CaptureMarkDrag, CGPoint)? {
        guard let mark = selectedAnnotation, canEdit(mark),
              let nearest = CaptureMarkLayout(mark, in: bounds).handles.min(by: {
                  hypot(position.x - $0.1.x, position.y - $0.1.y) < hypot(position.x - $1.1.x, position.y - $1.1.y)
              }), hypot(position.x - nearest.1.x, position.y - nearest.1.y) <= 7 else { return nil }
        return nearest
    }

    private func updatePointer(with event: NSEvent) {
        guard directEditing else { return }
        let position = convert(event.locationInWindow, from: nil)
        guard bounds.contains(position) else { hoveredMark = nil; return }
        if let content = window?.contentView,
           content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow) !== self {
            hoveredMark = nil
            return
        }

        let cursor: NSCursor
        if !words.isEmpty {
            hoveredMark = nil
            cursor = .iBeam
        } else if let moving, let mark = selectedAnnotation {
            hoveredMark = moving
            cursor = editingCursor(for: drag, rotation: mark.rotation ?? 0, dragging: true)
        } else if let (handle, _) = selectedHandle(at: position), let mark = selectedAnnotation {
            hoveredMark = selectedMark
            cursor = editingCursor(for: handle, rotation: mark.rotation ?? 0, dragging: false)
        } else {
            hoveredMark = pending == nil ? annotation(at: position) : nil
            cursor = hoveredMark == nil ? .crosshair : .openHand
        }
        if window != nil { cursor.set() }
    }

    private static let rotationCursor: NSCursor = {
        let config = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
            .applying(.init(paletteColors: [.black, .white]))
        guard let image = NSImage(systemSymbolName: "arrow.clockwise.circle.fill", accessibilityDescription: "旋转")?
            .withSymbolConfiguration(config) else { return .crosshair }
        return NSCursor(image: image, hotSpot: CGPoint(x: image.size.width / 2, y: image.size.height / 2))
    }()

    private func editingCursor(for handle: CaptureMarkDrag, rotation: CGFloat, dragging: Bool) -> NSCursor {
        switch handle {
        case .move: return dragging ? .closedHand : .openHand
        case .rotate: return Self.rotationCursor
        case .endpoint, .bend: return .crosshair
        case .resize(let x, let y):
            let angle = atan2(CGFloat(y - 1), CGFloat(x - 1)) + rotation
            let step = Int((angle / (.pi / 4)).rounded())
            let positions: [NSCursor.FrameResizePosition] = [.right, .bottomRight, .bottom, .bottomLeft,
                                                             .left, .topLeft, .top, .topRight]
            return .frameResize(position: positions[(step % 8 + 8) % 8], directions: .all)
        }
    }

    private func beginEditing(with event: NSEvent) -> Bool {
        let position = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, let index = annotation(at: position), document.marks[index].tool == .text {
            selectedMark = index
            editText(document.marks[index], replacing: index)
            return true
        }
        if let selectedMark, let selectedAnnotation, let (handle, location) = selectedHandle(at: position) {
            drag = handle
            if case .rotate = handle { draggedHandle = nil } else { draggedHandle = location }
            moving = selectedMark
            start = position
            pending = selectedAnnotation
            updatePointer(with: event)
            return true
        }
        guard let index = annotation(at: position) else { return false }
        let mark = document.marks[index]
        selectedMark = index
        drag = .move
        moving = index
        start = position
        pending = mark
        updatePointer(with: event)
        return true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = point(event)
        if let textAnchor, let to = wordIndex(at: point, nearest: true) {
            textRange = min(textAnchor, to)...max(textAnchor, to)
        } else if let start, let moving, document.marks.indices.contains(moving) {
            var position = convert(event.locationInWindow, from: nil)
            if let draggedHandle {
                position = CGPoint(x: position.x + draggedHandle.x - start.x, y: position.y + draggedHandle.y - start.y)
            }
            let mark = document.marks[moving]
            pending = CaptureMarkLayout(mark, in: bounds).changed(
                by: drag, from: start, to: position, constrained: event.modifierFlags.contains(.shift))
            if directEditing, window != nil { editingCursor(for: drag, rotation: mark.rotation ?? 0, dragging: true).set() }
        } else if pending?.tool == .pencil || (pending?.tool == .highlight && pending?.highlightShape == nil) {
            if pending?.points.last != point { pending?.points.append(point) }
        } else if pending != nil {
            pending?.points[1] = point
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if directEditing, moving != nil, window != nil { NSCursor.arrow.set() }
        if let pending {
            var marks = document.marks
            if let moving, marks.indices.contains(moving) {
                marks[moving] = pending
                commit(marks)
            } else if moving == nil, let first = pending.points.first, pending.points.dropFirst().contains(where: { $0 != first }) {
                marks.append(pending)
                commit(marks)
                if directEditing, pending.tool != .pencil { selectedMark = marks.count - 1 }
            }
        }
        finishDrag()
        updatePointer(with: event)
    }

    private func finishDrag() {
        pending = nil
        moving = nil
        drag = .move
        draggedHandle = nil
        start = nil
        textAnchor = nil
        hoveredMark = nil
        needsDisplay = true
    }

    func commit(_ marks: [CaptureMark]) {
        guard document.marks != marks else { return }
        document.replaceMarks(marks)
        changed?()
        if selectedMark != nil { toolChanged?() }
        needsDisplay = true
    }

    @discardableResult
    func updateSelectedAnnotation(_ update: (inout CaptureMark) -> Void) -> Bool {
        finishTextEditing()
        guard let selectedMark, selectedAnnotation != nil else { return false }
        var marks = document.marks
        update(&marks[selectedMark])
        commit(marks)
        return true
    }

    func deselectAnnotation() -> Bool {
        guard selectedMark != nil else { return false }
        finishDrag()
        selectedMark = nil
        return true
    }

    func nudgeAnnotation(dx: CGFloat, dy: CGFloat) -> Bool {
        updateSelectedAnnotation { mark in
            mark = CaptureMarkLayout(mark, in: bounds).changed(by: .move, from: .zero,
                                                               to: CGPoint(x: dx, y: dy), constrained: false)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let position = convert(event.locationInWindow, from: nil)
        if directEditing, let mark = selectedAnnotation, mark.tool == .arrow, mark.points.count > 2,
           CaptureMarkLayout(mark, in: bounds).handles.contains(where: { handle, point in
               if case .bend = handle { return hypot(point.x - position.x, point.y - position.y) <= 7 }
               return false
           }) {
            updateSelectedAnnotation { $0.points.remove(at: 2) }
        } else { super.rightMouseDown(with: event) }
    }

    func editHistory(redo: Bool) {
        finishTextEditing()
        finishDrag()
        if redo { document.redo() } else { document.undo() }
        selectedMark = nil
        changed?()
        needsDisplay = true
    }

    func recognizedText(all: Bool = false) -> String {
        if !all, let textRange, words.indices.contains(textRange.upperBound) {
            return CaptureOCR.text(words[textRange])
        }
        return CaptureOCR.text(words[...])
    }

    @objc func copy(_ sender: Any?) {
        if !words.isEmpty { copyText?(recognizedText()) }
    }

    func selectAllText() {
        guard !words.isEmpty else { return }
        textRange = 0...(words.count - 1)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51, let selectedMark, document.marks.indices.contains(selectedMark), words.isEmpty {
            var marks = document.marks
            marks.remove(at: selectedMark)
            _ = deselectAnnotation()
            commit(marks)
        } else {
            super.keyDown(with: event)
        }
    }

    private func editText(_ mark: CaptureMark, replacing index: Int? = nil) {
        guard let window, window.attachedSheet == nil else { return }
        let editor = CaptureTextEditor(frame: .zero)
        editor.markedTextChanged = { [weak self] in self?.layoutTextEditor() }
        editor.setAccessibilityLabel("文字标注")
        editor.isRichText = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.textContainerInset = CGSize(width: 3, height: 2)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = false
        let unlimited = CGFloat.greatestFiniteMagnitude
        editor.textContainer?.containerSize = CGSize(width: unlimited, height: unlimited)
        editor.string = mark.text
        editor.textColor = MarkupDocument.colors[min(max(0, mark.color), MarkupDocument.colors.count - 1)]
        editor.insertionPointColor = .controlAccentColor
        editor.wantsLayer = true
        editor.layer?.borderWidth = 1
        editor.layer?.borderColor = NSColor.controlAccentColor.cgColor
        editor.setSelectedRange(NSRange(location: mark.text.utf16.count, length: 0))
        textEdit = (mark, index, editor)
        editor.delegate = self
        addSubview(editor)
        layoutTextEditor()
        if !window.makeFirstResponder(editor) { finishTextEditing(commit: false) }
        needsDisplay = true
    }

    private func layoutTextEditor() {
        guard let (original, _, editor) = textEdit else { return }
        var mark = original
        mark.text = editor.string.isEmpty ? " " : editor.string
        let layout = CaptureMarkLayout(mark, in: bounds)
        if editor.font != layout.font { editor.font = layout.font }
        let inset = editor.textContainerInset
        let origin = CGPoint(x: layout.frame.minX - inset.width, y: layout.frame.minY - inset.height)
        editor.frameRotation = 0
        editor.frame = CGRect(origin: origin.applying(layout.transform),
                              size: CGSize(width: max(24, ceil(layout.labelSize.width) + inset.width * 2 + 4),
                                           height: ceil(layout.labelSize.height) + inset.height * 2 + 2))
        editor.frameRotation = (mark.rotation ?? 0) * 180 / .pi
    }

    func textDidChange(_ notification: Notification) {
        layoutTextEditor()
    }

    func textDidEndEditing(_ notification: Notification) {
        finishTextEditing()
    }

    func textView(_ textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        let shouldCommit = command == #selector(NSResponder.insertNewline(_:))
        guard shouldCommit || command == #selector(NSResponder.cancelOperation(_:)) else { return false }
        finishTextEditing(commit: shouldCommit)
        window?.makeFirstResponder(self)
        return true
    }

    func finishTextEditing(commit shouldCommit: Bool = true) {
        guard let (original, index, editor) = textEdit else { return }
        textEdit = nil
        editor.delegate = nil
        editor.removeFromSuperview()
        needsDisplay = true
        guard shouldCommit, !editor.string.isEmpty else { return }
        var marks = document.marks
        var updated = original
        updated.text = editor.string
        if let index {
            guard marks.indices.contains(index), marks[index] == original else { return }
            marks[index] = updated
        } else {
            marks.append(updated)
        }
        commit(marks)
        if directEditing { selectedMark = index ?? marks.count - 1 }
    }
}

@MainActor
func captureButton(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> NSButton {
    let button = CaptureActionButton(title: title, action: action)
    button.bezelStyle = .roundRect
    if let symbol { button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title); button.imagePosition = .imageOnly }
    button.setAccessibilityLabel(title)
    button.toolTip = title
    return button
}

@MainActor
private final class CaptureActionButton: NSButton {
    private let run: () -> Void

    init(title: String, action: @escaping () -> Void) {
        run = action
        super.init(frame: .zero)
        self.title = title
        target = self
        self.action = #selector(press)
    }

    required init?(coder: NSCoder) { nil }
    @objc private func press() { run() }
}
