import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import ZaFeKit

@MainActor
struct NativeLibraryTests {
    @Test func nativeWindowFiltersScopeAndSearch() async throws {
        let env = try WebTestEnvironment(nativeQuick: true, nativeLibrary: true)
        defer { env.cleanUp() }
        let rows = try env.seedNativeBaseline()
        let controller = env.controller
        controller.showManager()
        let host = try #require(controller.windows.libraryHost as? NativeLibraryController)
        let window = host.window
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        #expect(findWebView(in: window.contentView) == nil)
        #expect(window.isVisible)
        try await Task.sleep(for: .milliseconds(120))
        #expect(host.rows.count == 6)
        #expect(host.count(for: .all) == 6)
        #expect(host.count(for: .text) == 2)
        #expect(host.count(for: .images) == 1)
        #expect(host.count(for: .files) == 2)
        #expect(host.count(for: .notes) == 1)
        #expect(host.count(for: .favorites) == 1)
        #expect(host.count(for: .trash) == 1)

        #expect(host.setFilter(.favorites))
        #expect(host.rows.map(\.id) == [rows[0].id])
        #expect(host.setFilter(.images))
        #expect(host.rows.map(\.id) == [rows[2].id])
        #expect(host.setFilter(.files))
        #expect(Set(host.rows.map(\.id)) == [rows[3].id, rows[4].id])
        #expect(host.setFilter(.notes))
        #expect(host.rows.map(\.id) == [rows[5].id])
        #expect(host.setFilter(.trash))
        #expect(controller.mainOptions == .init())
        #expect(host.rows.count == 1 && host.trashSelection == host.rows.first?.id)
        #expect(host.setFilter(.all))

        #expect(host.applyScope(LibraryOptions(source: .clipboard, favoritesOnly: true)))
        #expect(host.rows.map(\.id) == [rows[0].id])
        #expect(host.hasScope)
        #expect(host.applyScope(.init()))
        #expect(host.rows.count == 6)

        host.search("周五")
        #expect(host.rows.map(\.id) == [rows[0].id])
        host.search("refused")
        #expect(host.rows.map(\.id) == [rows[2].id])
        host.search("")
        #expect(host.rows.count == 6)

        controller.changeWorkspaceLayout(.dual)
        #expect(controller.settings.workspaceLayout == .dual)
        window.setContentSize(NSSize(width: 900, height: 520))
        window.contentView?.layoutSubtreeIfNeeded()
        controller.changeWorkspaceLayout(.columns)
        #expect(controller.settings.workspaceLayout == .columns)
        controller.changeWorkspaceTheme(.graphite)
        #expect(controller.settings.workspaceTheme == .graphite)
        controller.changeWorkspaceTheme(.native)
    }

