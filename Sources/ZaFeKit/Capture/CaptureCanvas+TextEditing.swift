import AppKit

@MainActor
private final class CaptureTextEditor: NSTextView {
    var markedTextChanged: (() -> Void)?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        markedTextChanged?()
    }
}

@MainActor
extension CaptureCanvas {
    func editNote() {
        guard let selectedMark, let mark = selectedAnnotation else { return }
        editText(mark, replacing: selectedMark, note: true)
    }

    func editText(_ mark: CaptureMark, replacing index: Int? = nil, note: Bool = false) {
        guard let window, window.attachedSheet == nil else { return }
        let editor = CaptureTextEditor(frame: .zero)
        editor.markedTextChanged = { [weak self] in self?.layoutTextEditor() }
        editor.setAccessibilityLabel("文字标注")
        editor.isRichText = false
        editor.disableAutomaticEditing()
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.textContainerInset = CGSize(width: 3, height: 2)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = false
        let unlimited = CGFloat.greatestFiniteMagnitude
        editor.textContainer?.containerSize = CGSize(width: unlimited, height: unlimited)
        editor.string = note ? mark.appearance.note ?? "" : mark.text
        editor.textColor = mark.ink
        editor.insertionPointColor = .controlAccentColor
        editor.wantsLayer = true
        editor.layer?.borderWidth = 1
        editor.layer?.borderColor = NSColor.controlAccentColor.cgColor
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        textEdit = (mark, index, editor, note)
        editor.delegate = self
        addSubview(editor)
        layoutTextEditor()
        if !window.makeFirstResponder(editor) { finishTextEditing(commit: false) }
        toolChanged?()
        needsDisplay = true
    }

    func layoutTextEditor() {
        guard let (original, _, editor, note) = textEdit else { return }
        var mark = original
        let originalLayout = CaptureMarkLayout(original, in: bounds)
        if note {
            mark.tool = .text
            mark.rotation = nil
            mark.points = [normalized(originalLayout.notePosition)]
            mark.relativeSize = original.appearance.noteSize.map { $0 / 100 }
        }
        mark.text = editor.string.isEmpty ? " " : editor.string
        let layout = CaptureMarkLayout(mark, in: bounds)
        let inset = editor.textContainerInset
        let width = min(layout.labelWidth, max(4, layout.labelSize.width + 4))
        editor.textContainer?.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        if let font = layout.font, !editor.hasMarkedText() {
            let style = original.appearance.textStyle
            let alpha = original.ink.alphaComponent * original.appearance.inkAlpha
            let color = (note ? original.appearance.foreground?.appKit ?? original.ink : original.ink).withAlphaComponent(alpha)
            let attributes = MarkupDocument.labelAttributes(font: font, color: color, style: style, paragraph: layout.paragraph, unit: layout.unit)
            let selection = editor.selectedRange()
            editor.textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: editor.string.utf16.count))
            editor.typingAttributes = attributes
            editor.setSelectedRange(selection)
        }
        editor.drawsBackground = note && original.appearance.textStyle.background != nil
        if let background = original.appearance.textStyle.background {
            editor.backgroundColor = background.appKit.withAlphaComponent(original.appearance.textStyle.backgroundAlpha ?? background.alpha)
        }
        let origin = CGPoint(x: layout.frame.minX - inset.width, y: layout.frame.minY - inset.height)
        editor.frameRotation = 0
        editor.frame = CGRect(origin: origin.applying(layout.transform),
                              size: CGSize(width: max(24, ceil(width) + inset.width * 2),
                                           height: ceil(layout.labelSize.height) + inset.height * 2 + 2))
        editor.frameRotation = (mark.rotation ?? 0) * 180 / .pi
        needsDisplay = true
    }

    func textDidChange(_ notification: Notification) {
        layoutTextEditor()
    }

    func textDidEndEditing(_ notification: Notification) {
        if !keepingTextFocus { finishTextEditing() }
    }

    func restoreTextFocus() {
        if let draft = textEdit { window?.makeFirstResponder(draft.editor) }
    }

    func textView(_ textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        guard command == #selector(NSResponder.cancelOperation(_:)) else { return false }
        finishTextEditing()
        window?.makeFirstResponder(self)
        return true
    }

    func finishTextEditing(commit shouldCommit: Bool = true) {
        guard let (original, index, editor, note) = textEdit else { return }
        textEdit = nil
        editor.delegate = nil
        editor.removeFromSuperview()
        needsDisplay = true
        guard shouldCommit else { return }
        var marks = document.marks
        var updated = original
        if note { updated.appearance.note = editor.string.isEmpty ? nil : editor.string }
        else { updated.text = editor.string }
        if let index {
            guard marks.indices.contains(index) else { return }
            if !note, updated.text.isEmpty {
                selectedMark = nil
                marks.remove(at: index)
            } else { marks[index] = updated }
        } else {
            guard !updated.text.isEmpty else { toolChanged?(); return }
            marks.append(updated)
        }
        commit(marks)
        if (directEditing || tool != nil), CaptureAnnotationPreferences.current.reediting != .disabled,
           !updated.text.isEmpty { selectedMark = index ?? marks.count - 1 }
        toolChanged?()
    }
}
