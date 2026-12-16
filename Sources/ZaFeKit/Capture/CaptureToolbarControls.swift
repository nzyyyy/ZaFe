import AppKit

@MainActor
final class CaptureToolbarSurface: NSView {
    private let glass = NSVisualEffectView()
    private let radius: CGFloat
    private let usesPrototypeChrome: Bool
    private var theme: WorkspaceTheme = .native
    var usesLightChrome: Bool { usesPrototypeChrome && theme == .native }

    init(radius: CGFloat, usesPrototypeChrome: Bool = false) {
        self.radius = radius
        self.usesPrototypeChrome = usesPrototypeChrome
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        glass.material = .hudWindow
        glass.blendingMode = .withinWindow
        glass.state = .active
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
        applyTheme(.native)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ theme: WorkspaceTheme) {
        self.theme = theme
        let palette = theme.palette
        glass.isHidden = usesPrototypeChrome || palette != nil
        if usesPrototypeChrome {
            // Keep one backing layer from the first frame. Match .capture-tools in app.css.
            let color = WorkspaceTheme.Palette.color
            let style: (fill: NSColor, edge: NSColor, width: CGFloat, radius: CGFloat) = switch theme {
            case .native: (color(0xf6f8ff).withAlphaComponent(0.91), color(0xf5f8ff).withAlphaComponent(201/255), 1, 19)
            case .paper: (color(0xfffbf1), color(0xdbd0b9), 1, 3)
            case .graphite: (color(0x222835), color(0x536079), 1, 7)
            case .comic: (color(0xfffdf3), color(0x221e25), 2, 1)
            case .pixel: (color(0x28223d), color(0xa789e4), 2, 0)
            case .geometry: (color(0xfffefa), color(0x191b26), 2, 0)
            case .collage: (color(0xfff9ea), color(0x5a4d42), 1, 2)
            case .blueprint: (color(0x1c3a5a), color(0x9cc0e0), 1, 1)
            case .deco: (color(0x22302b), color(0xad955a), 1, 2)
            }
            layer?.cornerRadius = style.radius
            layer?.borderWidth = style.width
            layer?.borderColor = style.edge.cgColor
            layer?.backgroundColor = style.fill.cgColor
            return
        }
        layer?.cornerRadius = palette == nil ? radius : theme.panelRadius
        layer?.borderWidth = theme == .deco || theme == .comic ? 2 : 1
        layer?.borderColor = (palette?.line ?? NSColor.white.withAlphaComponent(0.15)).cgColor
        layer?.backgroundColor = (palette?.surface ?? NSColor(srgbRed: 0.13, green: 0.15, blue: 0.19, alpha: 0.9)).cgColor
    }
}

@MainActor
final class CaptureToolbarButton: NSButton {
    private static let accent = NSColor(srgbRed: 0.47, green: 0.74, blue: 1, alpha: 1)
    private let buttonSize: CGSize
    private let iconSize: CGFloat
    private let showsTitle: Bool
    private let run: (CaptureToolbarButton) -> Void
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private var preview: NSImage?
    var workspaceTheme: WorkspaceTheme = .native { didSet { updateTint() } }
    var swatch: NSColor? { didSet { needsDisplay = true } }
    var isChosen = false { didSet { updateTint(); setAccessibilityValue(isChosen ? 1 : 0) } }
    var isProminent = false { didSet { updateTint() } }

    override var intrinsicContentSize: NSSize { buttonSize }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    private var usesLightChrome: Bool {
        var ancestor = superview
        while let view = ancestor {
            if let surface = view as? CaptureToolbarSurface { return surface.usesLightChrome }
            ancestor = view.superview
        }
        return false
    }

    private static let prototypeAccent = NSColor(srgbRed: 52/255, green: 74/255, blue: 147/255, alpha: 1)