    @Test func multiSelectionTrashAndFileReferences() async throws {
        let env = try WebTestEnvironment(nativeQuick: true, nativeLibrary: true)
        defer { env.cleanUp() }
        let rows = try env.seedNativeBaseline()
        let controller = env.controller
        controller.showManager()
        let host = try #require(controller.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        try await Task.sleep(for: .milliseconds(100))

        host.select(rows[0].id)
        #expect(controller.mainSelection == rows[0].id)
        host.select(rows[1].id, command: true)
        #expect(controller.mainSelectedIDs == [rows[0].id, rows[1].id])
        #expect(host.multiIDs.count == 2)
        host.select(rows[0].id)
        host.select(rows[2].id, shift: true)
        #expect(controller.mainSelectedIDs == Set(rows[0...2].map(\.id)))
        #expect(host.multiIDs.count == 3)
        host.bulkFavorite()
        let allFavorite = rows[0...2].allSatisfy { $0.isFavorite }
        #expect(allFavorite)
        host.select(rows[0].id)
        host.toggleFavorite([rows[0].id])
        #expect(!rows[0].isFavorite)

        let validPath = try #require(rows[3].references.first?.path)
        #expect(FileManager.default.fileExists(atPath: validPath))
        host.select(rows[3].id)
        host.select(rows[4].id, command: true)
        host.bulkDelete()
        let request = try #require(controller.pendingDeletion)
        #expect(request.origin == .manager && request.permanentCount == 2 && request.includesFiles)
        controller.pendingDeletion = nil
        #expect(rows[3].deletedAt == nil && rows[4].deletedAt == nil)
        host.bulkDelete()
        host.confirmPendingDeletion()
        #expect(!env.store.records.contains { $0.id == rows[3].id || $0.id == rows[4].id })
        #expect(FileManager.default.fileExists(atPath: validPath))

        #expect(host.setFilter(.trash))
        let restored = try #require(host.rows.first)
        host.restore([restored.id])
        #expect(env.store.records.first { $0.id == restored.id }?.deletedAt == nil)
        #expect(host.setFilter(.trash))
        #expect(host.rows.isEmpty)
        #expect(host.setFilter(.all))
        host.perform(.delete, id: rows[5].id)
        #expect(rows[5].deletedAt != nil)
        #expect(host.setFilter(.trash))
        let purged = try #require(host.rows.first { $0.id == rows[5].id })
        host.toggleTrashCheck(purged.id, checked: true)
        #expect(host.multiIDs == [purged.id])
        host.bulkDelete()
        #expect(host.pendingPurge == [purged.id])
        host.confirmPurge()
        #expect(!env.store.records.contains { $0.id == purged.id })
        host.toggleTrashAll(true)
        #expect(host.checkedTrashIDs.isEmpty)
    }

