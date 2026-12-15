import AppKit

@MainActor
final class CaptureToolbar: NSView, NSWindowDelegate {
    weak var canvas: CaptureCanvas? { didSet { refreshTool() } }
    var onCommand: ((CaptureCommand) -> Void)?
    var onCancel: (() -> Void)?
    var onHeightChange: (() -> Void)?
    private let embedded: Bool
    private var optionsPanel: CapturePanel?
    private var outsideClick: Any?
    private weak var optionsAnchor: NSView?
    private var lastOptionsTool: MarkupTool?
    var workspaceTheme: WorkspaceTheme = .native {
        didSet {
            appearance = NSAppearance(named: workspaceTheme.appearanceName ?? .darkAqua)
            bar.applyTheme(workspaceTheme)
            settings.applyTheme(workspaceTheme)
            sizeBadge.applyTheme(workspaceTheme)
            pixelLabel.textColor = workspaceTheme.palette?.ink ?? .labelColor
            updateButtonThemes(in: self)
            if oldValue != workspaceTheme {
                closeOptions()
                if let canvas {
                    updateStyleControls(tool: canvas.tool, style: canvas.styledAnnotation?.appearance ?? canvas.toolStyle, force: true)
                }
            }
        }
    }
    private lazy var preferences = CaptureAnnotationSettings { [weak self] layoutChanged in
        guard let self else { return }
        if layoutChanged { buildMainRow() }
        refreshTool()
        canvas?.needsDisplay = true
        onHeightChange?()
    }

    static let defaultGroups: [[MarkupTool]] = [
        [.rectangle, .ellipse], [.pencil, .highlight], [.arrow, .line, .magnifier], [.text, .number, .watermark],
        [.mosaic, .autoMosaic], [.eraser, .spotlight],
    ]

    var preferredHeight: CGFloat { settings.isHidden ? 49 : 93 }
    var preferredWidth: CGFloat { max(300, mainRow.fittingSize.width + 14) }

