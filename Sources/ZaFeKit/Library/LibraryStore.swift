import AppKit
import CryptoKit
import Darwin
import ImageIO
import Observation
import SwiftData

enum ClipboardPayload {
    case text(String)
    case image(Data)
    case files([URL])

    var kind: RecordKind {
        switch self { case .text: .text; case .image: .image; case .files: .files }
    }
    var fingerprint: String {
        let data: Data
        switch self {
        case .text(let text): data = Data(text.utf8)
        case .image(let bytes): data = bytes
        case .files(let urls): data = (try? JSONEncoder().encode(urls.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })) ?? Data()
        }
        return kind.rawValue + ":" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor @Observable
final class LibraryStore {
    private(set) var records: [LibraryRecord] = []
    private var notices: [LibraryNotice] = []
    var notice: LibraryNotice? { notices.last }
    @ObservationIgnored var currentSurface: () -> LibraryNotice.Surface = { .library }
    @ObservationIgnored private var pendingSaves: [UUID: LibraryNotice.Surface] = [:]

    func notice(for surface: LibraryNotice.Surface) -> LibraryNotice? {
        notices.last { $0.surface == surface && $0.level != .success } ?? toast(for: surface)
    }

    func toast(for surface: LibraryNotice.Surface) -> LibraryNotice? {
        notices.last { $0.surface == surface && $0.level == .success }
    }
    /// 任意记录内容变化都会递增，供原生列表观察者刷新。
    private(set) var revision = 0 { didSet { lastSearch = nil } }
    @ObservationIgnored var beforeNotesDeleted: ((Set<UUID>) -> Bool)?
    @ObservationIgnored var onPermanentDeletion: ((Set<UUID>) -> Void)?
    @ObservationIgnored var onNotesDeleted: ((Set<UUID>) -> Void)?
    @ObservationIgnored lazy var imageOCR = ImageOCRIndex(store: self)
    let settings: AppSettings
    @ObservationIgnored let container: ModelContainer
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored let directory: URL
    @ObservationIgnored private let writeImage: (Data, URL) throws -> Void
    @ObservationIgnored private let saveNoteChanges: (ModelContext) throws -> Void
    @ObservationIgnored private let noteSaveDelay: Duration
    @ObservationIgnored private let noticeSuccessDuration: Duration
    @ObservationIgnored private var noteSaveTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTimers: [LibraryNotice.Surface: Task<Void, Never>] = [:]

    init(directory: URL, settings: AppSettings, inMemory: Bool = false,
         noteSaveDelay: Duration = .milliseconds(350), noticeSuccessDuration: Duration = .seconds(2),
         writeImage: @escaping (Data, URL) throws -> Void = { data, url in try data.write(to: url, options: .atomic) },
         saveNoteChanges: @escaping (ModelContext) throws -> Void = { try $0.save() }) throws {
        self.settings = settings
        self.directory = directory
        self.saveNoteChanges = saveNoteChanges
        self.noteSaveDelay = noteSaveDelay
        self.noticeSuccessDuration = noticeSuccessDuration
        self.writeImage = writeImage
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("Images"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let configuration = ModelConfiguration(url: directory.appendingPathComponent("Library.store"), allowsSave: true, cloudKitDatabase: .none)
        container = try ModelContainer(for: LibraryRecord.self, configurations: inMemory
            ? ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none) : configuration)
        context = ModelContext(container)
        context.autosaveEnabled = false
        try reload()
        cleanup()
        removeOrphanedImages()
        removeOrphanedNoteAttachments()
    }

    static func applicationDirectory() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("ZaFe", isDirectory: true)
    }

    func notify(_ message: String, level: LibraryNotice.Level = .error, action: LibraryNotice.Action? = nil,
                surface: LibraryNotice.Surface? = nil, recordID: UUID? = nil, isDiskFailure: Bool = false) {
        let target = surface ?? currentSurface()
        let current = LibraryNotice(isDiskFailure: isDiskFailure, surface: target, recordID: recordID,
                                    level: level, message: message, action: action)
        if level == .success {
            // A brief confirmation must not retire a pending undo or recovery action.
            if action == nil, toast(for: target)?.action != nil { return }
            notices.removeAll { $0.surface == target && $0.level == .success }
        } else {
            notices.removeAll {
                guard $0.surface == target, $0.level != .success else { return false }
                return $0.action == nil || ($0.action == action && $0.recordID == recordID && $0.isDiskFailure == isDiskFailure)
            }
        }
        notices.append(current)
        if level == .success { setNoticeFocused(current, false) }
    }

