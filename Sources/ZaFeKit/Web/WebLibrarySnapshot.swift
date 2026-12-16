import Foundation

/// Swift → 网页的内容库快照。字段形状与 `web/scripts/library.js` 的产品态约定一致。
struct WebLibrarySnapshot: Encodable, Equatable {
    let records: [WebSnapshotSupport.Record]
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
    let notice: WebSnapshotSupport.Notice?
    let copiedID: String?
    let focus: String?
}

@MainActor
enum WebLibrarySnapshotBuilder {
    static func make(controller: AppController, trashSelection: UUID?, checkedTrashIDs: Set<UUID>,
                     focus: String? = nil, selectionOnly: Bool = false, hitIndex: Int = 0) -> WebLibrarySnapshot {
        let filter = controller.mainFilter ?? .all
        let records = selectionOnly
            ? WebSnapshotSupport.selectedRecords(controller.mainSelection, store: controller.store, filter: filter,
                                                 query: controller.mainQuery, options: controller.mainOptions)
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
        let entries = WebSnapshotSupport.recordPayloads(records: records, selectedID: selection, store: store,
                                                       query: query, hitIndex: hitIndex)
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
            clipboard: WebSnapshotSupport.clipboardState(clipboard),
            notice: notice.map {
                WebSnapshotSupport.Notice(message: $0.message, level: WebSnapshotSupport.noticeLevel($0.level))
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
