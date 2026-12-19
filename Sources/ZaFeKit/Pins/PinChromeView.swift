import AppKit

/// Native title bar for pin windows: themed header, live source metadata and the menu/close actions.
@MainActor
final class PinChromeView: NSView {
    var onMenu: (() -> Void)?
    var onClose: (() -> Void)?
    var theme: WorkspaceTheme = .native {
        didSet { if theme != oldValue { applyTheme() } }
    }

    private let headingIcon = NSImageView()
    private let headingLabel = NSTextField(labelWithString: "")
    private let sourceIcon = NSImageView()
    private let sourceLabel = NSTextField(labelWithString: "")
    private let menuButton = PinChromeButton()
    private let closeButton = PinChromeButton()
    private var passesMouse = false
    private var live = false
    private var appName = ""
    private var sourceTitle = ""
    private var lastIconPNG = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        headingIcon.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        headingIcon.image?.isTemplate = true
        headingIcon.imageScaling = .scaleProportionallyUpOrDown
        headingIcon.setAccessibilityElement(false)
        sourceIcon.imageScaling = .scaleProportionallyUpOrDown
        sourceIcon.setAccessibilityElement(false)
        for label in [headingLabel, sourceLabel] {
            label.isEditable = false
            label.isSelectable = false
            label.isBordered = false
            label.drawsBackground = false
            label.lineBreakMode = .byTruncatingTail
            label.usesSingleLineMode = true
            label.cell?.truncatesLastVisibleLine = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        menuButton.configure(symbol: "ellipsis", label: "贴图菜单") { [weak self] in self?.onMenu?() }
        closeButton.configure(symbol: "xmark", label: "关闭") { [weak self] in self?.onClose?() }
        addSubview(headingIcon)
        addSubview(headingLabel)
        addSubview(sourceIcon)
        addSubview(sourceLabel)
        addSubview(menuButton)
        addSubview(closeButton)
        applyTheme()
    }

    required init?(coder: NSCoder) { nil }

    func update(theme: WorkspaceTheme, passesMouse: Bool, live: Bool, appName: String,
                sourceTitle: String, iconPNG: String) {
        if self.theme != theme { self.theme = theme }
        self.passesMouse = passesMouse
        self.live = live
        self.appName = appName
        self.sourceTitle = sourceTitle
        if lastIconPNG != iconPNG {
            lastIconPNG = iconPNG
            sourceIcon.image = Data(base64Encoded: iconPNG).flatMap { NSImage(data: $0) }
        }
        updateContent()
    }

