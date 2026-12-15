import AppKit
import Foundation

/// 快捷面板的 Swift → 网页快照。列表用摘要，选中记录才带完整内容。
struct WebQuickSnapshot: Encodable, Equatable {
    let records: [WebLibrarySnapshot.Record]
    let ocrPending: Int
    let selectionOnly: Bool
    let filter: String
    let query: String
    let selection: String?
    let detail: Bool
    let theme: String
    let clipboard: String
    let notice: WebLibrarySnapshot.Notice?
    let copiedID: String?
    let pinned: Bool
    let appearance: Bool
    let reduceTransparency: Bool
    let focus: String?
}

@MainActor
enum WebQuickSnapshotBuilder {
    static func make(controller: AppController, focus: String? = nil,
                     selectionOnly: Bool = false, hitIndex: Int = 0) -> WebQuickSnapshot {
        let selection = controller.quickSelection
        let records = selectionOnly
            ? WebLibrarySnapshotBuilder.selectedRecords(selection, store: controller.store,
                                                        filter: controller.quickFilter, query: controller.quickQuery)
            : controller.quickRecords
        let payloads = WebLibrarySnapshotBuilder.recordPayloads(
            records: records,
            selectedID: selection,
            store: controller.store, query: controller.quickQuery, hitIndex: hitIndex
        )
        return WebQuickSnapshot(
            records: payloads,
            ocrPending: controller.store.imageOCR.pending,
            selectionOnly: selectionOnly,
            filter: controller.quickFilter.webID,
            query: controller.quickQuery,
            selection: selection?.uuidString,
            detail: controller.quickDetail != nil,
            theme: controller.settings.workspaceTheme.rawValue,
            clipboard: WebLibrarySnapshotBuilder.clipboardState(controller.clipboard.state),
            notice: controller.store.notice.map {
                let action: String? = switch $0.action {
                case .retrySave: "retrySave"
                case .relocate: "relocate"
                case nil: nil
                }
                return WebLibrarySnapshot.Notice(
                    message: $0.message,
                    level: WebLibrarySnapshotBuilder.noticeLevel($0.level),
                    id: $0.id.uuidString,
                    action: action
                )
            },
            copiedID: controller.copiedRecordID?.uuidString,
            pinned: controller.isPinned,
            appearance: controller.isAdjustingPanelAppearance,
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            focus: focus
        )
    }
}
