import Foundation

/// 网页桥接消息里记录标识、字符串和便签拖拽参数的统一解析与校验。
enum WebRecordPayload {
    static func recordIDs(_ payload: [String: Any]) throws -> [UUID] {
        if let values = payload["ids"] as? [String] {
            let ids = values.compactMap(UUID.init(uuidString:))
            guard !ids.isEmpty, ids.count <= 5_000 else { throw WebActionError.invalidRequest }
            return ids
        }
        guard let value = payload["id"] as? String,
              let id = UUID(uuidString: value) else {
            throw WebActionError.invalidRequest
        }
        return [id]
    }

    static func string(_ payload: [String: Any], key: String, maxBytes: Int) throws -> String {
        let value = payload[key] as? String ?? ""
        guard value.utf8.count <= maxBytes else { throw WebActionError.invalidRequest }
        return value
    }

    @MainActor
    static func record(_ payload: [String: Any], store: LibraryStore) throws -> LibraryRecord {
        let id = try recordIDs(payload)[0]
        guard let record = record(id: id, store: store) else {
            throw WebActionError.missingRecord
        }
        return record
    }

    @MainActor
    static func record(id: UUID, store: LibraryStore) -> LibraryRecord? {
        store.records.first { $0.id == id }
    }

    @MainActor
    static func prepareDrag(_ payload: [String: Any], controller: AppController) throws -> String? {
        controller.prepareDragURL(for: try record(payload, store: controller.store))?.absoluteString
    }
}