    private let bar = CaptureToolbarSurface(radius: 12, usesPrototypeChrome: true)
    private let settings = CaptureToolbarSurface(radius: 9)
    private let sizeBadge = CaptureToolbarSurface(radius: 6)
    private let mainRow = NSStackView()
    private let settingsRow = NSStackView()
    private let pixelLabel = NSTextField(labelWithString: "")
    private let sizeLabel = NSTextField(labelWithString: "粗细")
    private let sizeField = NSTextField(string: "5")
    private let sizeGroup = NSStackView()
    private let sizeSlider = CaptureSettingsSlider(value: 5, minValue: 1, maxValue: 120, target: nil, action: nil)
    private lazy var highlightShapes = NSSegmentedControl(labels: HighlightShape.allCases.map(\.title), trackingMode: .selectOne,
                                                         target: self, action: #selector(changeHighlightShape))
    private var sizes = CaptureAnnotationPreferences.current.sizes
    private let defaultSizes: [MarkupTool: Int] = [
        .rectangle: 3, .ellipse: 3, .pencil: 5, .highlight: 16, .arrow: 5, .line: 5, .text: 24, .number: 24,
        .mosaic: 24, .eraser: 24, .spotlight: 5, .magnifier: 3, .watermark: 18,
    ]
    private lazy var styleButton = CaptureToolbarButton("标注样式", symbol: "slider.horizontal.3", width: 32, height: 29) {
        [weak self] in self?.showStyles(from: $0)
    }
    private enum StyleControl {
        case stroke, arrow, path, start, end, area, redaction, number, badge, link, watermark
    }

    private lazy var stylePickers = (0..<4).map { index in
        CaptureToolbarButton("标注选项", width: 73, height: 29) { [weak self] in self?.showStylePicker(at: index, from: $0) }
    }
    private var visibleStyleControls: [StyleControl] = []
    private var paletteCount = 0
    private var hiddenStyleIndices: [Int] = []
    private var hiddenColorIndices: [Int] = []
    /// 设置行放不下时，把被收起的选项收进这里，而不是让它们无声消失。
    private lazy var overflowButton = CaptureToolbarButton("更多设置", symbol: "ellipsis", width: 32, height: 29) {
        [weak self] button in self?.showOverflowSettings(from: button)
    }
    private lazy var fillButton = CaptureToolbarButton("填充", symbol: "square", iconSize: 13, width: 63, height: 29,
                                                        showsTitle: true) { [weak self] _ in
        self?.canvas?.updateAppearance { $0.fill = $0.fill != true }
    }
    private lazy var radiusButton = CaptureToolbarButton("圆角", symbol: "rectangle.roundedtop", width: 34, height: 29) { [weak self] button in
        self?.showRadius(from: button)
    }
    private lazy var boldButton = CaptureToolbarButton("粗体", symbol: "bold", width: 28, height: 29) { [weak self] _ in
        self?.canvas?.updateAppearance { $0.textStyle.bold = $0.textStyle.bold != true }
    }
    private lazy var italicButton = CaptureToolbarButton("斜体", symbol: "italic", width: 28, height: 29) { [weak self] _ in
        self?.canvas?.updateAppearance { $0.textStyle.italic = $0.textStyle.italic != true }
    }
    private lazy var outputButton = CaptureToolbarButton("截图阴影与边框", symbol: "square.dashed", width: 25, height: 26) {
        [weak self] in self?.showImageEffect(from: $0)
    }
    private var selection = CGRect.zero
    private var toolButtons: [(button: CaptureToolbarButton, tool: MarkupTool)] = []
    private var swatches: [CaptureToolbarButton] = []

    override var isFlipped: Bool { true }

    override convenience init(frame: CGRect) {
        self.init(frame: frame, embedded: false)
    }

    init(frame: CGRect, embedded: Bool) {
        self.embedded = embedded
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        bar.addSubview(mainRow)
        settings.addSubview(settingsRow)
        sizeBadge.addSubview(pixelLabel)
        addSubview(bar)
        addSubview(settings)
        addSubview(sizeBadge)
        pixelLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        pixelLabel.setAccessibilityLabel("选区像素尺寸")
        sizeBadge.isHidden = embedded
        if !embedded { addSubview(outputButton) }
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
        updateButtonThemes(in: self)
        let tool = canvas?.tool
        var groups = CaptureAnnotationPreferences.current.groups ?? Self.defaultGroups
        if let tool, let index = groups.firstIndex(where: { $0.contains(tool) }), toolButtons.indices.contains(index),
           toolButtons[index].tool != tool {
            toolButtons[index].tool = tool
            toolButtons[index].button.setIcon(tool.icon, title: tool.title)
            if CaptureAnnotationPreferences.current.rememberGroupTool, window?.isVisible == true {
                groups[index].removeAll { $0 == tool }
                groups[index].insert(tool, at: 0)
                CaptureAnnotationPreferences.current.groups = groups
            }
        }
        for entry in toolButtons { entry.button.isChosen = tool == entry.tool }
        let size = tool.flatMap { sizes[$0] ?? CaptureAnnotationPreferences.current.sizes[$0] ?? defaultSizes[$0] }
        canvas?.toolSize = size.map { CGFloat($0) }
        let isHighlight = tool == .highlight
        highlightShapes.isHidden = !isHighlight
        highlightShapes.selectedSegment = canvas?.highlightShape == .rectangle ? 1 : 0
        let selected = canvas?.styledAnnotation
        let style = selected?.appearance ?? canvas?.toolStyle
        if lastOptionsTool != tool {
            lastOptionsTool = tool
            closeOptions()
        }
        updateStyleControls(tool: tool, style: style ?? CaptureStyle())
        let geometry = tool == .rectangle || tool == .ellipse
        fillButton.isHidden = !geometry
        let filled = style?.fill == true
        if fillButton.isChosen != filled {
            fillButton.setIcon(filled ? "checkmark.square.fill" : "square", title: "填充")
            fillButton.isChosen = filled
        }
        radiusButton.isHidden = tool != .rectangle && !(isHighlight && canvas?.highlightShape == .rectangle)
        boldButton.isHidden = tool != .text && tool != .watermark
        italicButton.isHidden = boldButton.isHidden
        boldButton.isChosen = style?.textStyle.bold == true
        italicButton.isChosen = style?.textStyle.italic == true
        fillButton.setAccessibilityValue(fillButton.isChosen ? "已启用" : "未启用")
        sizeGroup.isHidden = size == nil || (isHighlight && canvas?.highlightShape == .rectangle)
            || (tool == .mosaic && style?.area != .brush) || (tool == .eraser && style?.area != .brush)
            || ([.rectangle, .ellipse].contains(tool) && style?.fill == true)
        let oldHeight = preferredHeight
        settings.isHidden = tool == nil
        outputButton.isChosen = canvas?.document.imageEffect.kind != nil && canvas?.document.imageEffect.kind != .some(.none)
        styleButton.setIcon(canvas?.recognizingPrivacy == true ? "hourglass" : "slider.horizontal.3",
                            title: canvas?.recognizingPrivacy == true ? "正在识别隐私目标" : "标注样式")
        if let size, let tool {
            let label = canvas?.editingNote == true ? "说明字号"
                : [.text, .watermark].contains(tool) ? "字号" : tool == .number ? "大小" : "粗细"
            sizeLabel.stringValue = label
            let maximum = maximumSize(for: tool)
            (sizeField.formatter as? NumberFormatter)?.maximum = NSNumber(value: maximum)
            sizeSlider.maxValue = Double(maximum)
            sizeSlider.setAccessibilityLabel(label + "滑条")
            sizeSlider.document = canvas?.document
            sizeSlider.canvas = canvas
            sizeField.setAccessibilityLabel(label)
            let selectedSize = canvas.flatMap { canvas in
                canvas.editingNote ? selected?.appearance.noteSize.map { min(canvas.bounds.width, canvas.bounds.height) * $0 / 100 }
                    : selected?.configuredSize(in: canvas.bounds)
            }
            let displayedSize = selectedSize.map { Int($0.rounded()) } ?? size
            sizeField.integerValue = displayedSize
            sizeSlider.integerValue = displayedSize
        }
        let palette = palette(for: tool)
        for (index, button) in swatches.enumerated() {
            button.swatch = palette.indices.contains(index) ? palette[index] : nil
            if !palette.indices.contains(index) { button.isHidden = true }
            button.isChosen = index == (selected?.color ?? canvas?.color)
        }
        paletteCount = [.mosaic, .autoMosaic, .eraser].contains(tool) ? 0 : min(swatches.count, palette.count)
        layoutControls()
        if oldHeight != preferredHeight { onHeightChange?() }
    }

    func setDefaultSize(_ value: CGFloat, for tool: MarkupTool) {
        sizes[tool] = Int(value.rounded())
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

    override func layout() {
        super.layout()
        if embedded { layoutControls() }
    }

    private func layoutControls() {
        if embedded {
            fitSettings(in: bounds.width - 10)
            bar.frame = CGRect(x: 5, y: 3, width: min(max(0, bounds.width - 10), mainRow.fittingSize.width), height: mainRow.fittingSize.height)
            settings.frame = CGRect(x: 5, y: bar.frame.maxY + 3, width: min(max(0, bounds.width - 10), settingsRow.fittingSize.width),
                                    height: settingsRow.fittingSize.height)
            mainRow.frame = CGRect(origin: .zero, size: mainRow.fittingSize)
            settingsRow.frame = CGRect(origin: .zero, size: settingsRow.fittingSize)
            return
        }
        guard !selection.isEmpty else { return }
        var available = bounds
        if let window, let screen = window.screen {
            let visible = convert(window.convertFromScreen(screen.visibleFrame), from: nil).intersection(bounds)
            if !visible.isEmpty { available = visible }
        }
        fitSettings(in: available.width - 12)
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
        if sizeBadge.frame.maxX + 31 > available.maxX {
            sizeBadge.frame.origin.x = max(left, available.maxX - 37 - sizeBadge.frame.width)
        }
        outputButton.frame = CGRect(x: sizeBadge.frame.maxX + 6, y: sizeBadge.frame.midY - 13, width: 25, height: 26)
    }

    private func fitSettings(in width: CGFloat) {
        var numberOfPickers = visibleStyleControls.count
        var numberOfColors = paletteCount
        if width > 0 {
            let fixedViews: [NSView] = [highlightShapes, fillButton, boldButton, italicButton, sizeGroup, radiusButton, styleButton]
            // 溢出按钮的位置始终预留，避免“收起 → 按钮出现 → 再收起”的来回抖动。
            let fixedWidth = fixedViews.filter { !$0.isHidden }.reduce(CGFloat(40)) { $0 + $1.fittingSize.width + 3 } + 35
            func usedWidth() -> CGFloat {
                fixedWidth + CGFloat(numberOfPickers) * 76 + CGFloat(numberOfColors) * 30
            }
            while usedWidth() > width, numberOfPickers > 0 { numberOfPickers -= 1 }
            while usedWidth() > width, numberOfColors > 0 { numberOfColors -= 1 }
        }
        hiddenStyleIndices = Array(numberOfPickers..<visibleStyleControls.count)
        hiddenColorIndices = Array(numberOfColors..<paletteCount)
        overflowButton.isHidden = hiddenStyleIndices.isEmpty && hiddenColorIndices.isEmpty
        for (index, picker) in stylePickers.enumerated() { picker.isHidden = index >= numberOfPickers }
        for (index, swatch) in swatches.enumerated() { swatch.isHidden = index >= numberOfColors }
        if optionsAnchor?.isHidden == true { closeOptions() }
    }

    private func updateButtonThemes(in view: NSView, force: Bool = false) {
        for child in view.subviews {
            if let button = child as? CaptureToolbarButton, force || button.workspaceTheme != workspaceTheme {
                button.workspaceTheme = workspaceTheme
            }
            if !child.subviews.isEmpty { updateButtonThemes(in: child, force: force) }
        }
    }

    private func buildMainRow() {
        // Button tint depends on the surface ancestor, available only after insertion.
        defer { updateButtonThemes(in: mainRow, force: true) }
        mainRow.alignment = .centerY
        mainRow.spacing = 3
        mainRow.edgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6)
        for view in mainRow.arrangedSubviews { view.removeFromSuperview() }
        toolButtons.removeAll()
        let groups = CaptureAnnotationPreferences.current.groups ?? Self.defaultGroups
        for group in groups {
            guard let tool = group.first else { continue }
            addTool(tool, alternatives: Array(group.dropFirst()))
        }
        addDivider(to: mainRow)
        mainRow.addArrangedSubview(CaptureToolbarButton("撤销 (⌘Z)", symbol: "arrow.uturn.backward") { [weak self] _ in
            self?.canvas?.editHistory(redo: false)
        })
        if embedded {
            mainRow.addArrangedSubview(CaptureToolbarButton("重做 (⌘Y)", symbol: "arrow.uturn.forward") { [weak self] _ in
                self?.canvas?.editHistory(redo: true)
            })
            mainRow.addArrangedSubview(CaptureToolbarButton("更多操作", symbol: "ellipsis") { [weak self] in
                self?.showMore(from: $0)
            })
            return
        }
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
        sizeField.widthAnchor.constraint(equalToConstant: 36).isActive = true
        sizeField.controlSize = .small
        sizeField.target = self
        sizeField.action = #selector(changeSize)
        sizeField.cell?.sendsActionOnEndEditing = true
        let unit = NSTextField(labelWithString: "pt")
        unit.font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        unit.textColor = .secondaryLabelColor
        sizeSlider.controlSize = .small
        sizeSlider.isContinuous = true
        sizeSlider.trackFillColor = CaptureStylePreview.accent
        sizeSlider.widthAnchor.constraint(equalToConstant: 76).isActive = true
        sizeSlider.target = self
        sizeSlider.action = #selector(slideSize)
        for view in [sizeLabel, sizeField, unit, sizeSlider] { sizeGroup.addArrangedSubview(view) }
        sizeGroup.spacing = 6
        settingsRow.addArrangedSubview(fillButton)
        settingsRow.addArrangedSubview(boldButton)
        settingsRow.addArrangedSubview(italicButton)
        for picker in stylePickers { settingsRow.addArrangedSubview(picker) }
        settingsRow.addArrangedSubview(radiusButton)
        settingsRow.addArrangedSubview(sizeGroup)
        addDivider(to: settingsRow)
        settingsRow.addArrangedSubview(styleButton)
        for index in 0..<10 {
            let button = CaptureToolbarButton(Self.swatchTitle(index), width: 27, height: 29) { [weak self] _ in
                self?.applyInk(index)
            }
            swatches.append(button)
            settingsRow.addArrangedSubview(button)
        }
        settingsRow.addArrangedSubview(overflowButton)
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
            let tools = [tool] + alternatives
            let selected = tools.firstIndex(of: toolButtons[index].tool)
            let choices = tools.map { CaptureStyleChoice(title: $0.title, preview: CaptureStylePreview(workspaceTheme).symbol($0.icon)) }
            presentOptions(from: button) { [weak self] options in
                options.gallery("标注工具", choices: choices, selected: selected) { [weak self] choice in
                    guard let self else { return }
                    closeOptions()
                    let option = tools[choice]
                    toolButtons[index].tool = option
                    toolButtons[index].button.setIcon(option.icon, title: option.title)
                    if canvas?.tool != option { choose(option) }
                }
            }
        }
        let group = NSStackView(views: [main, dropdown])
        group.alignment = .centerY
        group.spacing = 0
        mainRow.addArrangedSubview(group)
    }

