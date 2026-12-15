import AppKit
import SwiftData
import Testing
@testable import ZaFeKit

private enum Legacy {
    @Model final class LibraryRecord {
        @Attribute(.unique) var id: UUID
        var kindRaw: String
        var isClipboard: Bool
        var title: String
        var body: String
        var noteDocumentData: Data?
        var referencesData: Data
        var imageName: String?
        var fingerprint: String?
        var byteCount: Int
        var createdAt: Date
        var touchedAt: Date
        var lastCopiedAt: Date?
        var isFavorite: Bool
        var deletedAt: Date?

        init(id: UUID) {
            self.id = id
            kindRaw = "image"
            isClipboard = true
            title = "旧图片"
            body = ""
            referencesData = Data()
            byteCount = 42
            createdAt = .now
            touchedAt = .now
            isFavorite = true
        }
    }
}

@Suite(.serialized) @MainActor
struct ImageOCRTests {
    nonisolated static let sample = CaptureOCRResult(words: [
        CaptureWord(text: "连接失败😀 <i> Refused", box: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.2), line: 0),
        CaptureWord(text: "Connection refused!", box: CGRect(x: 0.1, y: 0.7, width: 0.8, height: 0.2), line: 1)
    ])

    func wait(_ store: LibraryStore) async throws {
        for _ in 0..<200 where store.imageOCR.pending > 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(store.imageOCR.pending == 0)
    }

    @Test func legacyDiskMigrationAndReopen() throws {
        let env = try WebTestEnvironment()
        defer { env.cleanUp() }
        let root = env.root.appendingPathComponent("old")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID()
        do {
            let config = ModelConfiguration(url: root.appendingPathComponent("Library.store"), cloudKitDatabase: .none)
            let container = try ModelContainer(for: Legacy.LibraryRecord.self, configurations: config)
            let context = ModelContext(container)
            context.insert(Legacy.LibraryRecord(id: id))
            try context.save()
        }
        do {
            let store = try LibraryStore(directory: root, settings: env.store.settings)
            let old = try #require(store.records.first)
            #expect(old.id == id && old.title == "旧图片" && old.isFavorite && old.ocrText == nil)
            store.saveOCR(old, result: Self.sample, layout: try Self.sample.encodedLayout())
        }
        let reopened = try LibraryStore(directory: root, settings: env.store.settings)
        #expect(reopened.visibleRecords(query: "连接", filter: .favorites).map(\.id) == [id])
        #expect(reopened.records.first?.ocrText == Self.sample.text)
    }

    @Test func historyLifecycleAndSnapshotParity() async throws {
        let env = try WebTestEnvironment()
        defer { env.cleanUp() }
        let store = env.store, controller = env.controller
        let data = try samplePNG()
        let image = try store.capture(.image(data), favorite: true)
        let date = image.touchedAt
        #expect(store.imageOCR.pending == 0 && image.ocrText == nil)
        store.imageOCR.recognize = { url in
            _ = try await ImageOCR.image(url)
            return Self.sample
        }
        store.imageOCR.backfill(failed: false)
        store.imageOCR.backfill(failed: false)
        #expect(store.imageOCR.pending == 1)
        try await wait(store)
        #expect(image.touchedAt == date && image.ocrText == Self.sample.text && image.body.isEmpty)
        #expect(image.matches("失败😀", filter: .images))
        #expect(!image.matches("失败", filter: .text))
        #expect(!image.matches("失败", filter: .all, options: LibraryOptions(source: .manual)))
        controller.mainQuery = "REFUSED"
        controller.quickQuery = controller.mainQuery
        controller.mainSelection = image.id
        controller.quickSelection = image.id
        let main = WebLibrarySnapshotBuilder.make(controller: controller, trashSelection: nil, checkedTrashIDs: [])
        let quick = WebQuickSnapshotBuilder.make(controller: controller, selectionOnly: true)
        #expect(main.counts?["image"] == 1 && main.counts?["star"] == 1)
        #expect(main.records == quick.records)
        let hit = try #require(main.records.first?.ocrHit)
        #expect(hit.count == 2 && hit.boxes == [Self.sample.words[0].box])
        let payload: [String: Any] = ["revision": store.revision, "index": 1, "query": controller.quickQuery]
        _ = try await controller.imageOCRAction("copyImageLine", record: image, payload: payload, quick: true, selection: image.id)
        #expect(env.pasteboard.string(forType: .string) == "Connection refused!")
        controller.clipboard.poll()
        #expect(store.records.count == 1)
        store.settings.automaticImageOCR = true
        _ = try store.capture(.image(data))
        #expect(store.imageOCR.pending == 0)
        #expect(store.delete(image))
        #expect(image.matches("失败", filter: .trash) && !image.matches("失败", filter: .all))
        store.restore(image)
        #expect(image.matches("失败", filter: .all))
        image.ocrLayout = Data([1, 2])
        #expect(ImageOCRHit.make(image, query: "连接", selected: true, index: 0)?.boxes.isEmpty == true)
        #expect(store.delete(image))
        store.clearOCR()
        #expect(!store.settings.automaticImageOCR && image.ocrText == nil && image.ocrLayout == nil)
        #expect(try store.imageData(for: image) == data)
    }

    @Test func cancellationAndRetry() async throws {
        let env = try WebTestEnvironment()
        defer { env.cleanUp() }
        let store = env.store
        let queue = store.imageOCR
        store.settings.automaticImageOCR = true
        queue.recognize = { _ in Self.sample }
        queue.setPaused(true)
        let image = try store.capture(.image(samplePNG()), favorite: true)
        #expect(queue.pending == 1 && image.ocrText == nil)
        queue.setPaused(false)
        #expect(store.delete(image))
        store.restore(image)
        try await wait(store)
        #expect(image.ocrText == nil)
        queue.enqueue(image.id, source: .manual)
        store.clearOCR()
        try await wait(store)
        #expect(image.ocrText == nil)
        queue.recognize = { _ in throw LibraryError.missingImage }
        queue.enqueue(image.id, source: .manual)
        try await wait(store)
        #expect(queue.stats.failed == 1)
        queue.recognize = { _ in CaptureOCRResult(words: []) }
        queue.backfill(failed: true)
        try await wait(store)
        #expect(queue.stats.empty == 1)
        queue.recognize = { _ in Self.sample }
        queue.enqueue(image.id, source: .manual)
        try await wait(store)
        queue.recognize = { _ in throw LibraryError.invalidImage }
        queue.enqueue(image.id, source: .manual)
        try await wait(store)
        #expect(image.ocrText == Self.sample.text)
        queue.enqueue(image.id, source: .manual)
        store.permanentlyDelete([image])
        try await wait(store)
        #expect(store.records.isEmpty)
    }

    @Test func ignoresLateResponseAndPreservesPendingNote() async throws {
        let env = try WebTestEnvironment()
        defer { env.cleanUp() }
        let store = env.store
        let image = try store.capture(.image(samplePNG()))
        let gate = RecognitionGate()
        store.imageOCR.recognize = { _ in await gate.wait() }
        store.imageOCR.enqueue(image.id, source: .manual)
        for _ in 0..<100 {
            if await gate.started { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await gate.started)
        store.clearOCR()
        await gate.finish()
        try await wait(store)
        #expect(image.ocrText == nil)
        let note = try #require(store.newNote())
        store.updateNote(note, body: "pending changes")
        store.imageOCR.recognize = { _ in Self.sample }
        store.imageOCR.enqueue(image.id, source: .manual)
        try await wait(store)
        #expect(note.body == "pending changes")
        #expect(image.ocrText == Self.sample.text)
    }
}

private actor RecognitionGate {
    private var continuation: CheckedContinuation<CaptureOCRResult, Never>?
    var started: Bool { continuation != nil }
    func wait() async -> CaptureOCRResult {
        await withCheckedContinuation { continuation = $0 }
    }
    func finish() {
        continuation?.resume(returning: ImageOCRTests.sample)
        continuation = nil
    }
}