    func interceptsMouse(at point: CGPoint) -> Bool {
        guard !isHidden else { return false }
        return (!menuButton.isHidden && menuButton.frame.contains(point))
            || (!closeButton.isHidden && closeButton.frame.contains(point))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let hit = super.hitTest(point)
        return hit is NSButton ? hit : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func applyTheme() {
        headingLabel.font = theme == .pixel || theme == .blueprint
            ? .monospacedSystemFont(ofSize: 13, weight: .bold)
            : .systemFont(ofSize: 13, weight: .bold)
        headingLabel.textColor = theme.nsChromeInk
        sourceLabel.font = theme == .pixel || theme == .blueprint
            ? .monospacedSystemFont(ofSize: 12, weight: .semibold)
            : .systemFont(ofSize: 12, weight: .semibold)
        sourceLabel.textColor = theme.nsChromeInk
        headingIcon.contentTintColor = theme.nsChromeInk
        menuButton.workspaceTheme = theme
        closeButton.workspaceTheme = theme
        needsLayout = true
        needsDisplay = true
    }

    private func updateContent() {
        let title = passesMouse ? "鼠标穿透已开启 · 从菜单栏解除" : "桌面贴图"
        let showsHeading = !(live && !passesMouse)
        headingLabel.isHidden = !showsHeading
        headingLabel.stringValue = title
        headingLabel.setAccessibilityLabel(title)
        headingIcon.isHidden = !showsHeading || live
        let showsSource = live && !appName.isEmpty
        sourceLabel.isHidden = !showsSource
        sourceLabel.stringValue = appName
        let tip = sourceTitle.isEmpty ? appName : sourceTitle
        sourceLabel.toolTip = showsSource ? tip : nil
        sourceLabel.setAccessibilityLabel(showsSource ? "来源应用：\(appName)" : "")
        sourceLabel.setAccessibilityValue(tip)
        sourceIcon.isHidden = !showsSource || sourceIcon.image == nil
        sourceIcon.toolTip = showsSource ? tip : nil
        menuButton.isHidden = passesMouse
        closeButton.isHidden = passesMouse || live
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let border = theme.frameBorderWidth
        let header = headerRect
        guard header.height > 0, header.width > 0 else { return }
        let buttonY = header.minY + (header.height - 32) / 2
        let right = bounds.width - border - 13
        if live || passesMouse {
            closeButton.frame = .zero
        } else {
            closeButton.frame = CGRect(x: right - 32, y: buttonY, width: 32, height: 32)
        }
        if passesMouse {
            menuButton.frame = .zero
        } else if live {
            menuButton.frame = CGRect(x: right - 32, y: buttonY, width: 32, height: 32)
        } else {
            menuButton.frame = CGRect(x: closeButton.frame.minX - 11 - 32, y: buttonY, width: 32, height: 32)
        }
        let rightLimit = passesMouse ? bounds.width - 13 : menuButton.frame.minX - 8
        let textHeight: CGFloat = 20
        let textY = header.minY + (header.height - textHeight) / 2
        var cursor: CGFloat = 59
        if !headingLabel.isHidden {
            if !headingIcon.isHidden {
                headingIcon.frame = CGRect(x: cursor, y: header.minY + (header.height - 16) / 2, width: 16, height: 16)
                cursor += 16 + 7
            } else {
                headingIcon.frame = .zero
            }
            // Keep room for the source even when the pass-through hint is long.
            let sourceSpace: CGFloat = sourceLabel.isHidden ? 0 : 11 + (sourceIcon.isHidden ? 0 : 23) + 60
            let available = max(0, rightLimit - cursor - sourceSpace)
            if passesMouse {
                let hint = available < 202 ? "穿透中 · 菜单栏解除" : "鼠标穿透已开启 · 从菜单栏解除"
                if headingLabel.stringValue != hint { headingLabel.stringValue = hint }
            }
            let width = min(ceil(headingLabel.intrinsicContentSize.width) + 8, available)
            headingLabel.frame = CGRect(x: cursor, y: textY, width: width, height: textHeight)
            cursor += width + (sourceLabel.isHidden ? 0 : 11)
        } else {
            headingIcon.frame = .zero
            headingLabel.frame = .zero
        }
        if !sourceLabel.isHidden {
            if !sourceIcon.isHidden {
                let side: CGFloat = 18
                sourceIcon.frame = CGRect(x: cursor, y: header.minY + (header.height - side) / 2, width: side, height: side)
                cursor += side + 5
            } else {
                sourceIcon.frame = .zero
            }
            sourceLabel.frame = CGRect(x: cursor, y: textY, width: max(0, rightLimit - cursor), height: textHeight)
        } else {
            sourceIcon.frame = .zero
            sourceLabel.frame = .zero
        }
    }

    private var headerRect: CGRect {
        let border = theme.frameBorderWidth
        return CGRect(x: border, y: bounds.height - border - 49,
                      width: max(0, bounds.width - 2 * border), height: 49)
    }

    private var borderColor: NSColor {
        switch theme {
        case .native: NSColor.white.withAlphaComponent(0.78)
        case .comic, .geometry: theme.nsInk
        case .pixel: WorkspaceTheme.Palette.color(0xa789e4)
        case .collage: WorkspaceTheme.Palette.color(0x5a4d42)
        case .blueprint: WorkspaceTheme.Palette.color(0x9cc0e0)
        case .deco: WorkspaceTheme.Palette.color(0xad955a)
        case .paper, .graphite: theme.nsLine
        }
    }

    private var separatorColor: NSColor {
        switch theme {
        case .comic, .geometry: theme.nsInk
        case .pixel: WorkspaceTheme.Palette.color(0xa789e4)
        case .blueprint: WorkspaceTheme.Palette.color(0x8bb0d4)
        case .deco: WorkspaceTheme.Palette.color(0xad955a)
        default: theme.nsLine
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let border = theme.frameBorderWidth
        let header = headerRect
        guard header.width > 0, header.height > 0 else { return }
        theme.nsChrome.setFill()
        header.fill()
        separatorColor.setFill()
        if theme == .deco {
            NSRect(x: header.minX, y: header.minY, width: header.width, height: 1).fill()
            NSRect(x: header.minX, y: header.minY + 2, width: header.width, height: 1).fill()
        } else {
            let height: CGFloat = theme == .comic || theme == .pixel || theme == .geometry ? 2 : 1
            NSRect(x: header.minX, y: header.minY, width: header.width, height: height).fill()
        }
        borderColor.setStroke()
        if theme == .deco {
            for inset in [CGFloat(0.5), 2.5] {
                let path = NSBezierPath(rect: bounds.insetBy(dx: inset, dy: inset))
                path.lineWidth = 1
                path.stroke()
            }
        } else {
            let path = NSBezierPath(rect: bounds.insetBy(dx: border / 2, dy: border / 2))
            path.lineWidth = border
            if theme == .collage || theme == .blueprint { path.setLineDash([3, 3], count: 2, phase: 0) }
            path.stroke()
        }
    }
}

@MainActor
private final class PinChromeButton: NSButton {
    var workspaceTheme: WorkspaceTheme = .native { didSet { updateTint(); needsDisplay = true } }
    private var handler: (() -> Void)?
    private var hovered = false
    private var tracking: NSTrackingArea?

    func configure(symbol: String, label: String, action: @escaping () -> Void) {
        title = ""
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        image?.isTemplate = true
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        isBordered = false
        target = self
        self.action = #selector(press)
        handler = action
        setAccessibilityLabel(label)
        toolTip = label
        updateTint()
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
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1),
                                 xRadius: min(workspaceTheme.controlRadius, 16),
                                 yRadius: min(workspaceTheme.controlRadius, 16))
        let fill = hovered || isHighlighted ? workspaceTheme.nsSelection : workspaceTheme.nsCanvas
        fill.setFill()
        shape.fill()
        workspaceTheme.nsLine.setStroke()
        shape.lineWidth = 1
        shape.stroke()
        super.draw(dirtyRect)
    }

    private func updateTint() {
        contentTintColor = workspaceTheme.nsInk
        needsDisplay = true
    }
}
