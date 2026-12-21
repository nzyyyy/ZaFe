import AppKit
import SwiftUI

@MainActor
final class CaptureOptions: NSViewController {
    private let rows = NSStackView()
    private var actions: [CaptureControlAction] = []
    private let build: (CaptureOptions) -> Void
    private let inspector: Bool
    private let maximumHeight: CGFloat
    private var picker: ((CaptureOptions) -> Void)?
    var onSizeChange: (() -> Void)?
    var document: MarkupDocument?
    var workspaceTheme: WorkspaceTheme = .native {
        didSet { if isViewLoaded { applyTheme() } }
    }
    private static let headingID = NSUserInterfaceItemIdentifier("WorkspaceAnnotationHeading")

    init(inspector: Bool = false, maximumHeight: CGFloat = 420, build: @escaping (CaptureOptions) -> Void) {
        self.inspector = inspector
        self.maximumHeight = min(420, maximumHeight)
        self.build = build
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = inspector
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = inspector ? 4 : 8
        rows.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        scroll.documentView = rows
        view = scroll
        applyTheme()
        rebuild()
    }

    func rebuild() {
        if let window = view.window, let focused = window.firstResponder as? NSView, focused.isDescendant(of: rows) {
            window.makeFirstResponder(nil)
        }
        for row in rows.arrangedSubviews { row.removeFromSuperview() }
        actions.removeAll()
        (picker ?? build)(self)
        fitToRows()
    }

