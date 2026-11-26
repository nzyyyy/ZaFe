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

struct CaptureMark: Codable, Equatable {
    var tool: MarkupTool
    var points: [CGPoint]
    var text = ""
    var color = 0

    var box: CGRect {
        guard let first = points.first else { return .zero }
        let last = points.last ?? first
        return CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                      width: abs(first.x - last.x), height: abs(first.y - last.y))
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
        let stroke = max(1, min(bounds.width, bounds.height) * 0.007)
        func point(_ value: CGPoint) -> CGPoint {
            CGPoint(x: bounds.minX + value.x * bounds.width, y: bounds.minY + value.y * bounds.height)
        }
        for mark in marks {
            guard let first = mark.points.first, let last = mark.points.last else { continue }
            let start = point(first), end = point(last)
            let box = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(start.x - end.x), height: abs(start.y - end.y))
            let color = Self.colors[min(max(0, mark.color), Self.colors.count - 1)]
            color.setStroke()
            color.setFill()
            let path = NSBezierPath()
            path.lineWidth = stroke
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            switch mark.tool {
            case .rectangle:
                path.appendRect(box)
            case .ellipse:
                path.appendOval(in: box)
            case .arrow:
                path.move(to: start)
                path.line(to: end)
                let angle = atan2(end.y - start.y, end.x - start.x)
                for delta in [-CGFloat.pi / 6, CGFloat.pi / 6] {
                    path.move(to: end)
                    path.line(to: CGPoint(x: end.x - cos(angle + delta) * stroke * 4,
                                          y: end.y - sin(angle + delta) * stroke * 4))
                }
            case .pencil, .highlight:
                if mark.tool == .highlight {
                    color.withAlphaComponent(0.35).setStroke()
                    path.lineWidth = stroke * 4
                }
                path.move(to: start)
                for value in mark.points.dropFirst() { path.line(to: point(value)) }
            case .text, .number:
                Self.drawLabel(mark.text, at: start, stroke: stroke, color: color, isNumber: mark.tool == .number)
                continue
            case .mosaic:
                drawMosaic(in: box, bounds: bounds)
                continue
            }
            path.stroke()
        }
    }

    private static func drawLabel(_ text: String, at point: CGPoint, stroke: CGFloat, color: NSColor, isNumber: Bool) {
        let font = NSFont.systemFont(ofSize: max(10, stroke * 4), weight: .semibold)
        let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: isNumber ? NSColor.white : color])
        if isNumber {
            let diameter = max(label.size().width, label.size().height) + stroke * 3
            color.setFill()
            NSBezierPath(ovalIn: CGRect(x: point.x, y: point.y, width: diameter, height: diameter)).fill()
            label.draw(at: CGPoint(x: point.x + (diameter - label.size().width) / 2,
                                   y: point.y + (diameter - label.size().height) / 2))
        } else {
            label.draw(at: point)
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
final class CaptureCanvas: NSView {
    let document: MarkupDocument
    var tool: MarkupTool?
    var color = 0
    var changed: (() -> Void)?
    var copyText: ((String) -> Void)?
    var words: [CaptureWord] = [] { didSet { textRange = nil; needsDisplay = true } }
    private var start: CGPoint?
    private var pending: CaptureMark?
    private var moving: Int?
    private var resizing = false
    private var textAnchor: Int?
    private var textRange: ClosedRange<Int>?
    private(set) var selectedMark: Int?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(document: MarkupDocument) {
        self.document = document
        super.init(frame: .zero)
        setAccessibilityRole(.image)
        setAccessibilityLabel("图像标注与文字选择")
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        var marks = document.marks
        if let pending {
            if let moving { marks[moving] = pending } else { marks.append(pending) }
        }
        document.draw(in: bounds, marks: marks)
        for (index, word) in words.enumerated() {
            let box = scaled(word.box)
            NSColor.controlAccentColor.withAlphaComponent(textRange?.contains(index) == true ? 0.40 : 0.11).setFill()
            NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2).fill()
        }
        if words.isEmpty, let selectedMark, marks.indices.contains(selectedMark) {
            NSColor.controlAccentColor.setStroke()
            let mark = marks[selectedMark]
            NSBezierPath(rect: scaled(markBounds(mark)).insetBy(dx: -4, dy: -4)).stroke()
            if let handle = resizeHandle(mark) {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(ovalIn: CGRect(x: handle.x - 4, y: handle.y - 4, width: 8, height: 8)).fill()
            }
        }
    }

    private func scaled(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX * bounds.width, y: box.minY * bounds.height,
               width: box.width * bounds.width, height: box.height * bounds.height)
    }

    private func markBounds(_ mark: CaptureMark) -> CGRect {
        guard let first = mark.points.first else { return .zero }
        if mark.tool == .number || mark.tool == .text {
            let height = max(12, min(bounds.width, bounds.height) * 0.035)
            let width = max(height, CGFloat(mark.text.count) * height * 0.55)
            return CGRect(x: first.x, y: first.y, width: width / bounds.width, height: height / bounds.height)
        }
        let xs = mark.points.map(\.x), ys = mark.points.map(\.y)
        return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0),
                      height: (ys.max() ?? 0) - (ys.min() ?? 0))
    }

    private func point(_ event: NSEvent) -> CGPoint {
        let position = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(1, max(0, position.x / max(1, bounds.width))),
                       y: min(1, max(0, position.y / max(1, bounds.height))))
    }

    private func resizeHandle(_ mark: CaptureMark) -> CGPoint? {
        switch mark.tool {
        case .rectangle, .ellipse, .arrow, .mosaic:
            return mark.points.last.map { CGPoint(x: $0.x * bounds.width, y: $0.y * bounds.height) }
        default:
            return nil
        }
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
        let point = point(event)
        if !words.isEmpty {
            textAnchor = wordIndex(at: point, nearest: false)
            textRange = textAnchor.map { $0...$0 }
        } else if let tool {
            selectedMark = nil
            if tool == .text {
                let mark = CaptureMark(tool: .text, points: [point], color: color)
                editText(mark)
            } else if tool == .number {
                let lastNumber = document.marks.filter { $0.tool == .number }.compactMap { Int($0.text) }.max() ?? 0
                commit(document.marks + [CaptureMark(tool: tool, points: [point], text: String(lastNumber + 1), color: color)])
            } else {
                start = point
                pending = CaptureMark(tool: tool, points: [point, point], color: color)
            }
        } else {
            let position = CGPoint(x: point.x * bounds.width, y: point.y * bounds.height)
            if let selectedMark, document.marks.indices.contains(selectedMark),
               let handle = resizeHandle(document.marks[selectedMark]), hypot(position.x - handle.x, position.y - handle.y) <= 9 {
                resizing = true
            } else {
                selectedMark = document.marks.indices.reversed().first { index in
                    scaled(markBounds(document.marks[index])).insetBy(dx: -7, dy: -7).contains(position)
                }
            }
            if event.clickCount == 2, let selectedMark, document.marks[selectedMark].tool == .text {
                editText(document.marks[selectedMark], replacing: selectedMark)
            } else {
                moving = selectedMark
                start = point
                if let selectedMark { pending = document.marks[selectedMark] }
            }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = point(event)
        if let textAnchor, let to = wordIndex(at: point, nearest: true) {
            textRange = min(textAnchor, to)...max(textAnchor, to)
        } else if let start, let moving {
            var mark = document.marks[moving]
            if resizing, !mark.points.isEmpty { mark.points[mark.points.count - 1] = point }
            else { mark.points = mark.points.map { CGPoint(x: $0.x + point.x - start.x, y: $0.y + point.y - start.y) } }
            pending = mark
        } else if pending?.tool == .pencil || pending?.tool == .highlight {
            if pending?.points.last != point { pending?.points.append(point) }
        } else if pending != nil {
            pending?.points[1] = point
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let pending {
            var marks = document.marks
            if let moving { marks[moving] = pending }
            else if let first = pending.points.first, pending.points.dropFirst().contains(where: { $0 != first }) { marks.append(pending) }
            commit(marks)
        }
        pending = nil
        moving = nil
        resizing = false
        start = nil
        textAnchor = nil
        needsDisplay = true
    }

    func commit(_ marks: [CaptureMark]) {
        document.replaceMarks(marks)
        changed?()
        needsDisplay = true
    }

    func editHistory(redo: Bool) {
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
            self.selectedMark = nil
            commit(marks)
        } else {
            super.keyDown(with: event)
        }
    }

    private func editText(_ mark: CaptureMark, replacing index: Int? = nil) {
        guard let host = window, host.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = index == nil ? "添加文字标注" : "编辑文字标注"
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 250, height: 25))
        field.stringValue = mark.text
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: host) { [weak self, weak host] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let self, let host, self.window === host,
                      !field.stringValue.isEmpty else { return }
                var marks = self.document.marks
                var updated = mark
                updated.text = field.stringValue
                if let index {
                    guard marks.indices.contains(index), marks[index] == mark else { return }
                    marks[index] = updated
                } else { marks.append(updated) }
                self.commit(marks)
            }
        }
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
