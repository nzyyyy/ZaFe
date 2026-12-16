import AppKit
import Testing
@testable import ZaFeKit

@MainActor @Suite(.serialized)
struct DesktopNoteTests {
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    @Test func activationLeavesToolbarUnfocusedAndPreservesEditing() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let controller = environment.controller
        let note = try #require(environment.store.newNote())
        controller.showDesktopNote(note)
        let panel = try #require(controller.desktopNotes.panels[note.id])
        try await Task.sleep(for: .milliseconds(80))
        #expect(panel.firstResponder === panel)
        let content = try #require(panel.contentView)
        let editor = try #require(descendants(content).compactMap { $0 as? NoteTextView }.first)
        try #require(panel.makeFirstResponder(editor))
        controller.showDesktopNote(try #require(environment.store.newNote()))
        controller.showDesktopNote(note)
        #expect(panel.firstResponder === editor)
        controller.desktopNotes.stop()
        controller.desktopNotes.restore()
        let restored = try #require(controller.desktopNotes.panels[note.id])
        restored.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(80))
        #expect(restored.firstResponder === restored)
    }

    @Test func independentWindowsRestoreAndCloseWithoutDeletingContent() throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let controller = environment.controller
        let manager = controller.desktopNotes
        let first = try #require(environment.store.newNote())
        let second = try #require(environment.store.newNote())
        controller.showDesktopNote(first)
        let panel = try #require(manager.panels[first.id])
        let content = try #require(panel.contentView)
        content.layoutSubtreeIfNeeded()
        let editor = try #require(descendants(content).compactMap { $0 as? NoteTextView }.first)
        editor.insertText("桌面编辑", replacementRange: NSRange(location: 0, length: 0))
        #expect(first.body == "桌面编辑")
        _ = try editor.insertImageData(samplePNG(), originalName: "sample.png")
        let document = try NoteDocument.decode(#require(first.noteDocumentData))
        #expect(document.images.count == 1)
        controller.openNoteEditor(first)
        controller.showDesktopNote(second)
        #expect(manager.panels.count == 2)
        #expect(manager.panels[first.id] === panel)
        panel.togglePin()
        panel.setTint(.mint)
        let expanded = panel.frame
        panel.toggleCollapse()
        #expect(panel.frame.height == DesktopNotePanel.headerHeight)
        #expect(panel.frame.maxY == expanded.maxY)
        #expect(panel.state.frame == expanded)
        manager.stop()
        manager.restore()
        #expect(manager.panels.count == 2)
        let restored = try #require(manager.panels[first.id])
        #expect(restored.state.tint == .mint)
        #expect(restored.level == .normal)
        #expect(restored.state.collapsed)
        controller.showDesktopNote(first)
        #expect(restored.frame == expanded)
        restored.performClose(nil)
        #expect(manager.panels[first.id] == nil)
        #expect(environment.store.records.contains { $0.id == first.id && $0.deletedAt == nil })
        #expect(environment.store.delete(second))
        #expect(manager.panels.isEmpty)
        manager.restore()
        #expect(manager.panels.isEmpty)
    }

    @Test func staleWebEditsProtectDesktopContentAndAttachments() throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let store = environment.store
        let note = try #require(store.newNote())
        store.updateNote(note, title: "桌面标题", body: "桌面正文")
        try store.applyWebNoteEdit(note, payload: ["base": "旧正文", "body": "网页正文"], title: false)
        #expect(note.body == "桌面正文")
        #expect(store.records.contains { $0.id != note.id && $0.body == "网页正文" })
        try store.applyWebNoteEdit(note, payload: ["base": "旧标题", "title": "网页标题"], title: true)
        #expect(note.title == "桌面标题")
        try store.applyWebNoteEdit(note, payload: ["base": "桌面标题", "title": "新标题"], title: true)
        #expect(note.title == "新标题")
        let image = try store.addNoteAttachment(to: note, data: samplePNG(), originalName: "test.png")
        #expect(store.updateNote(note, document: NoteDocument(blocks: [.text("正文"), .image(image)])))
        let saved = note.noteDocumentData
        try store.applyWebNoteEdit(note, payload: ["base": note.body, "body": "迟到的纯文本"], title: false)
        #expect(note.noteDocumentData == saved)
        #expect(store.records.contains { $0.body == "迟到的纯文本" })
        #expect(throws: WebLibraryActionError.self) {
            try store.applyWebNoteEdit(note, payload: ["body": "无版本"], title: false)
        }
    }
}