    private func choose(_ tool: MarkupTool) {
        guard let canvas else { return }
        window?.makeFirstResponder(canvas)
        canvas.tool = canvas.tool == tool ? nil : tool
        if canvas.tool == .watermark, !canvas.document.marks.contains(where: { $0.tool == .watermark }) {
            canvas.updateWatermark(CaptureAnnotationPreferences.current.watermark)
        }
        if canvas.tool == .watermark, !styleButton.isHidden { showStyles(from: styleButton) }
    }

    private func maximumSize(for tool: MarkupTool) -> Int {
        max(1, tool == .pencil ? CaptureAnnotationPreferences.current.pencilMax ?? 120 : 120)
    }

    @objc private func changeSize() {
        if let value = Int(sizeField.stringValue) { applySize(value) }
        else { refreshTool() }
    }

    @objc private func slideSize() {
        applySize(Int(sizeSlider.doubleValue.rounded()))
    }

    private func applySize(_ value: Int) {
        guard let canvas, let tool = canvas.tool else { return }
        guard (1...maximumSize(for: tool)).contains(value) else { refreshTool(); return }
        if !canvas.updateSize(CGFloat(value), for: tool) {
            sizes[tool] = value
            if window?.isVisible == true, CaptureAnnotationPreferences.current.sizes[tool] != value {
                CaptureAnnotationPreferences.current.sizes[tool] = value
            }
        }
        refreshTool()
    }

