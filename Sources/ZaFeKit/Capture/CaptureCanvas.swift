import AppKit

@MainActor
final class CaptureCanvas: NSView, NSTextViewDelegate {
    let document: MarkupDocument
    let directEditing: Bool
    var fullScreenOutline: NSColor? {
        didSet { needsDisplay = true }
    }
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
                if let tool {
                    color = colorOverrides[tool] ?? (tool == .highlight ? 1 : 0)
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
    var toolStyle = CaptureStyle()
    var styleOverrides: [MarkupTool: CaptureStyle] = [:]
    var colorOverrides: [MarkupTool: Int] = [:]
    var quickRegion: ((CGPoint) -> CGRect?)?
    var captureDate = Date()
    var toolChanged: (() -> Void)?
    var defaultSizeChanged: ((CGFloat, MarkupTool) -> Void)?
    var color = 0
    var changed: (() -> Void)?
    private var start: CGPoint?
    var pending: CaptureMark?
    var vertices: [CGPoint] = []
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
    var textEdit: (mark: CaptureMark, index: Int?, editor: NSTextView, note: Bool)?
    var editingText: Bool { textEdit != nil }
    var keepingTextFocus = false
    var styledAnnotation: CaptureMark? {
        if let mark = textEdit?.mark ?? selectedAnnotation { return mark }
        if tool == .watermark { return document.marks.last(where: { $0.tool == .watermark }) }
        return nil
    }
    var editingNote: Bool { textEdit?.note == true }

    var hasSelectedAnnotation: Bool { selectedMark != nil }
    var selectedMark: Int? {
        didSet {
            if selectedMark != oldValue { toolChanged?(); needsDisplay = true }
        }
    }
    var selectedAnnotation: CaptureMark? {
        guard let selectedMark, document.marks.indices.contains(selectedMark) else { return nil }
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
        setAccessibilityLabel("图像标注")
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
        if textEdit == nil, let hoveredMark, hoveredMark != selectedMark, marks.indices.contains(hoveredMark) {
            drawHover(for: CaptureMarkLayout(marks[hoveredMark], in: bounds))
        }
        if textEdit == nil, let selectedMark, marks.indices.contains(selectedMark) {
            drawHandles(for: CaptureMarkLayout(marks[selectedMark], in: bounds))
        }
        if let fullScreenOutline {
            fullScreenOutline.setFill()
            bounds.frame(withWidth: 3)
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

    func normalized(_ position: CGPoint, clipped: Bool = false) -> CGPoint {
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


    func newMark(_ tool: MarkupTool, points: [CGPoint]) -> CaptureMark {
        var mark = CaptureMark(tool: tool, points: points, color: color,
            relativeSize: toolSize.map { $0 / max(1, min(bounds.width, bounds.height)) },
            highlightShape: tool == .highlight && directEditing ? highlightShape : nil, style: toolStyle)
        if tool == .number { mark.setNumber(nextNumber) }
        return mark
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





    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        finishTextEditing()
        let point = point(event)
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
        if mode == .justCreated, mark.tool == .highlight, mark == document.marks.last {
            return tool == .highlight && mark.highlightShape == highlightShape
        }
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
        if let moving, let mark = selectedAnnotation {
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
        // Keep the brush active until the user explicitly selects a highlight.
        if mark.tool == .highlight { return }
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

    func finishDrag() {
        pending = nil
        copying = false
        freehandAnchor = nil
        moving = nil
        drag = .move
        draggedHandle = nil
        start = nil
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

    func annotationKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if modifiers == .shift {
            let shortcuts = CaptureAnnotationPreferences.current.shortcuts ?? Self.defaultShortcuts
            if let target = MarkupTool.allCases.first(where: { shortcuts[$0] == event.keyCode }) {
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
        if [51, 117].contains(event.keyCode), let selectedMark, document.marks.indices.contains(selectedMark) {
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
        guard let tool, CaptureAnnotationPreferences.current.scrollAdjusts,
              abs(event.scrollingDeltaY) > 0.5, event.momentumPhase.isEmpty else { return false }
        let delta: CGFloat = event.scrollingDeltaY > 0 ? 1 : -1
        if event.modifierFlags.contains(.command) {
            guard ![.eraser, .mosaic, .autoMosaic, .magnifier].contains(tool) else { return false }
            updateAppearance { style in
                let alpha = tool == .highlight ? style.highlightAlpha : style.alpha ?? (tool == .spotlight ? 0.7 : 1)
                style.alpha = min(1, max(0, alpha + 0.05 * delta))
            }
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








}
