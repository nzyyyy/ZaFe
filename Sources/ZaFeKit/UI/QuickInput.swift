import SwiftUI

/// Keep AppKit's marked text separate from the committed search or note title.
struct QuickInput: NSViewRepresentable {
    let host: NativeQuickPanelController
    let note: LibraryRecord?

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.host = host
        field.note = note
        field.delegate = field
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.placeholderString = note == nil ? "搜索全部记录" : "标题"
        field.setAccessibilityLabel(note == nil ? "搜索全部记录" : "便签标题")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.font = note == nil ? .systemFont(ofSize: 13) : .boldSystemFont(ofSize: 25)
        if let note {
            host.titleField = field
            if note.title.isEmpty && note.body.isEmpty {
                DispatchQueue.main.async { [weak field] in field?.window?.makeFirstResponder(field) }
            }
        }
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        let theme = host.controller.settings.workspaceTheme
        field.textColor = NSColor(theme.ink)
        field.placeholderAttributedString = NSAttributedString(string: note == nil ? "搜索全部记录" : "标题",
                                                               attributes: [.foregroundColor: NSColor(theme.muted)])
        let value = note?.title ?? host.controller.quickQuery
        guard !field.dirty, !field.composing, field.base != value else { return }
        field.base = value
        field.stringValue = value
    }

    final class Field: NSTextField, NSTextFieldDelegate {
        weak var host: NativeQuickPanelController?
        var note: LibraryRecord?
        var base = ""
        var dirty = false
        var composing: Bool { (currentEditor() as? NSTextView)?.hasMarkedText() == true }

        func controlTextDidChange(_ obj: Notification) {
            dirty = true
            if !composing { _ = commit() }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            if dirty { _ = commit() }
        }

        func commit() -> Bool {
            guard let host, !composing else { return false }
            let value = stringValue
            let store = host.controller.store
            if let note {
                guard note.deletedAt == nil, value.utf8.count <= 10_000 else {
                    store.notify("便签标题无法保存，请检查长度或记录状态。", action: .retrySave)
                    return false
                }
                if base != note.title && value != note.title {
                    do {
                        let document = try note.noteDocumentData.map(NoteDocument.decode) ?? NoteDocument(blocks: [.text(note.body)])
                        try store.saveQuickConflict(note, title: value, document: document)
                        stringValue = note.title
                    } catch {
                        store.notify(error.localizedDescription, action: .retrySave)
                        return false
                    }
                } else if value != note.title { store.updateNote(note, title: value) }
            } else {
                host.search(value)
                if value != host.controller.quickQuery { stringValue = host.controller.quickQuery }
            }
            base = stringValue
            dirty = false
            return true
        }
    }
}
