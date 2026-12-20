import AppKit
import Observation
import SwiftUI

@MainActor
final class CaptureOCRWindow: NSWindow, NSWindowDelegate, NSTextViewDelegate {
    let textView = CaptureOCRTextView()
    private let imageView = CaptureOCRImageView(frame: .zero)
    private let statusLabel = NSTextField(labelWithString: "")
    private let retryButton = NSButton()
    let footerModel = CaptureOCRFooterModel()
    private let recognize: (CGImage) async throws -> CaptureOCRResult
    private let copyText: (String) throws -> Void
    private let favoriteText: (String) throws -> Void
    private var snapshot: CGImage?
    private var task: Task<Void, Never>?
    private var requestID: UUID?
    private var workspaceTheme: WorkspaceTheme = .native
    var onClose: (() -> Void)?

    func applyWorkspaceTheme(_ theme: WorkspaceTheme) {
        workspaceTheme = theme
        theme.apply(to: self, opaque: true)
        let palette = theme.palette
        textView.backgroundColor = palette?.canvas ?? .textBackgroundColor
        textView.textColor = palette?.ink ?? .labelColor
        statusLabel.textColor = palette?.muted ?? .secondaryLabelColor
        imageView.layer?.backgroundColor = (palette?.surface ?? .windowBackgroundColor).cgColor
        retryButton.contentTintColor = palette?.accent
        footerModel.theme = theme
        if let scroll = textView.enclosingScrollView {
            scroll.backgroundColor = palette?.canvas ?? .textBackgroundColor
            PanelScrollStyling.apply(to: scroll, theme: theme)
        }
        updateFooter()
    }

    init(recognize: @escaping (CGImage) async throws -> CaptureOCRResult = CaptureOCR.recognize,
         copyText: @escaping (String) throws -> Void, favoriteText: @escaping (String) throws -> Void) {
        self.recognize = recognize
        self.copyText = copyText
        self.favoriteText = favoriteText
        super.init(contentRect: NSRect(x: 0, y: 0, width: 820, height: 465),
                   styleMask: [.titled, .closable, .resizable, .miniaturizable],
                   backing: .buffered, defer: false)
        title = "识别文字"
        isReleasedWhenClosed = false
        contentMinSize = NSSize(width: 560, height: 280)
        delegate = self
        buildContent()
    }

    private func buildContent() {
        imageView.onSelect = { [weak self] range, endpoint in
            self?.select(range ?? NSRange(location: 0, length: 0), reveal: endpoint)
        }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.font = .systemFont(ofSize: 14)
        textView.textContainerInset = NSSize(width: 19, height: 19)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel("识别结果")
        textView.delegate = self
        textView.onCopy = { [weak self] in self?.copyCurrent() }
        let menu = NSMenu()
        for (title, action) in [("复制所选", #selector(copySelection)), ("复制全文", #selector(copyAll)),
                                ("收藏文字", #selector(favorite))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        textView.menu = menu

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let right = NSView()
        right.addSubview(scroll)

        configure(retryButton, title: "重试", action: #selector(retry))
        footerModel.onCopySelection = { [weak self] in self?.copySelection() }
        footerModel.onCopyAll = { [weak self] in self?.copyAll() }
        footerModel.onFavorite = { [weak self] in self?.favorite() }
        let footerHost = NSHostingView(rootView: CaptureOCRFooterView(model: footerModel))
        footerHost.sizingOptions = []
        footerHost.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center
        let status = NSStackView(views: [statusLabel, retryButton])
        status.orientation = .vertical
        status.alignment = .centerX
        status.spacing = 8
        status.translatesAutoresizingMaskIntoConstraints = false
        right.addSubview(status)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: right.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: right.bottomAnchor),
            status.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])

        let split = NSSplitViewController()
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        for view in [imageView, right] {
            let controller = NSViewController()
            controller.view = view
            let item = NSSplitViewItem(viewController: controller)
            item.minimumThickness = 235
            item.preferredThicknessFraction = 0.5
            split.addSplitViewItem(item)
        }
        let container = NSViewController()
        container.view = NSView()
        container.addChild(split)
        let footer = footerHost
        for child in [split.view, footer] {
            child.translatesAutoresizingMaskIntoConstraints = false
            container.view.addSubview(child)
            child.leadingAnchor.constraint(equalTo: container.view.leadingAnchor).isActive = true
            child.trailingAnchor.constraint(equalTo: container.view.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            split.view.topAnchor.constraint(equalTo: container.view.topAnchor),
            split.view.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.bottomAnchor.constraint(equalTo: container.view.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 40)
        ])
        contentViewController = container
        applyWorkspaceTheme(workspaceTheme)
        update(result: nil, status: "")
    }

    private func configure(_ button: NSButton, title: String, action: Selector) {
        button.title = title
        button.bezelStyle = .rounded
        button.target = self
        button.action = action
    }

    func present(on screen: NSScreen?) {
        if !isVisible {
            if let visible = screen?.visibleFrame {
                let width = min(frame.width, visible.width)
                let height = min(frame.height, visible.height)
                setFrame(NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2,
                                width: width, height: height), display: false)
            } else { center() }
        }
        NSApp.activate()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(nil)
    }

