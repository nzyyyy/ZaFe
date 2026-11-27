import AppKit

@MainActor
final class CaptureToolbar: NSView {
    weak var canvas: CaptureCanvas? { didSet { refreshTool() } }
    var onCommand: ((CaptureCommand) -> Void)?
    var onCancel: (() -> Void)?

    private let bar = NSVisualEffectView()
    private let settings = NSVisualEffectView()
    private let sizeBadge = NSVisualEffectView()
    private let mainRow = NSStackView()
    private let settingsRow = NSStackView()
    private let pixelLabel = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "粗细")
    private let sizeField = NSTextField(string: "5")
    private let sizeGroup = NSStackView()
    private lazy var highlightShapes = NSSegmentedControl(labels: HighlightShape.allCases.map(\.title), trackingMode: .selectOne,
                                                         target: self, action: #selector(changeHighlightShape))
    private var sizes: [MarkupTool: Int] = [
        .rectangle: 3, .ellipse: 3, .pencil: 5, .highlight: 16, .arrow: 5, .text: 24, .number: 24,
    ]
    private var selection = CGRect.zero
    private var toolButtons: [(button: CaptureToolbarButton, tool: MarkupTool)] = []
    private var swatches: [CaptureToolbarButton] = []

    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        configure(bar, with: mainRow, radius: 12)
        configure(settings, with: settingsRow, radius: 9)
        configure(sizeBadge, with: pixelLabel, radius: 6)
        pixelLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        pixelLabel.setAccessibilityLabel("选区像素尺寸")
        buildMainRow()
        buildSettings()
        refreshTool()
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    func position(over rect: CGRect, pixels: CGSize) {
        selection = rect
        pixelLabel.stringValue = "\(Int(pixels.width)) × \(Int(pixels.height)) px"
        layoutControls()
    }

    func refreshTool() {
        let tool = canvas?.tool
        for entry in toolButtons { entry.button.isChosen = tool == entry.tool }
        let size = tool.flatMap { sizes[$0] }
        canvas?.toolSize = size.map { CGFloat($0) }
        let isHighlight = tool == .highlight
        highlightShapes.isHidden = !isHighlight
        highlightShapes.selectedSegment = canvas?.highlightShape == .rectangle ? 1 : 0
        sizeGroup.isHidden = isHighlight && canvas?.highlightShape == .rectangle
        settings.isHidden = size == nil && !isHighlight
        let selected = canvas?.selectedAnnotation
        if let size {
            let label = tool == .text ? "字号" : tool == .number ? "大小" : "粗细"
            sizeLabel.stringValue = label
            sizeField.setAccessibilityLabel(label)
            let selectedSize = canvas.flatMap { selected?.configuredSize(in: $0.bounds) }
            sizeField.integerValue = selectedSize.map { Int($0.rounded()) } ?? size
        }
        for (index, button) in swatches.enumerated() { button.isChosen = index == (selected?.color ?? canvas?.color) }
        layoutControls()
    }

    static func frames(in bounds: CGRect, selection: CGRect, bar: CGSize, settings: CGSize,
                       fullScreen: Bool = false) -> (CGRect, CGRect) {
        let margin: CGFloat = 6
        let gap: CGFloat = 8
        let left = bounds.minX + margin
        let top = bounds.minY + margin
        let right = bounds.maxX - margin
        let bottom = bounds.maxY - margin
        let below = selection.maxY + gap
        let above = selection.minY - gap - bar.height
        let barY: CGFloat
        if fullScreen {
            barY = max(top, bottom - bar.height)
        } else if below + bar.height <= bottom {
            barY = below
        } else {
            barY = max(top, min(above, bottom - bar.height))
        }
        let barX = fullScreen
            ? max(left, bounds.midX - bar.width / 2)
            : max(left, min(selection.maxX - bar.width, right - bar.width))
        let main = CGRect(origin: CGPoint(x: barX, y: barY), size: bar)
        let settingsBelow = main.maxY + gap
        let settingsY = settingsBelow + settings.height <= bottom ? settingsBelow : max(top, main.minY - gap - settings.height)
        let settingsX = max(left, min(main.minX, right - settings.width))
        return (main, CGRect(origin: CGPoint(x: settingsX, y: settingsY), size: settings))
    }

    private func layoutControls() {
        guard !selection.isEmpty else { return }
        var available = bounds
        if let window, let screen = window.screen {
            let visible = convert(window.convertFromScreen(screen.visibleFrame), from: nil).intersection(bounds)
            if !visible.isEmpty { available = visible }
        }
        (bar.frame, settings.frame) = Self.frames(in: available, selection: selection,
                                                  bar: mainRow.fittingSize, settings: settingsRow.fittingSize,
                                                  fullScreen: selection == bounds)
        mainRow.frame = bar.bounds
        settingsRow.frame = settings.bounds
        let label = pixelLabel.fittingSize
        let left = available.minX + 6
        let top = available.minY + 6
        sizeBadge.frame = CGRect(x: min(max(left, selection.minX), max(left, available.maxX - label.width - 22)),
                                 y: max(top, min(selection.minY - label.height - 14, available.maxY - label.height - 14)),
                                 width: label.width + 16, height: label.height + 8)
        let controls = settings.isHidden ? bar.frame : bar.frame.union(settings.frame)
        if sizeBadge.frame.intersects(controls) {
            sizeBadge.frame.origin.y = max(top, controls.minY - sizeBadge.frame.height - 6)
            if sizeBadge.frame.intersects(controls) { sizeBadge.frame.origin.y = controls.maxY + 6 }
        }
        pixelLabel.frame = sizeBadge.bounds.insetBy(dx: 8, dy: 4)
    }

    private func configure(_ background: NSVisualEffectView, with content: NSView, radius: CGFloat) {
        background.material = .hudWindow
        background.blendingMode = .withinWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = radius
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 1
        background.layer?.borderColor = NSColor.white.withAlphaComponent(0.15).cgColor
        background.layer?.backgroundColor = NSColor(srgbRed: 0.13, green: 0.15, blue: 0.19, alpha: 0.9).cgColor
        background.addSubview(content)
        addSubview(background)
    }

    private func buildMainRow() {
        mainRow.alignment = .centerY
        mainRow.spacing = 3
        mainRow.edgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6)
        addTool(.rectangle, alternatives: [.ellipse])
        addTool(.pencil, alternatives: [.highlight])
        addTool(.arrow)
        addTool(.text, alternatives: [.number])
        addTool(.mosaic)
        addDivider(to: mainRow)
        mainRow.addArrangedSubview(CaptureToolbarButton("撤销 (⌘Z)", symbol: "arrow.uturn.backward") { [weak self] _ in
            self?.canvas?.editHistory(redo: false)
        })
        mainRow.addArrangedSubview(commandButton("识别文字 (⇧C)", symbol: "text.viewfinder", command: .ocr))
        mainRow.addArrangedSubview(commandButton("贴图 (⌘T)", symbol: "pin", command: .pin))
        mainRow.addArrangedSubview(CaptureToolbarButton("更多操作", symbol: "ellipsis") { [weak self] button in
            self?.showMore(from: button)
        })
        addDivider(to: mainRow)
        mainRow.addArrangedSubview(commandButton("保存到本地 (⌘S)", symbol: "arrow.down.to.line", command: .save))
        mainRow.addArrangedSubview(CaptureToolbarButton("退出截图 (Esc)", symbol: "xmark", iconSize: 21) { [weak self] _ in
            self?.onCancel?()
        })
        let copy = commandButton("复制 (⌘C)", symbol: "document.on.document", command: .copy)
        copy.isProminent = true
        mainRow.addArrangedSubview(copy)
    }

    private func buildSettings() {
        settingsRow.spacing = 3
        settingsRow.edgeInsets = NSEdgeInsets(top: 5, left: 9, bottom: 5, right: 8)
        highlightShapes.setAccessibilityLabel("荧光笔形状")
        settingsRow.addArrangedSubview(highlightShapes)
        let formatter = NumberFormatter()
        formatter.allowsFloats = false
        formatter.minimum = 1
        formatter.maximum = 120
        sizeField.formatter = formatter
        sizeField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        sizeField.alignment = .center
        sizeField.widthAnchor.constraint(equalToConstant: 48).isActive = true
        sizeField.target = self
        sizeField.action = #selector(changeSize)
        sizeField.cell?.sendsActionOnEndEditing = true
        let unit = NSTextField(labelWithString: "pt")
        unit.textColor = .secondaryLabelColor
        for view in [sizeLabel, sizeField, unit] { sizeGroup.addArrangedSubview(view) }
        sizeGroup.spacing = 6
        settingsRow.addArrangedSubview(sizeGroup)
        addDivider(to: settingsRow)
        let titles = ["红", "黄", "绿", "蓝", "白", "黑"]
        for (index, color) in MarkupDocument.colors.enumerated() {
            let button = CaptureToolbarButton(titles[index], width: 27, height: 29) { [weak self] _ in
                guard let self, let canvas else { return }
                if !canvas.updateSelectedAnnotation({ $0.color = index }) { canvas.color = index }
                refreshTool()
            }
            button.swatch = color
            swatches.append(button)
            settingsRow.addArrangedSubview(button)
        }
    }

    private func addDivider(to stack: NSStackView) {
        let divider = NSBox()
        divider.boxType = .custom
        divider.borderWidth = 0
        divider.fillColor = NSColor.white.withAlphaComponent(0.17)
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 21).isActive = true
        if let previous = stack.arrangedSubviews.last { stack.setCustomSpacing(8, after: previous) }
        stack.addArrangedSubview(divider)
        stack.setCustomSpacing(8, after: divider)
    }

    private func addTool(_ tool: MarkupTool, alternatives: [MarkupTool] = []) {
        let index = toolButtons.count
        let main = CaptureToolbarButton(tool.title, symbol: tool.icon, iconSize: tool == .arrow ? 21 : 19) { [weak self] _ in
            guard let self else { return }
            choose(toolButtons[index].tool)
        }
        toolButtons.append((main, tool))
        guard !alternatives.isEmpty else {
            mainRow.addArrangedSubview(main)
            return
        }
        let dropdown = CaptureToolbarButton("\(tool.title)选项", symbol: "chevron.down", iconSize: 10, width: 18) { [weak self] button in
            guard let self else { return }
            let menu = NSMenu()
            for option in [tool] + alternatives {
                let item = menuItem(option.title, symbol: option.icon) { [weak self] in
                    guard let self else { return }
                    toolButtons[index].tool = option
                    toolButtons[index].button.setIcon(option.icon, title: option.title)
                    choose(option)
                }
                item.state = toolButtons[index].tool == option ? .on : .off
                menu.addItem(item)
            }
            show(menu, from: button)
        }
        let group = NSStackView(views: [main, dropdown])
        group.alignment = .centerY
        group.spacing = 0
        mainRow.addArrangedSubview(group)
    }

    private func choose(_ tool: MarkupTool) {
        guard let canvas else { return }
        window?.makeFirstResponder(canvas)
        canvas.words = []
        canvas.tool = tool
    }

    @objc private func changeSize() {
        guard let canvas, let tool = canvas.tool, let currentDefault = sizes[tool] else { return }
        if let value = Int(sizeField.stringValue), (1...120).contains(value) {
            if let selected = canvas.selectedAnnotation {
                let current = selected.configuredSize(in: canvas.bounds).map { Int($0.rounded()) } ?? currentDefault
                if current != value {
                    let relativeSize = CGFloat(value) / max(1, min(canvas.bounds.width, canvas.bounds.height))
                    canvas.updateSelectedAnnotation { $0.relativeSize = relativeSize }
                }
            } else { sizes[tool] = value }
        }
        refreshTool()
    }

    @objc private func changeHighlightShape() {
        canvas?.highlightShape = highlightShapes.selectedSegment == 1 ? .rectangle : .line
        refreshTool()
    }

    private func commandButton(_ title: String, symbol: String, command: CaptureCommand) -> CaptureToolbarButton {
        CaptureToolbarButton(title, symbol: symbol) { [weak self] _ in self?.onCommand?(command) }
    }

    private func showMore(from button: CaptureToolbarButton) {
        let menu = NSMenu()
        for (title, symbol, command, key) in [
            ("收藏", "star", CaptureCommand.favorite, ""), ("录屏", "record.circle", .record, "g"),
            ("选择当前屏幕", "arrow.up.left.and.arrow.down.right", .fullScreen, "a"),
        ] {
            let item = menuItem(title, symbol: symbol, key: key) { [weak self] in self?.onCommand?(command) }
            if key == "g" { item.keyEquivalentModifierMask = [] }
            menu.addItem(item)
        }
        let redo = menuItem("重做", symbol: "arrow.uturn.forward", key: "z") { [weak self] in
            self?.canvas?.editHistory(redo: true)
        }
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(redo)
        show(menu, from: button)
    }

    private func menuItem(_ title: String, symbol: String, key: String = "", action: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(invokeMenuItem(_:)), keyEquivalent: key)
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.representedObject = action
        return item
    }

    @objc private func invokeMenuItem(_ item: NSMenuItem) { (item.representedObject as? () -> Void)?() }

    private func show(_ menu: NSMenu, from button: CaptureToolbarButton) {
        let top = settings.isHidden ? bar.frame.minY : min(bar.frame.minY, settings.frame.minY)
        let x = convert(button.bounds, from: button).minX
        let origin = CGPoint(x: x, y: top - menu.size.height - 6)
        menu.popUp(positioning: nil, at: origin, in: self)
    }
}

