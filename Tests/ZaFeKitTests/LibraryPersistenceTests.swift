import AppKit
import Carbon
import ImageIO
import SwiftData
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct LibraryPersistenceTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func captureFavoriteReusesAnExistingClipboardRecordAndSurvivesCleanup() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let first = try store.capture(.text("选中的 OCR 文字"), now: now)
        let favorite = try store.capture(.text("选中的 OCR 文字"), now: now.addingTimeInterval(1), favorite: true)
        #expect(first.id == favorite.id)
        #expect(favorite.isFavorite)
        store.cleanup(now: now.addingTimeInterval(60 * 60 * 24 * 365))
        #expect(store.records.map(\.id) == [favorite.id])
    }

    @Test func duplicateClipboardUpdatesExistingButNeverMergesNotes() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let first = try store.capture(.text("hello"), now: now)
        #expect(first.lastCopiedAt == now)
        let note = try #require(store.newNote())
        #expect(note.lastCopiedAt == nil)
        store.updateNote(note, body: "hello")
        let next = try store.capture(.text("hello"), now: now.addingTimeInterval(5))
        #expect(first.id == next.id)
        #expect(next.touchedAt == now.addingTimeInterval(5))
        #expect(next.lastCopiedAt == now.addingTimeInterval(5))
        #expect(store.records.count == 2)
        #expect(note.body == "hello")
        store.delete(next)
        let replacement = try store.capture(.text("hello"), now: now.addingTimeInterval(10))
        #expect(replacement.id != first.id)
    }

    @Test func clipboardCopyTimeSurvivesRestoreAndReopening() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let firstCopy = Date.now.addingTimeInterval(-60)
        let lastCopy = firstCopy.addingTimeInterval(10)
        try autoreleasepool {
            let store = try library.store(inMemory: false)
            try store.capture(.text("重复文本"), now: firstCopy)
            let record = try store.capture(.text("重复文本"), now: lastCopy)
            store.setFavorite(record, true)
            store.delete(record)
            store.restore(record)
            #expect(record.touchedAt > lastCopy)
            #expect(record.lastCopiedAt == lastCopy)

            let legacy = try store.capture(.text("旧记录"), now: firstCopy)
            legacy.lastCopiedAt = nil
            store.setFavorite(legacy, true)
            store.delete(legacy)
            store.restore(legacy)
            #expect(legacy.lastCopiedAt == firstCopy)
        }
        try autoreleasepool {
            let store = try library.store(inMemory: false)
            #expect(store.records.count == 2)
            #expect(store.records.first { $0.body == "重复文本" }?.lastCopiedAt == lastCopy)
            #expect(store.records.first { $0.body == "旧记录" }?.lastCopiedAt == firstCopy)
        }
    }

    @Test func cleanupEnforcesAgeCountAndBytesAndProtectsManualContent() throws {
        let old = try LibraryRecord(kind: .text, isClipboard: true, body: "old", byteCount: 1, now: now.addingTimeInterval(-31 * 86_400))
        let recent = try LibraryRecord(kind: .text, isClipboard: true, body: "new", byteCount: 6, now: now)
        let older = try LibraryRecord(kind: .text, isClipboard: true, body: "older", byteCount: 5, now: now.addingTimeInterval(-1))
        let oldest = try LibraryRecord(kind: .text, isClipboard: true, body: "oldest", byteCount: 1, now: now.addingTimeInterval(-2))
        let favorite = try LibraryRecord(kind: .image, isClipboard: true, byteCount: 1_000_000, now: old.createdAt)
        favorite.isFavorite = true
        let note = try LibraryRecord(kind: .note, isClipboard: false, body: "keep", now: old.createdAt)
        let file = try LibraryRecord(kind: .files, isClipboard: false, now: old.createdAt)
        let records = [old, recent, older, oldest, favorite, note, file]
        #expect(RetentionPolicy.removals(in: records, limits: HistoryLimits(), now: now) == [old.id])
        #expect(RetentionPolicy.removals(in: records, limits: HistoryLimits(count: 1), now: now) == [old.id, older.id, oldest.id])
        #expect(RetentionPolicy.removals(in: records, limits: HistoryLimits(bytes: 10), now: now) == [old.id, older.id, oldest.id])
    }

    @Test func deletingAndRestoringProtectedItemsAndExpiringTrash() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        store.updateNote(note, title: "keep", body: "important")
        store.delete(note, now: now)
        #expect(store.visibleRecords(query: "", filter: .notes).isEmpty)
        #expect(store.visibleRecords(query: "", filter: .trash).count == 1)
        store.restore(note)
        #expect(note.deletedAt == nil)
        #expect(note.body == "important")
        store.delete(note, now: now)
        store.cleanup(now: now.addingTimeInterval(7 * 86_400))
        #expect(store.records.isEmpty)
    }

    @Test func batchTrashActionsOnlyAffectSelectedTrashedRecords() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let first = try #require(store.newNote())
        let second = try #require(store.newNote())
        let unselected = try #require(store.newNote())
        let original = try library.file()
        let fileRecord = try #require(store.addFiles([original]))
        let fileID = fileRecord.id
        let firstID = first.id

        store.delete(first)
        store.delete(second)
        store.delete(unselected)
        let fileTimestamp = fileRecord.touchedAt
        store.restore([firstID, second.id, fileID, UUID()])
        #expect(first.deletedAt == nil)
        #expect(second.deletedAt == nil)
        #expect(unselected.deletedAt != nil)
        #expect(fileRecord.touchedAt == fileTimestamp)

        store.delete(first)
        store.delete(fileRecord)
        store.delete(second)
        let confirmedIDs = Set([firstID, fileID, second.id, UUID()])
        store.restore(second)
        store.permanentlyDeleteTrashed(confirmedIDs)
        #expect(Set(store.records.map(\.id)) == Set([second.id, unselected.id]))
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func ordinaryHistoryIsDeletedImmediatelyAndFavoriteGoesToTrash() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let ordinary = try store.capture(.text("temporary"), now: now)
        store.delete(ordinary)
        #expect(store.records.isEmpty)
        let favorite = try store.capture(.text("saved"), now: now)
        store.setFavorite(favorite, true)
        store.delete(favorite, now: now)
        #expect(store.records.count == 1)
        #expect(favorite.deletedAt == now)
    }

    @Test func oversizedCapturePreservesOlderHistory() throws {
        let library = try TestLibrary(); defer { library.clean() }
        library.settings.historyMegabytes = 1
        let store = try library.store()
        let first = try store.capture(.text("first"))
        let second = try store.capture(.text("second"))
        let large = ClipboardPayload.text(String(repeating: "a", count: 1_000_001))
        #expect(throws: LibraryError.exceedsHistory) { try store.capture(large) }
        #expect(Set(store.records.map(\.id)) == [first.id, second.id])
        let saved = try store.capture(large, favorite: true)
        #expect(store.unfavoriteRemovals([saved.id]) == [saved.id])
    }

    @Test func restoreMergesDuplicatesAndKeepsWorkingAttachments() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let original = try library.file()
        let file = try #require(store.addFiles([original], favorite: true))
        let png = try samplePNG()
        let image = try store.capture(.image(png), favorite: true)
        let text = try store.capture(.text("same"), favorite: true)
        let ids: Set = [file.id, image.id, text.id]
        #expect(store.delete(ids))
        let active = try #require(store.addFiles([original]))
        let copy = try store.capture(.image(png))
        let newer = try store.capture(.text("same"))
        let copied = newer.lastCopiedAt
        try FileManager.default.removeItem(at: #require(store.imageURL(for: copy)))
        #expect(store.restore(ids))
        #expect(Set(store.records.map(\.id)) == [active.id, copy.id, newer.id])
        #expect(store.records.allSatisfy { $0.isFavorite && $0.deletedAt == nil })
        #expect(newer.lastCopiedAt == copied)
        #expect(try store.imageData(for: copy) == png)
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func cancellingFavoriteRequiresConsentBeforeRetention() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let record = try store.capture(.text("keep"))
        store.setFavorite(record, true)
        record.touchedAt = Date.now.addingTimeInterval(-31 * 86_400)
        #expect(store.flush())
        store.cleanup()
        #expect(store.records.count == 1)
        store.setFavorite(record, false)
        #expect(record.isFavorite && store.records.count == 1)
        store.setFavorite([record.id], false, confirmedRemovals: [record.id])
        #expect(store.records.isEmpty)
    }

    @Test func savedNotesAndImagesSurviveReopening() throws {
        let library = try TestLibrary(); defer { library.clean() }
        var noteID: UUID!
        var imageID: UUID!
        let png = try samplePNG()
        try autoreleasepool {
            let store = try library.store(inMemory: false)
            let note = try #require(store.newNote())
            store.updateNote(note, title: "标题", body: "长期内容\n第二行")
            noteID = note.id
            let image = try store.capture(.image(png))
            store.setFavorite(image, true)
            imageID = image.id
        }
        try autoreleasepool {
            let store = try library.store(inMemory: false)
            let note = try #require(store.records.first { $0.id == noteID })
            #expect(note.title == "标题")
            #expect(note.body == "长期内容\n第二行")
            store.updateNote(note, title: "修改后的标题", body: "再次编辑\n保留换行")
            #expect(store.flush())
            let image = try #require(store.records.first { $0.id == imageID })
            #expect(try store.imageData(for: image) == png)
        }
        try autoreleasepool {
            let store = try library.store(inMemory: false)
            let note = try #require(store.records.first { $0.id == noteID })
            #expect(note.title == "修改后的标题")
            #expect(note.body == "再次编辑\n保留换行")
        }
    }

    @Test func failedImageWriteLeavesNoRecordOrAttachment() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let directory = library.root.appendingPathComponent("Library")
        let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: true) { data, url in
            try data.write(to: url)
            throw CocoaError(.fileWriteOutOfSpace)
        }
        #expect(throws: (any Error).self) { try store.capture(.image(try samplePNG())) }
        #expect(store.records.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Images").path).isEmpty)
    }

    @Test func imageDeletionOnlyPurgesAttachmentAfterPermanentDelete() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let record = try store.capture(.image(try samplePNG()))
        let url = try #require(store.imageURL(for: record))
        store.setFavorite(record, true)
        store.delete(record)
        #expect(FileManager.default.fileExists(atPath: url.path))
        store.restore(record)
        #expect(try store.imageData(for: record) == samplePNG())
        store.permanentlyDelete([record])
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func missingFileCanBeReassociatedAndDeletingReferenceKeepsOriginal() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let original = try library.file()
        let record = try #require(store.addFiles([original]))
        let reference = try #require(record.references.first)
        try FileManager.default.removeItem(at: original)
        #expect(throws: (any Error).self) { try store.resolvedFiles(for: record) }
        #expect(record.references.first?.path == original.path)
        let replacement = try library.file("replacement.txt")
        store.relocate(record, referenceID: reference.id, to: replacement)
        let resolved = try store.resolvedFiles(for: record)
        #expect(resolved.first?.path == replacement.path)
        #expect(record.references.first?.id == reference.id)
        store.delete(record)
        store.permanentlyDelete([record])
        #expect(try String(contentsOf: replacement, encoding: .utf8) == "original")
    }

    @Test func movedFileBookmarkFindsOriginalAndRefreshesPath() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let original = try library.file()
        let record = try #require(store.addFiles([original]))
        let moved = library.root.appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: original, to: moved)
        let resolved = try store.readableFiles(for: record)
        #expect(resolved.first?.path == moved.path)
        #expect(record.references.first?.path == moved.path)
    }

    @Test func filesForSharingIncludeFoldersAndRequireEveryReferencedItem() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let file = try library.file("文件 with spaces.txt")
        let folder = library.root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = try store.capture(.files([file, folder]))

        #expect(try store.readableFiles(for: record).map(\.path) == [file.path, folder.path])

        try FileManager.default.removeItem(at: file)
        #expect(throws: (any Error).self) { try store.readableFiles(for: record) }
    }

    @Test func searchIncludesTextTitlesAndPathsButNotTrash() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        store.updateNote(note, title: "旅行", body: "Café\nbooking")
        #expect(store.visibleRecords(query: "cafe", filter: .notes).count == 1)
        #expect(store.visibleRecords(query: "旅行", filter: .all).count == 1)
        let file = try library.file("project.pdf")
        _ = store.addFiles([file])
        #expect(store.visibleRecords(query: "project.pdf", filter: .files).count == 1)
        #expect(store.visibleRecords(query: library.root.path, filter: .files).count == 1)
        store.delete(note)
        #expect(store.visibleRecords(query: "旅行", filter: .all).isEmpty)
        #expect(store.visibleRecords(query: "旅行", filter: .trash).count == 1)
    }

    @Test func duplicateManualFilesRemainSeparateFromTemporaryClipboardHistory() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let url = try library.file()
        let first = try #require(store.addFiles([url]))
        let second = try #require(store.addFiles([url]))
        #expect(first.id == second.id)
        let history = try store.capture(.files([url]))
        #expect(first.id != history.id)
        store.delete(history)
        #expect(store.records.count == 1)
        #expect(first.isProtected)
    }

    @Test func oversizedOrInvalidImagesNeverEnterLibrary() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        #expect(throws: (any Error).self) { try store.capture(.text(String(repeating: "a", count: HistoryLimits.maximumItemBytes + 1))) }
        #expect(throws: (any Error).self) { try store.capture(.image(Data(repeating: 1, count: HistoryLimits.maximumItemBytes + 1))) }
        #expect(throws: (any Error).self) { try store.capture(.image(Data("invalid".utf8))) }
        #expect(store.records.isEmpty)
    }

    @Test func noteChangesSaveAfterDebounceAndFlushImmediately() async throws {
        let library = try TestLibrary(); defer { library.clean() }
        let directory = library.root.appendingPathComponent("Library")
        let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: false,
                                     noteSaveDelay: .milliseconds(20))
        let note = try #require(store.newNote())
        store.updateNote(note, title: "第一版")
        store.updateNote(note, title: "最终标题", body: "防抖正文")
        try await Task.sleep(for: .milliseconds(80))
        let reopened = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
        #expect(reopened.records.first?.title == "最终标题")
        #expect(reopened.records.first?.body == "防抖正文")
        let reopenedNote = try #require(reopened.records.first)
        reopened.updateNote(reopenedNote, body: "立即保存")
        #expect(reopened.flush())
        let reopenedAgain = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
        #expect(reopenedAgain.records.first?.body == "立即保存")
    }

    @Test func noteAttachmentSurvivesTrashAndIsRemovedOnlyWithItsNote() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        let image = try store.addNoteAttachment(to: note, data: samplePNG(), originalName: "inline.png")
        let url = try store.noteAttachmentURL(for: note, image: image)
        #expect(store.updateNote(note, document: NoteDocument(blocks: [.image(image)])))
        let independent = try store.capture(.image(samplePNG()))
        let independentURL = try #require(store.imageURL(for: independent))
        store.delete(note)
        #expect(FileManager.default.fileExists(atPath: url.path))
        store.restore(note)
        #expect(note.noteDocumentData != nil)
        #expect(FileManager.default.fileExists(atPath: url.path))
        store.delete(note)
        store.permanentlyDeleteTrashed([note.id])
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(FileManager.default.fileExists(atPath: independentURL.path))
    }

    @Test func startupCleansOnlyUnreferencedValidNoteAttachments() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let directory = library.root.appendingPathComponent("Library")
        let png = try samplePNG()
        var referencedURL: URL!
        var orphanURL: URL!
        var corruptURL: URL!
        let unknown = directory.appendingPathComponent("NoteAttachments/unknown/backup.txt")
        try FileManager.default.createDirectory(at: unknown.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: unknown)
        var legacyURL: URL!
        try autoreleasepool {
            let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
            let note = try #require(store.newNote())
            let image = try store.addNoteAttachment(to: note, data: png, originalName: "inline.png")
            #expect(store.updateNote(note, document: NoteDocument(blocks: [.image(image)])))
            referencedURL = try store.noteAttachmentURL(for: note, image: image)
            orphanURL = referencedURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".png")
            try png.write(to: orphanURL)
            try png.write(to: orphanURL.deletingLastPathComponent().appendingPathComponent("unknown.png"))

            let corrupt = try #require(store.newNote())
            store.updateNote(corrupt, body: "损坏文档回退")
            corrupt.noteDocumentData = Data("invalid".utf8)
            let corruptDirectory = directory.appendingPathComponent("NoteAttachments").appendingPathComponent(corrupt.id.uuidString)
            try FileManager.default.createDirectory(at: corruptDirectory, withIntermediateDirectories: true)
            corruptURL = corruptDirectory.appendingPathComponent("keep.png")
            try png.write(to: corruptURL)

            let legacy = try #require(store.newNote())
            let legacyImage = try store.addNoteAttachment(to: legacy, data: png, originalName: "legacy.png")
            #expect(store.updateNote(legacy, document: NoteDocument(blocks: [.image(legacyImage)])))
            legacyURL = try store.noteAttachmentURL(for: legacy, image: legacyImage)
            store.updateNote(legacy, body: "旧便签")
            #expect(legacy.noteDocumentData == nil)
            #expect(FileManager.default.fileExists(atPath: legacyURL.path))
            #expect(store.flush())
        }
        _ = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
        #expect(FileManager.default.fileExists(atPath: referencedURL.path))
        #expect(!FileManager.default.fileExists(atPath: orphanURL.path))
        #expect(FileManager.default.fileExists(atPath: unknown.path))
        #expect(FileManager.default.fileExists(atPath: orphanURL.deletingLastPathComponent().appendingPathComponent("unknown.png").path))
        #expect(FileManager.default.fileExists(atPath: corruptURL.path))
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path))
    }

    @Test func previewDragAndImageExportUseExternalRepresentations() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let text = try store.capture(.text("标题\n正文"))
        let png = try samplePNG()
        let image = try store.capture(.image(png))
        let original = try library.file()
        let files = try store.capture(.files([original]))
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("保留剪贴板", forType: .string)
        let temporary = TemporaryContentStore(directory: library.root.appendingPathComponent("Content"))
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard, temporaryContent: temporary)
        controller.clipboard.stop()
        defer { controller.stop() }

        let textPreview = try #require(controller.previewItemURLs(for: text).first)
        #expect(textPreview.pathExtension == "txt")
        #expect(try String(contentsOf: textPreview, encoding: .utf8) == text.body)
        let imagePreview = try #require(controller.previewItemURLs(for: image).first)
        #expect(imagePreview.pathExtension == "png")
        #expect(try Data(contentsOf: imagePreview) == png)
        #expect(try controller.previewItemURLs(for: files) == [original])

        let textWriter = try #require(controller.draggingWriters(for: text).first as? NSString)
        #expect(textWriter as String == text.body)
        let imageWriter = try #require(controller.draggingWriters(for: image).first as? NSPasteboardItem)
        #expect(imageWriter.data(forType: .png) == png)
        #expect(imageWriter.string(forType: .fileURL) == imagePreview.absoluteString)
        #expect(try controller.draggingWriters(for: files).count == 1)
        #expect(pasteboard.string(forType: .string) == "保留剪贴板")

        let exported = library.root.appendingPathComponent("exported.png")
        let metadata = try temporary.exportImage(image, to: exported, store: store)
        #expect(metadata.fileExtension == "png")
        #expect(try Data(contentsOf: exported) == png)
        #expect(store.records.count == 3)
        temporary.draggingID = image.id
        temporary.previewURLs = [textPreview]
        #expect(store.delete([image.id, text.id]))
        #expect(FileManager.default.fileExists(atPath: imagePreview.path))
        #expect(FileManager.default.fileExists(atPath: textPreview.path))
        temporary.draggingID = nil
        temporary.previewURLs = []
        #expect(!FileManager.default.fileExists(atPath: imagePreview.path))
        #expect(!FileManager.default.fileExists(atPath: textPreview.path))
        #expect(FileManager.default.fileExists(atPath: exported.path))
        #expect(pasteboard.string(forType: .string) == "保留剪贴板")
    }

    @Test func selectionReconciliationAndDeletionRequestsAreScoped() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let text = try store.capture(.text("visible"))
        let note = try #require(store.newNote())
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard,
                                       temporaryContent: TemporaryContentStore(directory: library.root.appendingPathComponent("Content")))
        controller.clipboard.stop()
        defer { controller.stop() }
        controller.quickSelection = text.id
        controller.reconcileMainSelection()
        #expect(controller.mainSelectedIDs.count == 1)
        #expect(controller.quickSelection == text.id)
        controller.mainSelectedIDs = [text.id]
        #expect(controller.mainSelection == text.id)
        controller.mainSelectedIDs = [note.id]
        #expect(controller.mainSelection == note.id)
        controller.mainSelectedIDs = [text.id, note.id]
        controller.reconcileMainSelection()
        #expect(controller.mainSelectedIDs == [text.id, note.id])
        #expect(controller.mainSelection == note.id)
        controller.mainQuery = "no matches"
        controller.reconcileMainSelection()
        #expect(controller.mainSelectedIDs.isEmpty)
        #expect(controller.mainSelection == nil)

        controller.requestDeletion(of: [text], origin: .quickPanel)
        #expect(controller.pendingDeletion?.origin == .quickPanel)
        #expect(store.records.contains { $0.id == text.id })
        controller.confirmPendingDeletion()
        #expect(!store.records.contains { $0.id == text.id })
        #expect(controller.pendingDeletion == nil)
    }

    @Test func failedSecondFileReferenceTargetsThatReferenceForRelocation() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let first = try library.file("first.txt")
        let second = try library.file("second.txt")
        let record = try store.capture(.files([first, second]))
        let secondReference = try #require(record.references.last)
        try FileManager.default.removeItem(at: second)
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard)
        #expect(!monitor.copy(record))
        guard case let .relocate(recordID, referenceID)? = store.notice?.action else {
            Issue.record("Expected a relocation action for the failed reference, got \(String(describing: store.notice))")
            return
        }
        #expect(recordID == record.id)
        #expect(referenceID == secondReference.id)
    }

    @Test func orientedImageCacheUsesTransformedDimensions() async throws {
        let library = try TestLibrary(); defer { library.clean() }
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 4, bitsPerSample: 8,
                                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                               bytesPerRow: 8, bitsPerPixel: 32))
        rep.bitmapData?.initialize(repeating: 255, count: 32)
        let raw = try #require(rep.representation(using: .tiff, properties: [:]))
        let source = try #require(CGImageSourceCreateWithData(raw as CFData, nil))
        let cgImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: 6]
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let data = output as Data
        let url = library.root.appendingPathComponent("oriented.tiff")
        try data.write(to: url)
        let image = try #require(await RecordImageCache.shared.image(name: UUID().uuidString, url: url, maximumPixelSize: 100))
        #expect(image.pixelWidth == 4)
        #expect(image.pixelHeight == 2)
        #expect(image.image.width > image.image.height)
    }

    @Test func failedOrInvalidNoteImageDoesNotChangeDocument() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let directory = library.root.appendingPathComponent("Library")
        let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: true) { data, url in
            try data.write(to: url)
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let note = try #require(store.newNote())
        let original = NoteDocument(blocks: [.text("原正文")])
        #expect(store.updateNote(note, document: original))
        let originalData = note.noteDocumentData
        #expect(throws: (any Error).self) { try store.addNoteAttachment(to: note, data: samplePNG(), originalName: "failed.png") }
        #expect(throws: (any Error).self) { try store.addNoteAttachment(to: note, data: Data("bad".utf8), originalName: "bad.png") }
        #expect(throws: (any Error).self) {
            try store.addNoteAttachment(to: note, data: Data(repeating: 1, count: HistoryLimits.maximumItemBytes + 1), originalName: "large.png")
        }
        #expect(note.noteDocumentData == originalData)
        #expect(note.body == "原正文")
        let attachmentRoot = directory.appendingPathComponent("NoteAttachments")
        if FileManager.default.fileExists(atPath: attachmentRoot.path) {
            for directory in try FileManager.default.contentsOfDirectory(at: attachmentRoot, includingPropertiesForKeys: nil) {
                #expect(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).isEmpty)
            }
        }
    }
}
