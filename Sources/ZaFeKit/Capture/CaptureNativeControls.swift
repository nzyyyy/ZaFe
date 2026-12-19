import AppKit
import SwiftUI

/// Shared appearance and formatting for the native capture accessory controls.
extension WorkspaceTheme {
    var nsCanvas: NSColor { palette?.canvas ?? .windowBackgroundColor }
    var nsSurface: NSColor { palette?.surface ?? .windowBackgroundColor }
    var nsInk: NSColor { palette?.ink ?? .labelColor }
    var nsMuted: NSColor { palette?.muted ?? .secondaryLabelColor }
    var nsLine: NSColor { palette?.line ?? .separatorColor }
    var nsAccent: NSColor { palette?.accent ?? .controlAccentColor }
    var nsSelection: NSColor { palette?.selection ?? .selectedControlColor }
    var nsOnAccent: NSColor { palette?.onAccent ?? .white }

    var nsChrome: NSColor {
        switch self {
        case .comic: Palette.color(0xffda56)
        case .geometry: nsAccent
        case .paper, .collage: nsCanvas
        case .pixel, .blueprint, .deco, .graphite: palette?.rail ?? .windowBackgroundColor
        case .native: nsSurface
        }
    }

    var nsChromeInk: NSColor {
        switch self {
        case .geometry: .white
        case .deco: nsAccent
        default: nsInk
        }
    }

    /// Outer stroke width shared by pin windows and the capture panels.
    var frameBorderWidth: CGFloat {
        switch self {
        case .comic, .pixel, .geometry: 2
        case .deco: 3
        default: 1
        }
    }

    var controlRadius: CGFloat {
        switch self {
        case .native: 999
        case .paper: 2
        case .graphite: 4
        case .comic, .geometry: 0
        case .pixel: 0
        case .collage: 2
        case .blueprint, .deco: 1
        }
    }

    var dangerColor: Color { Color(nsColor: nsDanger) }

    var nsDanger: NSColor {
        switch self {
        case .graphite: Palette.color(0xffb3b2)
        case .pixel: Palette.color(0xffadc7)
        case .blueprint: Palette.color(0xffb8ae)
        case .deco: Palette.color(0xffb3a2)
        default: .systemRed
        }
    }
}

/// Mini/icon buttons used by the capture accessory windows, matching the product button states.
struct CaptureControlButtonStyle: ButtonStyle {
    enum Kind { case mini, icon }
    var kind: Kind = .mini
    var prominent = false
    var selected = false
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    private var active: Bool { prominent || selected }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: theme.controlRadius) }

    func makeBody(configuration: Configuration) -> some View {
        let background: Color = active ? theme.accent : (hovered || configuration.isPressed ? theme.selection : theme.canvas)
        let border: Color = active ? theme.accent : ([.comic, .geometry].contains(theme) ? theme.ink : theme.line)
        return configuration.label
            .font(.system(size: 12, weight: active || theme == .comic ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(active ? Color(nsColor: theme.palette?.onAccent ?? .white) : theme.ink)
            .padding(.horizontal, kind == .icon ? 0 : 8)
            .frame(width: kind == .icon ? 32 : nil)
            .frame(minHeight: kind == .icon ? 32 : 28)
            .background(background, in: shape)
            .overlay {
                shape.strokeBorder(border, style: StrokeStyle(lineWidth: theme == .deco ? 2 : 1,
                                                              dash: theme == .blueprint ? [3, 2] : []))
            }
            .overlay {
                if theme.hasHardShadow && !configuration.isPressed && !active {
                    shape.strokeBorder(theme == .comic ? theme.ink : Color(nsColor: WorkspaceTheme.Palette.color(0xbca686)),
                                       lineWidth: 1).offset(x: 1.5, y: 1.5)
                }
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.54)
            .onHover { hovered = $0 }
    }
}

enum CaptureTimeFormat {
    static func clock(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(0, seconds) : 0
        let whole = max(0, Int(floor(value)))
        return String(format: "%02d:%02d", whole / 60, whole % 60)
    }

    static func precise(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(0, seconds) : 0
        let ticks = max(0, Int((value * 100).rounded()))
        let whole = ticks / 100
        let time = String(format: "%02d:%02d", whole / 60, whole % 60)
        let hundredths = ticks % 100
        return hundredths == 0 ? time : time + String(format: ".%02d", hundredths)
    }
}

/// Decorative overlays (drop feedback) must not intercept drags or clicks meant for the window.
@MainActor
final class NonInteractiveHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}


