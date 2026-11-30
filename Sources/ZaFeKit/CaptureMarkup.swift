import AppKit
import Vision

enum MarkupTool: String, CaseIterable, Codable {
    case rectangle, ellipse, arrow, line, pencil, highlight, text, number, mosaic, autoMosaic, eraser, spotlight, magnifier, watermark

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
        case .autoMosaic: "自动马赛克"
        case .line: "直线／折线"
        case .eraser: "橡皮擦"
        case .spotlight: "聚光灯"
        case .magnifier: "放大镜"
        case .watermark: "水印"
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
        case .autoMosaic: "person.crop.rectangle"
        case .line: "point.3.connected.trianglepath.dotted"
        case .eraser: "eraser"
        case .spotlight: "lightbulb"
        case .magnifier: "plus.magnifyingglass"
        case .watermark: "text.below.photo"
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
    var style: CaptureStyle? = nil

    var appearance: CaptureStyle {
        get { style ?? CaptureStyle() }
        set { style = newValue }
    }

    @MainActor var ink: NSColor {
        appearance.color?.appKit ?? MarkupDocument.colors[min(max(0, color), MarkupDocument.colors.count - 1)]
    }

    var freehand: Bool {
        tool == .pencil || (tool == .highlight && highlightShape == nil)
            || ([.mosaic, .eraser].contains(tool) && appearance.area == .brush)
    }

    var number: Int? { appearance.numberValue ?? Int(text) }
    var numberFormat: CaptureNumberFormat { appearance.numberFormat ?? .decimal }

