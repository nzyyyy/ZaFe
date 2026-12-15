import Foundation
import UniformTypeIdentifiers

/// Swift → 网页的内容库快照。字段形状与 `web/scripts/views.js` 的产品态约定一致。
struct WebLibrarySnapshot: Encodable, Equatable {
    let records: [Record]
    let ocrPending: Int
    let selectionOnly: Bool
    let filter: String
    let query: String
    let options: LibraryOptions
    let counts: [String: Int]?
    let selection: String?
    let multi: [String]
    let trashSelection: String?
    let theme: String
    let layout: String
    let clipboard: String
    let notice: Notice?
    let copiedID: String?
    let focus: String?

    struct Record: Encodable, Equatable {
        let id: String
        let type: String
        let title: String
        let rawTitle: String?
        let summary: String
        let when: String
        let retainUntil: String?
        let star: Bool
        let trash: Bool
        let protected: Bool
        let body: String
        let ocrHit: ImageOCRHit?
        let ocrState: String?
        let ocrRevision: Int?
        let imageURL: String?
        let references: [Reference]?
        let note: Note?
        let deletionTitle: String
        let dragURLs: [String]
        let dragPaths: [String]
    }

    struct Reference: Encodable, Equatable {
        let name: String
        let path: String
        let isDirectory: Bool
        let available: Bool
    }

    struct Note: Encodable, Equatable {
        let editable: Bool
        let blocks: [Block]
    }

    struct Block: Encodable, Equatable {
        let type: String
        let text: String?
        let url: String?
        let name: String?
    }

    struct Notice: Encodable, Equatable {
        let message: String
        let level: String
        var id: String? = nil
        var action: String? = nil
    }
}

@MainActor
enum WebLibrarySnapshotBuilder {
    static func make(controller: AppController, trashSelection: UUID?, checkedTrashIDs: Set<UUID>,
                     focus: String? = nil, selectionOnly: Bool = false, hitIndex: Int = 0) -> WebLibrarySnapshot {
        let filter = controller.mainFilter ?? .all
        let records = selectionOnly
            ? selectedRecords(controller.mainSelection, store: controller.store, filter: filter, query: controller.mainQuery, options: controller.mainOptions)
            : controller.mainRecords
        let visibleIDs = Set(records.map(\.id))
        let selection: UUID?
        let multi: Set<UUID>
        if filter == .trash {
            selection = trashSelection ?? records.first?.id
            multi = checkedTrashIDs.intersection(visibleIDs)
        } else {
            selection = controller.mainSelection
            // 与原生列表一致：只有真正多选时才显示批量操作条。
            multi = controller.mainSelectedIDs.count > 1
                ? controller.mainSelectedIDs.intersection(visibleIDs)
                : []
        }
        return make(
            records: records, filter: filter, query: controller.mainQuery,
            selection: selection, multi: multi,
            trashSelection: filter == .trash ? selection : nil,
            theme: controller.settings.workspaceTheme,
            layout: controller.settings.workspaceLayout,
            clipboard: controller.clipboard.state,
            notice: controller.store.notice,
            copiedID: controller.copiedRecordID,
            store: controller.store, options: controller.mainOptions,
            focus: focus, selectionOnly: selectionOnly, hitIndex: hitIndex
        )
    }

    /// 纯构建入口：不依赖 `AppController`，便于回归测试。
    static func make(records: [LibraryRecord], filter: LibraryFilter, query: String,
                     selection: UUID?, multi: Set<UUID>, trashSelection: UUID?,
                     theme: WorkspaceTheme, layout: WorkspaceLayout,
                     clipboard: ClipboardMonitor.State, notice: LibraryNotice?,
                     copiedID: UUID?, store: LibraryStore, options: LibraryOptions = .init(),
                     focus: String? = nil, selectionOnly: Bool = false, hitIndex: Int = 0) -> WebLibrarySnapshot {
        let entries = recordPayloads(records: records, selectedID: selection, store: store, query: query, hitIndex: hitIndex)
        return WebLibrarySnapshot(
            records: entries,
            ocrPending: store.imageOCR.pending,
            selectionOnly: selectionOnly,
            filter: filter.webID,
            query: query,
            options: options,
            counts: selectionOnly ? nil : counts(store: store, query: query, options: options),
            selection: selection?.uuidString,
            multi: entries.filter { multi.contains(UUID(uuidString: $0.id)!) }.map(\.id),
            trashSelection: filter == .trash ? trashSelection?.uuidString : nil,
            theme: theme.rawValue,
            layout: layout.rawValue,
            clipboard: clipboardState(clipboard),
            notice: notice.map {
                WebLibrarySnapshot.Notice(message: $0.message, level: noticeLevel($0.level))
            },
            copiedID: copiedID?.uuidString,
            focus: focus
        )
    }

