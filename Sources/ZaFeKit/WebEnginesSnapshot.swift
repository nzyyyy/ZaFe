import Foundation

/// 翻译引擎管理窗的网页快照。API Key 等敏感配置不进入快照。
struct WebEnginesSnapshot: Encodable, Equatable {
    let engines: [Engine]
    let theme: String
    let shortcutHint: String

    struct Engine: Encodable, Equatable {
        let id: String
        let title: String
        let shortTitle: String
        let tag: String
        let engine: String
        let status: String
        let enabled: Bool
        let available: Bool
        let isModel: Bool
        let protocolName: String?
        let address: String?
        let model: String?
        let official: Bool
        let configured: Bool
        let canMoveUp: Bool
        let canMoveDown: Bool
    }
}

@MainActor
enum WebEnginesSnapshotBuilder {
    static func make(settings: AppSettings) -> WebEnginesSnapshot {
        let entries = settings.translationEnginePreferences
        let engines = entries.enumerated().map { index, entry in
            WebEnginesSnapshot.Engine(
                id: entry.id.webID,
                title: entry.title,
                shortTitle: entry.shortTitle,
                tag: tag(for: entry),
                engine: entry.engine.rawValue,
                status: status(for: entry, settings: settings),
                enabled: entry.enabled,
                available: settings.isTranslationEngineAvailable(entry),
                isModel: entry.configuration != nil,
                protocolName: entry.configuration?.apiProtocol.title,
                address: entry.configuration?.address,
                model: entry.configuration?.model,
                official: official(for: entry.engine, settings: settings),
                configured: configured(for: entry.engine, settings: settings),
                canMoveUp: index > 0,
                canMoveDown: index < entries.count - 1
            )
        }
        return WebEnginesSnapshot(
            engines: engines,
            theme: settings.workspaceTheme.rawValue,
            shortcutHint: "⌘↩ 使用排在最前的可用引擎"
        )
    }

    private static func tag(for entry: TranslationEnginePreference) -> String {
        switch entry.engine {
        case .apple: "A"
        case .online: "AI"
        case .youdao: "有"
        case .deepL: "D"
        }
    }

    private static func status(for entry: TranslationEnginePreference, settings: AppSettings) -> String {
        switch entry.engine {
        case .apple:
            return "设备端"
        case .online:
            return entry.configuration?.apiProtocol.title ?? "未配置"
        case .youdao:
            return settings.youdaoUsesOfficialAPI
                ? (settings.youdaoTranslationConfigured ? "官方 API" : "缺少密钥")
                : "免密钥"
        case .deepL:
            return settings.deepLUsesOfficialAPI
                ? (settings.deepLTranslationConfigured ? "官方 API" : "缺少密钥")
                : "免密钥"
        }
    }

    private static func official(for engine: TranslationEngine, settings: AppSettings) -> Bool {
        switch engine {
        case .youdao: settings.youdaoUsesOfficialAPI
        case .deepL: settings.deepLUsesOfficialAPI
        case .apple, .online: false
        }
    }

    private static func configured(for engine: TranslationEngine, settings: AppSettings) -> Bool {
        switch engine {
        case .youdao: settings.youdaoTranslationConfigured
        case .deepL: settings.deepLTranslationConfigured
        case .apple, .online: true
        }
    }
}