    private func fitToRows() {
        let size = rows.fittingSize
        let minimum: CGFloat = inspector ? 224 : 264
        let needsScroller = size.height > maximumHeight
        rows.frame = CGRect(origin: .zero, size: CGSize(width: max(minimum, size.width), height: size.height))
        preferredContentSize = CGSize(width: rows.frame.width + (needsScroller ? 14 : 0), height: min(maximumHeight, size.height))
        view.frame.size = preferredContentSize
        onSizeChange?()
        if let scroll = view as? NSScrollView {
            scroll.hasVerticalScroller = needsScroller
            PanelScrollStyling.apply(to: scroll, theme: workspaceTheme)
            scroll.tile()
            let clip = scroll.contentView
            let y = rows.isFlipped ? 0 : max(0, rows.frame.height - clip.bounds.height)
            clip.scroll(to: CGPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
        }
    }

    func heading(_ title: String) {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.identifier = Self.headingID
        label.textColor = workspaceTheme.palette?.accent ?? CaptureStylePreview.accent
        rows.addArrangedSubview(label)
        rows.setCustomSpacing(7, after: label)
    }

    private func applyTheme() {
        let theme = workspaceTheme
        view.appearance = theme.appearanceName.flatMap(NSAppearance.init(named:))
        view.wantsLayer = true
        if inspector, let scroll = view as? NSScrollView {
            scroll.backgroundColor = theme.palette?.canvas ?? WorkspaceTheme.Palette.color(0x25272d)
            scroll.layer?.masksToBounds = true
            scroll.layer?.cornerRadius = theme.panelRadius
            scroll.layer?.borderWidth = 1
            scroll.layer?.borderColor = (theme.palette?.line ?? .darkGray).cgColor
        } else {
            view.layer?.backgroundColor = theme.palette?.canvas.cgColor
        }
        if let scroll = view as? NSScrollView { PanelScrollStyling.apply(to: scroll, theme: theme) }
        for label in rows.arrangedSubviews.compactMap({ $0 as? NSTextField }) where label.identifier == Self.headingID {
            label.textColor = theme.palette?.accent ?? CaptureStylePreview.accent
        }
    }

    func gallery(_ title: String, choices: [CaptureStyleChoice], selected: Int? = nil, action: @escaping (Int) -> Void) {
        heading(title)
        for (index, choice) in choices.enumerated() {
            let button = CaptureStyleMenuRow(choice, chosen: index == selected)
            connect(button) { _ in action(index) }
            rows.addArrangedSubview(button)
        }
    }

    private func pickerControl(_ title: String, choices: [CaptureStyleChoice], selected: Int, action: @escaping (Int) -> Void) {
        guard choices.indices.contains(selected) else { return }
        let current = choices[selected]
        let button = CaptureStyleMenuRow(current, disclosure: true, width: 182)
        button.setAccessibilityLabel(title + "，" + current.title)
        connect(button) { [weak self] _ in
            guard let self else { return }
            picker = { options in options.pickerPage(title, choices: choices, selected: selected, action: action) }
            rebuild()
        }
        add(title, button)
    }

    private func pickerPage(_ title: String, choices: [CaptureStyleChoice], selected: Int, action: @escaping (Int) -> Void) {
        let back = CaptureStyleMenuRow(CaptureStyleChoice(title: "返回" + (title == "字体" ? "文字样式" : "样式设置"),
                                                           preview: CaptureStylePreview(workspaceTheme).symbol("chevron.left")))
        connect(back) { [weak self] _ in
            self?.picker = nil
            self?.pickerAction = nil
            self?.rebuild()
        }
        rows.addArrangedSubview(back)
        heading(title)
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 2
        let populate: (String) -> Void = { [weak self] filter in
            guard let self else { return }
            for row in list.arrangedSubviews { row.removeFromSuperview() }
            for (index, choice) in choices.enumerated() where filter.isEmpty || choice.title.localizedCaseInsensitiveContains(filter) {
                let button = CaptureStyleMenuRow(choice, chosen: index == selected)
                button.workspaceTheme = workspaceTheme
                button.target = self
                button.action = #selector(choosePickerRow(_:))
                button.tag = index
                list.addArrangedSubview(button)
            }
        }
        pickerAction = action
        if choices.count > 18 {
            let search = NSSearchField()
            search.contentType = .zafeSearch
            search.placeholderString = "搜索" + title
            search.sendsSearchStringImmediately = true
            search.widthAnchor.constraint(equalToConstant: 238).isActive = true
            connect(search) { [weak self] sender in
                populate(sender.stringValue)
                self?.fitToRows()
            }
            rows.addArrangedSubview(search)
        }
        rows.addArrangedSubview(list)
        populate("")
    }

    private var pickerAction: ((Int) -> Void)?

    @objc private func choosePickerRow(_ sender: NSButton) {
        let action = pickerAction
        pickerAction = nil
        picker = nil
        action?(sender.tag)
        rebuild()
    }

    func toggle(_ title: String, _ value: Bool, rebuild: Bool = false, action: @escaping (Bool) -> Void) {
        if inspector {
            let button = CaptureStyleMenuRow(CaptureStyleChoice(title: title, preview: CaptureStylePreview(workspaceTheme).symbol(value ? "checkmark.square.fill" : "square")),
                                             chosen: value)
            connect(button) { [weak self] _ in
                action(!value)
                self?.rebuild()
            }
            rows.addArrangedSubview(button)
            return
        }
        let button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        button.state = value ? .on : .off
        connect(button) { [weak self] sender in
            action((sender as? NSButton)?.state == .on)
            if rebuild { self?.rebuild() }
        }
        rows.addArrangedSubview(button)
    }

    func choices<T: CaptureStyleOption>(_ title: String, _ value: T, options: [T]? = nil, rebuild: Bool = false,
                                        action: @escaping (T) -> Void) {
        let items = options ?? Array(T.allCases)
        let selected = items.firstIndex(of: value) ?? 0
        if inspector {
            pickerControl(title, choices: items.map(CaptureStylePreview(workspaceTheme).choice), selected: selected) { action(items[$0]) }
            return
        }
        menu(title, items: items.map(\.title), selected: selected, rebuild: rebuild) {
            action(items[$0])
        }
    }

    func menu(_ title: String, items: [String], selected: Int, rebuild: Bool = false, action: @escaping (Int) -> Void) {
        if inspector {
            pickerControl(title, choices: items.map { CaptureStyleChoice(title: $0) }, selected: selected, action: action)
            return
        }
        let popup = NSPopUpButton()
        popup.addItems(withTitles: items)
        popup.selectItem(at: selected)
        popup.setAccessibilityLabel(title)
        popup.widthAnchor.constraint(lessThanOrEqualToConstant: 175).isActive = true
        connect(popup) { [weak self] sender in
            guard let index = (sender as? NSPopUpButton)?.indexOfSelectedItem, items.indices.contains(index) else { return }
            action(index)
            if rebuild { self?.rebuild() }
        }
        add(title, popup)
    }

    func slider(_ title: String, _ value: CGFloat, _ range: ClosedRange<CGFloat>, decimals: Int = 0,
                action: @escaping (CGFloat) -> Void) {
        let slider = CaptureSettingsSlider(value: Double(value), minValue: Double(range.lowerBound),
                                           maxValue: Double(range.upperBound), target: nil, action: nil)
        slider.isContinuous = true
        if inspector { slider.trackFillColor = workspaceTheme.palette?.accent ?? CaptureStylePreview.accent }
        slider.document = document
        slider.widthAnchor.constraint(equalToConstant: 121).isActive = true
        slider.setAccessibilityLabel(title)
        let field = NSTextField(string: String(format: "%.*f", decimals, Double(value)))
        field.contentType = .zafeAnnotation
        field.setAccessibilityLabel(title + "数值")
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.widthAnchor.constraint(equalToConstant: 42).isActive = true
        field.cell?.sendsActionOnEndEditing = true
        connect(slider) { [weak field] sender in
            let value = sender.doubleValue
            field?.stringValue = String(format: "%.*f", decimals, value)
            action(decimals == 0 ? CGFloat(value.rounded()) : CGFloat(value))
        }
        connect(field) { [weak slider] sender in
            guard let slider else { return }
            if let number = Double(sender.stringValue), number.isFinite {
                let value = min(range.upperBound, max(range.lowerBound, CGFloat(number)))
                slider.doubleValue = Double(value)
                action(decimals == 0 ? value.rounded() : value)
            }
            sender.stringValue = String(format: "%.*f", decimals, slider.doubleValue)
        }
        add(title, slider, field)
    }

    func palette(_ title: String, _ value: String, action: @escaping (String) -> Void) {
        let editor = AnnotationPalette(title: title, value: value, save: action)
            .workspaceTheme(workspaceTheme)
            .frame(width: 320, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in self?.fitToRows() }
            }
        rows.addArrangedSubview(NSHostingView(rootView: editor))
    }