    func loadIndexed(_ image: CGImage, result: CaptureOCRResult, selection: NSRange?) {
        imageView.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        update(result: result, status: "")
        if let selection { select(selection, reveal: selection.location) }
    }

    @discardableResult
    func load(_ image: CGImage) -> Task<Void, Never> {
        snapshot = image
        imageView.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        update(result: nil, status: "正在识别…")
        let previous = task
        previous?.cancel()
        let id = UUID()
        requestID = id
        let recognize = self.recognize
        let work = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled, self?.requestID == id, let image = self?.snapshot else { return }
            defer {
                if self?.requestID == id { self?.task = nil }
            }
            do {
                let result = try await recognize(image)
                guard !Task.isCancelled, self?.requestID == id else { return }
                if result.words.isEmpty {
                    self?.update(result: nil, status: "未识别到文字")
                } else {
                    self?.update(result: result, status: "")
                }
            } catch {
                guard !Task.isCancelled, self?.requestID == id else { return }
                self?.update(result: nil, status: "文字识别失败", canRetry: true)
            }
        }
        task = work
        return work
    }

    private func update(result: CaptureOCRResult?, status: String, canRetry: Bool = false) {
        footerModel.resetFeedback()
        imageView.result = result
        textView.string = result?.text ?? ""
        select(NSRange(location: 0, length: 0))
        statusLabel.stringValue = status
        statusLabel.isHidden = status.isEmpty
        retryButton.isHidden = !canRetry
        updateFooter()
    }

    private func select(_ range: NSRange, reveal endpoint: Int? = nil) {
        if textView.selectedRange() != range { textView.setSelectedRange(range) }
        syncSelection()
        if let endpoint { textView.scrollRangeToVisible(NSRange(location: endpoint, length: 0)) }
    }

    private func syncSelection() {
        imageView.selection = textView.selectedRange()
        updateFooter()
    }

    private func updateFooter() {
        let lines = textView.string.isEmpty ? 0 : textView.string.split(separator: "\n", omittingEmptySubsequences: false).count
        let hasSelection = textView.selectedRange().length > 0
        footerModel.lineCount = lines
        footerModel.hasSelection = hasSelection
        footerModel.statusText = lines > 0 ? "识别结果 · \(lines) 行" : "识别未完成"
    }

    func textViewDidChangeSelection(_ notification: Notification) { syncSelection() }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53, modifiers.isEmpty { close(); return }
            if modifiers == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a":
                    if let result = imageView.result { select(result.fullRange) }
                    return
                case "c":
                    copyCurrent()
                    return
                default: break
                }
            }
        }
        super.sendEvent(event)
    }

    @objc func copySelection() {
        if let text = imageView.result?.text(in: textView.selectedRange()) { footerModel.perform(.selection) { try copyText(text) } }
    }

    @objc func copyAll() {
        if let result = imageView.result { footerModel.perform(.all) { try copyText(result.text) } }
    }

    private func copyCurrent() {
        if textView.selectedRange().length > 0 { copySelection() }
        else { copyAll() }
    }

    @objc private func favorite() {
        guard let result = imageView.result else { return }
        let selection = textView.selectedRange()
        guard let text = selection.length == 0 ? result.text : result.text(in: selection) else { return }
        footerModel.perform(.favorite) { try favoriteText(text) }
    }

    @objc private func retry() {
        if let snapshot { load(snapshot) }
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copySelection): imageView.result != nil && textView.selectedRange().length > 0
        case #selector(copyAll), #selector(favorite): imageView.result != nil
        default: super.validateMenuItem(menuItem)
        }
    }

    func windowWillClose(_ notification: Notification) {
        let wasKey = isKeyWindow
        task?.cancel()
        requestID = nil
        snapshot = nil
        imageView.image = nil
        update(result: nil, status: "")
        let restoreFocus = onClose
        onClose = nil
        if wasKey, NSApp.isActive, let restoreFocus {
            DispatchQueue.main.async {
                if NSApp.isActive { restoreFocus() }
            }
        }
    }
}

@Observable @MainActor
final class CaptureOCRFooterModel {
    var theme: WorkspaceTheme = .native
    var lineCount = 0
    var hasSelection = false
    var statusText = "识别未完成"
    enum Action { case selection, all, favorite }
    var completed: Action?
    var failure: String?
    @ObservationIgnored private var reset: Task<Void, Never>?

    func resetFeedback() {
        reset?.cancel()
        failure = nil
        completed = nil
    }

    func perform(_ action: Action, work: () throws -> Void) {
        resetFeedback()
        do {
            try work()
            completed = action
            reset = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
                self?.completed = nil
            }
        } catch {
            failure = (action == .favorite ? "收藏失败" : "复制失败") + "，请重试。" + error.localizedDescription
            AccessibilityNotification.Announcement(failure ?? "").post()
        }
    }
    @ObservationIgnored var onCopySelection: (() -> Void)?
    @ObservationIgnored var onCopyAll: (() -> Void)?
    @ObservationIgnored var onFavorite: (() -> Void)?
}

