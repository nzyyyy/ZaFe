import AppKit

enum PinContent: Codable {
    case image
    case text(String)
    case file(FileReference)
}

struct PinRecord: Codable, Identifiable {
    let id: UUID
    var content: PinContent
    var frame: CGRect
    var opacity: Double = 1
    var locked = false
    var passesMouse = false
    var marks: [CaptureMark] = []
    var closedAt: Date?
    var imageEffect: CaptureImageEffect? = nil
}

struct PinArchive {
    let directory: URL
    private var manifest: URL { directory.appendingPathComponent("pins.json") }

    func load() throws -> [PinRecord] {
        guard FileManager.default.fileExists(atPath: manifest.path) else { return [] }
        return try JSONDecoder().decode([PinRecord].self, from: Data(contentsOf: manifest))
    }

    func write(_ records: [PinRecord]) throws {
        try prepareDirectory()
        try JSONEncoder().encode(records).write(to: manifest, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifest.path)
    }

    func writeImage(_ png: Data, id: UUID) throws {
        try prepareDirectory()
        let url = imageURL(id)
        try png.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func imageURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString).appendingPathExtension("png") }

    static func prune(_ records: inout [PinRecord], keeping limit: Int = 20) -> [UUID] {
        let closed = records.filter { $0.closedAt != nil }.sorted { $0.closedAt! > $1.closedAt! }
        let removed = Set(closed.dropFirst(limit).map(\.id))
        records.removeAll { removed.contains($0.id) }
        return Array(removed)
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}

@MainActor
final class PinShelf: NSObject, NSWindowDelegate {
    private let archive: PinArchive
    private var records: [PinRecord] = []
    private var loaded = false
    private var windows: [UUID: PinPanel] = [:]
    private var persistTask: Task<Void, Never>?
    var hasVisibleWindows: Bool { windows.values.contains { $0.isVisible } }
    var onCommand: ((CaptureCommand, CaptureCanvas, NSWindow) -> Void)?
    var report: ((Error) -> Void)?
    var workspaceTheme: WorkspaceTheme = .native {
        didSet { for panel in windows.values { panel.applyWorkspaceTheme(workspaceTheme) } }
    }

    init(directory: URL) { archive = PinArchive(directory: directory) }

    func restoreOpen() {
        guard load() else { return }
        for record in records where record.closedAt == nil && windows[record.id] == nil {
            do { try present(record, key: false) }
            catch { report?(error) }
        }
    }

    func restoreLast() {
        guard load(), let index = records.indices.filter({ records[$0].closedAt != nil })
            .max(by: { records[$0].closedAt! < records[$1].closedAt! }) else { return }
        do {
            try present(records[index], key: true)
            records[index].closedAt = nil
            persist()
        } catch { report?(error) }
    }

    func openImage(_ image: CGImage, marks: [CaptureMark], near frame: CGRect?, effect: CaptureImageEffect? = nil) throws {
        let id = UUID()
        let size = CGSize(width: image.width, height: image.height)
        let scale = min(1, 620 / max(size.width, size.height))
        let suggested = frame ?? Self.defaultFrame(size: CGSize(width: max(120, size.width * scale), height: max(85, size.height * scale)))
        try add(PinRecord(id: id, content: .image, frame: suggested, marks: marks, imageEffect: effect),
                png: MarkupDocument.png(image))
    }

    @discardableResult
    func open(_ payload: ClipboardPayload) throws -> Bool {
        guard load() else { return false }
        switch payload {
        case .image(let bytes):
            try openImage(MarkupDocument.decode(bytes), marks: [], near: nil)
        case .text(let text):
            try add(PinRecord(id: UUID(), content: .text(text), frame: Self.defaultFrame(size: CGSize(width: 380, height: 230))))
        case .files(let files):
            let references = try files.map { try FileReference(url: $0) }
            for (index, reference) in references.enumerated() {
                let frame = Self.defaultFrame(size: CGSize(width: 350, height: 215)).offsetBy(dx: CGFloat(index % 8) * 16, dy: -CGFloat(index % 8) * 16)
                try add(PinRecord(id: UUID(), content: .file(reference), frame: frame))
            }
        }
        return true
    }