    func field(_ title: String, _ value: String, action: @escaping (String) -> Void) {
        let field = NSTextField(string: value)
        field.contentType = .zafeAnnotation
        field.setAccessibilityLabel(title)
        field.widthAnchor.constraint(equalToConstant: 165).isActive = true
        field.cell?.sendsActionOnEndEditing = true
        connect(field) { action($0.stringValue) }
        add(title, field)
    }

    func color(_ title: String, _ value: CaptureColor, action: @escaping (CaptureColor) -> Void) {
        let well = NSColorWell()
        well.colorWellStyle = .minimal
        well.color = value.appKit
        well.setAccessibilityLabel(title)
        let field = NSTextField(string: value.hex)
        field.contentType = .zafeAnnotation
        field.setAccessibilityLabel(title + "十六进制值")
        field.widthAnchor.constraint(equalToConstant: 80).isActive = true
        field.cell?.sendsActionOnEndEditing = true
        connect(well) { [weak field] sender in
            guard let well = sender as? NSColorWell else { return }
            let color = CaptureColor(well.color)
            field?.stringValue = color.hex
            action(color)
        }
        connect(field) { [weak well] sender in
            guard let color = CaptureColor(hex: sender.stringValue) else { return }
            well?.color = color.appKit
            action(color)
        }
        add(title, well, field)
    }

    func button(_ title: String, rebuild: Bool = false, action: @escaping () -> Void) {
        if inspector {
            let button = CaptureStyleMenuRow(CaptureStyleChoice(title: title))
            connect(button) { [weak self] _ in
                action()
                if rebuild { self?.rebuild() }
            }
            rows.addArrangedSubview(button)
        } else {
            rows.addArrangedSubview(captureButton(title) { [weak self] in
                action()
                if rebuild { self?.rebuild() }
            })
        }
    }

    func label(_ text: String) {
        rows.addArrangedSubview(NSTextField(wrappingLabelWithString: text))
    }

    private func add(_ title: String, _ controls: NSView...) {
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 88).isActive = true
        label.lineBreakMode = .byTruncatingTail
        let row = NSStackView(views: [label] + controls)
        row.alignment = .centerY
        row.spacing = 8
        rows.addArrangedSubview(row)
    }

    private func connect(_ control: NSControl, _ action: @escaping (NSControl) -> Void) {
        (control as? CaptureStyleMenuRow)?.workspaceTheme = workspaceTheme
        let target = CaptureControlAction(action)
        control.target = target
        control.action = #selector(CaptureControlAction.invoke(_:))
        actions.append(target)
    }
}

@MainActor
private final class CaptureControlAction: NSObject {
    private let action: (NSControl) -> Void
    init(_ action: @escaping (NSControl) -> Void) { self.action = action }
    @objc func invoke(_ control: NSControl) { action(control) }
}

@MainActor
final class CaptureSettingsSlider: NSSlider {
    weak var document: MarkupDocument?
    weak var canvas: CaptureCanvas?

    override func mouseDown(with event: NSEvent) {
        let keepsDraft = canvas?.editingText == true && canvas?.keepingTextFocus == false
        if keepsDraft { canvas?.keepingTextFocus = true }
        document?.beginChange()
        super.mouseDown(with: event)
        document?.endChange()
        if keepsDraft {
            canvas?.keepingTextFocus = false
            canvas?.restoreTextFocus()
        }
    }
}

extension CaptureColor {
    var hex: String {
        let bytes = [red, green, blue, alpha].map { Int((min(1, max(0, $0)) * 255).rounded()) }
        let digits = (alpha >= 1 ? bytes.prefix(3) : bytes[...]).map { String(format: "%02X", $0) }
        return "#" + digits.joined()
    }

    init?(hex: String) {
        let value = hex.trimmingCharacters(in: .whitespacesAndNewlines).trimmingPrefix("#")
        guard [6, 8].contains(value.count), let raw = UInt32(value, radix: 16) else { return nil }
        let padded = value.count == 6 ? (raw << 8) | 255 : raw
        red = CGFloat((padded >> 24) & 255) / 255
        green = CGFloat((padded >> 16) & 255) / 255
        blue = CGFloat((padded >> 8) & 255) / 255
        alpha = CGFloat(padded & 255) / 255
    }
}
