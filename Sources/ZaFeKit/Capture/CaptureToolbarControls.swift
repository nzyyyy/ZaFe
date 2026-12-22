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
final class CaptureToolGroup: NSStackView {
    let main: CaptureToolbarButton
    let dropdown: CaptureToolbarButton
    var isExpanded = false {
        didSet {
            dropdown.setIcon(isExpanded ? "chevron.up" : "chevron.down", title: dropdown.toolTip ?? "")
            dropdown.setAccessibilityExpanded(isExpanded)
            refresh()
        }
    }

    init(main: CaptureToolbarButton, dropdown: CaptureToolbarButton) {
        self.main = main
        self.dropdown = dropdown
        super.init(frame: .zero)
        alignment = .centerY
        spacing = 0
        main.usesSoftHover = true
        addArrangedSubview(main)
        addArrangedSubview(dropdown)
        dropdown.setAccessibilityExpanded(false)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    fileprivate func refresh() {
        let theme = main.workspaceTheme
        dropdown.contentTintColor = main.isChosen || isExpanded ? theme.nsAccent
            : theme.nsInk.withAlphaComponent(dropdown.isHovered ? 1 : 0.75)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let selected = main.isChosen || isExpanded
        guard selected || main.hoverOpacity > 0 else { return }
        let theme = main.workspaceTheme
        let rect = bounds.insetBy(dx: 0.5, dy: 4)
        let radius = selected ? theme.buttonRadius : 6
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        (selected ? theme.nsSelection : theme.nsInk.withAlphaComponent(main.hoverOpacity)).setFill()
        path.fill()
        if selected {
            theme.nsAccent.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }
}

@MainActor
final class CaptureToolbarButton: NSButton {
    private let buttonSize: CGSize
    private let iconSize: CGFloat
    private let showsTitle: Bool
    private let run: (CaptureToolbarButton) -> Void
    private var tracking: NSTrackingArea?
    fileprivate private(set) var isHovered = false
    var usesSoftHover = false {
        didSet { animations[#keyPath(CaptureToolbarButton.hoverOpacity)] = CABasicAnimation() }
    }
    @objc dynamic private(set) var hoverOpacity: CGFloat = 0 {
        didSet { (toolGroup ?? self as NSView).needsDisplay = true }
    }
    private var toolGroup: CaptureToolGroup? { superview as? CaptureToolGroup }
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

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        isHovered = hovered
        toolGroup?.refresh()
        updateHover(pressed: false)
    }

    override func mouseDown(with event: NSEvent) {
        updateHover(pressed: isEnabled)
        defer { updateHover(pressed: false) }
        super.mouseDown(with: event)
    }

    private func updateHover(pressed: Bool) {
        // Both halves drive one background so crossing the seam keeps the same tint.
        let owner = toolGroup?.main ?? self
        guard owner.usesSoftHover else { needsDisplay = true; return }
        let hovered = owner.isHovered || toolGroup?.dropdown.isHovered == true
        let opacity: CGFloat = pressed ? 0.12 : hovered ? 0.06 : 0
        guard window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            owner.hoverOpacity = opacity
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = pressed ? 0 : 0.1
            owner.animator().hoverOpacity = opacity
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    override func draw(_ dirtyRect: NSRect) {
        if let toolGroup {
            // Move the glyphs inward without shrinking either hit target.
            NSGraphicsContext.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.translateX(by: self === toolGroup.main ? 2 : -2, yBy: 0)
            transform.concat()
            super.draw(dirtyRect)
            NSGraphicsContext.restoreGraphicsState()
            return
        }
        let inlineSelection = isChosen && swatch == nil
        let hovered = usesSoftHover ? hoverOpacity > 0 : isHovered || isHighlighted
        if isProminent || inlineSelection || (hovered && !isChosen) {
            let fill = isProminent ? workspaceTheme.nsBrand
                : inlineSelection ? workspaceTheme.nsSelection
                : usesSoftHover ? workspaceTheme.nsInk.withAlphaComponent(hoverOpacity) : workspaceTheme.nsSurface
            fill.setFill()
            let inset: CGFloat = 4
            let size = CGSize(width: buttonSize.width - (buttonSize.width == buttonSize.height ? 2 * inset : 0),
                              height: buttonSize.height - 2 * inset)
            let background = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                    width: size.width, height: size.height)
            let radius = usesSoftHover && !inlineSelection ? 6 : workspaceTheme.buttonRadius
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
        toolGroup?.refresh()
        needsDisplay = true
    }

    @objc private func press() { run(self) }
}