    @ObservationIgnored private var focusedNotices: Set<UUID> = []

    var hasFocusedNotice: Bool {
        guard !focusedNotices.isEmpty else { return false }
        let surface = currentSurface()
        return notices.contains { $0.surface == surface && focusedNotices.contains($0.id) }
    }

    func setNoticeFocused(_ current: LibraryNotice, _ focused: Bool) {
        if focused { focusedNotices.insert(current.id) }
        else { focusedNotices.remove(current.id) }
        let target = current.surface
        guard current.level == .success, toast(for: target)?.id == current.id else { return }
        noticeTimers[target]?.cancel()
        guard !focused else { return }
        let delay: Duration = current.action == nil ? noticeSuccessDuration : .seconds(5)
        noticeTimers[target] = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.clearNotice(current)
        }
    }

    func clearNotice(_ current: LibraryNotice) {
        if toast(for: current.surface)?.id == current.id {
            noticeTimers.removeValue(forKey: current.surface)?.cancel()
        }
        notices.removeAll { $0.id == current.id }
    }

    func clearDraftFailure(on surface: LibraryNotice.Surface, recordID: UUID) {
        guard !notices.isEmpty else { return }
        notices.removeAll {
            $0.surface == surface && $0.recordID == recordID && $0.action == .retrySave && !$0.isDiskFailure
        }
    }

    func clearNotice() {
        notices.removeAll()
        for timer in noticeTimers.values { timer.cancel() }
        noticeTimers.removeAll()
    }

    func report(_ error: Error, record: LibraryRecord? = nil) {
        let referenceError = error as? FileReferenceError
        let underlying = referenceError?.underlying ?? error
        let canRelocate = referenceError != nil || underlying is LibraryError || (underlying as? CocoaError)?.code == .fileReadNoPermission
        let reference = record?.references.first { $0.id == referenceError?.referenceID } ?? record?.references.first
        if let record, let reference, canRelocate {
            notify(underlying.localizedDescription, action: .relocate(recordID: record.id, referenceID: reference.id))
        } else {
            notify(underlying.localizedDescription)
        }
    }

    // The list, selection reconciliation and sidebar all ask for the same matches.
    @ObservationIgnored private var lastSearch: (revision: Int, query: String, matches: [LibraryRecord])?

    func searchCandidates(_ query: String) -> [LibraryRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return records }
        if let lastSearch, lastSearch.revision == revision, lastSearch.query == needle { return lastSearch.matches }
        let matches = records.filter { $0.containsText(needle) }
        lastSearch = (revision, needle, matches)
        return matches
    }

    func visibleRecords(query: String, filter: LibraryFilter, options: LibraryOptions = .init()) -> [LibraryRecord] {
        // Read SwiftData properties once per result, not once per sort comparison.
        let matches = searchCandidates(query).filter { $0.matches("", filter: filter, options: options) }
        var keyed: [(record: LibraryRecord, date: Date, id: String)] = matches.map { record in
            let date = filter == .trash ? record.deletedAt ?? record.touchedAt : record.touchedAt
            return (record, date, record.id.uuidString)
        }
        keyed.sort { lhs, rhs in
            lhs.date == rhs.date ? lhs.id < rhs.id : lhs.date > rhs.date
        }
        return keyed.map { $0.record }
    }

    @discardableResult
    func flush() -> Bool {
        noteSaveTask?.cancel()
        noteSaveTask = nil
        return saveImmediately()
    }

    @discardableResult
    private func saveImmediately() -> Bool {
        guard context.hasChanges || !pendingSaves.isEmpty else { return true }
        do {
            if context.hasChanges { try saveNoteChanges(context) }
            let savedIDs = pendingSaves
            notices.removeAll { notice in
                guard let id = notice.recordID else { return false }
                return notice.action == .retrySave && savedIDs[id] == notice.surface && notice.isDiskFailure
            }
            pendingSaves.removeAll()
            return true
        } catch {
            let message = "保存失败：\(error.localizedDescription)"
            if pendingSaves.isEmpty { notify(message, action: .retrySave) }
            for (id, surface) in pendingSaves {
                notify(message, action: .retrySave, surface: surface, recordID: id, isDiskFailure: true)
            }
            return false
        }
    }

    private func reload() throws {
        records = try context.fetch(FetchDescriptor<LibraryRecord>(sortBy: [SortDescriptor(\.touchedAt, order: .reverse)]))
    }

    @discardableResult
    private func change(_ action: () throws -> Void) -> Bool {
        guard flush() else { return false }
        do {
            try action()
            try context.save()
            do { try reload() }
            catch { notify("已保存，但列表刷新失败：\(error.localizedDescription)", level: .warning, action: .retrySave) }
            revision &+= 1
            return true
        } catch {
            context.rollback()
            try? reload()
            notify(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func capture(_ payload: ClipboardPayload, now: Date = .now, favorite: Bool = false) throws -> LibraryRecord {
        guard flush() else { throw CocoaError(.fileWriteUnknown) }
        switch payload {
        case .text(let text):
            guard text.utf8.count <= HistoryLimits.maximumItemBytes else { throw LibraryError.tooLarge }
            guard !text.isEmpty else { throw LibraryError.emptyClipboard }
        case .image(let data):
            guard data.count <= HistoryLimits.maximumItemBytes else { throw LibraryError.tooLarge }
            try Self.validateImage(data)
        case .files(let urls):
            guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { throw LibraryError.invalidFile }
        }
        let fingerprint = payload.fingerprint
        if let existing = records.first(where: { $0.isClipboard && $0.deletedAt == nil && $0.fingerprint == fingerprint }) {
            let previousTouchedAt = existing.touchedAt
            let previousCopiedAt = existing.lastCopiedAt
            let previousFavorite = existing.isFavorite
            existing.touchedAt = now
            existing.lastCopiedAt = now
            existing.isFavorite = previousFavorite || favorite
            do { try context.save() }
            catch {
                existing.touchedAt = previousTouchedAt
                existing.lastCopiedAt = previousCopiedAt
                existing.isFavorite = previousFavorite
                throw error
            }
            revision &+= 1
            cleanup(now: now)
            return existing
        }

        var attachment: URL?
        do {
            let record: LibraryRecord
            switch payload {
            case .text(let text):
                record = try LibraryRecord(kind: .text, isClipboard: true, body: text, fingerprint: fingerprint, byteCount: text.utf8.count, now: now)
            case .image(let data):
                let name = UUID().uuidString + ".image"
                let url = try imageURL(name: name)
                attachment = url
                try writeImage(data, url)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                record = try LibraryRecord(kind: .image, isClipboard: true, imageName: name, fingerprint: fingerprint, byteCount: data.count, now: now)
            case .files(let urls):
                let references = try urls.map { try FileReference(url: $0) }
                record = try LibraryRecord(kind: .files, isClipboard: true, references: references, fingerprint: fingerprint,
                                           byteCount: try JSONEncoder().encode(references).count, now: now)
            }
            guard favorite || record.byteCount <= settings.limits.bytes else { throw LibraryError.exceedsHistory }
            record.isFavorite = favorite
            context.insert(record)
            try context.save()
            revision &+= 1
            attachment = nil
            do { try reload() }
            catch {
                records.insert(record, at: 0)
                notify("已保存，但列表刷新失败：\(error.localizedDescription)", level: .warning, action: .retrySave)
            }
            cleanup(now: now)
            if case .image = payload, settings.automaticImageOCR, records.contains(where: { $0 === record }) {
                imageOCR.enqueue(record.id, source: .automatic)
            }
            return record
        } catch {
            context.rollback()
            if let attachment { try? FileManager.default.removeItem(at: attachment) }
            try? reload()
            throw error
        }
    }

    nonisolated static func validateImage(_ data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 16_384, height <= 16_384,
              width <= 40_000_000 / height else { throw LibraryError.invalidImage }
    }

    @discardableResult
    func newNote() -> LibraryRecord? {
        do {
            let record = try LibraryRecord(kind: .note, isClipboard: false)
            return change { context.insert(record) } ? record : nil
        } catch { notify(error.localizedDescription); return nil }
    }

    @discardableResult
    func makeNote(from source: LibraryRecord) -> LibraryRecord? {
        guard source.kind == .text, source.deletedAt == nil else { return nil }
        do {
            let record = try LibraryRecord(kind: .note, isClipboard: false, title: source.title, body: source.body)
            return change { context.insert(record) } ? record : nil
        } catch { notify(error.localizedDescription); return nil }
    }

    // A note owns its attachment directory. A conflict copy must survive deletion of the original.
    func saveQuickConflict(_ source: LibraryRecord, title: String, document: NoteDocument,
                           origin: OperationOrigin = .quickPanel, surface: LibraryNotice.Surface? = nil) throws {
        guard source.kind == .note, source.deletedAt == nil else { throw LibraryError.invalidRequest }
        let draft = try LibraryRecord(kind: .note, isClipboard: false, title: "冲突副本 · " + title,
                                      body: document.plainText)
        draft.noteDocumentData = try document.encoded()
        draft.byteCount = draft.body.utf8.count + document.images.reduce(0) { $0 + $1.byteCount }
        var saved = false
        defer { if !saved { removeNoteAttachmentDirectories(for: [draft.id]) } }
        if !document.images.isEmpty {
            try FileManager.default.createDirectory(at: noteAttachmentDirectory(for: draft.id),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for image in document.images {
                let target = try noteAttachmentURL(for: draft, image: image)
                if !FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.copyItem(at: noteAttachmentURL(for: source, image: image), to: target)
                }
            }
        }
        guard change({ context.insert(draft) }) else { throw LibraryError.invalidRequest }
        saved = true
        notify("便签已在其他窗口修改，\(origin == .quickPanel ? "快捷面板" : "当前窗口")草稿已另存为冲突副本。", level: .warning, action: .viewConflict(draft.id), surface: surface, recordID: source.id)
    }

    func updateNote(_ record: LibraryRecord, title: String? = nil, body: String? = nil, surface: LibraryNotice.Surface? = nil) {
        guard record.kind == .note, record.deletedAt == nil else { return }
        if let title { record.title = title }
        if let body {
            record.body = body
            record.noteDocumentData = nil
            record.byteCount = body.utf8.count
        }
        record.touchedAt = .now
        revision &+= 1
        scheduleNoteSave(record.id, surface: surface)
    }

    @discardableResult
    func updateNote(_ record: LibraryRecord, document: NoteDocument, surface: LibraryNotice.Surface? = nil) -> Bool {
        guard record.kind == .note, record.deletedAt == nil else { return false }
        do {
            let data = try document.encoded()
            record.noteDocumentData = data
            record.body = document.plainText
            record.byteCount = record.body.utf8.count + document.images.reduce(0) { $0 + $1.byteCount }
            record.touchedAt = .now
            revision &+= 1
            scheduleNoteSave(record.id, surface: surface)
            return true
        } catch {
            notify(error.localizedDescription, action: .retrySave, surface: surface, recordID: record.id)
            return false
        }
    }

    private func scheduleNoteSave(_ id: UUID, surface: LibraryNotice.Surface?) {
        noteSaveTask?.cancel()
        pendingSaves[id] = surface ?? currentSurface()
        let saveDelay = noteSaveDelay
        noteSaveTask = Task { [weak self] in
            do { try await Task.sleep(for: saveDelay) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            noteSaveTask = nil
            _ = saveImmediately()
        }
    }

    func addNoteAttachment(to record: LibraryRecord, data: Data, originalName: String) throws -> NoteImageMetadata {
        guard record.kind == .note, record.deletedAt == nil else { throw LibraryError.invalidFile }
        guard data.count <= HistoryLimits.maximumItemBytes else { throw LibraryError.tooLarge }
        try Self.validateImage(data)
        let imageMetadata = try ImageContent.metadata(for: data)
        let id = UUID()
        let storedName = id.uuidString + "." + imageMetadata.fileExtension
        let directory = noteAttachmentDirectory(for: record.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent(storedName)
        do {
            try writeImage(data, url)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return NoteImageMetadata(id: id, storedName: storedName, originalName: originalName,
                                     typeIdentifier: imageMetadata.typeIdentifier, pixelWidth: imageMetadata.pixelWidth,
                                     pixelHeight: imageMetadata.pixelHeight, byteCount: data.count, displayWidthRatio: 1)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func noteAttachmentURL(for record: LibraryRecord, image: NoteImageMetadata) throws -> URL {
        guard record.kind == .note else { throw LibraryError.invalidFile }
        let prefix = image.id.uuidString + "."
        let fileExtension = String(image.storedName.dropFirst(prefix.count))
        guard image.storedName.hasPrefix(prefix), !fileExtension.isEmpty,
              fileExtension.allSatisfy({ $0.isLetter || $0.isNumber }) else { throw LibraryError.missingImage }
        return noteAttachmentDirectory(for: record.id).appendingPathComponent(image.storedName)
    }

    func noteAttachmentData(for record: LibraryRecord, image: NoteImageMetadata) throws -> Data {
        try Data(contentsOf: noteAttachmentURL(for: record, image: image))
    }

    @discardableResult
    func recordCopied(_ record: LibraryRecord, now: Date = .now) -> Bool {
        guard record.isClipboard, record.deletedAt == nil else { return true }
        let previous = record.lastCopiedAt
        record.lastCopiedAt = now
        do {
            try context.save()
            try reload()
            revision &+= 1
            return true
        } catch {
            record.lastCopiedAt = previous
            try? reload()
            notify("已复制，但复制时间保存失败：\(error.localizedDescription)", level: .warning, action: .retrySave)
            return false
        }
    }

    @discardableResult
    func addFiles(_ urls: [URL], favorite: Bool = false, surface: LibraryNotice.Surface? = nil) -> LibraryRecord? {
        var last: LibraryRecord?
        var savedCount = 0
        var failures = [String]()
        for url in urls {
            do {
                guard url.isFileURL else { throw LibraryError.invalidFile }
                if let existing = records.first(where: {
                    !$0.isClipboard && $0.kind == .files && $0.deletedAt == nil && $0.references.first?.path == url.standardizedFileURL.resolvingSymlinksInPath().path
                }) {
                    if change({
                        existing.touchedAt = .now
                        if favorite { existing.isFavorite = true }
                    }) { last = existing; savedCount += 1 }
                    continue
                }
                let reference = try FileReference(url: url.standardizedFileURL)
                let record = try LibraryRecord(kind: .files, isClipboard: false, references: [reference])
                record.isFavorite = favorite
                if change({ context.insert(record) }) { last = record; savedCount += 1 }
                else { failures.append(url.lastPathComponent) }
            } catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
        }
        if !failures.isEmpty {
            let prefix = savedCount > 0 ? "已添加 \(savedCount) 个文件，但有部分失败：" : "文件未添加："
            notify(prefix + failures.joined(separator: "；"), level: .warning, surface: surface)
        } else if savedCount > 0 {
            notify(savedCount == 1 ? "已添加文件" : "已添加 \(savedCount) 个文件", level: .success, surface: surface)
        }
        return last
    }

    func setFavorite(_ record: LibraryRecord, _ value: Bool) {
        setFavorite([record.id], value)
    }

    func unfavoriteRemovals(_ ids: Set<UUID>) -> Set<UUID> {
        guard records.contains(where: { ids.contains($0.id) && $0.isClipboard && $0.isFavorite && $0.deletedAt == nil })
        else { return [] }
        return RetentionPolicy.removals(in: records.filter { $0.deletedAt == nil }, limits: settings.limits,
                                        now: .now, unfavoriting: ids)
    }

    func setFavorite(_ ids: Set<UUID>, _ value: Bool, confirmedRemovals: Set<UUID> = []) {
        let targets = records.filter { $0.deletedAt == nil && ids.contains($0.id) && $0.isFavorite != value }
        guard !targets.isEmpty else { return }
        let removals = value ? [] : unfavoriteRemovals(ids)
        guard removals == confirmedRemovals, removals.isEmpty || targets.count == ids.count else {
            notify("清理范围已变化，请重新取消收藏。", level: .warning)
            return
        }
        let victims = records.filter { removals.contains($0.id) }
        let names = victims.compactMap(\.imageName)
        guard change({
            for record in targets { record.isFavorite = value }
            for record in victims { context.delete(record) }
        }) else { return }
        finishDeletion(removals, images: names)
    }

    @discardableResult
    func delete(_ record: LibraryRecord, now: Date = .now) -> Bool {
        delete([record.id], now: now)
    }

    @discardableResult
    func delete(_ ids: Set<UUID>, now: Date = .now) -> Bool {
        guard beforeNotesDeleted?(ids) != false else { return false }
        let targets = records.filter { $0.deletedAt == nil && ids.contains($0.id) }
        guard !targets.isEmpty else { return false }
        let protected = targets.filter(\.isProtected)
        let ordinary = targets.filter { !$0.isProtected }
        let ordinaryIDs = Set(ordinary.map(\.id))
        let imageNames = ordinary.compactMap(\.imageName)
        guard change({
            for record in protected { record.deletedAt = now }
            for record in ordinary { context.delete(record) }
        }) else { return false }
        let notes = Set(protected.filter { $0.kind == .note }.map(\.id))
        if !notes.isEmpty { onNotesDeleted?(notes) }
        imageOCR.invalidate(ids.subtracting(ordinaryIDs))
        finishDeletion(ordinaryIDs, images: imageNames)
        return true
    }

    @discardableResult
    func restore(_ record: LibraryRecord) -> Bool {
        restore([record.id])
    }

    private func duplicateKey(_ record: LibraryRecord) -> String? {
        if record.kind == .note { return nil }
        if record.kind == .files {
            let references = record.references
            guard !references.isEmpty else { return nil }
            guard let paths = try? references.map({ try $0.resolved().url.path }) else { return nil }
            return (record.isClipboard ? "clipboard:" : "manual:") + paths.joined(separator: "\0")
        }
        return record.isClipboard ? record.fingerprint : nil
    }

    private func hasValidImage(_ record: LibraryRecord) -> Bool {
        guard let url = imageURL(for: record), url.isLocalItem(.typeRegular) else { return false }
        return (try? ImageContent.metadata(at: url)) != nil
    }

    private func mergeRestored(_ record: LibraryRecord, into existing: LibraryRecord, now: Date) -> String? {
        existing.isFavorite = existing.isFavorite || record.isFavorite
        if let copied = record.lastCopiedAt {
            existing.lastCopiedAt = max(existing.lastCopiedAt ?? existing.touchedAt, copied)
        }
        existing.touchedAt = now
        guard record.kind == .image else { return nil }
        if !hasValidImage(existing), hasValidImage(record) {
            swap(&existing.imageName, &record.imageName)
            existing.byteCount = record.byteCount
        }
        if existing.ocrText == nil, record.ocrText != nil {
            existing.ocrText = record.ocrText
            existing.ocrLayout = record.ocrLayout
            existing.ocrStateRaw = record.ocrStateRaw
            existing.ocrVersion = record.ocrVersion
        }
        return record.imageName == existing.imageName ? nil : record.imageName
    }

    @discardableResult
    func restore(_ ids: Set<UUID>) -> Bool {
        let trashed = trashedRecords(withIDs: ids)
        guard !trashed.isEmpty else { return false }
        let now = Date.now
        let kinds = Set(trashed.map(\.kind))
        var active = [String: LibraryRecord]()
        for record in records where record.deletedAt == nil && kinds.contains(record.kind) {
            if let key = duplicateKey(record), active[key] == nil { active[key] = record }
        }
        var merged = Set<UUID>()
        var obsoleteImages = [String]()
        guard change({
            for record in trashed {
                if record.isClipboard, record.lastCopiedAt == nil { record.lastCopiedAt = record.touchedAt }
                if let key = duplicateKey(record) {
                    if let existing = active[key] {
                        if let name = mergeRestored(record, into: existing, now: now) { obsoleteImages.append(name) }
                        merged.insert(record.id)
                        context.delete(record)
                        continue
                    }
                    active[key] = record
                }
                record.deletedAt = nil
                record.touchedAt = now
            }
        }) else { return false }
        finishDeletion(merged, images: obsoleteImages)
        return true
    }

    @discardableResult
    func permanentlyDeleteTrashed(_ ids: Set<UUID>) -> Bool {
        let trashed = trashedRecords(withIDs: ids)
        return !trashed.isEmpty && permanentlyDelete(trashed)
    }

    private func trashedRecords(withIDs ids: Set<UUID>) -> [LibraryRecord] {
        records.filter { $0.deletedAt != nil && ids.contains($0.id) }
    }

    @discardableResult
    func permanentlyDelete(_ records: [LibraryRecord]) -> Bool {
        let ids = Set(records.map(\.id))
        let names = records.compactMap(\.imageName)
        let noteIDs = records.filter { $0.kind == .note }.map(\.id)
        guard change({ for record in records { context.delete(record) } }) else { return false }
        finishDeletion(ids, images: names)
        removeNoteAttachmentDirectories(for: noteIDs)
        return true
    }

    private func finishDeletion(_ ids: Set<UUID>, images: [String]) {
        guard !ids.isEmpty else { return }
        imageOCR.invalidate(ids)
        onPermanentDeletion?(ids)
        removeImageAttachments(named: images)
    }

    private func removeImageAttachments(named names: [String]) {
        for name in names {
            do {
                let url = try imageURL(name: name)
                if url.deletingLastPathComponent().isLocalItem(.typeDirectory), url.isLocalItem(.typeRegular) {
                    try FileManager.default.removeItem(at: url)
                }
            } catch { notify("图片清理未完成，将在下次启动重试。", level: .warning) }
        }
    }

    private func noteAttachmentDirectory(for noteID: UUID) -> URL {
        directory.appendingPathComponent("NoteAttachments", isDirectory: true)
            .appendingPathComponent(noteID.uuidString, isDirectory: true)
    }

    private func pruneNoteDirectory(_ folder: URL, keeping names: Set<String>) throws {
        guard folder.deletingLastPathComponent().isLocalItem(.typeDirectory), folder.isLocalItem(.typeDirectory) else { return }
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where !names.contains(file.lastPathComponent) && file.isGeneratedImage {
            try FileManager.default.removeItem(at: file)
        }
        _ = rmdir(folder.path) // Only remove an empty directory. Unknown files belong to the user.
    }

    private func removeNoteAttachmentDirectories(for noteIDs: [UUID]) {
        for id in noteIDs {
            do { try pruneNoteDirectory(noteAttachmentDirectory(for: id), keeping: []) }
            catch { notify("便签图片清理未完成，将在下次启动重试。", level: .warning) }
        }
    }

    private func removeOrphanedNoteAttachments() {
        let root = directory.appendingPathComponent("NoteAttachments", isDirectory: true)
        guard root.isLocalItem(.typeDirectory) else { return }
        let notes = Dictionary(uniqueKeysWithValues: records.filter { $0.kind == .note }.map { ($0.id, $0) })
        do {
            for folder in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
                var names = Set<String>()
                if let data = notes[id]?.noteDocumentData {
                    guard let document = try? NoteDocument.decode(data) else { continue }
                    names = Set(document.images.map(\.storedName))
                }
                try pruneNoteDirectory(folder, keeping: names)
            }
        } catch { notify("便签图片清理未完成：\(error.localizedDescription)", level: .warning) }
    }

    func cleanup(now: Date = .now) {
        let ids = RetentionPolicy.removals(in: records, limits: settings.limits, now: now)
        if !ids.isEmpty { permanentlyDelete(records.filter { ids.contains($0.id) }) }
    }

    var canSaveOCR: Bool { !context.hasChanges }

    func saveOCR(_ record: LibraryRecord, result: CaptureOCRResult?, layout: Data?, missing: Bool = false) {
        guard canSaveOCR else { return }
        if result == nil, record.ocrText != nil {
            notify(missing ? "找不到原图，已保留原有文字" : "重新识别失败，已保留原有文字")
            return
        }
        let empty = result?.text.isEmpty == true
        record.ocrStateRaw = result == nil ? (missing ? "missing" : "failed") : (empty ? "empty" : "ready")
        record.ocrText = empty ? nil : result?.text
        record.ocrLayout = empty ? nil : layout
        record.ocrVersion = ImageOCRIndex.version
        do {
            try context.save()
            revision &+= 1
        } catch {
            // No pending note edits were present at entry.
            context.rollback()
            notify("图片文字保存失败，请重试")
        }
    }

    func clearOCR() {
        settings.automaticImageOCR = false
        imageOCR.cancelAll()
        guard flush() else { return }
        let indexed = records.filter { $0.kind == .image && $0.ocrStateRaw != nil }
        for start in stride(from: 0, to: indexed.count, by: 100) {
            for record in indexed[start..<min(start + 100, indexed.count)] {
                record.ocrText = nil
                record.ocrLayout = nil
                record.ocrVersion = nil
                record.ocrStateRaw = nil
            }
            do { try context.save() }
            catch {
                context.rollback()
                revision &+= 1
                notify("识别结果未完全清除，请重试", surface: .settings)
                return
            }
        }
        revision &+= 1
        notify("已清除图片文字识别结果", level: .success, surface: .settings)
    }

    func imageURL(for record: LibraryRecord) -> URL? {
        guard let name = record.imageName else { return nil }
        return try? imageURL(name: name)
    }

    private func imageURL(name: String) throws -> URL {
        guard name.hasSuffix(".image"), UUID(uuidString: String(name.dropLast(6))) != nil else { throw LibraryError.missingImage }
        return directory.appendingPathComponent("Images", isDirectory: true).appendingPathComponent(name)
    }

    func imageData(for record: LibraryRecord) throws -> Data {
        guard let url = imageURL(for: record) else { throw LibraryError.missingImage }
        return try Data(contentsOf: url)
    }

    private func removeOrphanedImages() {
        let activeNames = Set(records.compactMap(\.imageName))
        do {
            let root = directory.appendingPathComponent("Images")
            guard root.isLocalItem(.typeDirectory) else { return }
            for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                if !activeNames.contains(url.lastPathComponent), (try? imageURL(name: url.lastPathComponent)) != nil,
                   url.isLocalItem(.typeRegular) {
                    try FileManager.default.removeItem(at: url)
                }
            }
        } catch { notify("图片清理未完成：\(error.localizedDescription)", level: .warning) }
    }

    func resolvedFiles(for record: LibraryRecord) throws -> [URL] {
        let references = record.references
        guard !references.isEmpty else { throw LibraryError.invalidFile }
        var refreshed = references
        let urls = try references.enumerated().map { index, reference in
            do {
                let result = try reference.resolved()
                if let update = result.refreshed { refreshed[index] = update }
                return result.url
            } catch { throw FileReferenceError(referenceID: reference.id, underlying: error) }
        }
        if refreshed != references {
            let data = try JSONEncoder().encode(refreshed)
            guard change({ record.referencesData = data }) else { throw CocoaError(.fileWriteUnknown) }
        }
        return urls
    }

    func fileIsAvailable(_ reference: FileReference) -> Bool { (try? reference.resolved()) != nil }

    func readableFiles(for record: LibraryRecord) throws -> [URL] {
        let urls = try resolvedFiles(for: record)
        for (index, url) in urls.enumerated() {
            do { try FileReference.checkReadable(url) }
            catch { throw FileReferenceError(referenceID: record.references[index].id, underlying: error) }
        }
        return urls
    }

    func relocate(_ record: LibraryRecord, referenceID: UUID, to url: URL) {
        do {
            var references = record.references
            guard let index = references.firstIndex(where: { $0.id == referenceID }) else { throw LibraryError.invalidFile }
            var newReference = try FileReference(url: url)
            newReference.id = referenceID
            references[index] = newReference
            let data = try JSONEncoder().encode(references)
            guard change({ record.referencesData = data; record.fingerprint = nil }) else { return }
            notices.removeAll { $0.action == .relocate(recordID: record.id, referenceID: referenceID) }
        } catch { notify(error.localizedDescription) }
    }
}