    @Test func sharedDetailOCRPreviewAndFileActions() async throws {
        let env = try WebTestEnvironment(nativeQuick: true, nativeLibrary: true)
        defer { env.cleanUp() }
        let rows = try env.seedNativeBaseline()
        let controller = env.controller
        controller.showManager()
        let host = try #require(controller.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        try await Task.sleep(for: .milliseconds(120))

        host.search("refused")
        host.select(rows[2].id)
        #expect(host.selectedRecord === rows[2])
        _ = try await controller.imageOCRAction("copyImageLine", record: rows[2], revision: env.store.revision,
                                               requestedQuery: "refused", index: 0, quick: false,
                                               selection: controller.mainSelection)
        #expect(env.pasteboard.string(forType: .string)?.localizedCaseInsensitiveContains("refused") == true)

        host.search("")
        host.perform(.path, id: rows[3].id)
        let path = try #require(rows[3].references.first?.path)
        #expect(env.pasteboard.string(forType: .string) == path)
        host.perform(.copy, id: rows[0].id)
        #expect(env.pasteboard.string(forType: .string) == rows[0].body)

        let note = rows[5]
        let document = try NoteDocument.decode(#require(note.noteDocumentData))
        let attachment = try #require(document.images.first)
        controller.previewNoteAttachment(note, attachmentID: attachment.id, origin: .manager)
        #expect(controller.windows.previewHost is NativeNotePreviewController)
        let preview = try #require(controller.windows.notePreviewWindow)
        for _ in 0..<100 where preview.title != "插图.png" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(preview.title == "插图.png")
        #expect(findWebView(in: preview.contentView) == nil)
        preview.close()
        try await Task.sleep(for: .milliseconds(50))
        #expect(controller.windows.previewHost == nil)
    }

    @Test func noteEditingConflictAndSaveFailureProtection() async throws {
        let env = try WebTestEnvironment(nativeQuick: true, nativeLibrary: true)
        defer { env.cleanUp() }
        let rows = try env.seedNativeBaseline()
        let note = rows[5]
        let controller = env.controller
        controller.showManager()
        let host = try #require(controller.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        host.select(note.id)
        try await Task.sleep(for: .milliseconds(120))

        let title = try #require(host.titleField)
        title.stringValue = "内容库标题"
        title.dirty = true
        #expect(host.finishEditing())
        #expect(note.title == "内容库标题")

        let editor = try #require(host.editor)
        env.store.updateNote(note, body: "来自另一个窗口")
        editor.content.append(NSAttributedString(string: "追加"))
        editor.commitDocument()
        #expect(note.body == "来自另一个窗口")
        let copy = try #require(env.store.records.first { $0.title.hasPrefix("冲突副本") })
        #expect(copy.body == "图文便签追加")
        let copyData = try #require(copy.noteDocumentData)
        let copyImage = try #require(try NoteDocument.decode(copyData).images.first)
        #expect(env.store.delete(note))
        env.store.permanentlyDeleteTrashed([note.id])
        #expect(try !env.store.noteAttachmentData(for: copy, image: copyImage).isEmpty)

        host.select(copy.id)
        try await Task.sleep(for: .milliseconds(120))
        let copyTitle = try #require(host.titleField)
        env.store.updateNote(copy, title: "外部标题")
        copyTitle.stringValue = "草稿标题"
        copyTitle.dirty = true
        #expect(host.finishEditing())
        #expect(copy.title == "外部标题")
        #expect(env.store.records.contains { $0.title.hasPrefix("冲突副本") && $0.title.contains("草稿标题") })
        copyTitle.stringValue = String(repeating: "字", count: 4000)
        copyTitle.dirty = true
        #expect(!host.finishEditing())
        #expect(!host.windowShouldClose(host.window))
        #expect(env.store.records.contains { $0.id == copy.id && $0.deletedAt == nil })
        copyTitle.stringValue = "已修复"
        #expect(host.finishEditing())
        #expect(copy.title == "已修复")
        #expect(await controller.flushNoteEditors())
    }

    @Test func rowTargetReceivesClicks() async throws {
        let env = try WebTestEnvironment(nativeQuick: true, nativeLibrary: true)
        defer { env.cleanUp() }
        _ = try env.seedNativeBaseline()
        let controller = env.controller
        controller.showManager()
        let host = try #require(controller.windows.libraryHost as? NativeLibraryController)
        let window = host.window
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        try await Task.sleep(for: .milliseconds(150))
        let root = try #require(window.contentView)
        func targets(_ view: NSView) -> [LibraryRowTarget.Target] {
            if let target = view as? LibraryRowTarget.Target { return [target] }
            return view.subviews.flatMap(targets)
        }
        let all = targets(root)
        #expect(all.count >= 5)
        func click(_ target: LibraryRowTarget.Target, modifiers: NSEvent.ModifierFlags = []) throws {
            let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
            #expect(root.hitTest(point) === target)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
            }
        }
        let first = try #require(all.first)
        try click(first)
        #expect(controller.mainSelection == first.row.id)
        let second = try #require(targets(root).first { $0.row.id != first.row.id })
        try click(second, modifiers: .command)
        #expect(controller.mainSelectedIDs == [first.row.id, second.row.id])
        let firstAgain = try #require(targets(root).first { $0.row.id == first.row.id })
        try click(firstAgain, modifiers: .command)
        #expect(controller.mainSelectedIDs == [second.row.id])
    }
}