    private func add(_ record: PinRecord, png: Data? = nil) throws {
        guard load() else { return }
        if let png { try archive.writeImage(png, id: record.id) }
        do {
            try present(record, key: true)
            records.append(record)
            persist()
        } catch {
            if png != nil { try? FileManager.default.removeItem(at: archive.imageURL(record.id)) }
            throw error
        }
    }

    private func load() -> Bool {
        guard !loaded else { return true }
        do {
            records = try archive.load()
            loaded = true
            return true
        } catch {
            report?(error)
            return false
        }
    }

    private func present(_ record: PinRecord, key: Bool) throws {
        let panel = PinPanel(record: record, frame: Self.visibleFrame(record.frame))
        panel.applyWorkspaceTheme(workspaceTheme)
        panel.delegate = self
        panel.onReport = { [weak self] in self?.report?($0) }
        panel.onChange = { [weak self, weak panel] in
            guard let self, let panel else { return }
            update(panel)
        }
        panel.onCaptureCommand = { [weak self, weak panel] command, canvas in
            guard let panel else { return }
            self?.onCommand?(command, canvas, panel)
        }
        switch record.content {
        case .image:
            let image = try MarkupDocument.decode(Data(contentsOf: archive.imageURL(record.id)))
            panel.showImage(MarkupDocument(image: image, marks: record.marks, imageEffect: record.imageEffect ?? .init()))
        case .text(let text):
            panel.showText(text)
        case .file(let reference):
            panel.showFile(reference)
        }
        windows[record.id] = panel
        if key && !record.passesMouse { panel.makeKeyAndOrderFront(nil) }
        else { panel.orderFrontRegardless() }
    }

    func disablePassThrough() {
        for panel in windows.values where panel.ignoresMouseEvents {
            panel.setPassThrough(false)
            update(panel)
        }
    }

    func stop() {
        guard loaded else { return }
        for panel in windows.values {
            panel.canvas?.finishTextEditing()
            panel.closeMarkupOptions()
            panel.orderOut(nil)
        }
        persistTask?.cancel()
        persist()
    }

    func windowDidMove(_ notification: Notification) {
        if let panel = notification.object as? PinPanel { update(panel) }
    }

    func windowDidResize(_ notification: Notification) {
        if let panel = notification.object as? PinPanel { update(panel) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? PinPanel,
              let index = records.firstIndex(where: { $0.id == panel.pinID }) else { return }
        panel.canvas?.finishTextEditing()
        panel.closeMarkupOptions()
        records[index].closedAt = .now
        windows.removeValue(forKey: panel.pinID)
        let removed = PinArchive.prune(&records)
        if persist() {
            for id in removed { try? FileManager.default.removeItem(at: archive.imageURL(id)) }
        }
    }

    private func update(_ panel: PinPanel) {
        guard let index = records.firstIndex(where: { $0.id == panel.pinID }) else { return }
        records[index].frame = panel.frame
        records[index].opacity = panel.alphaValue
        records[index].locked = panel.locked
        records[index].passesMouse = panel.ignoresMouseEvents
        if let document = panel.canvas?.document {
            records[index].marks = document.marks
            records[index].imageEffect = document.imageEffect.kind == .none ? nil : document.imageEffect
        }
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            try archive.write(records)
            return true
        } catch {
            report?(error)
            return false
        }
    }

    private static func defaultFrame(size: CGSize) -> CGRect {
        let point = NSEvent.mouseLocation
        return CGRect(x: point.x + 10, y: point.y - size.height - 10, width: size.width, height: size.height)
    }

    static func visibleFrame(_ frame: CGRect) -> CGRect {
        let point = CGPoint(x: frame.midX, y: frame.midY)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.visibleFrame.contains(point) }
            ?? NSScreen.screens.first { $0.visibleFrame.contains(mouse) } ?? NSScreen.main
        guard let available = screen?.visibleFrame else { return frame }
        let width = min(available.width, max(120, frame.width))
        let height = min(available.height, max(72, frame.height))
        return CGRect(x: min(max(available.minX, frame.minX), available.maxX - width),
                      y: min(max(available.minY, frame.minY), available.maxY - height),
                      width: width, height: height)
    }
}