@MainActor
private final class CaptureToolbarButton: NSButton {
    private static let accent = NSColor(srgbRed: 0.47, green: 0.74, blue: 1, alpha: 1)
    private let buttonSize: CGSize
    private let iconSize: CGFloat
    private let run: (CaptureToolbarButton) -> Void
    private var tracking: NSTrackingArea?
    private var isHovered = false
    var swatch: NSColor? { didSet { needsDisplay = true } }
    var isChosen = false { didSet { updateTint(); setAccessibilityValue(isChosen ? 1 : 0) } }
    var isProminent = false { didSet { updateTint() } }

    override var intrinsicContentSize: NSSize { buttonSize }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    init(_ title: String, symbol: String? = nil, iconSize: CGFloat = 19, width: CGFloat = 38, height: CGFloat = 38,
         action: @escaping (CaptureToolbarButton) -> Void) {
        buttonSize = CGSize(width: width, height: height)
        self.iconSize = iconSize
        run = action
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: height),
        ])
        self.title = ""
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        target = self
        self.action = #selector(press)
        setIcon(symbol, title: title)
        updateTint()
    }

    required init?(coder: NSCoder) { nil }

    func setIcon(_ symbol: String?, title: String) {
        image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }?
            .withSymbolConfiguration(.init(pointSize: iconSize, weight: .medium))
        image?.isTemplate = true
        setAccessibilityLabel(title)
        toolTip = title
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
        if isProminent || ((isHovered || isHighlighted) && !isChosen) {
            let fill = isProminent ? Self.accent.blended(withFraction: isHovered ? 0.30 : 0.15, of: .white) ?? Self.accent
                : NSColor.white.withAlphaComponent(0.12)
            fill.setFill()
            let inset: CGFloat = 4
            let size = CGSize(width: buttonSize.width - (buttonSize.width == buttonSize.height ? 2 * inset : 0),
                              height: buttonSize.height - 2 * inset)
            let background = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                    width: size.width, height: size.height)
            NSBezierPath(roundedRect: background, xRadius: 7, yRadius: 7).fill()
        }
        super.draw(dirtyRect)
        if let swatch {
            let circle = CGRect(x: bounds.midX - 7, y: bounds.midY - 7, width: 14, height: 14)
            swatch.setFill()
            NSBezierPath(ovalIn: circle).fill()
            NSColor.white.withAlphaComponent(isChosen ? 1 : 0.4).setStroke()
            NSBezierPath(ovalIn: circle.insetBy(dx: isChosen ? -2.5 : 0, dy: isChosen ? -2.5 : 0)).stroke()
        }
    }

    private func updateTint() {
        contentTintColor = isProminent ? .black : isChosen ? Self.accent : .white
        needsDisplay = true
    }

    @objc private func press() { run(self) }
}