    @objc private func changeHighlightShape() {
        let shape: HighlightShape = highlightShapes.selectedSegment == 1 ? .rectangle : .line
        canvas?.setHighlightShape(shape)
        refreshTool()
    }

    private func palette(for tool: MarkupTool?) -> [NSColor] {
        let custom = tool == .highlight ? CaptureAnnotationPreferences.current.highlighterPalette
            : CaptureAnnotationPreferences.current.palette
        return custom?.map(\.appKit) ?? MarkupDocument.colors
    }

    private func commandButton(_ title: String, symbol: String, command: CaptureCommand) -> CaptureToolbarButton {
        CaptureToolbarButton(title, symbol: symbol) { [weak self] _ in self?.onCommand?(command) }
    }

    private func showMore(from button: CaptureToolbarButton) {
        var actions: [(String, String, String?, () -> Void)] = []
        if !embedded {
            actions.append(contentsOf: [
                ("收藏", "star", nil, { [weak self] in self?.onCommand?(.favorite) }),
                ("录屏", "record.circle", "G", { [weak self] in self?.onCommand?(.record) }),
                ("选择当前屏幕", "arrow.up.left.and.arrow.down.right", "⌘A", { [weak self] in self?.onCommand?(.fullScreen) }),
            ])
        }
        actions.append(contentsOf: [
            ("重做", "arrow.uturn.forward", "⌘Y", { [weak self] in self?.canvas?.editHistory(redo: true) }),
            ("标注设置…", "gearshape", nil, { [weak self, weak button] in
                if let self, let button { showPreferences(from: button) }
            }),
            ("清除全部标注", "trash", nil, { [weak self] in self?.canvas?.clearAnnotations() }),
        ])
        presentOptions(from: button) { [weak self] options in
            let choices = actions.map { CaptureStyleChoice(title: $0.0, preview: CaptureStylePreview(options.workspaceTheme).symbol($0.1), shortcut: $0.2) }
            options.gallery("更多操作", choices: choices) { [weak self] index in
                self?.closeOptions()
                actions[index].3()
            }
        }
    }

    private func updateStyleControls(tool: MarkupTool?, style: CaptureStyle, force: Bool = false) {
        let controls: [StyleControl]
        switch tool {
        case .rectangle, .ellipse: controls = style.fill == true ? [] : [.stroke]
        case .arrow: controls = style.arrow == .filled ? [.arrow] : [.arrow, .stroke]
        case .line: controls = style.lineMode == .fill ? [.path] : [.stroke, .path, .start, .end]
        case .pencil: controls = [.stroke]
        case .number: controls = [.number, .badge]
        case .mosaic: controls = [.redaction, .area]
        case .autoMosaic: controls = [.redaction]
        case .eraser, .spotlight: controls = [.area]
        case .magnifier: controls = [.area, .link]
        case .watermark: controls = [.watermark]
        default: controls = []
        }
        visibleStyleControls = controls
        for (index, picker) in stylePickers.enumerated() {
            picker.isHidden = !controls.indices.contains(index)
            if controls.indices.contains(index) {
                styleChoices(for: controls[index], style: style, all: false) { title, choices, selected, _ in
                    let choice = choices[selected]
                    let label = title + "，" + choice.title
                    if force || picker.accessibilityLabel() != label { picker.setPreview(choice.preview, title: label) }
                }
            }
        }
    }

