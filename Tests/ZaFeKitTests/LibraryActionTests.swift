import AppKit
import Carbon
import ImageIO
import SwiftData
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct LibraryActionTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func unstarRechecksWhichOtherRecordWillBeRemoved() throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        env.store.settings.historyCount = 1
        let older = try env.store.capture(.text("older"))
        let newer = try env.store.capture(.text("newer"), favorite: true)
        env.controller.setFavorite([newer.id], false, origin: .quickPanel)
        #expect(env.controller.pendingDeletion?.permanentIDs == [older.id])
        #expect(newer.isFavorite && env.store.records.count == 2)
        env.store.setFavorite(older, true)
        env.controller.confirmPendingDeletion()
        #expect(newer.isFavorite && older.isFavorite)
        env.store.setFavorite(older, false)
        env.controller.setFavorite([newer.id], false, origin: .manager)
        env.controller.confirmPendingDeletion()
        #expect(env.store.records.map(\.id) == [newer.id])
        #expect(!newer.isFavorite)
    }

    @Test func trashSelectionSurvivesFailedFlush() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try LibraryStore(directory: library.root, settings: library.settings, inMemory: true,
                                     saveNoteChanges: { _ in throw CocoaError(.fileWriteUnknown) })
        let board = NSPasteboard(name: .init(UUID().uuidString))
        let controller = AppController(store: store, settings: library.settings, pasteboard: board)
        controller.clipboard.stop()
        defer { controller.stop(); board.releaseGlobally() }
        let note = try #require(store.newNote())
        #expect(store.delete(note))
        let draft = try #require(store.newNote())
        let host = NativeLibraryController(controller: controller)
        try #require(host.setFilter(.trash))
        host.toggleTrashCheck(note.id, checked: true)
        store.updateNote(draft, body: "pending")
        host.restore([note.id])
        #expect(host.checkedTrashIDs == [note.id] && host.trashSelection == note.id)
        host.pendingPurge = [note.id]
        host.confirmPurge()
        #expect(host.checkedTrashIDs == [note.id] && host.trashSelection == note.id)
        #expect(note.deletedAt != nil && store.records.contains(note))
    }

    @Test func addingFilesReportsSuccessWithoutOpeningQuickPanel() throws {
        let application = NSApplication.shared
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        defer { controller.stop() }

        #expect(!controller.addFiles([library.root.appendingPathComponent("missing.txt")]))
        let file = try library.file()
        #expect(controller.addFiles([file]))
        let record = try #require(store.records.first)
        #expect(record.references.first?.path == file.path)
        #expect(controller.mainSelection == record.id)
        #expect(!application.windows.contains { $0 is QuickPanel && $0.delegate === controller })
    }

    @Test func droppedFilesRejectLocalDragsAndAcceptTheSameFileFromOutside() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let file = try library.file()
        let clipboardRecord = try store.capture(.files([file]))
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        defer { controller.stop() }

        #expect(!controller.addDroppedFiles([file], isLocal: true))
        #expect(store.records.map(\.id) == [clipboardRecord.id])
        #expect(controller.mainSelection == nil)

        #expect(controller.addDroppedFiles([file], isLocal: false))
        #expect(store.records.count == 2)
        #expect(store.records.first { !$0.isClipboard }?.references.first?.path == file.path)
    }

    @Test func textToNotePreservesSourceAndClipboardDeduplication() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let source = try store.capture(.text("标题\n完整正文"), now: now)
        let note = try #require(store.makeNote(from: source))
        #expect(note.id != source.id)
        #expect(note.kind == .note)
        #expect(!note.isClipboard)
        #expect(note.body == source.body)
        #expect(store.records.count == 2)
        #expect(store.makeNote(from: note) == nil)
        let copiedAgain = try store.capture(.text("标题\n完整正文"), now: now.addingTimeInterval(30))
        #expect(copiedAgain.id == source.id)
        #expect(store.records.count == 2)
    }

    @Test func batchFavoriteAndMixedDeleteKeepUnselectedRecordsAndOriginalFiles() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let ordinary = try store.capture(.text("ordinary"))
        let note = try #require(store.newNote())
        let unselected = try #require(store.newNote())
        let original = try library.file()
        let file = try #require(store.addFiles([original]))
        store.setFavorite([ordinary.id, note.id], true)
        #expect(ordinary.isFavorite && note.isFavorite)
        store.setFavorite([ordinary.id, note.id], false)
        #expect(!ordinary.isFavorite && !note.isFavorite)

        store.delete([ordinary.id, note.id, file.id], now: now)
        #expect(!store.records.contains { $0.id == ordinary.id })
        #expect(note.deletedAt == now)
        #expect(file.deletedAt == now)
        #expect(unselected.deletedAt == nil)
        #expect(FileManager.default.fileExists(atPath: original.path))
        store.restore([note.id, file.id])
        #expect(note.deletedAt == nil && file.deletedAt == nil)
    }
}
