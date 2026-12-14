import AppKit
import Foundation
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WebLibrarySnapshotTests {
    @Test func mapsRecordsFiltersAndNoteEditability() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZaFeWebSnapshot-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let suite = "ZaFeWebSnapshot-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let store = try LibraryStore(directory: root, settings: settings, inMemory: true)
        let now = Date(timeIntervalSince1970: 2_000_000_000)

        let text = try store.capture(.text("clipboard text"), now: now)
        store.setFavorite(text, true)
        let png = try samplePNG()
        let image = try store.capture(.image(png), now: now.addingTimeInterval(1))
        let fileURL = root.appendingPathComponent("example.txt")
        try Data("file".utf8).write(to: fileURL)
        let file = try #require(store.addFiles([fileURL]))

        let simple = try #require(store.newNote())
        store.updateNote(simple, title: "简单便签", body: "纯文本")
        let rich = try #require(store.newNote())
        let attachment = try store.addNoteAttachment(to: rich, data: png, originalName: "pixel.png")
        #expect(store.updateNote(rich, document: NoteDocument(blocks: [.text("带图片"), .image(attachment)])))

        let all = store.visibleRecords(query: "", filter: .all)
        let allSnapshot = WebLibrarySnapshotBuilder.make(
            records: all, filter: .all, query: "",
            selection: simple.id, multi: [text.id, simple.id],
            trashSelection: nil, theme: .native, layout: .columns,
            clipboard: .running, notice: nil, copiedID: text.id, store: store
        )
        #expect(allSnapshot.filter == "all")
        #expect(allSnapshot.counts == ["all": 5, "text": 1, "image": 1, "file": 1, "note": 2, "star": 1])
        #expect(store.visibleRecords(query: "", filter: .text).map(\.id) == [text.id])
        #expect(store.visibleRecords(query: image.subtitle, filter: .images).map(\.id) == [image.id])
        #expect(store.visibleRecords(query: "", filter: .all, options: .init(source: .clipboard, favoritesOnly: true)).map(\.id) == [text.id])
        #expect(store.visibleRecords(query: "", filter: .files, options: .init(source: .clipboard)).isEmpty)
        #expect(store.visibleRecords(query: "", filter: .files, options: .init(source: .manual)).map(\.id) == [file.id])
        #expect(allSnapshot.selection == simple.id.uuidString)
        #expect(allSnapshot.multi == all.filter { [text.id, simple.id].contains($0.id) }.map(\.id.uuidString))
        #expect(allSnapshot.copiedID == text.id.uuidString)
        #expect(allSnapshot.clipboard == "ready")

        let textEntry = try #require(allSnapshot.records.first { $0.id == text.id.uuidString })
        #expect(textEntry.type == "text")
        #expect(textEntry.star)
        let imageEntry = try #require(allSnapshot.records.first { $0.id == image.id.uuidString })
        #expect(imageEntry.type == "image")
        #expect(imageEntry.imageURL == "zafe-resource://image/\(image.id.uuidString)")
        let fileEntry = try #require(allSnapshot.records.first { $0.id == file.id.uuidString })
        #expect(fileEntry.type == "file")
        #expect(fileEntry.references?.first?.name == "example.txt")
        #expect(fileEntry.dragURLs.count == 1)
        #expect(fileEntry.dragURLs.first?.hasPrefix("file://") == true)
        #expect(fileEntry.dragPaths.first?.hasSuffix("example.txt") == true)
        let simpleEntry = try #require(allSnapshot.records.first { $0.id == simple.id.uuidString })
        #expect(simpleEntry.note?.editable == true)
        #expect(simpleEntry.rawTitle == "简单便签")
        let richEntry = try #require(allSnapshot.records.first { $0.id == rich.id.uuidString })
        #expect(richEntry.rawTitle == "")

        let richSnapshot = WebLibrarySnapshotBuilder.make(
            records: all, filter: .all, query: "", selection: rich.id, multi: [],
            trashSelection: nil, theme: .native, layout: .columns,
            clipboard: .running, notice: nil, copiedID: nil, store: store
        )
        let selectedRich = try #require(richSnapshot.records.first { $0.id == rich.id.uuidString })
        #expect(selectedRich.note?.editable == false)
        #expect(selectedRich.note?.blocks.contains {
            $0.type == "image" && $0.url?.hasPrefix("zafe-resource://note/") == true
        } == true)

        let notes = store.visibleRecords(query: "", filter: .notes)
        let notesSnapshot = WebLibrarySnapshotBuilder.make(
            records: notes, filter: .notes, query: "",
            selection: rich.id, multi: [rich.id, simple.id], trashSelection: nil,
            theme: .paper, layout: .stack, clipboard: .needsConsent,
            notice: nil, copiedID: nil, store: store
        )
        #expect(notesSnapshot.filter == "note")
        #expect(notesSnapshot.theme == "paper")
        #expect(notesSnapshot.layout == "stack")
        #expect(notesSnapshot.clipboard == "waiting")

        let favorites = store.visibleRecords(query: "", filter: .favorites)
        let favoritesSnapshot = WebLibrarySnapshotBuilder.make(
            records: favorites, filter: .favorites, query: "", selection: text.id, multi: [],
            trashSelection: nil, theme: .comic, layout: .dual, clipboard: .denied,
            notice: LibraryNotice(level: .warning, message: "警告", action: nil),
            copiedID: nil, store: store
        )
        #expect(favoritesSnapshot.filter == "star")
        #expect(favoritesSnapshot.notice?.level == "warning")
        #expect(favoritesSnapshot.clipboard == "denied")

        let files = store.visibleRecords(query: "", filter: .files)
        #expect(files.map(\.id) == [file.id])
        let filesSnapshot = WebLibrarySnapshotBuilder.make(
            records: files, filter: .files, query: "", selection: file.id, multi: [],
            trashSelection: nil, theme: .native, layout: .columns,
            clipboard: .running, notice: nil, copiedID: nil, store: store
        )
        #expect(filesSnapshot.filter == "file")

        #expect(filesSnapshot.records.first?.retainUntil == nil)
        #expect(store.delete([file.id], now: now))
        let trash = store.visibleRecords(query: "", filter: .trash)
        let trashSnapshot = WebLibrarySnapshotBuilder.make(
            records: trash, filter: .trash, query: "", selection: file.id, multi: [file.id],
            trashSelection: file.id, theme: .native, layout: .columns,
            clipboard: .running, notice: nil, copiedID: nil, store: store
        )
        let deadline = now.addingTimeInterval(7 * 86_400).formatted(date: .abbreviated, time: .omitted)
        #expect(trashSnapshot.records.first?.retainUntil == deadline)
        #expect(trashSnapshot.filter == "trash")
        #expect(trashSnapshot.selection == file.id.uuidString)
        #expect(trashSnapshot.trashSelection == file.id.uuidString)
        #expect(trashSnapshot.multi == [file.id.uuidString])

        let encoded = try JSONEncoder().encode(allSnapshot)
        #expect(try JSONSerialization.jsonObject(with: encoded) is [String: Any])
    }

    @Test func mapsWebIdentifiersAndRelativeTime() {
        #expect(LibraryFilter(webID: "file") == .files)
        #expect(LibraryFilter(webID: "note") == .notes)
        #expect(LibraryFilter(webID: "star") == .favorites)
        #expect(LibraryFilter(webID: "trash") == .trash)
        #expect(LibraryFilter(webID: "unknown") == nil)
        #expect(RecordKind.files.webType == "file")
        #expect(RecordKind.note.webType == "note")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date.now
        #expect(WebLibraryTime.string(for: now.addingTimeInterval(30), now: now, calendar: calendar).contains(":"))
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        #expect(WebLibraryTime.string(for: yesterday, now: now, calendar: calendar) == "昨天")
    }

    @Test func revisionAdvancesForNoteAndClipboardMutations() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZaFeWebRevision-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "ZaFeWebRevision-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try LibraryStore(directory: root, settings: AppSettings(defaults: defaults), inMemory: true)

        let note = try #require(store.newNote())
        let initial = store.revision
        store.updateNote(note, title: "标题")
        #expect(store.revision > initial)
        let afterTitle = store.revision
        store.updateNote(note, body: "正文")
        #expect(store.revision > afterTitle)
        let afterBody = store.revision
        _ = try store.capture(.text("重复内容"))
        let afterFirstCapture = store.revision
        #expect(afterFirstCapture > afterBody)
        _ = try store.capture(.text("重复内容"))
        #expect(store.revision > afterFirstCapture)
    }

    @Test func onlySendsSelectionUpdatesAgainstAnAcknowledgedList() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZaFeWebListDelivery-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        defer { defaults.removePersistentDomain(forName: root.lastPathComponent) }
        let store = try LibraryStore(directory: root, settings: AppSettings(defaults: defaults), inMemory: true)
        let first = try store.capture(.text("first"))
        let second = try store.capture(.text("second"))
        let delivery = WebListSnapshotDelivery()
        var sent: [Bool] = []
        func send(selection: UUID, query: String = "", failIncremental: Bool = false) async throws {
            try await delivery.send(store: store, filter: .all, query: query,
                                    selection: selection, canSendSelectionOnly: true) { incremental in
                sent.append(incremental)
                if incremental && failIncremental { throw CocoaError(.coderInvalidValue) }
            }
        }
        try await send(selection: first.id)
        try await send(selection: second.id)
        try await send(selection: first.id, failIncremental: true)
        store.setFavorite(first, true)
        try await send(selection: second.id)
        try await send(selection: first.id, query: "first")
        #expect(sent == [false, true, true, false, false, false])
    }
}
