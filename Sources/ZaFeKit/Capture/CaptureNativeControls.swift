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

    var nsBrand: NSColor { color(0x292530, 0xe3f678) }
    var nsChrome: NSColor { nsCanvas }
    var nsChromeInk: NSColor { nsInk }
    var frameBorderWidth: CGFloat { 1 }
    var controlRadius: CGFloat { 9 }
    var dangerColor: Color { Color(nsColor: nsDanger) }
    var nsDanger: NSColor { color(0xb33242, 0xffadb5) }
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
        let background: Color = active ? theme.brand : (hovered || configuration.isPressed ? theme.selection : theme.canvas)
        let border: Color = active ? theme.brand : theme.line
        return configuration.label
            .font(.system(size: 12, weight: active ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(active ? Color(nsColor: theme.palette?.onAccent ?? .white) : theme.ink)
            .padding(.horizontal, kind == .icon ? 0 : 8)
            .frame(width: kind == .icon ? 32 : nil)
            .frame(minHeight: kind == .icon ? 32 : 28)
            .background(background, in: shape)
            .overlay {
                shape.strokeBorder(border, lineWidth: 1)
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

    private var iconWidth: CGFloat { image == nil ? 0 : 14 + 5 }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(attributedTitle.size().width) + iconWidth + 22, height: 28)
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
        let fill = active ? workspaceTheme.nsBrand
            : (hovered || isHighlighted ? workspaceTheme.nsSelection : workspaceTheme.nsCanvas)
        fill.setFill()
        shape.fill()
        let border = active ? workspaceTheme.nsBrand
            : workspaceTheme.nsLine
        border.setStroke()
        shape.lineWidth = 1
        shape.stroke()
        let text = attributedTitle
        let size = text.size()
        let x = floor(bounds.midX - (ceil(size.width) + iconWidth) / 2)
        if let image, let context = NSGraphicsContext.current?.cgContext {
            let rect = CGRect(x: x, y: bounds.midY - 7, width: 14, height: 14)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            contentTintColor?.setFill()
            rect.fill(using: .sourceIn)
            context.endTransparencyLayer()
        }
        text.draw(at: CGPoint(x: x + iconWidth, y: floor(bounds.midY - size.height / 2)))
    }

    private var titleAttributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.systemFont(ofSize: 12, weight: prominent ? .semibold : .medium),
            .foregroundColor: prominent ? workspaceTheme.nsOnAccent : workspaceTheme.nsInk,
        ]
    }

    private func applyTheme() {
        font = .systemFont(ofSize: 12, weight: prominent ? .semibold : .medium)
        attributedTitle = NSAttributedString(string: title, attributes: titleAttributes)
        contentTintColor = prominent ? workspaceTheme.nsOnAccent : workspaceTheme.nsInk
        if let iconSymbol {
            image = FoldIcon.image(iconSymbol, size: 14)
            image?.isTemplate = true
        } else {
            image = nil
        }
        alphaValue = isEnabled ? 1 : 0.54
        needsDisplay = true
    }
}
