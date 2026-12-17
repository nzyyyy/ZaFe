import Foundation

/// 设置页的 Swift → 网页快照。
struct WebSettingsSnapshot: Encodable, Equatable {
    let tab: String
    var selectedEngine: String?
    var engines: [WebEnginesSnapshot.Engine]?
    var annotation: [CaptureAnnotationSettings.Row]?
    let theme: String
    let layout: String
    let loginEnabled: Bool
    let loginNeedsApproval: Bool
    let loginError: String?
    let hotkeys: [HotKey]
    let historyDays: Int
    let historyCount: Int
    let historyMegabytes: Int
    let clipboard: String
    let automaticImageOCR: Bool
    let imageOCR: ImageOCRIndex.Stats
    let autoPinNotes: Bool
    let floatingBall: Bool
    let smartSelection: Bool
    let translationSummary: String
    let translationEnabledCount: Int
    let notice: WebSnapshotSupport.Notice?

    struct HotKey: Encodable, Equatable {
        let action: UInt32
        let title: String
        let label: String
    }
}

@MainActor
enum WebSettingsSnapshotBuilder {
    static func make(controller: AppController, tab: String) -> WebSettingsSnapshot {
        let settings = controller.settings
        let actions = HotKeyAction.allCases
        let hotkeys = actions.map { action in
            WebSettingsSnapshot.HotKey(
                action: action.rawValue,
                title: action.title,
                label: settings.shortcut(for: action).label
            )
        }
        let engines = settings.enabledTranslationEntries
        return WebSettingsSnapshot(
            tab: tab,
            theme: settings.workspaceTheme.rawValue,
            layout: settings.workspaceLayout.rawValue,
            loginEnabled: controller.loginItems.enabled,
            loginNeedsApproval: controller.loginItems.needsApproval,
            loginError: controller.loginItems.error,
            hotkeys: hotkeys,
            historyDays: settings.historyDays,
            historyCount: settings.historyCount,
            historyMegabytes: settings.historyMegabytes,
            clipboard: WebSnapshotSupport.clipboardState(controller.clipboard.state),
            automaticImageOCR: settings.automaticImageOCR,
            imageOCR: tab == "history" ? controller.store.imageOCR.stats : .init(),
            autoPinNotes: settings.autoPinNotes,
            floatingBall: settings.desktopFloatingBallEnabled,
            smartSelection: settings.smartSelectionEnabled,
            translationSummary: engines.isEmpty ? "未启用" : engines.map(\.shortTitle).joined(separator: "、"),
            translationEnabledCount: engines.count,
            notice: controller.store.notice.map {
                WebSnapshotSupport.Notice(
                    message: $0.message,
                    level: WebSnapshotSupport.noticeLevel($0.level)
                )
            }
        )
    }
}