/// AppKit mini button used by the native recording/playback accessory bars.
@MainActor
final class CaptureBarButton: NSButton {
    var workspaceTheme: WorkspaceTheme = .native {
        didSet {
            applyTheme()
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    private let prominent: Bool
    private var iconSymbol: String?
    private var handler: (() -> Void)?
    private var hovered = false
    private var tracking: NSTrackingArea?

    init(title: String, symbol: String? = nil, prominent: Bool = false, action: @escaping () -> Void) {
        self.prominent = prominent
        iconSymbol = symbol
        handler = action
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        imagePosition = symbol == nil ? .noImage : .imageLeading
        imageScaling = .scaleNone
        setButtonType(.momentaryChange)
        target = self
        self.action = #selector(press)
        setAccessibilityLabel(title)
        toolTip = title
        applyTheme()
    }

    required init?(coder: NSCoder) { nil }

    func setTitle(_ title: String, symbol: String? = nil) {
        guard self.title != title || iconSymbol != symbol else { return }
        self.title = title
        iconSymbol = symbol
        setAccessibilityLabel(title)
        toolTip = title
        applyTheme()
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1 : 0.54
            needsDisplay = true
        }
    }

    override var intrinsicContentSize: NSSize {
        let height: CGFloat = 28
        let attributes = titleAttributes
        let text = (title as NSString).size(withAttributes: attributes)
        if iconSymbol == nil && title.isEmpty { return NSSize(width: 32, height: 32) }
        let icon: CGFloat = iconSymbol == nil ? 0 : 14 + (title.isEmpty ? 0 : 5)
        return NSSize(width: ceil(max(30, text.width + icon + 16)), height: height)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func press() { handler?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let radius = min(workspaceTheme.controlRadius, bounds.height / 2)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        let active = prominent
        let fill = active ? workspaceTheme.nsAccent
            : (hovered || isHighlighted ? workspaceTheme.nsSelection : workspaceTheme.nsCanvas)
        fill.setFill()
        shape.fill()
        let border = active ? workspaceTheme.nsAccent
            : ([.comic, .geometry].contains(workspaceTheme) ? workspaceTheme.nsInk : workspaceTheme.nsLine)
        border.setStroke()
        shape.lineWidth = workspaceTheme == .deco ? 2 : 1
        if workspaceTheme == .blueprint { shape.setLineDash([3, 2], count: 2, phase: 0) }
        shape.stroke()
        super.draw(dirtyRect)
    }

    private var titleAttributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.systemFont(ofSize: 12, weight: prominent || workspaceTheme == .comic ? .semibold : .medium),
            .foregroundColor: prominent ? workspaceTheme.nsOnAccent : workspaceTheme.nsInk,
        ]
    }

    private func applyTheme() {
        font = .systemFont(ofSize: 12, weight: prominent || workspaceTheme == .comic ? .semibold : .medium)
        attributedTitle = NSAttributedString(string: title, attributes: titleAttributes)
        contentTintColor = prominent ? workspaceTheme.nsOnAccent : workspaceTheme.nsInk
        if let iconSymbol {
            image = NSImage(systemSymbolName: iconSymbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            image?.isTemplate = true
        } else {
            image = nil
        }
        alphaValue = isEnabled ? 1 : 0.54
        needsDisplay = true
    }
}
