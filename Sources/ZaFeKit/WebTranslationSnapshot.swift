import AppKit
import Foundation
import Translation

struct WebTranslationSnapshot: Encodable, Equatable {
    let origin: String
    let mode: String
    let text: String
    let sourceLabel: String
    let targetLabel: String
    let issue: String?
    let engines: [Engine]
    let pinned: Bool
    let theme: String
    let transparency: Int
    let reduceTransparency: Bool
    let canTranslate: Bool
    let firstTitle: String?
    let runningCount: Int
    let successCount: Int
    let failureCount: Int

    struct Engine: Encodable, Equatable {
        let id: String
        let title: String
        let engine: String
        let shortTitle: String
        let tag: String
        let protocolName: String?
        let available: Bool
        let expanded: Bool
        let state: String
        let output: Output?
        let failure: String?
        let copied: Bool
        let copyError: String?
    }

    struct Output: Encodable, Equatable {
        let text: String
        let label: String
        let dictionary: Dictionary?
    }

    struct Dictionary: Encodable, Equatable {
        let word: String
        let language: String
        let definitions: [String]
        let pronunciations: [Pronunciation]
        let forms: [Detail]
        let phrases: [Detail]
    }

    struct Pronunciation: Encodable, Equatable {
        let label: String
        let phonetic: String
        let language: String
    }

    struct Detail: Encodable, Equatable {
        let label: String
        let text: String
    }
}

@MainActor
enum WebTranslationSnapshotBuilder {
    static func make(_ controller: TranslationController) -> WebTranslationSnapshot {
        let model = controller.model
        let settings = controller.settings
        let entries = settings.enabledTranslationEntries
        let runs = entries.compactMap { model.run(for: $0.id) }
        let engines = entries.map { entry -> WebTranslationSnapshot.Engine in
            let run = model.run(for: entry.id)
            return WebTranslationSnapshot.Engine(
                id: entry.id.webID,
                title: entry.title,
                engine: entry.engine.rawValue,
                shortTitle: entry.shortTitle,
                tag: tag(for: entry),
                protocolName: entry.configuration?.apiProtocol.title,
                available: settings.isTranslationEngineAvailable(entry),
                expanded: run.map(controller.isExpanded) == true,
                state: state(run),
                output: run?.output.map(output),
                failure: run?.failure,
                copied: model.copiedEngines.contains(entry.id),
                copyError: model.copyErrors[entry.id]
            )
        }
        return WebTranslationSnapshot(
            origin: model.origin.label,
            mode: mode(model.origin),
            text: model.text,
            sourceLabel: sourceLabel(model),
            targetLabel: targetLabel(model),
            issue: issue(controller.issue),
            engines: engines,
            pinned: controller.isPinned,
            theme: settings.workspaceTheme.rawValue,
            transparency: Int((settings.quickPanelTransparency * 100).rounded()),
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            canTranslate: model.canTranslate,
            firstTitle: settings.firstAvailableTranslationEntry?.shortTitle,
            runningCount: runs.filter(\.isRunning).count,
            successCount: runs.filter { $0.output != nil }.count,
            failureCount: runs.filter { $0.failure != nil }.count
        )
    }

    private static func mode(_ origin: TranslationOrigin) -> String {
        switch origin {
        case .input: "input"
        case .clipboard: "clipboard"
        case .selection: "selection"
        }
    }

    private static func sourceLabel(_ model: TranslationModel) -> String {
        if let source = model.source { return TranslationLanguages.label(source) }
        if let detected = model.detectedSource { return "自动 · \(TranslationLanguages.label(detected))" }
        return "自动识别"
    }

    private static func targetLabel(_ model: TranslationModel) -> String {
        switch model.target {
        case .automatic:
            return "自动 · \(TranslationLanguages.label(model.resolvedTarget))"
        case .language(let language):
            return TranslationLanguages.label(language)
        }
    }

    private static func issue(_ issue: TranslationController.Issue?) -> String? {
        switch issue {
        case .accessibility: "accessibility"
        case .clipboardDenied: "clipboardDenied"
        case .clipboardEmpty: "clipboardEmpty"
        case nil: nil
        }
    }

    private static func state(_ run: TranslationRun?) -> String {
        guard let run else { return "idle" }
        switch run.state {
        case .running: return "running"
        case .success: return "success"
        case .failure: return "failure"
        }
    }

    private static func output(_ output: TranslationOutput) -> WebTranslationSnapshot.Output {
        WebTranslationSnapshot.Output(
            text: output.text,
            label: output.label,
            dictionary: output.dictionary.map { entry in
                WebTranslationSnapshot.Dictionary(
                    word: entry.word,
                    language: entry.language,
                    definitions: entry.definitions,
                    pronunciations: entry.pronunciation.map {
                        .init(label: $0.label, phonetic: $0.phonetic, language: $0.language)
                    },
                    forms: entry.forms.map { .init(label: $0.label, text: $0.text) },
                    phrases: entry.phrases.map { .init(label: $0.label, text: $0.text) }
                )
            }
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
}

extension TranslationEngineID {
    var webID: String {
        switch self {
        case .builtIn(let engine): "builtin:\(engine.rawValue)"
        case .model(let id): "model:\(id.uuidString)"
        }
    }

    init?(webID: String) {
        if webID.hasPrefix("builtin:") {
            guard let engine = TranslationEngine(rawValue: String(webID.dropFirst("builtin:".count))) else { return nil }
            self = .builtIn(engine)
        } else if webID.hasPrefix("model:") {
            guard let id = UUID(uuidString: String(webID.dropFirst("model:".count))) else { return nil }
            self = .model(id)
        } else {
            return nil
        }
    }
}
