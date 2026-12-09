import AppKit
import SwiftUI

struct TranslationSourceEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let entryID: UUID
    let focusOnOpen: Bool
    let label: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = TranslationSourceTextView(sourceFrame: scroll.contentView.bounds)
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? TranslationSourceTextView else { return }
        editor.setAccessibilityLabel(label)
        editor.onTextChange = { [text = $text] value in
            if text.wrappedValue != value { text.wrappedValue = value }
        }
        editor.onFocusChange = { [focused = $focused] value in
            DispatchQueue.main.async { focused.wrappedValue = value }
        }
        if editor.entryID != entryID {
            editor.entryID = entryID
            editor.replaceDocument(with: text)
            if focusOnOpen {
                let end = (text as NSString).length
                editor.setSelectedRange(NSRange(location: end, length: 0))
            }
            DispatchQueue.main.async { [weak editor, entryID, focusOnOpen] in
                guard let editor, editor.entryID == entryID, let window = editor.window, window.isKeyWindow else { return }
                if focusOnOpen {
                    window.makeFirstResponder(editor)
                    editor.scrollRangeToVisible(editor.selectedRange())
                } else if window.firstResponder === editor { window.makeFirstResponder(nil) }
            }
        } else if !editor.hasMarkedText(), editor.string != text {
            editor.replaceDocument(with: text)
        }
    }
}

final class TranslationSourceTextView: NSTextView {
    private let placeholder = "输入或粘贴要翻译的文字"
    private let entryUndoManager = UndoManager()
    private var editingInput = false
    var entryID: UUID?
    var onTextChange: ((String) -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    convenience init(sourceFrame: NSRect) {
        self.init(frame: sourceFrame)
        isRichText = false
        allowsUndo = true
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: 15)
        textColor = .labelColor
        insertionPointColor = .controlAccentColor
        textContainerInset = NSSize(width: 10, height: 8)
        self.textContainer?.lineFragmentPadding = 0
        self.textContainer?.widthTracksTextView = true
        minSize = NSSize(width: 0, height: 85)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        setAccessibilityHelp(placeholder)
    }

    override var undoManager: UndoManager? { entryUndoManager }

    var placeholderOrigin: NSPoint? {
        guard string.isEmpty, !hasMarkedText() else { return nil }
        let origin = textContainerOrigin
        return NSPoint(x: origin.x + (textContainer?.lineFragmentPadding ?? 0), y: origin.y)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let origin = placeholderOrigin, let font {
            (placeholder as NSString).draw(at: origin, withAttributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        updateInput { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange) }
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        updateInput { super.insertText(string, replacementRange: replacementRange) }
    }

    override func unmarkText() {
        super.unmarkText()
        publishEdit()
    }

    override func didChangeText() {
        super.didChangeText()
        publishEdit()
    }

    func replaceDocument(with text: String) {
        editingInput = true
        if hasMarkedText() {
            inputContext?.discardMarkedText()
            unmarkText()
        }
        string = text
        setSelectedRange(NSRange(location: 0, length: 0))
        entryUndoManager.removeAllActions()
        editingInput = false
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        onFocusChange?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onFocusChange?(false)
        return true
    }

    private func updateInput(_ edit: () -> Void) {
        let wasEditing = editingInput
        editingInput = true
        edit()
        editingInput = wasEditing
        publishEdit()
    }

    private func publishEdit() {
        needsDisplay = true
        if !editingInput, !hasMarkedText() { onTextChange?(string) }
    }
}