    private func styleChoices(for control: StyleControl, style: CaptureStyle, all: Bool,
                              use: (String, [CaptureStyleChoice], Int, @escaping (Int) -> Void) -> Void) {
        guard let canvas else { return }
        func options<T: CaptureStyleOption>(_ title: String, value: T, allowed: [T]? = nil, apply: @escaping (T) -> Void) {
            let values = allowed ?? Array(T.allCases)
            if all {
                use(title, values.map(CaptureStylePreview(workspaceTheme).choice), values.firstIndex(of: value) ?? 0, { apply(values[$0]) })
            } else {
                use(title, [CaptureStylePreview(workspaceTheme).choice(value)], 0, { _ in })
            }
        }
        func bind<T: CaptureStyleOption>(_ title: String, _ key: WritableKeyPath<CaptureStyle, T?>, _ fallback: T, allowed: [T]? = nil) {
            options(title, value: style[keyPath: key] ?? fallback, allowed: allowed) { value in
                canvas.updateAppearance { $0[keyPath: key] = value }
            }
        }
        switch control {
        case .stroke: bind("线型", \.line, .solid)
        case .arrow: bind("箭头外形", \.arrow, .classic)
        case .path: bind("绘制方式", \.lineMode, .straight)
        case .start: bind("起点", \.firstEndpoint, .none)
        case .end: bind("终点", \.lastEndpoint, .none)
        case .area:
            let tool = canvas.tool
            bind("覆盖形状", \.area, tool == .eraser ? .brush : .rectangle,
                 allowed: tool == .spotlight || tool == .magnifier ? [.rectangle, .ellipse] : [.rectangle, .brush])
        case .redaction:
            bind("处理效果", \.redaction, .pixelate, allowed: canvas.tool == .autoMosaic ? [.pixelate, .blur] : nil)
        case .link: bind("连线", \.link, .line)
        case .number:
            options("编号形式", value: style.numberFormat ?? .decimal) { value in
                if !canvas.updateSelectedAnnotation({
                    let number = $0.number ?? 1
                    $0.appearance.numberFormat = value
                    $0.setNumber(number)
                }) { canvas.updateAppearance { $0.numberFormat = value } }
            }
        case .badge: bind("编号外观", \.badge, .solid)
        case .watermark: bind("排列位置", \.watermarkPosition, .tiled)
        }
    }

    private func showStylePicker(at index: Int, from button: CaptureToolbarButton) {
        guard let canvas, visibleStyleControls.indices.contains(index) else { return }
        let style = canvas.styledAnnotation?.appearance ?? canvas.toolStyle
        styleChoices(for: visibleStyleControls[index], style: style, all: true) { title, choices, selected, choose in
            presentOptions(from: button) { [weak self] options in
                options.gallery(title, choices: choices, selected: selected) { [weak self] index in
                    choose(index)
                    self?.closeOptions()
                }
            }
        }
    }

    private func showOverflowSettings(from button: CaptureToolbarButton) {
        guard let canvas else { return }
        let style = canvas.styledAnnotation?.appearance ?? canvas.toolStyle
        let pickers = hiddenStyleIndices
        let palette = palette(for: canvas.tool)
        let colors = hiddenColorIndices.filter { palette.indices.contains($0) }
        guard !pickers.isEmpty || !colors.isEmpty else { return }
        let currentInk = canvas.styledAnnotation?.color ?? canvas.color
        presentOptions(from: button) { [weak self] options in
            guard let self, self.canvas != nil else { return }
            options.heading("更多设置")
            for index in pickers where self.visibleStyleControls.indices.contains(index) {
                self.styleChoices(for: self.visibleStyleControls[index], style: style, all: true) { title, choices, selected, choose in
                    options.gallery(title, choices: choices, selected: selected) { [weak self] choice in
                        choose(choice)
                        self?.closeOptions()
                    }
                }
            }
            if !colors.isEmpty {
                let choices = colors.map { CaptureStyleChoice(title: Self.swatchTitle($0), preview: Self.swatchImage(palette[$0])) }
                options.gallery("颜色", choices: choices, selected: colors.firstIndex(of: currentInk)) { [weak self] choice in
                    self?.applyInk(colors[choice])
                    self?.closeOptions()
                }
            }
        }
    }

    private func applyInk(_ index: Int) {
        guard let canvas else { return }
        let colors = palette(for: canvas.tool)
        guard colors.indices.contains(index) else { return }
        let custom = canvas.tool == .highlight
            ? CaptureAnnotationPreferences.current.highlighterPalette : CaptureAnnotationPreferences.current.palette
        canvas.updateInk(index, custom: custom != nil ? CaptureColor(colors[index]) : nil)
    }

    private static let swatchTitles = ["红", "黄", "绿", "蓝", "白", "黑"]

    private static func swatchTitle(_ index: Int) -> String {
        swatchTitles.indices.contains(index) ? swatchTitles[index] : "色板颜色 \(index + 1)"
    }

