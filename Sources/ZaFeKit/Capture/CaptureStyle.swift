import AppKit

protocol CaptureStyleOption: CaseIterable, Equatable, Codable {
    var title: String { get }
}

enum CaptureLineStyle: Int, CaptureStyleOption {
    case solid, dash, dot, dashDot, dashDotDot
    var title: String { ["实线", "虚线", "点线", "点划线", "双点划线"][rawValue] }

    func apply(to path: NSBezierPath, width: CGFloat) {
        let pattern: [CGFloat]
        switch self {
        case .solid: return
        case .dash: pattern = [4, 2]
        case .dot: pattern = [0.1, 2]
        case .dashDot: pattern = [4, 2, 0.1, 2]
        case .dashDotDot: pattern = [4, 2, 0.1, 2, 0.1, 2]
        }
        let lengths = pattern.map { $0 * max(1, width) }
        path.setLineDash(lengths, count: lengths.count, phase: 0)
    }
}

enum CaptureArrowStyle: Int, CaptureStyleOption {
    case open, openDouble, classic, classicDouble, solid, solidDouble, outline, filled, dimensionLine, dimensionArrow
    var title: String {
        ["线条箭头", "线条双向箭头", "直箭头", "直双向箭头", "实心箭头", "实心双向箭头",
         "箭头轮廓", "箭头填充", "尺寸标注线", "尺寸标注箭头"][rawValue]
    }
}

enum CaptureEndpoint: Int, CaptureStyleOption {
    case none, arrow, triangle, dot, diamond, slash, cross
    var title: String { ["无", "线条箭头", "实心箭头", "圆点", "菱形", "斜线", "十字"][rawValue] }
}

enum CaptureLineMode: Int, CaptureStyleOption {
    case straight, polyline, curve, wave, fill
    var title: String { ["直线", "折线", "曲线", "波浪线", "填充"][rawValue] }
}

enum CaptureArea: Int, CaptureStyleOption {
    case rectangle, brush, ellipse
    var title: String { ["矩形", "画笔", "椭圆"][rawValue] }
}

enum CaptureRedaction: Int, CaptureStyleOption {
    case pixelate, blur, repair
    var title: String { ["马赛克", "模糊", "智能擦除"][rawValue] }
}

enum CaptureTextWrap: Int, CaptureStyleOption {
    case word, character, none
    var title: String { ["按单词或字符换行", "按字符换行", "不自动换行"][rawValue] }
}

enum CaptureNumberFormat: Int, CaptureStyleOption {
    case decimal, roman, lower, upper, chinese
    var title: String { ["数字", "罗马数字", "小写字母", "大写字母", "中文数字"][rawValue] }

    func label(_ value: Int) -> String {
        switch self {
        case .decimal: return String(value)
        case .chinese:
            let format = NumberFormatter()
            format.locale = Locale(identifier: "zh_CN")
            format.numberStyle = .spellOut
            return format.string(from: NSNumber(value: value)) ?? String(value)
        case .lower, .upper:
            var number = max(1, value)
            var result = ""
            let alphabet = Array(self == .lower ? "abcdefghijklmnopqrstuvwxyz" : "ABCDEFGHIJKLMNOPQRSTUVWXYZ")
            while number > 0 {
                number -= 1
                result.insert(alphabet[number % 26], at: result.startIndex)
                number /= 26
            }
            return result
        case .roman:
            guard (1...3999).contains(value) else { return String(value) }
            var rest = value
            var result = ""
            for (number, digits) in [(1000,"M"),(900,"CM"),(500,"D"),(400,"CD"),(100,"C"),(90,"XC"),(50,"L"),
                                     (40,"XL"),(10,"X"),(9,"IX"),(5,"V"),(4,"IV"),(1,"I")] {
                result += String(repeating: digits, count: rest / number)
                rest %= number
            }
            return result
        }
    }
}

enum CaptureBadge: Int, CaptureStyleOption {
    case solid, outlined, hollow, text, roundedSquare
    var title: String { ["实心圆", "带描边圆", "空心圆", "仅文字", "圆角方块"][rawValue] }
}

enum CaptureMagnifierLink: Int, CaptureStyleOption {
    case line, dot, outline, none
    var title: String { ["直线", "点线", "形状", "隐藏"][rawValue] }
}

enum CaptureWatermarkPosition: Int, CaptureStyleOption {
    case tiled, topLeft, top, topRight, bottomLeft, bottom, bottomRight, center
    var title: String { ["平铺", "左上", "顶部居中", "右上", "左下", "底部居中", "右下", "居中"][rawValue] }
}

enum CaptureOutputEffect: Int, CaptureStyleOption {
    case none, shadow, border
    var title: String { ["无", "阴影", "边框"][rawValue] }
}

struct CaptureColor: Codable, Equatable {
    var red: CGFloat
    var green: CGFloat
    var blue: CGFloat
    var alpha: CGFloat

    init(_ color: NSColor) {
        let color = color.usingColorSpace(.sRGB) ?? .black
        red = color.redComponent
        green = color.greenComponent
        blue = color.blueComponent
        alpha = color.alphaComponent
    }

    var appKit: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}

struct CaptureTextStyle: Codable, Equatable {
    var family: String?
    var bold: Bool?
    var italic: Bool?
    var outline: CGFloat?
    var outlineColor: CaptureColor?
    var background: CaptureColor?
    var backgroundAlpha: CGFloat?
    var backgroundRadius: CGFloat?
    var padding: CGFloat?
    var wrap: CaptureTextWrap?
}