    init(_ title: String, symbol: String? = nil, iconSize: CGFloat = 19, width: CGFloat = 38, height: CGFloat = 38,
         showsTitle: Bool = false, action: @escaping (CaptureToolbarButton) -> Void) {
        buttonSize = CGSize(width: width, height: height)
        self.iconSize = iconSize
        self.showsTitle = showsTitle
        run = action
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: height),
        ])
        self.title = ""
        isBordered = false
        imagePosition = showsTitle ? .imageLeft : .imageOnly
        if showsTitle { font = .systemFont(ofSize: 12, weight: .medium) }
        imageScaling = .scaleNone
        target = self
        self.action = #selector(press)
        setIcon(symbol, title: title)
        updateTint()
    }

    required init?(coder: NSCoder) { nil }

    func setIcon(_ symbol: String?, title: String) {
        preview = nil
        image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }?
            .withSymbolConfiguration(.init(pointSize: iconSize, weight: .medium))
        image?.isTemplate = true
        if showsTitle { self.title = title }
        setAccessibilityLabel(title)
        toolTip = title
    }

    func setPreview(_ preview: NSImage?, title: String) {
        setIcon(nil, title: title)
        self.preview = preview
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    override func draw(_ dirtyRect: NSRect) {
        let palette = workspaceTheme.palette
        let light = usesLightChrome
        let accent = light ? Self.prototypeAccent : Self.accent
        let inlineSelection = isChosen && swatch == nil && (palette != nil || buttonSize.height == 29)
        if isProminent || inlineSelection || ((isHovered || isHighlighted) && !isChosen) {
            let fill = isProminent ? palette?.accent ?? accent.blended(withFraction: isHovered ? 0.30 : 0.15, of: .white) ?? accent
                : inlineSelection ? palette?.selection ?? accent.withAlphaComponent(0.17)
                : palette?.control ?? (light ? NSColor.black : .white).withAlphaComponent(0.12)
            fill.setFill()
            let inset: CGFloat = 4
            let size = CGSize(width: buttonSize.width - (buttonSize.width == buttonSize.height ? 2 * inset : 0),
                              height: buttonSize.height - 2 * inset)
            let background = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                    width: size.width, height: size.height)
            let radius = palette == nil ? 7 : workspaceTheme.buttonRadius
            let path = NSBezierPath(roundedRect: background, xRadius: radius, yRadius: radius)
            path.fill()
            if let palette, inlineSelection {
                palette.accent.setStroke()
                path.lineWidth = workspaceTheme == .deco ? 2 : 1
                if workspaceTheme == .blueprint { path.setLineDash([3, 2], count: 2, phase: 0) }
                path.stroke()
            }
        }
        super.draw(dirtyRect)
        if let preview {
            let rect = CGRect(x: 4 + (52 - preview.size.width) / 2, y: bounds.midY - preview.size.height / 2,
                              width: preview.size.width, height: preview.size.height)
            preview.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            CaptureStylePreview(workspaceTheme).symbol("chevron.down")?.draw(
                in: CGRect(x: bounds.maxX - 13, y: bounds.midY - 4, width: 8, height: 8),
                from: .zero, operation: .sourceOver, fraction: 0.64, respectFlipped: true, hints: nil)
        }
        if let swatch {
            let circle = CGRect(x: bounds.midX - 7, y: bounds.midY - 7, width: 14, height: 14)
            swatch.setFill()
            NSBezierPath(ovalIn: circle).fill()
            (palette?.ink ?? .white).withAlphaComponent(isChosen ? 1 : 0.4).setStroke()
            NSBezierPath(ovalIn: circle.insetBy(dx: isChosen ? -2.5 : 0, dy: isChosen ? -2.5 : 0)).stroke()
        }
    }

    private func updateTint() {
        let palette = workspaceTheme.palette
        let light = usesLightChrome
        contentTintColor = isProminent ? palette?.onAccent ?? (light ? .white : .black)
            : isChosen ? palette?.ink ?? (light ? Self.prototypeAccent : Self.accent) : palette?.ink ?? (light ? .black : .white)
        needsDisplay = true
    }

    @objc private func press() { run(self) }
}
