import Foundation
import Observation

/// 主内容库与快捷面板的筛选、查询、选择和多选状态。
@MainActor @Observable
final class LibrarySelectionModel {
    var mainFilter: LibraryFilter? = .all
    private var rangeAnchor: UUID?
    var mainPrimarySelection: UUID?
    var mainSelectedIDs = Set<UUID>()
    var mainOptions = LibraryOptions()
    var mainQuery = ""
    var mainSelection: UUID? {
        get { mainPrimarySelection }
        set {
            rangeAnchor = nil
            mainPrimarySelection = newValue
            mainSelectedIDs = newValue.map { [$0] } ?? []
        }
    }
    var quickFilter: LibraryFilter = .all
    var quickQuery = ""
    var quickSelection: UUID?
    var quickDetailID: UUID?

    func setSelectedIDs(_ ids: Set<UUID>, visible: [LibraryRecord]) {
        rangeAnchor = nil
        mainSelectedIDs = ids
        adjustPrimary(visible: visible)
    }

    private func adjustPrimary(visible: [LibraryRecord]) {
        if let mainPrimarySelection, mainSelectedIDs.contains(mainPrimarySelection) { return }
        if mainSelectedIDs.count < 2 {
            mainPrimarySelection = mainSelectedIDs.first
        } else {
            mainPrimarySelection = visible.first { mainSelectedIDs.contains($0.id) }?.id ?? mainSelectedIDs.first
        }
    }

    func reconcile(visible: [LibraryRecord]) {
        mainSelectedIDs.formIntersection(visible.map(\.id))
        if let rangeAnchor, !mainSelectedIDs.contains(rangeAnchor) { self.rangeAnchor = nil }
        adjustPrimary(visible: visible)
        if mainSelectedIDs.isEmpty, let first = visible.first { mainSelection = first.id }
    }

    /// 网页内容库的单击/⌘/Shift 多选入口。
    func select(_ id: UUID, extending: Bool = false, toggling: Bool = false,
                visible: [LibraryRecord], isVisible: (UUID) -> Bool) {
        if !extending && !toggling {
            guard isVisible(id) else { return }
            mainSelection = id
            return
        }
        guard let index = visible.firstIndex(where: { $0.id == id }) else { return }
        if extending, let anchor = rangeAnchor ?? mainSelection,
           let anchorIndex = visible.firstIndex(where: { $0.id == anchor }) {
            rangeAnchor = anchor
            let range = anchorIndex <= index ? anchorIndex...index : index...anchorIndex
            mainSelectedIDs = Set(visible[range].map(\.id))
            mainPrimarySelection = id
        } else if toggling {
            rangeAnchor = nil
            if mainSelectedIDs.contains(id) {
                mainSelectedIDs.remove(id)
                if mainPrimarySelection == id { mainPrimarySelection = mainSelectedIDs.first }
            } else {
                mainSelectedIDs.insert(id)
                mainPrimarySelection = id
            }
        } else {
            mainSelection = id
        }
    }
}
