import AppKit

@MainActor
final class PinBody: NSView {
    var theme: WorkspaceTheme = .native { didSet { needsLayout = true } }
    // Match the outer .pin stroke in app.css, outside the 49 pt title bar.
    private var border: CGFloat {
        guard showsChrome else { return 0 }
        return theme.frameBorderWidth
    }

    private var header: CGFloat { showsChrome ? 49 + border : 0 }

    func canDragWindow(at point: CGPoint) -> Bool {
        // Keep the resize edges and native close button under AppKit's control.
        guard bounds.insetBy(dx: 8, dy: 8).contains(point) else { return false }
        if showsChrome && point.y >= bounds.maxY - header {
            if let chrome = chrome as? PinChromeView {
                if chrome.interceptsMouse(at: chrome.convert(point, from: self)) { return false }
                return point.x > 58 && point.x < bounds.maxX - 8
            }
            return point.x > 58 && point.x < bounds.maxX - 108
        }
        if point.x < 45 && point.y > bounds.maxY - 40 { return false }
        return imageSize != nil && tools == nil
    }

    weak var body: NSView? { didSet { needsLayout = true } }
    weak var tools: CaptureToolbar?
    var imageSize: CGSize?
    weak var chrome: NSView?
    var showsChrome: Bool {
        bounds.width >= 305 && bounds.height >= 210 + (tools?.preferredHeight ?? 0)
    }

    override func layout() {
        super.layout()
        let toolbarHeight = tools?.preferredHeight ?? 0
        let content = bounds
        let showChrome = showsChrome
        chrome?.isHidden = !showChrome
        chrome?.frame = content
        let available = CGRect(x: border, y: toolbarHeight + border, width: content.width - 2 * border,
                               height: max(1, content.height - toolbarHeight - header - border))
        if let imageSize {
            let pixels = CGRect(origin: .zero, size: imageSize)
            let inset = (body as? CaptureCanvas)?.document.imageEffect.outset(in: pixels) ?? 0
            let scale = min(available.width / (imageSize.width + inset * 2), available.height / (imageSize.height + inset * 2))
            let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
            body?.frame = CGRect(x: available.midX - size.width / 2, y: available.midY - size.height / 2, width: size.width, height: size.height)
        } else { body?.frame = available.insetBy(dx: 0, dy: 7) }
        tools?.frame = CGRect(x: 6, y: 2, width: max(1, content.width - 12), height: max(1, toolbarHeight - 4))
    }
}

@MainActor
final class PinFileView: NSView, NSDraggingSource {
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