struct CaptureStyle: Codable, Equatable {
    var line: CaptureLineStyle?
    var alpha: CGFloat?
    var fill: Bool?
    var radius: CGFloat?
    var color: CaptureColor?
    var arcStart: CGFloat?
    var arcSweep: CGFloat?
    var innerRadius: CGFloat?
    var arrow: CaptureArrowStyle?
    var lineMode: CaptureLineMode?
    var firstEndpoint: CaptureEndpoint?
    var lastEndpoint: CaptureEndpoint?
    var squareCap: Bool?
    var sharpJoin: Bool?
    var smooth: Bool?
    var multiply: Bool?
    var area: CaptureArea?
    var redaction: CaptureRedaction?
    var pixelStrength: CGFloat?
    var blurStrength: CGFloat?
    var text: CaptureTextStyle?
    var numberFormat: CaptureNumberFormat?
    var badge: CaptureBadge?
    var numberValue: Int?
    var foreground: CaptureColor?
    var numberScale: CGFloat?
    var arrowScale: CGFloat?
    var note: String?
    var notePoint: CGPoint?
    var noteSize: CGFloat?
    var noteHorizontal: Bool?
    var noteGuide: Bool?
    var pointer: CGPoint?
    var magnification: CGFloat?
    var link: CaptureMagnifierLink?
    var sampleMarks: Bool?
    var pixelated: Bool?
    var shadow: Bool?
    var watermarkPosition: CaptureWatermarkPosition?
    var gap: CGFloat?
    var watermarkAngle: CGFloat?
    var timestamp: Date?
    var targetID: String?

    // Keep the chosen colors on the canvas and archived marks only.
    var preferenceStyle: Self {
        var style = self
        style.color = nil
        style.foreground = nil
        style.text?.outlineColor = nil
        if let background = style.text?.background {
            style.text?.background = CaptureColor(.black.withAlphaComponent(background.alpha))
        }
        return style
    }

    // Archived highlights without an explicit alpha were drawn at 35%.
    var highlightAlpha: CGFloat { alpha == nil ? 0.35 : inkAlpha }
    var inkAlpha: CGFloat { min(1, max(0, alpha ?? 1)) }
    var corner: CGFloat { max(0, radius ?? 0) }
    var textStyle: CaptureTextStyle {
        get { text ?? CaptureTextStyle() }
        set { text = newValue }
    }
}

struct CaptureImageEffect: Codable, Equatable {
    var kind = CaptureOutputEffect.none
    var strength: CGFloat = 12
    var color = CaptureColor(NSColor.black.withAlphaComponent(0.55))

    func outset(in bounds: CGRect) -> CGFloat {
        guard kind == .shadow else { return 0 }
        return max(1, min(100, strength)) * min(bounds.width, bounds.height) / 300 * 2
    }
}

enum CaptureReediting: Int, CaptureStyleOption {
    case enabled, justCreated, disabled, textOnly
    var title: String { ["启用", "仅刚绘制的标注", "关闭", "仅文字可用"][rawValue] }
}

struct CaptureAnnotationPreferences: Codable {
    var styles: [MarkupTool: CaptureStyle] = [:]
    var sizes: [MarkupTool: Int] = [:]
    var palette: [CaptureColor]?
    var highlighterPalette: [CaptureColor]?
    var highlightBlendVersion: Int? = 1
    var groups: [[MarkupTool]]?
    var shortcuts: [MarkupTool: UInt16]?
    var lastTool: MarkupTool?
    var rememberScreenshotTool = false
    var rememberPinTool = false
    var rememberGroupTool = false
    var scrollAdjusts = true
    var quickMark = true
    var quickPadding: CGFloat = 0
    var reediting = CaptureReediting.enabled
    var eraseReediting = false
    var showBend = true
    var arrowNoteOnDoubleClick = true
    var showShapeControls = true
    var angles: CGFloat = 0
    var highlightSnap = false
    var pencilCursor: Int?
    var pencilMax: Int?
    var allowOutside = false
    var fillNumberGaps = true
    var startAtZero = false
    var globalCount = false
    var nextNumbers: [CaptureNumberFormat: Int] = [:]
    var autoPrivacy = true
    var syncRedactions = true
    var automaticWatermark = false
    var watermark = ""
    var imageEffect: CaptureImageEffect?

    var highlightStyle: CaptureStyle {
        var style = styles[.highlight] ?? CaptureStyle()
        if style.alpha == nil { style.alpha = 0.55 }
        return style
    }

    mutating func migrateHighlightBlend() {
        guard highlightBlendVersion == nil else { return }
        // The old brush stored multiply=true even when only its color was changed.
        styles[.highlight]?.multiply = false
        highlightBlendVersion = 1
    }

    @MainActor static var current: Self = {
        guard let data = UserDefaults.standard.data(forKey: "CaptureAnnotationPreferences"),
              var value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        value.styles = value.styles.mapValues(\.preferenceStyle)
        value.migrateHighlightBlend()
        return value
    }() {
        didSet {
            if let data = try? JSONEncoder().encode(current) {
                UserDefaults.standard.set(data, forKey: "CaptureAnnotationPreferences")
            }
        }
    }
}
