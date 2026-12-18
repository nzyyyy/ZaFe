import AppKit

final class QuickPanel: NSPanel {
    static let minimumSize = NSSize(width: 380, height: 400)
    nonisolated static let cornerRadius: CGFloat = 12
    static let frameKey = "quickPanelFrame"
    var glassView: NSGlassEffectView?
    private var titlebarDragRegion: (rect: CGRect, viewportWidth: CGFloat)?

    static func makeWindow() -> QuickPanel {
        let window = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 466, height: 590),
                                styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "ZaFe"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isFloatingPanel = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.minSize = QuickPanel.minimumSize
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        return window
    }

    func applyWorkspaceTheme(_ theme: WorkspaceTheme) {
        theme.apply(to: self)
        contentView?.layer?.cornerRadius = theme.panelRadius
        glassView?.cornerRadius = theme.panelRadius
    }

    static func savedFrame(in defaults: UserDefaults) -> NSRect? {
        guard let value = defaults.string(forKey: frameKey) else { return nil }
        let frame = NSRectFromString(value)
        guard [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height].allSatisfy(\.isFinite),
              frame.size.width > 0, frame.size.height > 0 else { return nil }
        return frame
    }

    static func constrainedFrame(_ frame: NSRect, visibleFrames: [NSRect], fallback: NSRect) -> NSRect {
        let screen = visibleFrames.max {
            let lhs = $0.intersection(frame), rhs = $1.intersection(frame)
            return (lhs.isNull ? 0 : lhs.width * lhs.height) < (rhs.isNull ? 0 : rhs.width * rhs.height)
        }
        let visible = (screen.flatMap { $0.intersects(frame) ? $0 : nil } ?? fallback).insetBy(dx: 8, dy: 8)
        let size = NSSize(width: min(visible.width, max(minimumSize.width, frame.width)),
                          height: min(visible.height, max(minimumSize.height, frame.height)))
        return NSRect(x: min(max(frame.minX, visible.minX), visible.maxX - size.width),
                      y: min(max(frame.minY, visible.minY), visible.maxY - size.height),
                      width: size.width, height: size.height)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func updateTitlebarDragRegion(_ payload: [String: Any]) {
        guard let x = payload["x"] as? Double, let y = payload["y"] as? Double,
              let width = payload["width"] as? Double, let height = payload["height"] as? Double,
              let viewportWidth = payload["viewportWidth"] as? Double,
              [x, y, width, height, viewportWidth].allSatisfy(\.isFinite),
              x >= 0, y >= 0, width > 0, height > 0, x + width <= viewportWidth else {
            titlebarDragRegion = nil
            return
        }
        titlebarDragRegion = (CGRect(x: x, y: y, width: width, height: height), viewportWidth)
    }

    func isInTitlebarDragRegion(_ locationInWindow: CGPoint) -> Bool {
        guard let contentView, let region = titlebarDragRegion,
              abs(contentView.bounds.width - region.viewportWidth) < 1 else { return false }
        let point = contentView.convert(locationInWindow, from: nil)
        let webPoint = CGPoint(x: point.x - contentView.bounds.minX, y: contentView.bounds.maxY - point.y)
        return region.rect.contains(webPoint)
    }

    override func sendEvent(_ event: NSEvent) {
        // Restore key status before AppKit can consume the click to focus the panel.
        if event.type == .leftMouseDown, !isKeyWindow, attachedSheet == nil { makeKey() }
        if event.type == .leftMouseDown, isMovable, attachedSheet == nil,
           isInTitlebarDragRegion(event.locationInWindow) {
            performDrag(with: event)
            return
        }
        super.sendEvent(event)
    }
}
