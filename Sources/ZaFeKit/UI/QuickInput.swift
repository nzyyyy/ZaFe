import SwiftUI

// Give non-credential fields distinct semantics so macOS won't infer one-time codes.
extension NSTextContentType {
    static let zafeSearch = Self(rawValue: "dev.zafe.local.search")
    static let zafeNoteTitle = Self(rawValue: "dev.zafe.local.note-title")
    static let zafeSetting = Self(rawValue: "dev.zafe.local.setting")
    static let zafeAnnotation = Self(rawValue: "dev.zafe.local.annotation")
}

extension View {
    func literalInput(_ type: NSTextContentType) -> some View {
        textContentType(type).autocorrectionDisabled()
    }
}

extension NSTextView {
    func disableAutomaticEditing() {
        if isAutomaticSpellingCorrectionEnabled { isAutomaticSpellingCorrectionEnabled = false }
        if isAutomaticTextReplacementEnabled { isAutomaticTextReplacementEnabled = false }
        if isAutomaticQuoteSubstitutionEnabled { isAutomaticQuoteSubstitutionEnabled = false }
        if isAutomaticDashSubstitutionEnabled { isAutomaticDashSubstitutionEnabled = false }
        if isAutomaticTextCompletionEnabled { isAutomaticTextCompletionEnabled = false }
    }
}

@MainActor protocol NoteDetailHost: AnyObject {
    var titleField: QuickInput.Field? { get set }
    var editor: NoteTextView? { get set }
}

extension NoteDetailHost {
    var hasDraft: Bool {
        titleField?.dirty == true || titleField?.composing == true ||
        editor?.hasPendingEdit == true || editor?.hasMarkedText() == true
    }

    func commitDraft(in window: NSWindow) -> Bool {
        if let input = window.firstResponder as? NSTextView, input.hasMarkedText() { input.unmarkText() }
        guard window.makeFirstResponder(nil) else { return false }
        if let titleField, titleField.dirty, !titleField.commit() { return false }
        if let editor, editor.hasPendingEdit { editor.commitDocument() }
        return !hasDraft
    }
}

@MainActor protocol QuickSearchHost: AnyObject {
    var controller: AppController { get }
    var searchField: QuickInput.Field? { get set }
    var searchFocused: Bool { get set }
    var searchTooLong: Bool { get }
    var currentQuery: String { get }
    func performSearch(_ query: String)
}

/// Keep AppKit's marked text separate from the committed search or note title.
struct QuickInput: NSViewRepresentable {
    let controller: AppController
    let note: LibraryRecord?
    var prompt: String = "搜索全部记录"
    var origin: OperationOrigin = .quickPanel
    var titleFont: NSFont = .boldSystemFont(ofSize: 25)
    var focusWhenEmpty: Bool = true
    var getSearchValue: () -> String = { "" }
    var onSearch: (String) -> Void = { _ in }
    var onField: (Field) -> Void = { _ in }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.controller = controller
        field.note = note
        field.delegate = field
        field.origin = origin
        field.getSearchValue = getSearchValue
        field.onSearch = onSearch
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.contentType = note == nil ? .zafeSearch : .zafeNoteTitle
        field.lineBreakMode = .byTruncatingTail
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.font = note == nil ? .systemFont(ofSize: 14) : titleFont
        onField(field)
        if focusWhenEmpty, let note, note.title.isEmpty && note.body.isEmpty {
            DispatchQueue.main.async { [weak field] in field?.window?.makeFirstResponder(field) }
        }
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        field.note = note
        field.origin = origin
        field.getSearchValue = getSearchValue
        field.onSearch = onSearch
        let theme = controller.settings.workspaceTheme
        field.textColor = NSColor(theme.ink)
        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor(theme.muted)]
        // The field editor otherwise uses its own default placeholder font.
        if note == nil { attributes[.font] = field.font }
        field.placeholderAttributedString = NSAttributedString(string: prompt, attributes: attributes)
        let value = note?.title ?? getSearchValue()
        guard !field.dirty, !field.composing, field.base != value else { return }
        field.base = value
        field.stringValue = value
    }

    final class Field: NSTextField, NSTextFieldDelegate {
        weak var controller: AppController?
        var note: LibraryRecord?
        var origin: OperationOrigin = .quickPanel
        var getSearchValue: () -> String = { "" }
        var onSearch: (String) -> Void = { _ in }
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
            guard let controller, !composing else { return false }
            let value = stringValue
            let store = controller.store
            if let note {
                let surface = LibraryNotice.Surface.note(window, id: note.id, origin: origin)
                guard note.deletedAt == nil, value.utf8.count <= 10_000 else {
                    store.notify("便签标题无法保存，请检查长度或记录状态。", action: .retrySave, surface: surface, recordID: note.id)
                    return false
                }
                if base != note.title && value != note.title {
                    do {
                        let document = try note.noteDocumentData.map(NoteDocument.decode) ?? NoteDocument(blocks: [.text(note.body)])
                        try store.saveQuickConflict(note, title: value, document: document, origin: origin, surface: surface)
                        stringValue = note.title
                    } catch {
                        store.notify(error.localizedDescription, action: .retrySave, surface: surface, recordID: note.id)
                        return false
                    }
                } else if value != note.title { store.updateNote(note, title: value, surface: surface) }
                store.clearDraftFailure(on: surface, recordID: note.id)
            } else {
                onSearch(value)
                let current = getSearchValue()
                if value != current { stringValue = current }
            }
            base = stringValue
            dirty = false
            return true
        }
    }
}

extension QuickSearchHost {
    func dismissSearchIfNeeded(_ event: NSEvent) {
        guard event.type == .leftMouseDown, let field = searchField,
              let window = field.window, event.window === window, field.currentEditor() != nil,
              !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) else { return }
        window.makeFirstResponder(nil)
    }
}
