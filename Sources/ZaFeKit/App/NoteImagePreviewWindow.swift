import AppKit

final class NoteImagePreviewWindow: NSWindow {
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() } else { super.keyDown(with: event) }
    }
}
