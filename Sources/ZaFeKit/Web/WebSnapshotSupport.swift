import Foundation
import UniformTypeIdentifiers

/// 各网页快照共享的记录 DTO 与映射逻辑。
@MainActor
enum WebSnapshotSupport {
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

    static func selectedRecords(_ id: UUID?, store: LibraryStore, filter: LibraryFilter,
                                query: String, options: LibraryOptions = .init()) -> [LibraryRecord] {
        guard let id, let record = store.records.first(where: { $0.id == id && $0.matches(query, filter: filter, options: options) })
        else { return [] }
        return [record]
    }

    static func recordPayloads(records: [LibraryRecord], selectedID: UUID?,
                               store: LibraryStore, query: String = "", hitIndex: Int = 0) -> [Record] {
        records.map { recordPayload(for: $0, selectedID: selectedID, store: store, query: query, hitIndex: hitIndex) }
    }

    private static func recordPayload(for record: LibraryRecord, selectedID: UUID?,
                                      store: LibraryStore, query: String, hitIndex: Int) -> Record {
        let isSelected = record.id == selectedID
        let references = record.kind == .files ? record.references.map { reference in
            Reference(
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
        return Record(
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

    private static func notePayload(for record: LibraryRecord) -> Note {
        let textBlock = Block(type: "text", text: record.body, url: nil, name: nil)
        guard record.deletedAt == nil else {
            return Note(editable: false, blocks: [textBlock])
        }
        if record.noteDocumentData != nil {
            guard let data = record.noteDocumentData, let document = try? NoteDocument.decode(data) else {
                // 无法解码时保持只读，避免把带附件的内容覆盖成纯文本。
                return Note(editable: false, blocks: [textBlock])
            }
            let blocks = document.blocks.map { block -> Block in
                switch block {
                case .text(let text):
                    return Block(type: "text", text: text, url: nil, name: nil)
                case .image(let image):
                    return Block(
                        type: "image", text: nil,
                        url: "zafe-resource://note/\(record.id.uuidString)/\(image.id.uuidString)",
                        name: image.originalName
                    )
                }
            }
            return Note(editable: document.images.isEmpty, blocks: blocks)
        }
        return Note(editable: true, blocks: [textBlock])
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
