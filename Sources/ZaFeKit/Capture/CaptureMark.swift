import AppKit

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