@MainActor
private final class PinPanel: NSPanel, NSMenuDelegate {
    let pinID: UUID
    var locked: Bool
    let bodyView = PinBody()
    var canvas: CaptureCanvas?
    var onChange: (() -> Void)?
    var onReport: ((Error) -> Void)?
    var onCaptureCommand: ((CaptureCommand, CaptureCanvas) -> Void)?
    private var annotationTools: CaptureToolbar?
    private var textView: NSTextView?
    private var file: FileReference?
    private var workspaceTheme: WorkspaceTheme = .native
    private weak var chrome: CaptureWebControls?
    private var showingControls = false

    override var canBecomeKey: Bool { true }

    init(record: PinRecord, frame: CGRect) {
        pinID = record.id
        locked = record.locked
        super.init(contentRect: frame, styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = "ZaFe 贴图"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        alphaValue = min(1, max(0.2, record.opacity))
        ignoresMouseEvents = record.passesMouse
        contentMinSize = CGSize(width: 120, height: 72)
        contentView = bodyView
        let menu = NSMenu()
        menu.delegate = self
        bodyView.menu = menu
        let chrome = CaptureWebControls(.pin, frame: bodyView.bounds, fallback: NSView())
        chrome.onAction = { [weak self] action, value in self?.handleChrome(action, value: value) }
        chrome.onPresentationChanged = { [weak self] visible in
            self?.bodyView.webReady = visible
            self?.bodyView.needsLayout = true
        }
        bodyView.addSubview(chrome, positioned: .below, relativeTo: nil)
        bodyView.chrome = chrome
        self.chrome = chrome
        standardWindowButton(.zoomButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        applyLock()
    }

    required init?(coder: NSCoder) { nil }

    func applyWorkspaceTheme(_ theme: WorkspaceTheme) {
        workspaceTheme = theme
        theme.apply(to: self, opaque: true)
        annotationTools?.workspaceTheme = theme
        textView?.backgroundColor = theme.palette?.canvas ?? .textBackgroundColor
        textView?.textColor = theme.palette?.ink ?? .labelColor
        if let scroll = textView?.enclosingScrollView { PanelScrollStyling.apply(to: scroll, theme: theme) }
        bodyView.needsDisplay = true
        updateChrome()
    }

    func showImage(_ document: MarkupDocument) {
        let canvas = CaptureCanvas(document: document, directEditing: true)
        canvas.changed = { [weak self] in self?.onChange?() }
        acceptsMouseMovedEvents = true
        canvas.menu = bodyView.menu
        bodyView.addSubview(canvas)
        bodyView.imageSize = CGSize(width: document.image.width, height: document.image.height)
        bodyView.body = canvas
        self.canvas = canvas
        updateChrome()
    }

    func showText(_ text: String) {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        let view = NSTextView()
        view.backgroundColor = .textBackgroundColor
        view.isEditable = false
        view.isSelectable = true
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.textContainerInset = CGSize(width: 12, height: 14)
        view.textContainer?.widthTracksTextView = true
        view.font = .systemFont(ofSize: 14)
        view.string = text
        scroll.documentView = view
        bodyView.addSubview(scroll)
        bodyView.body = scroll
        textView = view
        applyWorkspaceTheme(workspaceTheme)
    }

    func showFile(_ file: FileReference) {
        self.file = file
        let view = PinFileView(file: file)
        view.report = { [weak self] in self?.onReport?($0) }
        view.menu = bodyView.menu
        bodyView.addSubview(view)
        bodyView.body = view
        updateChrome()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        if canvas != nil || textView != nil { add("复制", #selector(copyPin)) }
        if canvas != nil {
            add(annotationTools == nil ? "显示标注工具" : "隐藏标注工具", #selector(toggleMarkup))
            add("识别文字", #selector(recognize))
            add("另存为 PNG…", #selector(savePNG))
            add("收藏图片", #selector(favorite))
        }
        if file != nil { add("打开文件", #selector(openFile)) }
        menu.addItem(.separator())
        add(locked ? "解锁" : "锁定", #selector(toggleLock))
        add("开启鼠标穿透", #selector(passThrough))
        add("关闭贴图", #selector(closePin))
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !locked, bodyView.showsChrome {
            let point = bodyView.convert(event.locationInWindow, from: nil)
            let frame = bodyView.bounds
            if point.y >= frame.maxY - 49, point.x > 58, point.x < frame.maxX - 108 {
                performDrag(with: event)
                return
            }
        }
        if event.type == .keyDown, firstResponder is NSTextView {
            super.sendEvent(event)
            return
        }
        if let canvas, event.type == .keyDown {
            if event.keyCode == 49, event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty {
                toggleMarkup()
                return
            }
            if annotationTools != nil, canvas.annotationKey(event) { return }
            if event.keyCode == 53, annotationTools?.closeOptions() == true || canvas.deselectAnnotation() { return }
        }
        if event.type == .scrollWheel, annotationTools != nil, let canvas,
           canvas.bounds.contains(canvas.convert(event.locationInWindow, from: nil)), canvas.adjustWithScroll(event) { return }
        if event.type == .scrollWheel, event.modifierFlags.contains(.command) {
            alphaValue = min(1, max(0.2, alphaValue + (event.scrollingDeltaY > 0 ? 0.05 : -0.05)))
            onChange?()
            updateChrome()
        } else if event.type == .scrollWheel, canvas != nil, !locked, abs(event.scrollingDeltaY) > 0.5 {
            let factor = event.scrollingDeltaY > 0 ? 1.10 : 1 / 1.10
            let rect = CGRect(x: frame.minX, y: frame.maxY - frame.height * factor,
                              width: frame.width * factor, height: frame.height * factor)
            setFrame(PinShelf.visibleFrame(rect), display: true)
        } else if event.type == .keyDown, event.modifierFlags.contains(.command), let canvas,
                  let letter = event.charactersIgnoringModifiers?.lowercased() {
            switch letter {
            case "c": onCaptureCommand?(.copy, canvas)
            case "z": canvas.editHistory(redo: event.modifierFlags.contains(.shift))
            default: super.sendEvent(event)
            }
        } else {
            super.sendEvent(event)
        }
    }

    @objc private func copyPin() {
        if let canvas { onCaptureCommand?(.copy, canvas) }
        else if let textView, textView.selectedRange().length > 0 { textView.copy(nil) }
        else if let textView {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(textView.string, forType: .string)
        }
    }

    @objc private func recognize() { if let canvas { onCaptureCommand?(.ocr, canvas) } }
    @objc private func savePNG() { if let canvas { onCaptureCommand?(.save, canvas) } }
    @objc private func favorite() { if let canvas { onCaptureCommand?(.favorite, canvas) } }
    @objc private func toggleLock() { locked.toggle(); applyLock(); onChange?(); updateChrome() }
    @objc private func passThrough() { setPassThrough(true); onChange?() }
    @objc private func closePin() { close() }

    func setPassThrough(_ passes: Bool) {
        ignoresMouseEvents = passes
        updateChrome()
    }

    private func updateChrome() {
        bodyView.footerHeight = showingControls ? 84 : 38
        chrome?.update([
            "theme": workspaceTheme.rawValue, "controls": showingControls, "passesMouse": ignoresMouseEvents,
            "opacity": Int((alphaValue * 100).rounded()), "locked": locked,
            "kind": canvas != nil ? "image" : file != nil ? "file" : "text",
            "annotating": annotationTools != nil
        ])
    }

    private func handleChrome(_ action: String, value: String) {
        switch action {
        case "controls": showingControls.toggle()
        case "close": closePin()
        case "mark": toggleMarkup()
        case "copy": copyPin()
        case "open": openFile()
        case "lock": toggleLock()
        case "pass": passThrough()
        case "opacity":
            guard let opacity = Int(value), (20...100).contains(opacity) else { return }
            alphaValue = Double(opacity) / 100
            onChange?()
        default: return
        }
        updateChrome()
    }

    @objc private func openFile() {
        guard let file else { return }
        do { NSWorkspace.shared.open(try file.resolved().url) }
        catch { onReport?(error) }
    }

    private func applyLock() {
        isMovable = !locked
        if locked { styleMask.remove(.resizable) } else { styleMask.insert(.resizable) }
    }

    func closeMarkupOptions() {
        annotationTools?.closeOptions()
        canvas?.cancelPrivacyRecognition()
    }

    @objc private func toggleMarkup() {
        guard let canvas else { return }
        if let tools = annotationTools {
            tools.closeOptions()
            tools.removeFromSuperview()
            annotationTools = nil
            bodyView.tools = nil
            canvas.tool = nil
            canvas.toolChanged = nil
            canvas.defaultSizeChanged = nil
        } else {
            let tools = CaptureToolbar(frame: .zero, embedded: true)
            tools.workspaceTheme = workspaceTheme
            tools.canvas = canvas
            tools.onCommand = { [weak self, weak canvas] command in
                guard let self, let canvas else { return }
                onCaptureCommand?(command, canvas)
            }
            tools.onHeightChange = { [weak self] in self?.bodyView.needsLayout = true }
            canvas.toolChanged = { [weak tools] in tools?.refreshTool() }
            canvas.defaultSizeChanged = { [weak tools] in tools?.setDefaultSize($0, for: $1) }
            bodyView.addSubview(tools)
            bodyView.tools = tools
            annotationTools = tools
            if CaptureAnnotationPreferences.current.rememberPinTool {
                canvas.tool = CaptureAnnotationPreferences.current.lastTool
            }
            let width = max(frame.width, tools.preferredWidth)
            let height = max(frame.height, 104 + tools.preferredHeight)
            if width != frame.width || height != frame.height {
                setFrame(PinShelf.visibleFrame(CGRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)), display: true)
            }
            makeFirstResponder(canvas)
        }
        bodyView.needsLayout = true
        updateChrome()
    }

}

@MainActor
private final class PinBody: NSView {
    weak var body: NSView? { didSet { needsLayout = true } }
    weak var tools: CaptureToolbar?
    var imageSize: CGSize?
    weak var chrome: NSView?
    var webReady = false
    var footerHeight: CGFloat = 38 { didSet { if oldValue != footerHeight { needsLayout = true } } }
    var showsChrome: Bool {
        webReady && bounds.width >= 305 && bounds.height >= 210 + (tools?.preferredHeight ?? 0)
    }

    override func layout() {
        super.layout()
        let toolbarHeight = tools?.preferredHeight ?? 0
        let content = bounds.insetBy(dx: 0, dy: 0)
        let showChrome = showsChrome
        chrome?.isHidden = !showChrome
        chrome?.frame = content
        let footer: CGFloat = showChrome ? footerHeight : 0
        let header: CGFloat = showChrome ? 49 : 0
        let available = CGRect(x: 0, y: toolbarHeight + footer, width: content.width,
                               height: max(1, content.height - toolbarHeight - footer - header))
        if let imageSize {
            let pixels = CGRect(origin: .zero, size: imageSize)
            let inset = (body as? CaptureCanvas)?.document.imageEffect.outset(in: pixels) ?? 0
            let scale = min(available.width / (imageSize.width + inset * 2), available.height / (imageSize.height + inset * 2))
            let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
            body?.frame = CGRect(x: available.midX - size.width / 2, y: available.midY - size.height / 2, width: size.width, height: size.height)
        } else { body?.frame = available.insetBy(dx: 0, dy: 7) }
        tools?.frame = CGRect(x: 6, y: footer + 2, width: max(1, content.width - 12), height: max(1, toolbarHeight - 4))
    }
}

@MainActor
private final class PinFileView: NSView, NSDraggingSource {
    let file: FileReference
    var report: ((Error) -> Void)?
    private var dragging = false
    override var mouseDownCanMoveWindow: Bool { false }

    init(file: FileReference) {
        self.file = file
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(file.name)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let icon = NSWorkspace.shared.icon(for: file.isDirectory ? .folder : .item)
        icon.draw(in: CGRect(x: 12, y: bounds.midY - 18, width: 36, height: 36))
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        NSAttributedString(string: file.name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium),
                           .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
            .draw(in: CGRect(x: 58, y: bounds.midY - 9, width: max(0, bounds.width - 70), height: 20))
    }

    override func mouseDown(with event: NSEvent) {
        dragging = false
        if event.clickCount == 2 {
            do { NSWorkspace.shared.open(try file.resolved().url) }
            catch { report?(error) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging else { return }
        do {
            let url = try file.resolved().url
            try FileReference.checkReadable(url)
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(CGRect(x: 8, y: 8, width: 36, height: 36), contents: NSWorkspace.shared.icon(forFile: url.path))
            dragging = true
            beginDraggingSession(with: [item], event: event, source: self)
        } catch {
            dragging = true
            report?(error)
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}
