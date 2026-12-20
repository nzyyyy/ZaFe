import AppKit

final class QuickPanel: NSPanel {
    static let minimumSize = NSSize(width: 380, height: 400)
    nonisolated static let cornerRadius: CGFloat = 21
    static let frameKey = "quickPanelFrame"

    static func makeWindow() -> QuickPanel {
        let window = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 490, height: 586),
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

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        if let host = (delegate as? AppController)?.quickHost as? QuickSearchHost {
            host.searchFocused = host.searchField?.currentEditor() != nil
        }
        return accepted
    }

    override func sendEvent(_ event: NSEvent) {
        // Restore key status before AppKit can consume the click to focus the panel.
        if event.type == .leftMouseDown, !isKeyWindow, attachedSheet == nil { makeKey() }
        ((delegate as? AppController)?.quickHost as? QuickSearchHost)?.dismissSearchIfNeeded(event)
        if event.type == .leftMouseDown,
           let editor = (delegate as? TranslationController)?.nativeHost?.editor,
           firstResponder === editor, let scroll = editor.enclosingScrollView,
           !scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) {
            makeFirstResponder(nil)
        }
        super.sendEvent(event)
    }
}
