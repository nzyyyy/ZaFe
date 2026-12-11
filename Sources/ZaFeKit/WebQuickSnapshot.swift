import AppKit
import Foundation

/// 快捷面板的 Swift → 网页快照。列表用摘要，选中记录才带完整内容。
struct WebQuickSnapshot: Encodable, Equatable {
    let records: [WebLibrarySnapshot.Record]
    let selectionOnly: Bool
    let filter: String
    let query: String
    let selection: String?
    let detail: Bool
    let counts: [String: Int]?
    let theme: String
    let clipboard: String
    let notice: WebLibrarySnapshot.Notice?
    let copiedID: String?
    let pinned: Bool
    let appearance: Bool
    let transparency: Int
    let reduceTransparency: Bool
    let hotkey: String
    let focus: String?
}

@MainActor
enum WebQuickSnapshotBuilder {
    static func make(controller: AppController, focus: String? = nil,
                     selectionOnly: Bool = false) -> WebQuickSnapshot {
        let selection = controller.quickSelection
        let records = selectionOnly
            ? WebLibrarySnapshotBuilder.selectedRecords(selection, store: controller.store,
                                                        filter: controller.quickFilter, query: controller.quickQuery)
            : controller.quickRecords
        let payloads = WebLibrarySnapshotBuilder.recordPayloads(
            records: records,
            selectedID: selection,
            store: controller.store
        )
        let counts = selectionOnly ? nil : Dictionary(uniqueKeysWithValues: controller.quickFilterCounts.map {
            ($0.key.webID, $0.value)
        })
        return WebQuickSnapshot(
            records: payloads,
            selectionOnly: selectionOnly,
            filter: controller.quickFilter.webID,
            query: controller.quickQuery,
            selection: selection?.uuidString,
            detail: controller.quickDetail != nil,
            counts: counts,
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
            transparency: Int((controller.settings.quickPanelTransparency * 100).rounded()),
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            hotkey: controller.settings.hotKeyLabel,
            focus: focus
        )
    }
}