    mutating func setNumber(_ value: Int) {
        appearance.numberValue = value
        text = numberFormat.label(value)
    }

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
        case (.pencil, _), (.watermark, _), (.autoMosaic, _): false
        case (.highlight, .highlight): self.highlightShape == highlightShape
        case (.rectangle, .ellipse), (.ellipse, .rectangle): true
        default: self.tool == tool
        }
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
                finishDrag()
                vertices = []
                if let oldValue {
                    styleOverrides[oldValue] = toolStyle
                    colorOverrides[oldValue] = color
                }
                if window?.isVisible == true, let tool, tool != .watermark {
                    CaptureAnnotationPreferences.current.lastTool = tool
                }
                toolStyle = tool.map(defaultStyle) ?? CaptureStyle()
                if let tool, oldValue == nil || !CaptureAnnotationPreferences.current.commonColor || tool == .highlight || oldValue == .highlight {
                    color = colorOverrides[tool] ?? CaptureAnnotationPreferences.current.colors[tool] ?? (tool == .highlight ? 1 : 0)
                }
                if tool == .watermark, window?.isVisible == true,
                   !document.marks.contains(where: { $0.tool == .watermark }) {
                    updateWatermark(CaptureAnnotationPreferences.current.watermark)
                }
                if let mark = selectedAnnotation, let tool, mark.canEdit(with: tool, highlightShape: highlightShape),
                   [.rectangle, .ellipse].contains(mark.tool), mark.tool != tool {
                    updateSelectedAnnotation { $0.tool = tool }
                } else if directEditing || tool != nil {
                    selectedMark = nil
                    hoveredMark = nil
                }
                if tool == .autoMosaic { recognizePrivacy() }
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
    private(set) var toolStyle = CaptureStyle()
    private var styleOverrides: [MarkupTool: CaptureStyle] = [:]
    private var colorOverrides: [MarkupTool: Int] = [:]
    var quickRegion: ((CGPoint) -> CGRect?)?
    var captureDate = Date()
    var toolChanged: (() -> Void)?
    var defaultSizeChanged: ((CGFloat, MarkupTool) -> Void)?
    var color = 0
    var changed: (() -> Void)?
    var copyText: ((String) -> Void)?
    var words: [CaptureWord] = [] { didSet { textRange = nil; needsDisplay = true } }
    private var start: CGPoint?
    private var pending: CaptureMark?
    private var vertices: [CGPoint] = []
    private var copying = false
    private var freehandAnchor: Int?
    private var redactionStart: CGPoint?
    private var redactionEnd: CGPoint?
    private var redactionDrag = false
    private var privacyTargets: [CapturePrivacyTarget] = []
    private var privacyHover: CGPoint?
    private var numberHover: CGPoint?
    private var privacyTask: Task<Void, Never>?
    private(set) var recognizingPrivacy = false
    private var privacyReady = false
    private(set) var privacyError = false
    private var nextNumbers: [CaptureNumberFormat: Int] = [:]
    private var moving: Int?
    private var drag: CaptureMarkDrag = .move
    private var draggedHandle: CGPoint?
    private var tracking: NSTrackingArea?
    private(set) var hoveredMark: Int? {
        didSet { if hoveredMark != oldValue { needsDisplay = true } }
    }
    private var textAnchor: Int?
    private var textRange: ClosedRange<Int>?
    private var textEdit: (mark: CaptureMark, index: Int?, editor: NSTextView, note: Bool)?
    var editingText: Bool { textEdit != nil }
    var keepingTextFocus = false
    var styledAnnotation: CaptureMark? {
        if let mark = textEdit?.mark ?? selectedAnnotation { return mark }
        if tool == .watermark { return document.marks.last(where: { $0.tool == .watermark }) }
        return nil
    }
    var editingNote: Bool { textEdit?.note == true }

    var hasSelectedAnnotation: Bool { selectedMark != nil }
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
    override var wantsDefaultClipping: Bool { document.imageEffect.kind != .shadow }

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
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate,
                                                        .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { updatePointer(with: event) }
    override func mouseMoved(with event: NSEvent) {
        if tool == .autoMosaic { privacyHover = point(event); needsDisplay = true }
        if tool == .number {
            numberHover = convert(event.locationInWindow, from: nil)
            needsDisplay = true
        }
        if !vertices.isEmpty, let pending {
            var preview = pending
            preview.points = vertices + [alignedPoint(point(event), from: vertices.last!, event: event)]
            self.pending = preview
            needsDisplay = true
        }
        updatePointer(with: event)
    }
    override func cursorUpdate(with event: NSEvent) { updatePointer(with: event) }
    override func mouseExited(with event: NSEvent) {
        hoveredMark = nil
        privacyHover = nil
        numberHover = nil
        if tool == .autoMosaic || tool == .number { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        var marks = document.marks
        if let pending {
            if let moving, marks.indices.contains(moving), !copying { marks[moving] = pending }
            else { marks.append(pending) }
        }
        if let draft = textEdit, let index = draft.index, marks.indices.contains(index) {
            if draft.note { marks[index].appearance.note = nil }
            else { marks.remove(at: index) }
        }
        document.draw(in: bounds, marks: marks)
        if tool == .autoMosaic { drawPrivacyHints() }
        if tool == .number, selectedAnnotation == nil, pending == nil, let numberHover,
           bounds.contains(numberHover), textEdit == nil {
            let label = (toolStyle.numberFormat ?? .decimal).label(nextNumber) as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white]
            let size = label.size(withAttributes: attributes)
            let marker = CGRect(x: min(bounds.maxX - size.width - 10, numberHover.x + 12),
                                y: min(bounds.maxY - size.height - 8, numberHover.y + 9), width: size.width + 10, height: size.height + 8)
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: marker, xRadius: 5, yRadius: 5).fill()
            label.draw(at: CGPoint(x: marker.minX + 5, y: marker.minY + 4), withAttributes: attributes)
        }
        if let draft = textEdit {
            var mark = draft.mark
            mark.text = draft.editor.string
            if !draft.note {
                let layout = CaptureMarkLayout(mark, in: bounds)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current?.cgContext.concatenate(layout.transform)
                MarkupDocument.drawTextBackground(style: mark.appearance.textStyle, rect: layout.frame, unit: layout.unit)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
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
            for part in layout.arrowParts() { part.path.stroke() }
        } else {
            let path = layout.shapePath()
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
            case .bend, .rotate, .radius, .arcStart, .arcEnd, .innerRadius, .sample, .magnified: path = NSBezierPath(ovalIn: rect)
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
        return normalized(position, clipped: !CaptureAnnotationPreferences.current.allowOutside)
    }

    private func normalized(_ position: CGPoint, clipped: Bool = false) -> CGPoint {
        let x = position.x / max(1, bounds.width), y = position.y / max(1, bounds.height)
        return clipped ? CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y))) : CGPoint(x: x, y: y)
    }

    private func alignedPoint(_ point: CGPoint, from first: CGPoint, event: NSEvent, defaultSnap: Bool = false,
                              degrees: CGFloat = 45) -> CGPoint {
        guard event.modifierFlags.contains(.shift) != defaultSnap else { return point }
        let layout = CaptureMarkLayout(CaptureMark(tool: .line, points: [first]), in: bounds)
        return normalized(layout.aligned(scaled(CGRect(origin: point, size: .zero)).origin,
                                        from: layout.points[0], degrees: degrees))
    }

    func defaultStyle(for tool: MarkupTool) -> CaptureStyle {
        if let style = styleOverrides[tool] { return style }
        if let style = CaptureAnnotationPreferences.current.styles[tool] { return style }
        var style = CaptureStyle()
        switch tool {
        case .arrow: style.arrow = .classic
        case .pencil: style.smooth = true
        case .eraser: style.area = .brush
        case .highlight: style.multiply = true
        case .text:
            style.textStyle.bold = false
            style.textStyle.wrap = .word
        case .watermark: style.alpha = 0.3
        default: break
        }
        return style
    }

    private func newMark(_ tool: MarkupTool, points: [CGPoint]) -> CaptureMark {
        var mark = CaptureMark(tool: tool, points: points, color: color,
            relativeSize: toolSize.map { $0 / max(1, min(bounds.width, bounds.height)) },
            highlightShape: tool == .highlight && directEditing ? highlightShape : nil, style: toolStyle)
        if tool == .number { mark.setNumber(nextNumber) }
        return mark
    }

    func setHighlightShape(_ shape: HighlightShape) {
        if let index = selectedMark, selectedAnnotation?.tool == .highlight {
            var marks = document.marks
            marks[index].highlightShape = shape
            highlightShape = shape
            commit(marks)
            selectedMark = index
        } else { highlightShape = shape }
    }

    func updateAppearance(_ update: (inout CaptureStyle) -> Void) {
        if var draft = textEdit {
            update(&draft.mark.appearance)
            textEdit = draft
            layoutTextEditor()
            needsDisplay = true
        } else if tool == .autoMosaic {
            update(&toolStyle)
            commit(document.marks.map { mark in
                guard mark.tool == .autoMosaic else { return mark }
                var result = mark
                update(&result.appearance)
                return result
            })
        } else if tool == .watermark, let index = document.marks.lastIndex(where: { $0.tool == .watermark }) {
            update(&toolStyle)
            var marks = document.marks
            update(&marks[index].appearance)
            commit(marks)
        } else if !updateSelectedAnnotation({ update(&$0.appearance) }) {
            update(&toolStyle)
            if var pending, !vertices.isEmpty {
                update(&pending.appearance)
                if pending.appearance.lineMode == .straight { pending.appearance.lineMode = .polyline }
                self.pending = pending
            }
        }
        if (styledAnnotation == nil || tool == .watermark || tool == .autoMosaic), let tool {
            styleOverrides[tool] = toolStyle
            if window?.isVisible == true { CaptureAnnotationPreferences.current.styles[tool] = toolStyle }
        }
        toolChanged?()
    }

    func updateSize(_ size: CGFloat, for tool: MarkupTool) -> Bool {
        let relative = size / max(1, min(bounds.width, bounds.height))
        if var draft = textEdit {
            if draft.note { draft.mark.appearance.noteSize = relative * 100 }
            else { draft.mark.relativeSize = relative }
            textEdit = draft
            layoutTextEditor()
            needsDisplay = true
            return true
        }
        if tool == .watermark, let index = document.marks.lastIndex(where: { $0.tool == .watermark }) {
            var marks = document.marks
            marks[index].relativeSize = relative
            commit(marks)
            return false
        }
        return updateSelectedAnnotation { $0.relativeSize = relative }
    }

    func updateInk(_ index: Int, custom: CaptureColor?) {
        if var draft = textEdit {
            draft.mark.color = index
            draft.mark.appearance.color = custom
            textEdit = draft
            layoutTextEditor()
            needsDisplay = true
        } else if !updateSelectedAnnotation({ $0.color = index; $0.appearance.color = custom }) {
            color = index
            updateAppearance { $0.color = custom }
            if window?.isVisible == true, let tool {
                CaptureAnnotationPreferences.current.colors[tool] = index
                if CaptureAnnotationPreferences.current.commonColor, tool != .highlight {
                    for other in MarkupTool.allCases where other != .highlight {
                        CaptureAnnotationPreferences.current.colors[other] = index
                        var style = defaultStyle(for: other)
                        style.color = custom
                        styleOverrides[other] = style
                        CaptureAnnotationPreferences.current.styles[other] = style
                    }
                }
            }
        }
        toolChanged?()
    }

    var nextNumber: Int {
        let format = toolStyle.numberFormat ?? .decimal
        let start = CaptureAnnotationPreferences.current.startAtZero && format == .decimal ? 0 : 1
        if let next = nextNumbers[format] { return next }
        if CaptureAnnotationPreferences.current.globalCount, let next = CaptureAnnotationPreferences.current.nextNumbers[format] { return next }
        return (document.marks.filter { $0.tool == .number && $0.numberFormat == format }.compactMap(\.number).max() ?? start - 1) + 1
    }

    func setNextNumber(_ value: Int?) {
        let format = toolStyle.numberFormat ?? .decimal
        let minValue = CaptureAnnotationPreferences.current.startAtZero && format == .decimal ? 0 : 1
        let value = value.map { min(999_999, max(minValue, $0)) }
        nextNumbers[format] = value
        needsDisplay = true
        if CaptureAnnotationPreferences.current.globalCount, window?.isVisible == true {
            CaptureAnnotationPreferences.current.nextNumbers[format] = value
        }
        toolChanged?()
    }

    func clearAnnotations() {
        finishTextEditing()
        finishDrag()
        vertices = []
        selectedMark = nil
        document.clear()
        changed?()
        needsDisplay = true
        toolChanged?()
    }

    func updateWatermark(_ text: String, date: Date? = nil) {
        var marks = document.marks
        let index = marks.lastIndex { $0.tool == .watermark }
        if text.isEmpty {
            if let index { marks.remove(at: index) }
        } else if let index {
            marks[index].text = text
        } else {
            var mark = newMark(.watermark, points: [.zero])
            mark.style = defaultStyle(for: .watermark)
            mark.color = CaptureAnnotationPreferences.current.colors[.watermark] ?? color
            mark.relativeSize = CGFloat(CaptureAnnotationPreferences.current.sizes[.watermark] ?? 18) / max(1, min(bounds.width, bounds.height))
            mark.text = text
            mark.appearance.timestamp = date ?? captureDate
            marks.append(mark)
        }
        commit(marks)
        if window?.isVisible == true, tool == .watermark { CaptureAnnotationPreferences.current.watermark = text }
    }

    func togglePointer() {
        updateSelectedAnnotation { mark in
            let layout = CaptureMarkLayout(mark, in: bounds)
            mark.appearance.pointer = mark.appearance.pointer == nil
                ? normalized(CGPoint(x: layout.frame.maxX + 28, y: layout.frame.maxY + 22)) : nil
        }
    }

    func editNote() {
        guard let selectedMark, let mark = selectedAnnotation else { return }
        editText(mark, replacing: selectedMark, note: true)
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
        if tool == .autoMosaic {
            let position = convert(event.locationInWindow, from: nil)
            if selectPrivacyHandle(at: position), beginEditing(with: event) { return }
            redactionStart = point
            redactionEnd = point
            return
        }
        if !vertices.isEmpty {
            let value = alignedPoint(point, from: vertices.last!, event: event)
            if vertices.last != value { vertices.append(value) }
            pending?.points = vertices
            if event.clickCount > 1 { _ = finishLine() }
            return
        }
        if (directEditing || tool == nil), beginEditing(with: event) { return }
        selectedMark = nil
        guard let tool else { return }
        switch tool {
        case .text:
            editText(newMark(tool, points: [point]))
        case .watermark:
            return
        case .number:
            pending = newMark(tool, points: [point])
        case .line where toolStyle.lineMode != nil && toolStyle.lineMode != .straight:
            vertices = [point]
            pending = newMark(tool, points: [point, point])
        default:
            pending = newMark(tool, points: [point, point])
        }
        needsDisplay = true
    }

    private func canEdit(_ mark: CaptureMark) -> Bool {
        guard !mark.points.isEmpty, !mark.freehand, mark.tool != .watermark else { return false }
        if mark.tool == .eraser, !CaptureAnnotationPreferences.current.eraseReediting { return false }
        if mark.tool == .autoMosaic { return tool == .autoMosaic }
        let mode = CaptureAnnotationPreferences.current.reediting
        guard mode == .enabled || (mode == .textOnly && mark.tool == .text) else { return mark == selectedAnnotation }
        return tool.map { mark.canEdit(with: $0, highlightShape: highlightShape) } ?? !directEditing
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
            cursor = tool == nil ? .arrow : hoveredMark == nil ? .crosshair : .openHand
        }
        if window != nil {
            if tool == .pencil, hoveredMark == nil { pencilCursor().set() }
            else { cursor.set() }
        }
    }

    private func pencilCursor() -> NSCursor {
        let mode = CaptureAnnotationPreferences.current.pencilCursor ?? 0
        let diameter = min(80, max(2, toolSize ?? 5))
        let length = max(21, diameter + 4)
        let center = length / 2
        let image = NSImage(size: CGSize(width: length, height: length), flipped: false) { _ in
            let path = NSBezierPath()
            if mode != 1 {
                path.appendOval(in: CGRect(x: center - diameter / 2, y: center - diameter / 2,
                                           width: diameter, height: diameter))
            }
            if mode != 2 {
                path.move(to: CGPoint(x: center - 7, y: center))
                path.line(to: CGPoint(x: center + 7, y: center))
                path.move(to: CGPoint(x: center, y: center - 7))
                path.line(to: CGPoint(x: center, y: center + 7))
            }
            NSColor.black.setStroke()
            path.lineWidth = 2.5
            path.stroke()
            NSColor.white.setStroke()
            path.lineWidth = 1
            path.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: center, y: center))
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
        case .endpoint, .bend, .radius, .arcStart, .arcEnd, .innerRadius, .pointer, .note: return .crosshair
        case .sample, .magnified: return dragging ? .closedHand : .openHand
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
        if let selectedMark, let selectedAnnotation, let (handle, location) = selectedHandle(at: position) {
            drag = handle
            switch handle {
            case .rotate, .sample, .magnified: draggedHandle = nil
            default: draggedHandle = location
            }
            moving = selectedMark
            start = position
            pending = selectedAnnotation
            updatePointer(with: event)
            return true
        }
        guard let index = annotation(at: position) else { return false }
        let mark = document.marks[index]
        selectedMark = index
        if mark.tool == .text, tool == .text, !event.modifierFlags.contains(.option) {
            let layout = CaptureMarkLayout(mark, in: bounds)
            let inner = layout.frame.insetBy(dx: 1, dy: 1)
            if event.clickCount == 2 || inner.contains(position.applying(layout.transform.inverted())) {
                editText(mark, replacing: index)
                return true
            }
        }
        if mark.tool == .arrow, event.clickCount == 2, CaptureAnnotationPreferences.current.arrowNoteOnDoubleClick {
            editText(mark, replacing: index, note: true)
            return true
        }
        if mark.tool == .magnifier {
            drag = CaptureMarkLayout(mark, in: bounds).magnifiedRect.contains(position) ? .magnified : .sample
        } else { drag = .move }
        copying = event.modifierFlags.contains(.option) && mark.tool != .autoMosaic
        moving = index
        start = position
        pending = mark
        updatePointer(with: event)
        return true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = point(event)
        if let redactionStart {
            redactionEnd = point
            redactionDrag = redactionDrag || hypot((point.x - redactionStart.x) * bounds.width,
                                                  (point.y - redactionStart.y) * bounds.height) > 3
        } else if let textAnchor, let to = wordIndex(at: point, nearest: true) {
            textRange = min(textAnchor, to)...max(textAnchor, to)
        } else if let start, let moving, document.marks.indices.contains(moving) {
            var position = convert(event.locationInWindow, from: nil)
            if let draggedHandle {
                position = CGPoint(x: position.x + draggedHandle.x - start.x, y: position.y + draggedHandle.y - start.y)
            }
            let mark = document.marks[moving]
            pending = CaptureMarkLayout(mark, in: bounds).changed(
                by: drag, from: start, to: position, constrained: event.modifierFlags.contains(.shift))
            if window != nil { editingCursor(for: drag, rotation: mark.rotation ?? 0, dragging: true).set() }
        } else if !vertices.isEmpty {
            pending?.points = vertices + [alignedPoint(point, from: vertices.last!, event: event)]
        } else if var mark = pending, let first = mark.points.first {
            let shift = event.modifierFlags.contains(.shift)
            if mark.tool == .number {
                if hypot((point.x - first.x) * bounds.width, (point.y - first.y) * bounds.height) > 5 {
                    mark.appearance.pointer = point
                }
            } else if mark.freehand {
                var target = point
                if shift && mark.tool != .highlight {
                    if freehandAnchor == nil { freehandAnchor = max(0, mark.points.count - 1) }
                    let anchor = freehandAnchor ?? 0
                    let degrees = CaptureAnnotationPreferences.current.angles
                    if degrees > 0 { target = alignedPoint(point, from: mark.points[anchor], event: event, degrees: degrees) }
                    mark.points = Array(mark.points.prefix(anchor + 1)) + [target]
                } else {
                    freehandAnchor = nil
                    if mark.points.last != target { mark.points.append(target) }
                }
            } else if [.arrow, .line].contains(mark.tool) || (mark.tool == .highlight && mark.highlightShape == .line) {
                mark.points[1] = alignedPoint(point, from: first, event: event,
                    defaultSnap: mark.tool == .highlight && CaptureAnnotationPreferences.current.highlightSnap)
            } else if shift {
                let x = (point.x - first.x) * bounds.width, y = (point.y - first.y) * bounds.height
                let distance = max(abs(x), abs(y))
                mark.points[1] = CGPoint(x: first.x + (x < 0 ? -distance : distance) / max(1, bounds.width),
                                         y: first.y + (y < 0 ? -distance : distance) / max(1, bounds.height))
            } else { mark.points[1] = point }
            pending = mark
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let redactionStart {
            let end = redactionEnd ?? redactionStart
            if redactionDrag {
                togglePrivacyTargets(in: CaptureMark(tool: .autoMosaic, points: [redactionStart, end]).box)
            } else if let target = privacyTargets.first(where: { liveBox($0).contains(end) }) {
                togglePrivacyTarget(target, sync: CaptureAnnotationPreferences.current.syncRedactions)
            }
            self.redactionStart = nil
            redactionEnd = nil
            redactionDrag = false
            needsDisplay = true
            return
        }
        guard vertices.isEmpty else { return }
        if moving != nil, window != nil { NSCursor.arrow.set() }
        if var pending {
            var marks = document.marks
            if let moving, marks.indices.contains(moving), !copying {
                marks[moving] = pending
                commit(marks)
            } else if copying, let moving, marks.indices.contains(moving), marks[moving] != pending {
                if pending.tool == .number {
                    pending.setNumber((marks.filter { $0.tool == .number && $0.numberFormat == pending.numberFormat }.compactMap(\.number).max() ?? 0) + 1)
                }
                appendMark(pending)
            } else if moving == nil, let first = pending.points.first,
                      pending.tool == .number || pending.tool == .pencil || pending.points.dropFirst().contains(where: { $0 != first }) {
                if pending.tool == .number, let number = pending.number { setNextNumber(number + 1) }
                appendMark(pending)
            }
        }
        finishDrag()
        updatePointer(with: event)
    }

    private func appendMark(_ mark: CaptureMark) {
        let marks = document.marks + [mark]
        commit(marks)
        if (directEditing || tool != nil), !mark.freehand,
           (mark.tool != .eraser || CaptureAnnotationPreferences.current.eraseReediting),
           CaptureAnnotationPreferences.current.reediting != .disabled {
            selectedMark = marks.count - 1
        }
    }

    @discardableResult
    func finishLine() -> Bool {
        guard !vertices.isEmpty, var mark = pending else { return false }
        mark.points = vertices
        if vertices.count >= (mark.appearance.lineMode == .fill ? 3 : 2) { appendMark(mark) }
        vertices = []
        finishDrag()
        return true
    }

    private func recognizePrivacy() {
        guard !privacyReady, privacyTask == nil else { return }
        recognizingPrivacy = true
        privacyError = false
        let image = document.image
        privacyTask = Task { [weak self] in
            do {
                let targets = try await CapturePrivacy.recognize(image)
                guard !Task.isCancelled, let self else { return }
                installPrivacyTargets(targets)
                privacyReady = true
            } catch {
                guard !Task.isCancelled, let self else { return }
                privacyError = true
            }
            guard !Task.isCancelled, let self else { return }
            recognizingPrivacy = false
            privacyTask = nil
            toolChanged?()
            needsDisplay = true
        }
    }

    private func installPrivacyTargets(_ targets: [CapturePrivacyTarget]) {
        var retained = document.marks.filter { $0.tool == .autoMosaic }
        var output = document.marks.filter { $0.tool != .autoMosaic }
        privacyTargets = targets
        for target in targets {
            let match = retained.firstIndex { mark in
                if mark.appearance.targetID == target.id { return true }
                let area = mark.box.intersection(target.box)
                return !area.isNull && area.width * area.height > min(mark.box.width * mark.box.height,
                                                                      target.box.width * target.box.height) * 0.7
            }
            if let match {
                var mark = retained.remove(at: match)
                mark.appearance.targetID = target.id
                output.append(mark)
            } else if CaptureAnnotationPreferences.current.autoPrivacy, target.automatic {
                output.append(privacyMark(target))
            }
        }
        for mark in retained {
            let visible = mark.box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard let id = mark.appearance.targetID, !visible.isNull, !visible.isEmpty else { continue }
            privacyTargets.append(CapturePrivacyTarget(id: id, group: id, box: visible, automatic: false))
        }
        commit(output + retained)
    }

    func updateCrop(_ image: CGImage, from oldFrame: CGRect, to newFrame: CGRect) {
        finishTextEditing()
        finishDrag()
        if !words.isEmpty { words = [] }
        vertices = []
        let shouldRecognize = tool == .autoMosaic || recognizingPrivacy || privacyReady
            || document.marks.contains { $0.tool == .autoMosaic }
        cancelPrivacyRecognition()
        privacyTargets = []
        privacyReady = false
        selectedMark = nil
        document.recrop(image, from: oldFrame, to: newFrame)
        frame = newFrame
        if shouldRecognize { recognizePrivacy() }
        needsDisplay = true
    }

    func cancelPrivacyRecognition() {
        privacyTask?.cancel()
        privacyTask = nil
        recognizingPrivacy = false
    }

    private func privacyMark(_ target: CapturePrivacyTarget) -> CaptureMark {
        var style = defaultStyle(for: .autoMosaic)
        style.targetID = target.id
        return CaptureMark(tool: .autoMosaic, points: [target.box.origin, CGPoint(x: target.box.maxX, y: target.box.maxY)],
                           style: style)
    }

    private func liveBox(_ target: CapturePrivacyTarget) -> CGRect {
        document.marks.first { $0.tool == .autoMosaic && $0.appearance.targetID == target.id }?.box ?? target.box
    }

    private func selectPrivacyHandle(at position: CGPoint) -> Bool {
        if selectedHandle(at: position) != nil { return true }
        for index in document.marks.indices.reversed() where document.marks[index].tool == .autoMosaic {
            let layout = CaptureMarkLayout(document.marks[index], in: bounds)
            guard layout.handles.contains(where: { hypot($0.1.x - position.x, $0.1.y - position.y) <= 7 }) else { continue }
            selectedMark = index
            return true
        }
        return false
    }

    private func togglePrivacyTarget(_ target: CapturePrivacyTarget, sync: Bool) {
        let targets = sync ? privacyTargets.filter { $0.group == target.group } : [target]
        let ids = Set(targets.map(\.id))
        let remove = document.marks.contains { $0.tool == .autoMosaic && $0.appearance.targetID == target.id }
        if remove {
            selectedMark = nil
            commit(document.marks.filter { $0.tool != .autoMosaic || !ids.contains($0.appearance.targetID ?? "") })
        } else {
            let saved = Set(document.marks.filter { $0.tool == .autoMosaic }.compactMap { $0.appearance.targetID })
            let additions = targets.filter { !saved.contains($0.id) }.map(privacyMark)
            commit(document.marks + additions)
            selectedMark = sync || additions.isEmpty ? nil : document.marks.count - 1
        }
    }

    private func togglePrivacyTargets(in area: CGRect) {
        let targets = privacyTargets.filter { area.intersects(liveBox($0)) }
        let saved = Set(document.marks.filter { $0.tool == .autoMosaic }.compactMap { $0.appearance.targetID })
        let missing = targets.filter { !saved.contains($0.id) }
        selectedMark = nil
        if !missing.isEmpty { commit(document.marks + missing.map(privacyMark)) }
        else {
            let ids = Set(targets.map(\.id))
            commit(document.marks.filter { $0.tool != .autoMosaic || !ids.contains($0.appearance.targetID ?? "") })
        }
    }

    private func drawPrivacyHints() {
        if recognizingPrivacy || privacyError {
            let text = recognizingPrivacy ? "正在识别隐私目标…" : "未能识别隐私目标，切换工具后可重试"
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white]
            let label = NSAttributedString(string: text, attributes: attributes)
            let size = label.size()
            let rect = CGRect(x: max(4, bounds.midX - size.width / 2 - 8), y: 8, width: size.width + 16, height: size.height + 8)
            NSColor.black.withAlphaComponent(0.8).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
            label.draw(at: CGPoint(x: rect.minX + 8, y: rect.minY + 4))
        }
        let saved = Set(document.marks.filter { $0.tool == .autoMosaic }.compactMap { $0.appearance.targetID })
        let hovered = privacyHover.flatMap { p in privacyTargets.first { liveBox($0).contains(p) } }
        let sync = CaptureAnnotationPreferences.current.syncRedactions
        for target in privacyTargets {
            let active = hovered?.id == target.id || (sync && hovered?.group == target.group)
            let stroke: NSColor = active ? (saved.contains(hovered?.id ?? "") ? .systemGreen : .systemRed) : .controlAccentColor
            stroke.withAlphaComponent(active ? 1 : 0.25).setStroke()
            let border = NSBezierPath(rect: scaled(liveBox(target)))
            border.lineWidth = active ? 2 : 1
            border.stroke()
        }
        if redactionDrag, let redactionStart, let redactionEnd {
            NSColor.controlAccentColor.setStroke()
            NSBezierPath(rect: scaled(CaptureMark(tool: .autoMosaic, points: [redactionStart, redactionEnd]).box)).stroke()
        }
    }

    private func finishDrag() {
        pending = nil
        copying = false
        freehandAnchor = nil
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
        if selectedMark != nil || tool == .watermark { toolChanged?() }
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
        if !vertices.isEmpty {
            vertices = []
            finishDrag()
            return true
        }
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
        if finishLine() { return }
        let position = convert(event.locationInWindow, from: nil)
        if let mark = selectedAnnotation, mark.tool == .arrow, mark.points.count > 2,
           CaptureMarkLayout(mark, in: bounds).handles.contains(where: { handle, point in
               if case .bend = handle { return hypot(point.x - position.x, point.y - position.y) <= 7 }
               return false
           }) {
            updateSelectedAnnotation { $0.points.remove(at: 2) }
        } else if selectedMark == nil, CaptureAnnotationPreferences.current.quickMark, let tool,
                  [.rectangle, .ellipse, .mosaic, .eraser, .spotlight, .magnifier].contains(tool),
                  let region = quickRegion?(position), !region.isEmpty {
            let pad = CaptureAnnotationPreferences.current.quickPadding
            let rect = region.insetBy(dx: -pad, dy: -pad).intersection(bounds)
            guard !rect.isEmpty else { return }
            var mark = newMark(tool, points: [normalized(rect.origin), normalized(CGPoint(x: rect.maxX, y: rect.maxY))])
            if [.mosaic, .eraser].contains(tool) { mark.appearance.area = .rectangle }
            appendMark(mark)
        } else { super.rightMouseDown(with: event) }
    }

    func editHistory(redo: Bool) {
        finishTextEditing()
        finishDrag()
        vertices = []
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

    func annotationKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if modifiers == .shift {
            let shortcuts = CaptureAnnotationPreferences.current.shortcuts ?? Self.defaultShortcuts
            if let target = MarkupTool.allCases.first(where: { shortcuts[$0] == event.keyCode }) {
                words = []
                tool = tool == target ? nil : target
                return true
            }
        }
        if modifiers.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "e" {
            let enabled = CaptureAnnotationPreferences.current.reediting == .enabled
            CaptureAnnotationPreferences.current.reediting = enabled ? .justCreated : .enabled
            return true
        }
        if modifiers == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
            editHistory(redo: true)
            return true
        }
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "y" {
            editHistory(redo: true)
            return true
        }
        if [36, 76].contains(event.keyCode), !vertices.isEmpty { return finishLine() }
        if event.keyCode == 48, modifiers.isEmpty {
            switch tool {
            case .rectangle: tool = .ellipse
            case .ellipse: tool = .rectangle
            case .line:
                updateAppearance {
                    if $0.firstEndpoint == nil && $0.lastEndpoint == nil { $0.lastEndpoint = .arrow }
                    else { $0.firstEndpoint = nil; $0.lastEndpoint = nil }
                }
            default: return false
            }
            return true
        }
        guard modifiers.isEmpty, tool == .number else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "z": setNextNumber(nextNumber + 1)
        case "x": setNextNumber(nextNumber - 1)
        case "a" where selectedAnnotation?.tool == .number: editNote()
        default: return false
        }
        return true
    }

    static let defaultShortcuts: [MarkupTool: UInt16] = [
        .rectangle: 18, .line: 19, .arrow: 20, .number: 21, .pencil: 23, .highlight: 22,
        .mosaic: 26, .text: 28, .eraser: 25, .spotlight: 29, .watermark: 27, .magnifier: 24, .autoMosaic: 33,
    ]

    override func keyDown(with event: NSEvent) {
        if annotationKey(event) { return }
        if [51, 117].contains(event.keyCode), let selectedMark, document.marks.indices.contains(selectedMark), words.isEmpty {
            var marks = document.marks
            let removed = marks.remove(at: selectedMark)
            if removed.tool == .number, CaptureAnnotationPreferences.current.fillNumberGaps, let number = removed.number {
                var current = number + 1
                while let index = marks.firstIndex(where: { $0.tool == .number && $0.numberFormat == removed.numberFormat && $0.number == current }) {
                    marks[index].setNumber(current - 1)
                    current += 1
                }
                nextNumbers[removed.numberFormat] = nil
            }
            _ = deselectAnnotation()
            commit(marks)
        } else { super.keyDown(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        if !adjustWithScroll(event) { super.scrollWheel(with: event) }
    }

    @discardableResult
    func adjustWithScroll(_ event: NSEvent) -> Bool {
        guard let tool, words.isEmpty, CaptureAnnotationPreferences.current.scrollAdjusts,
              abs(event.scrollingDeltaY) > 0.5, event.momentumPhase.isEmpty else { return false }
        let delta: CGFloat = event.scrollingDeltaY > 0 ? 1 : -1
        if event.modifierFlags.contains(.command) {
            guard ![.eraser, .mosaic, .autoMosaic, .magnifier].contains(tool) else { return false }
            updateAppearance { $0.alpha = min(1, max(0, ($0.alpha ?? (tool == .spotlight ? 0.7 : tool == .highlight ? 0.35 : 1)) + 0.05 * delta)) }
        } else if tool == .magnifier {
            updateAppearance { $0.magnification = min(8, max(1, ($0.magnification ?? 2) + 0.25 * delta)) }
        } else if tool == .mosaic || tool == .autoMosaic, (styledAnnotation?.appearance ?? toolStyle).area != .brush {
            updateAppearance {
                if $0.redaction == .blur { $0.blurStrength = min(100, max(1, ($0.blurStrength ?? 12) + delta)) }
                else if $0.redaction != .repair { $0.pixelStrength = min(100, max(1, ($0.pixelStrength ?? 14) + delta)) }
            }
        } else if let current = styledAnnotation?.configuredSize(in: bounds) ?? toolSize {
            let maximum = CGFloat(tool == .pencil ? CaptureAnnotationPreferences.current.pencilMax ?? 120 : 120)
            let value = min(maximum, max(1, current + delta))
            if !updateSize(value, for: tool) {
                toolSize = value
                defaultSizeChanged?(value, tool)
                if window?.isVisible == true { CaptureAnnotationPreferences.current.sizes[tool] = Int(value) }
            }
            toolChanged?()
        } else { return false }
        return true
    }

    private func editText(_ mark: CaptureMark, replacing index: Int? = nil, note: Bool = false) {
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
        editor.string = note ? mark.appearance.note ?? "" : mark.text
        editor.textColor = mark.ink
        editor.insertionPointColor = .controlAccentColor
        editor.wantsLayer = true
        editor.layer?.borderWidth = 1
        editor.layer?.borderColor = NSColor.controlAccentColor.cgColor
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        textEdit = (mark, index, editor, note)
        editor.delegate = self
        addSubview(editor)
        layoutTextEditor()
        if !window.makeFirstResponder(editor) { finishTextEditing(commit: false) }
        toolChanged?()
        needsDisplay = true
    }

    private func layoutTextEditor() {
        guard let (original, _, editor, note) = textEdit else { return }
        var mark = original
        let originalLayout = CaptureMarkLayout(original, in: bounds)
        if note {
            mark.tool = .text
            mark.rotation = nil
            mark.points = [normalized(originalLayout.notePosition)]
            mark.relativeSize = original.appearance.noteSize.map { $0 / 100 }
        }
        mark.text = editor.string.isEmpty ? " " : editor.string
        let layout = CaptureMarkLayout(mark, in: bounds)
        let inset = editor.textContainerInset
        let width = min(layout.labelWidth, max(4, layout.labelSize.width + 4))
        editor.textContainer?.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        if let font = layout.font, !editor.hasMarkedText() {
            let style = original.appearance.textStyle
            let alpha = original.ink.alphaComponent * original.appearance.inkAlpha
            let color = (note ? original.appearance.foreground?.appKit ?? original.ink : original.ink).withAlphaComponent(alpha)
            let attributes = MarkupDocument.labelAttributes(font: font, color: color, style: style, paragraph: layout.paragraph, unit: layout.unit)
            let selection = editor.selectedRange()
            editor.textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: editor.string.utf16.count))
            editor.typingAttributes = attributes
            editor.setSelectedRange(selection)
        }
        editor.drawsBackground = note && original.appearance.textStyle.background != nil
        if let background = original.appearance.textStyle.background {
            editor.backgroundColor = background.appKit.withAlphaComponent(original.appearance.textStyle.backgroundAlpha ?? background.alpha)
        }
        let origin = CGPoint(x: layout.frame.minX - inset.width, y: layout.frame.minY - inset.height)
        editor.frameRotation = 0
        editor.frame = CGRect(origin: origin.applying(layout.transform),
                              size: CGSize(width: max(24, ceil(width) + inset.width * 2),
                                           height: ceil(layout.labelSize.height) + inset.height * 2 + 2))
        editor.frameRotation = (mark.rotation ?? 0) * 180 / .pi
        needsDisplay = true
    }

    func textDidChange(_ notification: Notification) {
        layoutTextEditor()
    }

    func textDidEndEditing(_ notification: Notification) {
        if !keepingTextFocus { finishTextEditing() }
    }

    func restoreTextFocus() {
        if let draft = textEdit { window?.makeFirstResponder(draft.editor) }
    }

    func textView(_ textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        guard command == #selector(NSResponder.cancelOperation(_:)) else { return false }
        finishTextEditing()
        window?.makeFirstResponder(self)
        return true
    }

    func finishTextEditing(commit shouldCommit: Bool = true) {
        guard let (original, index, editor, note) = textEdit else { return }
        textEdit = nil
        editor.delegate = nil
        editor.removeFromSuperview()
        needsDisplay = true
        guard shouldCommit else { return }
        var marks = document.marks
        var updated = original
        if note { updated.appearance.note = editor.string.isEmpty ? nil : editor.string }
        else { updated.text = editor.string }
        if let index {
            guard marks.indices.contains(index) else { return }
            if !note, updated.text.isEmpty {
                selectedMark = nil
                marks.remove(at: index)
            } else { marks[index] = updated }
        } else {
            guard !updated.text.isEmpty else { toolChanged?(); return }
            marks.append(updated)
        }
        commit(marks)
        if (directEditing || tool != nil), CaptureAnnotationPreferences.current.reediting != .disabled,
           !updated.text.isEmpty { selectedMark = index ?? marks.count - 1 }
        toolChanged?()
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