    private static func counts(store: LibraryStore, query: String, options: LibraryOptions) -> [String: Int] {
        var result: [String: Int] = [:]
        for record in store.searchCandidates(query) {
            if record.deletedAt != nil {
                result["trash", default: 0] += 1
                continue
            }
            guard record.matches("", filter: .all, options: options) else { continue }
            result["all", default: 0] += 1
            result[record.kind.webType, default: 0] += 1
            if record.isFavorite { result["star", default: 0] += 1 }
        }
        return result
    }

    static func selectedRecords(_ id: UUID?, store: LibraryStore, filter: LibraryFilter,
                                query: String, options: LibraryOptions = .init()) -> [LibraryRecord] {
        guard let id, let record = store.records.first(where: { $0.id == id && $0.matches(query, filter: filter, options: options) })
        else { return [] }
        return [record]
    }

    static func recordPayloads(records: [LibraryRecord], selectedID: UUID?,
                               store: LibraryStore, query: String = "", hitIndex: Int = 0) -> [WebLibrarySnapshot.Record] {
        records.map { recordPayload(for: $0, selectedID: selectedID, store: store, query: query, hitIndex: hitIndex) }
    }

    private static func recordPayload(for record: LibraryRecord, selectedID: UUID?,
                                      store: LibraryStore, query: String, hitIndex: Int) -> WebLibrarySnapshot.Record {
        let isSelected = record.id == selectedID
        let references = record.kind == .files ? record.references.map { reference in
            WebLibrarySnapshot.Reference(
                name: reference.name,
                path: reference.path,
                isDirectory: reference.isDirectory,
                available: store.fileIsAvailable(reference)
            )
        } : nil
        let dragReferences = record.kind == .files && record.deletedAt == nil ? record.references : []
        let dragTargets = dragReferences.compactMap { reference -> (URL, String)? in
            guard store.fileIsAvailable(reference),
                  let url = try? reference.resolved().url else { return nil }
            return (url, reference.path)
        }
        return WebLibrarySnapshot.Record(
            id: record.id.uuidString,
            type: record.kind.webType,
            title: record.displayTitle,
            rawTitle: record.kind == .note ? record.title : nil,
            summary: summary(for: record, store: store),
            when: WebLibraryTime.string(for: record.deletedAt ?? record.touchedAt),
            retainUntil: record.deletedAt.map {
                $0.addingTimeInterval(Double(HistoryLimits.trashDays) * 86_400).formatted(date: .abbreviated, time: .omitted)
            },
            star: record.isFavorite,
            trash: record.deletedAt != nil,
            protected: record.isProtected,
            // 列表只用摘要；正文只给选中的记录，以及需要支持拖出的文本记录。
            body: record.kind == .text || isSelected ? record.body : "",
            ocrHit: record.kind == .image ? ImageOCRHit.make(record, query: query, selected: isSelected, index: hitIndex) : nil,
            ocrState: isSelected ? record.ocrStateRaw : nil,
            ocrRevision: isSelected && record.kind == .image ? store.revision : nil,
            imageURL: record.kind == .image ? "zafe-resource://image/\(record.id.uuidString)" : nil,
            references: references,
            note: record.kind == .note && isSelected ? notePayload(for: record) : nil,
            deletionTitle: record.deletionTitle,
            dragURLs: dragTargets.map { $0.0.absoluteString },
            dragPaths: dragTargets.map { $0.1 }
        )
    }