extension NativeLibraryTests {
    @Test func draftSurvivesNavigationAndCrossWindowDeletion() async throws {
        let env = try WebTestEnvironment(nativeQuick: true, nativeLibrary: true)
        defer { env.cleanUp() }
        let note = try env.seedNativeBaseline()[5]
        let c = env.controller
        c.showManager()
        let host = try #require(c.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        host.select(note.id)
        try await Task.sleep(for: .milliseconds(120))
        func invalidate(_ field: QuickInput.Field) {
            field.stringValue = String(repeating: "字", count: 4000)
            field.dirty = true
        }
        let field = try #require(host.titleField)
        invalidate(field)
        let count = env.store.records.count
        host.search("周五")
        #expect(!host.setFilter(.images))
        #expect(!host.applyScope(.init(source: .clipboard, favoritesOnly: true)))
        c.newNote(origin: .manager)
        c.requestDeletion(of: [note], origin: .manager)
        #expect(env.store.records.count == count && note.deletedAt == nil)
        #expect(c.mainSelection == note.id && c.mainQuery.isEmpty && field.dirty)
        field.stringValue = "内容库"
        try #require(host.finishEditing())

        c.openNoteEditor(note)
        c.windows.noteEditorWindow?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        try await Task.sleep(for: .milliseconds(120))
        let independent = try #require(c.windows.noteEditorHost?.titleField)
        invalidate(independent)
        #expect(!env.store.delete(note))
        c.showDesktopNote(note)
        #expect(c.windows.noteEditorID == note.id && c.desktopNotes.panels.isEmpty)
        independent.stringValue = "独立编辑"
        c.showDesktopNote(note)
        let panel = try #require(c.desktopNotes.panels[note.id])
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        try await Task.sleep(for: .milliseconds(120))
        let desktop = try #require(panel.inputHost.titleField)
        invalidate(desktop)
        panel.toggleCollapse()
        panel.performClose(nil)
        #expect(!panel.state.collapsed && panel.isVisible)
        #expect(!env.store.delete(note))
        #expect(!(await c.flushNoteEditors()))
        desktop.stringValue = "桌面"
        host.retry(try #require(env.store.notice))
        #expect(note.title == "桌面" && !desktop.dirty)
        #expect(await c.flushNoteEditors())
        #expect(env.store.delete(note))
        #expect(c.desktopNotes.panels[note.id] == nil)
    }

    @Test func changedProtectionRequiresNewConsentEvenWithSameCount() async throws {
        let env = try WebTestEnvironment(nativeQuick: true, nativeLibrary: true)
        defer { env.cleanUp() }
        let records = try env.seedNativeBaseline()
        let c = env.controller
        let a = records[0], b = records[1]
        c.requestDeletion(of: [a, b], origin: .manager)
        let original = try #require(c.pendingDeletion)
        #expect(original.permanentIDs == [b.id])
        env.store.setFavorite(b, true)
        env.store.setFavorite(a, false)
        c.confirmPendingDeletion()
        try await Task.sleep(for: .milliseconds(50))
        let updated = try #require(c.pendingDeletion)
        #expect(original.id != updated.id && updated.permanentIDs == [a.id])
        #expect(env.store.records.contains(a) && env.store.records.contains(b))
        #expect(a.deletedAt == nil && b.deletedAt == nil)
        c.pendingDeletion = nil
        c.confirmPendingDeletion()
        #expect(env.store.records.contains(a))
        c.requestDeletion(of: [a, b], origin: .manager)
        c.confirmPendingDeletion()
        #expect(!env.store.records.contains(a) && b.deletedAt != nil)
    }

    @Test func conflictAttachmentRetryAndIndependentQueries() async throws {
        let env = try WebTestEnvironment(nativeQuick: true, nativeLibrary: true)
        defer { env.cleanUp() }
        let note = try env.seedNativeBaseline()[5]
        let c = env.controller
        c.showManager()
        let host = try #require(c.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        host.search("图文")
        c.quickQuery = "周五"
        c.showQuickDetail(note)
        let quick = try #require(c.quickHost as? NativeQuickPanelController)
        quick.panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        try await Task.sleep(for: .milliseconds(150))
        #expect(c.mainQuery == "图文" && c.quickQuery == "周五")
        let editor = try #require(host.editor)
        let other = try #require(quick.editor)
        let doc = try NoteDocument.decode(#require(note.noteDocumentData))
        let image = try #require(doc.images.first)
        let source = try env.store.noteAttachmentURL(for: note, image: image)
        let backup = env.root.appendingPathComponent("paused.png")
        other.content.append(NSAttributedString(string: "快捷面板"))
        other.commitDocument()
        try FileManager.default.moveItem(at: source, to: backup)
        editor.content.append(NSAttributedString(string: "内容库"))
        editor.commitDocument()
        #expect(editor.hasPendingEdit && !host.finishEditing())
        #expect(!env.store.delete(note))
        #expect(!env.store.records.contains { $0.title.hasPrefix("冲突副本") })
        let notice = try #require(env.store.notice)
        try FileManager.default.moveItem(at: backup, to: source)
        host.retry(notice)
        #expect(!editor.hasPendingEdit && note.body == "图文便签快捷面板")
        let copy = try #require(env.store.records.first { $0.title.hasPrefix("冲突副本") })
        #expect(copy.body == "图文便签内容库")
        #expect(try env.store.noteAttachmentData(for: copy, image: image) == Data(contentsOf: source))
    }

    @Test func diskSaveFailureBlocksCloseAndRetryPersists() async throws {
        let library = try TestLibrary()
        defer { library.clean() }
        var failSave = false
        let store = try LibraryStore(directory: library.root.appendingPathComponent("Library"),
                                     settings: library.settings, saveNoteChanges: { context in
            if failSave { throw CocoaError(.fileWriteOutOfSpace) }
            try context.save()
        })
        let note = try #require(store.newNote())
        let board = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        let c = AppController(store: store, settings: library.settings, pasteboard: board, nativeQuick: true, nativeLibrary: true)
        defer { c.stop() }
        c.showManager()
        let host = try #require(c.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        try await Task.sleep(for: .milliseconds(120))
        failSave = true
        store.updateNote(note, title: "重试后仍在")
        #expect(!host.windowShouldClose(host.window))
        let notice = try #require(store.notice)
        #expect(notice.action == .retrySave)
        failSave = false
        host.retry(notice)
        #expect(store.notice == nil)
        #expect(try library.store(inMemory: false).records.first?.title == "重试后仍在")
    }

    @Test func keyboardRangeScrollAndImageResolution() async throws {
        let env = try WebTestEnvironment(nativeQuick: true, nativeLibrary: true)
        defer { env.cleanUp() }
        for i in 0..<24 { _ = try env.store.capture(.text("键盘测试 \(i)")) }
        let c = env.controller
        c.showManager()
        let host = try #require(c.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        try await Task.sleep(for: .milliseconds(120))
        func step(_ code: UInt16) throws {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
                timestamp: 0, windowNumber: host.window.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
            try #require(host.handleKey(key))
        }
        for _ in 0..<18 { try step(125) }
        #expect(host.multiIDs == Set(host.rows.prefix(19).map(\.id)))
        try step(126)
        #expect(host.multiIDs == Set(host.rows.prefix(18).map(\.id)))
        try await Task.sleep(for: .milliseconds(300))
        let scroll = try #require(host.listScroll)
        #expect(scroll.contentView.bounds.minY > 0)
        host.search("键盘测试 21")
        #expect(host.multiIDs.isEmpty && host.rows.count == 1)
        #expect([1, 1.5, 3, 8].map { ZoomableImageView.decodeSize(for: $0) } == [2048, 4096, 8192, 8192])
    }

    @Test func zoomedOCRMovesBothScrollAxes() async throws {
        let png = try samplePNG()
        let bitmap = try #require(NSBitmapImageRep(data: png)?.cgImage)
        let image = RecordImage(image: bitmap, pixelWidth: 1600, pixelHeight: 1200)
        func content(_ origin: CGFloat) -> ZoomableImageView {
            ZoomableImageView(image: image, detail: "", zoom: .constant(4),
                              boxes: [CGRect(x: origin, y: origin, width: 0.06, height: 0.05)])
        }
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 560, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: content(0.05))
        host.sizingOptions = []
        window.contentView = host
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(120))
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = findScroll(child) { return scroll }
            }
            return nil
        }
        let scroll = try #require(findScroll(host))
        host.rootView = content(0.8)
        try await Task.sleep(for: .milliseconds(200))
        let far = scroll.contentView.bounds.origin
        #expect(far.x > 500 && far.y > 400)
        host.rootView = content(0.05)
        try await Task.sleep(for: .milliseconds(200))
        let near = scroll.contentView.bounds.origin
        #expect(near.x < 10 && near.y < 10)
    }
}
