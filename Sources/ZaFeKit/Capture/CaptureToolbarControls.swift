import AppKit

@MainActor
final class CaptureToolbarSurface: NSView {
    private let glass = NSGlassEffectView()
    private let radius: CGFloat
    private var theme: WorkspaceTheme = .native
    var liquidGlassEnabled: Bool {
        didSet { applyTheme(theme) }
    }

    init(radius: CGFloat, glass enabled: Bool = false) {
        self.radius = radius
        liquidGlassEnabled = enabled
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        glass.cornerRadius = radius
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
        applyTheme(.native)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ theme: WorkspaceTheme) {
        self.theme = theme
        glass.isHidden = !liquidGlassEnabled || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        layer?.cornerRadius = radius
        layer?.borderWidth = 1
        layer?.borderColor = theme.nsLine.cgColor
        layer?.backgroundColor = theme.nsCanvas.withAlphaComponent(glass.isHidden ? 1 : 0.68).cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme(theme)
    }
}

@MainActor
final class CaptureToolbarButton: NSButton {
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
        image = symbol.flatMap { FoldIcon.image($0, size: iconSize) }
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
        let inlineSelection = isChosen && swatch == nil
        if isProminent || inlineSelection || ((isHovered || isHighlighted) && !isChosen) {
            let fill = isProminent ? workspaceTheme.nsBrand
                : inlineSelection ? workspaceTheme.nsSelection : workspaceTheme.nsSurface
            fill.setFill()
            let inset: CGFloat = 4
            let size = CGSize(width: buttonSize.width - (buttonSize.width == buttonSize.height ? 2 * inset : 0),
                              height: buttonSize.height - 2 * inset)
            let background = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                    width: size.width, height: size.height)
            let radius = workspaceTheme.buttonRadius
            let path = NSBezierPath(roundedRect: background, xRadius: radius, yRadius: radius)
            path.fill()
            if inlineSelection {
                workspaceTheme.nsAccent.setStroke()
                path.lineWidth = 1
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
            workspaceTheme.nsInk.withAlphaComponent(isChosen ? 1 : 0.4).setStroke()
            NSBezierPath(ovalIn: circle.insetBy(dx: isChosen ? -2.5 : 0, dy: isChosen ? -2.5 : 0)).stroke()
        }
    }

    private func updateTint() {
        contentTintColor = isProminent ? workspaceTheme.nsOnAccent
            : isChosen ? workspaceTheme.nsAccent : workspaceTheme.nsInk
        needsDisplay = true
    }

    @objc private func press() { run(self) }
}
