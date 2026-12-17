import AppKit
import SwiftUI

extension WebSettingsController {
    func handleEngineAction(_ action: String, _ payload: [String: Any]) async throws {
        switch action {
        case "setEngineEnabled":
            let id = try engineID(payload)
            controller.translation.setEntry(id, enabled: payload["enabled"] as? Bool == true)
        case "moveEngine":
            try moveEngine(payload)
        case "addModel":
            openTranslationModelEditor(nil)
        case "editModel":
            guard let entry = entry(for: try engineID(payload)), let configuration = entry.configuration else {
                throw WebActionError.missingRecord
            }
            openTranslationModelEditor(configuration)
        case "deleteModel":
            try await deleteModel(payload)
        case "setOfficialAPI":
            try setOfficialAPI(payload)
        case "configureCredentials":
            guard let entry = entry(for: try engineID(payload)),
                  entry.engine == .youdao || entry.engine == .deepL else {
                throw WebActionError.missingRecord
            }
            openTranslationCredentialEditor(entry.engine)
        default: throw WebActionError.invalidRequest
        }
    }

    private func openTranslationModelEditor(_ configuration: ModelTranslationConfiguration?) {
        let config = configuration ?? ModelTranslationConfiguration()
        let content = PanelHostingView(rootView: TranslationModelEditor(configuration: config, isNew: configuration == nil,
            save: { [weak self] draft, key in
                try self?.controller.translation.saveModel(draft, key: key)
                self?.finishEditing()
            }, delete: { [weak self] in
                try self?.controller.translation.deleteModel(config.id)
                self?.finishEditing()
            }, cancelNew: { [weak self] in self?.finishEditing() },
            changed: { [weak self] in self?.editorChanged($0) }))
        content.themeProvider = { [settings = controller.settings] in settings.workspaceTheme }
        embed(content, page: configuration == nil ? .addModel : .editModel)
    }

    private func openTranslationCredentialEditor(_ engine: TranslationEngine) {
        let content = PanelHostingView(rootView: TranslationEngineDetail(engine: engine, settings: controller.settings,
            changed: { [weak self] in self?.editorChanged($0) }))
        content.themeProvider = { [settings = controller.settings] in settings.workspaceTheme }
        embed(content, page: .credentials)
    }

    private func moveEngine(_ payload: [String: Any]) throws {
        let id = try engineID(payload)
        guard let index = controller.settings.translationEnginePreferences.firstIndex(where: { $0.id == id }) else {
            throw WebActionError.missingRecord
        }
        let up = payload["direction"] as? String == "up"
        let destination = up ? index - 1 : index + 2
        guard destination >= 0, destination <= controller.settings.translationEnginePreferences.count else { return }
        controller.settings.moveTranslationEngines(from: IndexSet(integer: index), to: destination)
    }

    private func deleteModel(_ payload: [String: Any]) async throws {
        let id = try engineID(payload)
        guard case .model(let modelID) = id,
              let entry = entry(for: id) else {
            throw WebActionError.missingRecord
        }
        let alert = NSAlert()
        alert.messageText = "删除「\(entry.title)」？"
        alert.informativeText = "模型配置和对应密钥会一并移除。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "删除")
        guard await alert.beginSheetModal(for: window) == .alertSecondButtonReturn else { return }
        try controller.translation.deleteModel(modelID)
    }

    private func setOfficialAPI(_ payload: [String: Any]) throws {
        let id = try engineID(payload)
        guard let entry = entry(for: id) else { throw WebActionError.missingRecord }
        let enabled = payload["enabled"] as? Bool == true
        switch entry.engine {
        case .youdao:
            controller.settings.youdaoUsesOfficialAPI = enabled
            if enabled, !controller.settings.youdaoTranslationConfigured {
                openTranslationCredentialEditor(.youdao)
            }
        case .deepL:
            controller.settings.deepLUsesOfficialAPI = enabled
            if enabled, !controller.settings.deepLTranslationConfigured {
                openTranslationCredentialEditor(.deepL)
            }
        case .apple, .online:
            break
        }
    }

    private func engineID(_ payload: [String: Any]) throws -> TranslationEngineID {
        guard let value = payload["id"] as? String,
              let id = TranslationEngineID(webID: value) else {
            throw WebActionError.invalidRequest
        }
        return id
    }

    private func entry(for id: TranslationEngineID) -> TranslationEnginePreference? {
        controller.settings.translationEnginePreferences.first { $0.id == id }
    }
}