    private static func swatchImage(_ color: NSColor) -> NSImage {
        NSImage(size: CGSize(width: 20, height: 20), flipped: false) { rect in
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5))
            color.setFill()
            dot.fill()
            NSColor.white.withAlphaComponent(0.3).setStroke()
            dot.lineWidth = 1
            dot.stroke()
            return true
        }
    }

    private func showRadius(from button: CaptureToolbarButton) {
        presentOptions(from: button) { [weak self] options in
            guard let canvas = self?.canvas else { return }
            let radius = canvas.styledAnnotation?.appearance.radius ?? canvas.toolStyle.radius ?? 0
            options.heading("圆角")
            options.slider("圆角", radius, 0...50, decimals: 1) { value in canvas.updateAppearance { $0.radius = value } }
        }
    }

    private func presentOptions(from button: NSView, build: @escaping (CaptureOptions) -> Void) {
        guard let window else { return }
        if optionsAnchor === button, optionsPanel?.isVisible == true {
            closeOptions()
            return
        }
        closeOptions()
        canvas?.keepingTextFocus = canvas?.editingText == true
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = window.screen?.visibleFrame ?? window.frame
        let placement = Self.optionPlacement(anchor: anchor, within: visible)
        let options = CaptureOptions(inspector: true, maximumHeight: placement.height, build: build)
        options.document = canvas?.document
        options.workspaceTheme = workspaceTheme
        let panel = CapturePanel(contentRect: options.view.frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.level = window.level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.captureKey = { [weak self] event in event.keyCode == 53 && self?.closeOptions() == true }
        optionsAnchor = button
        optionsPanel = panel
        options.onSizeChange = { [weak self] in self?.positionOptions() }
        panel.contentViewController = options
        positionOptions()
        window.addChildWindow(panel, ordered: .above)
        if window.isVisible { panel.makeKeyAndOrderFront(nil) }

        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideClick = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            guard let self, event.window !== optionsPanel, !(event.window is NSColorPanel) else { return event }
            let onAnchor = event.window === self.window && optionsAnchor.map {
                $0.bounds.contains($0.convert(event.locationInWindow, from: nil))
            } == true
            closeOptions()
            return onAnchor ? nil : event
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel = notification.object as? CapturePanel, panel === optionsPanel else { return }
        // Color wells open a separate system panel and still need their target.
        Task { @MainActor [weak self, weak panel] in
            guard let self, let panel, panel === optionsPanel, !panel.isKeyWindow,
                  !(NSApp.keyWindow is NSColorPanel) else { return }
            closeOptions()
        }
    }

    private func positionOptions() {
        guard let panel = optionsPanel, let button = optionsAnchor, let window,
              let options = panel.contentViewController else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        panel.setFrame(Self.optionsFrame(size: options.preferredContentSize, anchor: anchor,
                                         within: window.screen?.visibleFrame ?? window.frame), display: true)
    }

    static func optionsFrame(size: CGSize, anchor: CGRect, within screen: CGRect) -> CGRect {
        let y = optionPlacement(anchor: anchor, within: screen).edge == .maxY
            ? anchor.maxY + 6 : anchor.minY - size.height - 6
        let x = anchor.midX - size.width / 2
        return CGRect(x: max(screen.minX, min(x, screen.maxX - size.width)),
                      y: max(screen.minY, min(y, screen.maxY - size.height)),
                      width: size.width, height: size.height)
    }

    static func optionPlacement(anchor: CGRect, within visible: CGRect) -> (edge: NSRectEdge, height: CGFloat) {
        let below = anchor.minY - visible.minY
        let above = visible.maxY - anchor.maxY
        // Reserve space for the gap and shadow as the picker changes height.
        return (above > below ? .maxY : .minY, max(1, max(above, below) - 32))
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { closeOptions() }
        super.viewWillMove(toWindow: newWindow)
    }

    @discardableResult
    func closeOptions() -> Bool {
        guard let panel = optionsPanel else { return false }
        optionsPanel = nil
        optionsAnchor = nil
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
        panel.delegate = nil
        let restoreKey = panel.isKeyWindow
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if restoreKey, window?.isVisible == true { window?.makeKey() }
        canvas?.keepingTextFocus = false
        canvas?.restoreTextFocus()
        return true
    }

    private func showStyles(from button: NSView) {
        presentOptions(from: button) { [weak self] options in
            if let tool = self?.canvas?.tool { options.heading(tool.title + "样式") }
            self?.buildStyleOptions(options)
        }
    }

    private func buildStyleOptions(_ options: CaptureOptions) {
        guard let canvas, let tool = canvas.tool else { return }
        let style = canvas.styledAnnotation?.appearance ?? canvas.toolStyle
        let palette = palette(for: tool)
        let fallback = palette.indices.contains(canvas.color) ? palette[canvas.color] : NSColor.systemRed
        let ink = canvas.styledAnnotation?.ink ?? style.color?.appKit ?? fallback
        func choose<T: CaptureStyleOption>(_ title: String, _ key: WritableKeyPath<CaptureStyle, T?>, _ value: T,
                                           allowed: [T]? = nil, rebuild: Bool = false) {
            options.choices(title, style[keyPath: key] ?? value, options: allowed, rebuild: rebuild) { value in
                canvas.updateAppearance { $0[keyPath: key] = value }
            }
        }
        func toggle(_ title: String, _ key: WritableKeyPath<CaptureStyle, Bool?>, _ value: Bool = false, rebuild: Bool = false) {
            options.toggle(title, style[keyPath: key] ?? value, rebuild: rebuild) { value in
                canvas.updateAppearance { $0[keyPath: key] = value }
            }
        }
        func slider(_ title: String, _ key: WritableKeyPath<CaptureStyle, CGFloat?>, _ value: CGFloat,
                    _ range: ClosedRange<CGFloat>, decimals: Int = 0) {
            options.slider(title, style[keyPath: key] ?? value, range, decimals: decimals) { value in
                canvas.updateAppearance { $0[keyPath: key] = value }
            }
        }
        func line() { choose("线型", \.line, .solid) }
        func radius() { slider("圆角", \.radius, 0, 0...50, decimals: 1) }
        func opacity(default value: CGFloat = 1) {
            options.slider("不透明度 %", (style.alpha ?? value) * 100, 0...100) { value in
                canvas.updateAppearance { $0.alpha = value / 100 }
            }
        }

        switch tool {
        case .rectangle, .ellipse:
            if let selected = canvas.selectedAnnotation {
                options.menu("形状", items: ["矩形", "椭圆"], selected: selected.tool == .ellipse ? 1 : 0, rebuild: true) {
                    canvas.tool = $0 == 0 ? .rectangle : .ellipse
                }
            }
            toggle("填充", \.fill, rebuild: true)
            if style.fill != true { line() }
            if (canvas.selectedAnnotation?.tool ?? tool) == .rectangle { radius() }
            else {
                slider("起始角度", \.arcStart, 0, -180...360)
                slider("扇区角度", \.arcSweep, 360, 1...360)
                options.slider("内径 %", (style.innerRadius ?? 0) * 100, 0...98) { value in
                    canvas.updateAppearance { $0.innerRadius = value / 100 }
                }
            }
            opacity()
        case .arrow:
            choose("箭头外形", \.arrow, .classic, rebuild: true)
            if style.arrow != .filled { line() }
            opacity()
            if canvas.selectedAnnotation != nil, !canvas.editingNote {
                options.button(style.note?.isEmpty == false ? "修改箭头说明" : "添加箭头说明") { [weak self] in
                    self?.closeOptions()
                    canvas.editNote()
                }
            }
            if style.note != nil || canvas.editingNote {
                toggle("说明始终水平", \.noteHorizontal)
                slider("说明字号 %", \.noteSize, 3, 1...30, decimals: 1)
                options.button("说明使用自动字号") { canvas.updateAppearance { $0.noteSize = nil } }
                textOptions(options, canvas: canvas, style: style.textStyle, wrapping: false)
                options.color("说明颜色", style.foreground ?? CaptureColor(ink)) { color in canvas.updateAppearance { $0.foreground = color } }
            }
        case .line:
            choose("绘制方式", \.lineMode, .straight, rebuild: true)
            if style.lineMode != .fill {
                line()
                choose("开始端点", \.firstEndpoint, .none)
                choose("结束端点", \.lastEndpoint, .none)
                toggle("尖角连接", \.sharpJoin)
                toggle("方形端点", \.squareCap)
            }
            opacity()
        case .pencil:
            line()
            opacity()
            toggle("平滑笔迹", \.smooth, true)
        case .highlight:
            if canvas.highlightShape == .rectangle || canvas.selectedAnnotation?.highlightShape == .rectangle { radius() }
            toggle("正片叠底", \.multiply)
            opacity(default: style.highlightAlpha)
        case .text:
            textOptions(options, canvas: canvas, style: style.textStyle, wrapping: true)
            opacity()
            if canvas.selectedAnnotation != nil {
                options.button(style.pointer == nil ? "添加指向箭头" : "隐藏指向箭头", rebuild: true) { canvas.togglePointer() }
            }
        case .number:
            let format = style.numberFormat ?? .decimal
            options.choices("编号形式", format, rebuild: true) { value in
                if !canvas.updateSelectedAnnotation({
                    let number = $0.number ?? 1
                    $0.appearance.numberFormat = value
                    $0.setNumber(number)
                }) {
                    canvas.updateAppearance { $0.numberFormat = value }
                }
            }
            choose("编号外观", \.badge, .solid)
            options.field("下一个编号", String(canvas.nextNumber)) { if let value = Int($0) { canvas.setNextNumber(value) } }
            options.button("重置接下来的编号", rebuild: true) { canvas.setNextNumber(nil) }
            slider("编号文字比例", \.numberScale, 1, 0.4...2, decimals: 1)
            slider("箭头粗细比例", \.arrowScale, 1, 0.4...2, decimals: 1)
            choose("箭头端点", \.lastEndpoint, .triangle)
            options.color("编号前景色", style.foreground ?? CaptureColor(.white)) { color in canvas.updateAppearance { $0.foreground = color } }
            if let mark = canvas.selectedAnnotation, let current = mark.number {
                options.field("当前编号", String(current)) { value in
                    if let number = Int(value), (0...999_999).contains(number) {
                        canvas.updateSelectedAnnotation { $0.setNumber(number) }
                    }
                }
                options.button(style.pointer == nil ? "添加指向箭头" : "隐藏指向箭头", rebuild: true) { canvas.togglePointer() }
                options.button("编辑序号说明") { [weak self] in self?.closeOptions(); canvas.editNote() }
            }
            toggle("说明导向线", \.noteGuide)
            slider("说明字号 %", \.noteSize, 3, 1...30, decimals: 1)
            textOptions(options, canvas: canvas, style: style.textStyle, wrapping: true)
        case .mosaic, .autoMosaic:
            if tool == .mosaic { choose("覆盖方式", \.area, .rectangle, allowed: [.rectangle, .brush], rebuild: true) }
            choose("处理效果", \.redaction, .pixelate, allowed: tool == .mosaic ? nil : [.pixelate, .blur], rebuild: true)
            if style.redaction == .blur { slider("模糊强度", \.blurStrength, 12, 1...100) }
            else if style.redaction != .repair { slider("像素化强度", \.pixelStrength, 14, 1...100) }
            if tool == .mosaic, style.area != .brush { radius() }
            if tool == .autoMosaic {
                options.toggle("同步相同内容", CaptureAnnotationPreferences.current.syncRedactions) {
                    CaptureAnnotationPreferences.current.syncRedactions = $0
                    canvas.needsDisplay = true
                }
            }
            return
        case .eraser:
            choose("擦除方式", \.area, .brush, allowed: [.rectangle, .brush], rebuild: true)
            if style.area == .rectangle { radius() }
            options.button("清除全部标注") { [weak self] in self?.closeOptions(); canvas.clearAnnotations() }
            return
        case .spotlight:
            choose("亮区形状", \.area, .rectangle, allowed: [.rectangle, .ellipse], rebuild: true)
            if style.area != .ellipse { radius() }
            toggle("描边", \.fill)
            opacity(default: 0.7)
        case .magnifier:
            choose("取样形状", \.area, .rectangle, allowed: [.rectangle, .ellipse], rebuild: true)
            if style.area != .ellipse { radius() }
            slider("放大倍率", \.magnification, 2, 1...8, decimals: 1)
            choose("连线", \.link, .line)
            toggle("包含下层标注", \.sampleMarks)
            toggle("显示像素边缘", \.pixelated)
            toggle("放大区阴影", \.shadow)
        case .watermark:
            let text = canvas.document.marks.last(where: { $0.tool == .watermark })?.text ?? ""
            options.field("水印内容", text) { canvas.updateWatermark($0) }
            options.button("插入截图时间", rebuild: true) {
                let value = canvas.document.marks.last(where: { $0.tool == .watermark })?.text ?? ""
                canvas.updateWatermark(value + "$yyyy-MM-dd HH:mm:ss$")
            }
            choose("排列位置", \.watermarkPosition, .tiled, rebuild: true)
            if style.watermarkPosition == nil || style.watermarkPosition == .tiled {
                slider("平铺间距", \.gap, 20, 0...100)
                slider("平铺角度", \.watermarkAngle, -30, -90...90)
            }
            textOptions(options, canvas: canvas, style: style.textStyle, wrapping: false, watermark: true)
            opacity(default: 0.3)
            options.button("清除水印", rebuild: true) { canvas.updateWatermark("") }
        }
        options.color(tool == .spotlight ? "描边颜色" : "自定义颜色", CaptureColor(ink)) { canvas.updateInk(canvas.color, custom: $0) }
    }

    private func textOptions(_ options: CaptureOptions, canvas: CaptureCanvas, style: CaptureTextStyle,
                             wrapping: Bool, watermark: Bool = false) {
        func change(_ action: @escaping (inout CaptureTextStyle) -> Void) {
            canvas.updateAppearance { action(&$0.textStyle) }
        }
        let families = ["系统字体"] + NSFontManager.shared.availableFontFamilies
        options.menu("字体", items: families, selected: families.firstIndex(of: style.family ?? "系统字体") ?? 0) { index in
            change { $0.family = index == 0 ? nil : families[index] }
        }
        options.toggle("粗体", style.bold == true) { value in change { $0.bold = value } }
        options.toggle("斜体", style.italic == true) { value in change { $0.italic = value } }
        options.toggle("文字描边", (style.outline ?? 0) > 0, rebuild: true) { value in change { $0.outline = value ? 0.3 : nil } }
        if (style.outline ?? 0) > 0 {
            options.slider("描边粗细 %", style.outline ?? 0.3, 0.1...3, decimals: 1) { value in change { $0.outline = value } }
            options.color("描边颜色", style.outlineColor ?? CaptureColor(.black)) { value in change { $0.outlineColor = value } }
        }
        if !watermark {
            options.toggle("文字背景", style.background != nil, rebuild: true) { value in
                change { $0.background = value ? CaptureColor(.black.withAlphaComponent(0.65)) : nil }
            }
            if let background = style.background {
                options.color("背景颜色", background) { value in change { $0.background = value } }
                options.slider("背景透明度 %", (style.backgroundAlpha ?? background.alpha) * 100, 0...100) { value in
                    change { $0.backgroundAlpha = value / 100 }
                }
                options.slider("背景圆角", style.backgroundRadius ?? 0, 0...12, decimals: 1) { value in change { $0.backgroundRadius = value } }
                options.slider("背景内边距", style.padding ?? 1, 0...12, decimals: 1) { value in change { $0.padding = value } }
            }
        }
        if wrapping {
            options.choices("自动换行", style.wrap ?? .word) { value in change { $0.wrap = value } }
        }
    }

    private func showImageEffect(from button: NSView) {
        presentOptions(from: button) { [weak self] options in
            guard let self, let canvas else { return }
            let effect = canvas.document.imageEffect
            @MainActor func update(_ action: (inout CaptureImageEffect) -> Void) {
                action(&canvas.document.imageEffect)
                if CaptureAnnotationPreferences.current.imageEffect != nil {
                    CaptureAnnotationPreferences.current.imageEffect = canvas.document.imageEffect
                }
                canvas.superview?.needsDisplay = true
                canvas.needsDisplay = true
                canvas.changed?()
                refreshTool()
            }
            options.choices("截图效果", effect.kind, rebuild: true) { kind in update { $0.kind = kind } }
            if effect.kind != .none {
                options.slider("强度", effect.strength, 1...100) { value in update { $0.strength = value } }
                options.color("颜色", effect.color) { color in update { $0.color = color } }
            }
            options.toggle("每次截图都使用", CaptureAnnotationPreferences.current.imageEffect != nil) {
                CaptureAnnotationPreferences.current.imageEffect = $0 ? canvas.document.imageEffect : nil
            }
        }
    }

    private func showPreferences(from button: NSView) {
        presentOptions(from: button) { [weak self] in self?.preferences.build($0) }
    }


}

@MainActor
private final class CaptureToolbarSurface: NSView {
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
private final class CaptureToolbarButton: NSButton {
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