private struct CaptureOCRFooterView: View {
    let model: CaptureOCRFooterModel

    var body: some View {
        let theme = model.theme
        HStack(spacing: 9) {
            Text(model.failure ?? model.statusText)
                .font(.system(size: 11))
                .foregroundStyle(model.failure == nil ? theme.muted : theme.dangerColor)
                .lineLimit(2)
                .truncationMode(.tail)
                .accessibilityLabel(model.failure ?? model.statusText)
                .help(model.failure ?? model.statusText)
            Spacer(minLength: 0)
            Button(model.completed == .selection ? "已复制 ✓" : "复制所选") { model.onCopySelection?() }
                .buttonStyle(CaptureControlButtonStyle())
                .disabled(!model.hasSelection)
                .accessibilityLabel("复制所选")
            Button(model.completed == .all ? "已复制 ✓" : "复制全文") { model.onCopyAll?() }
                .buttonStyle(CaptureControlButtonStyle(prominent: true))
                .disabled(model.lineCount == 0)
                .accessibilityLabel("复制全文")
            Button { model.onFavorite?() } label: {
                FoldIcon(model.completed == .favorite ? "checkmark" : "star")
            }
            .buttonStyle(CaptureControlButtonStyle(kind: .icon))
            .disabled(model.lineCount == 0)
            .accessibilityLabel("收藏").help("收藏所选文字或全文")
        }
        .padding(.horizontal, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.surface)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(theme.line).frame(height: 1)
                .allowsHitTesting(false)
        }
        .workspaceTheme(theme)
    }
}

@MainActor
final class CaptureOCRTextView: NSTextView {
    var onCopy: (() -> Void)?

    override func copy(_ sender: Any?) { onCopy?() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return !string.isEmpty }
        return super.validateUserInterfaceItem(item)
    }
}

@MainActor
private final class CaptureOCRImageView: NSView {
    private let preview = NSImageView()
    private let highlight = CaptureOCRHighlightView()

    var image: NSImage? {
        get { preview.image }
        set {
            preview.image = newValue
            needsLayout = true
        }
    }

    var result: CaptureOCRResult? {
        get { highlight.result }
        set {
            highlight.result = newValue
            anchor = nil
            window?.invalidateCursorRects(for: self)
        }
    }

    var selection: NSRange {
        get { highlight.selection }
        set { highlight.selection = newValue }
    }

    var onSelect: ((NSRange?, Int?) -> Void)?
    private var anchor: Int?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        preview.wantsLayer = true
        preview.imageScaling = .scaleAxesIndependently
        preview.setAccessibilityElement(false)
        highlight.wantsLayer = true
        addSubview(preview)
        addSubview(highlight)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("原始图像")
    }

    required init?(coder: NSCoder) { nil }

    private var imageRect: CGRect {
        let available = bounds.insetBy(dx: 15, dy: 15)
        guard !available.isEmpty, let size = image?.size, size.width > 0, size.height > 0 else { return .zero }
        let scale = min(available.width / size.width, available.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(x: available.midX - width / 2, y: available.midY - height / 2, width: width, height: height)
    }

    override func layout() {
        super.layout()
        let rect = imageRect
        preview.frame = rect
        highlight.frame = rect
        window?.invalidateCursorRects(for: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func resetCursorRects() {
        if result != nil, !imageRect.isEmpty { addCursorRect(imageRect, cursor: .iBeam) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let rect = imageRect
        guard let result else { return }
        anchor = rect.contains(point) ? result.wordIndex(at: normalized(point, in: rect), nearest: false) : nil
        let range = anchor.map { result.ranges[$0] }
        onSelect?(range, range?.location)
    }

    override func mouseDragged(with event: NSEvent) {
        let rect = imageRect
        guard !rect.isEmpty, let anchor, let result,
              let end = result.wordIndex(at: normalized(convert(event.locationInWindow, from: nil), in: rect),
                                         nearest: true) else { return }
        onSelect?(result.range(from: anchor, through: end), result.ranges[end].location)
    }

    override func mouseUp(with event: NSEvent) { anchor = nil }

    private func normalized(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
    }
}

@MainActor
private final class CaptureOCRHighlightView: NSView {
    var result: CaptureOCRResult? { didSet { needsDisplay = true } }
    var selection = NSRange(location: 0, length: 0) {
        didSet { if selection != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let result, selection.length > 0 else { return }
        let transform = CGAffineTransform(scaleX: bounds.width, y: bounds.height)
        NSColor.controlAccentColor.withAlphaComponent(0.45).setFill()
        for (word, range) in zip(result.words, result.ranges) where NSIntersectionRange(range, selection).length > 0 {
            guard !word.box.isEmpty else { continue }
            NSBezierPath(roundedRect: word.box.applying(transform), xRadius: 2, yRadius: 2).fill()
        }
    }
}