    private static func notePayload(for record: LibraryRecord) -> WebLibrarySnapshot.Note {
        let textBlock = WebLibrarySnapshot.Block(type: "text", text: record.body, url: nil, name: nil)
        guard record.deletedAt == nil else {
            return WebLibrarySnapshot.Note(editable: false, blocks: [textBlock])
        }
        if record.noteDocumentData != nil {
            guard let data = record.noteDocumentData, let document = try? NoteDocument.decode(data) else {
                // 无法解码时保持只读，避免把带附件的内容覆盖成纯文本。
                return WebLibrarySnapshot.Note(editable: false, blocks: [textBlock])
            }
            let blocks = document.blocks.map { block -> WebLibrarySnapshot.Block in
                switch block {
                case .text(let text):
                    return WebLibrarySnapshot.Block(type: "text", text: text, url: nil, name: nil)
                case .image(let image):
                    return WebLibrarySnapshot.Block(
                        type: "image", text: nil,
                        url: "zafe-resource://note/\(record.id.uuidString)/\(image.id.uuidString)",
                        name: image.originalName
                    )
                }
            }
            return WebLibrarySnapshot.Note(editable: document.images.isEmpty, blocks: blocks)
        }
        return WebLibrarySnapshot.Note(editable: true, blocks: [textBlock])
    }

    private static func summary(for record: LibraryRecord, store: LibraryStore) -> String {
        switch record.kind {
        case .text, .note:
            return record.subtitle
        case .image:
            return record.subtitle
        case .files:
            let references = record.references
            guard let first = references.first else { return record.subtitle }
            let url = (try? first.resolved().url) ?? URL(fileURLWithPath: first.path)
            let values = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey])
            let type = values?.contentType?.localizedDescription
                ?? UTType(filenameExtension: url.pathExtension)?.localizedDescription
                ?? (first.isDirectory ? "文件夹" : "文件")
            var components = [references.count > 1 ? "\(references.count) 项" : type]
            if references.count == 1, let size = values?.fileSize {
                components.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
            }
            if references.contains(where: { !store.fileIsAvailable($0) }) {
                components.append("引用不可用")
            }
            components.append(first.path)
            return components.joined(separator: " · ")
        }
    }

    static func clipboardState(_ state: ClipboardMonitor.State) -> String {
        switch state {
        case .running: "ready"
        case .needsConsent: "waiting"
        case .denied: "denied"
        }
    }

    static func noticeLevel(_ level: LibraryNotice.Level) -> String {
        switch level {
        case .success: "success"
        case .warning: "warning"
        case .error: "error"
        }
    }
}

/// 仅在网页已经确认收到相同资料库范围的快照时，后续点选才可以复用列表。
@MainActor
final class WebListSnapshotDelivery {
    private struct Scope: Equatable {
        let revision: Int
        let filter: LibraryFilter
        let query: String
        let options: LibraryOptions
        let day: Date
    }

    private var acknowledged: (scope: Scope, selection: UUID?, showsDetail: Bool)?
    private var generation = 0

    func send(store: LibraryStore, filter: LibraryFilter, query: String, selection: UUID?,
              options: LibraryOptions = .init(), showsDetail: Bool = false, canSendSelectionOnly: Bool,
              update: (Bool) async throws -> Void) async throws {
        let scope = Scope(revision: store.revision, filter: filter, query: query, options: options,
                          day: Calendar.current.startOfDay(for: .now))
        let previous = acknowledged
        let selectionOnly = canSendSelectionOnly && previous?.scope == scope
            && (previous?.selection != selection || previous?.showsDetail != showsDetail)
        // A simultaneous push must send a full list until the preceding one is acknowledged.
        acknowledged = nil
        generation += 1
        let submission = generation
        do {
            try await update(selectionOnly)
        } catch {
            guard selectionOnly, generation == submission, !Task.isCancelled else { throw error }
            try await update(false)
        }
        if generation == submission {
            acknowledged = (scope, selection, showsDetail)
        }
    }
}

enum WebLibraryTime {
    static func string(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) {
            return date.formatted(.dateTime.hour().minute())
        }
        if calendar.isDateInYesterday(date) {
            return "昨天"
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
        }
        return date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))
    }
}

extension LibraryFilter {
    /// 网页原型使用的筛选标识（文件/收藏与 Swift 枚举名不同）。
    var webID: String {
        switch self {
        case .all: "all"
        case .text: "text"
        case .images: "image"
        case .files: "file"
        case .notes: "note"
        case .favorites: "star"
        case .trash: "trash"
        }
    }

    init?(webID: String) {
        guard let filter = Self.allCases.first(where: { $0.webID == webID }) else { return nil }
        self = filter
    }
}

extension RecordKind {
    var webType: String {
        switch self {
        case .text: "text"
        case .image: "image"
        case .files: "file"
        case .note: "note"
        }
    }
}
