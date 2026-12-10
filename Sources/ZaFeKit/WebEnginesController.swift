import AppKit
import WebKit

/// 翻译引擎管理窗的 Web 宿主；模型和凭据编辑仍由原生安全表单完成。
@MainActor
final class WebEnginesController: NSObject {
    private let controller: AppController
    private let bridge = WebEnginesMessageBridge()
    private let host: WebWorkspaceHost
    let window: NSWindow

    private var snapshotTask: Task<Void, Never>?
    private var isLoading = false
    private var isLoaded = false

    init(controller: AppController) {
        self.controller = controller
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "zafe")
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.ZAFE_BOOT={mode:'engines',window:'native'};",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        host = WebWorkspaceHost(
            frame: NSRect(x: 0, y: 0, width: 760, height: 520),
            configuration: configuration
        )
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()

        bridge.owner = self
        window.title = "翻译引擎管理"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 620, height: 420)
        host.webView.autoresizingMask = [.width, .height]
        window.contentView = host.webView
        controller.settings.workspaceTheme.apply(to: window)
        window.center()
        startObserving()
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        loadIfNeeded()
    }

    func applyTheme() {
        controller.settings.workspaceTheme.apply(to: window)
        scheduleSnapshot()
    }

    func close() {
        window.close()
    }

    private func loadIfNeeded() {
        if isLoaded {
            scheduleSnapshot()
            window.makeFirstResponder(host.webView)
            return
        }
        guard !isLoading else { return }
        isLoading = true
        Task { @MainActor in
            do {
                try await host.loadProduct()
                isLoaded = true
                isLoading = false
                await pushSnapshot()
                window.makeFirstResponder(host.webView)
            } catch {
                isLoading = false
                controller.store.notify("翻译引擎管理网页加载失败：\(error.localizedDescription)")
            }
        }
    }

    private func scheduleSnapshot() {
        snapshotTask?.cancel()
        snapshotTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled, let self else { return }
            await self.pushSnapshot()
        }
    }

    private func pushSnapshot() async {
        guard isLoaded else { return }
        let snapshot = WebEnginesSnapshotBuilder.make(settings: controller.settings)
        do {
            let data = try JSONEncoder().encode(snapshot)
            let object = try JSONSerialization.jsonObject(with: data)
            try await host.evaluateAsync(
                "if (window.ZaFeApp) window.ZaFeApp.applyEnginesSnapshot(payload); return true;",
                arguments: ["payload": object]
            )
        } catch {}
    }

    private func startObserving() {
        withObservationTracking {
            _ = controller.settings.translationEnginePreferences
            _ = controller.settings.workspaceTheme
            _ = controller.settings.youdaoUsesOfficialAPI
            _ = controller.settings.youdaoTranslationConfigured
            _ = controller.settings.deepLUsesOfficialAPI
            _ = controller.settings.deepLTranslationConfigured
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.scheduleSnapshot()
                self.startObserving()
            }
        }
    }

    // MARK: - Messages

    func handle(_ body: Any) async -> [String: Any] {
        guard let message = body as? [String: Any],
              let action = message["action"] as? String else {
            return ["ok": false, "error": "无效的请求"]
        }
        let payload = message["payload"] as? [String: Any] ?? [:]
        do {
            switch action {
            case "setEngineEnabled":
                let id = try engineID(payload)
                controller.translation.setEntry(id, enabled: payload["enabled"] as? Bool == true)
            case "moveEngine":
                try moveEngine(payload)
            case "addModel":
                controller.openTranslationModelEditor(nil)
            case "editModel":
                guard let entry = entry(for: try engineID(payload)), let configuration = entry.configuration else {
                    throw WebLibraryActionError.missingRecord
                }
                controller.openTranslationModelEditor(configuration)
            case "deleteModel":
                try deleteModel(payload)
            case "setOfficialAPI":
                try setOfficialAPI(payload)
            case "configureCredentials":
                guard let entry = entry(for: try engineID(payload)),
                      entry.engine == .youdao || entry.engine == .deepL else {
                    throw WebLibraryActionError.missingRecord
                }
                controller.openTranslationCredentialEditor(entry.engine)
            case "closeEngines":
                window.close()
            default:
                return ["ok": false, "error": "未知操作：\(action)"]
            }
            scheduleSnapshot()
            return ["ok": true]
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    private func moveEngine(_ payload: [String: Any]) throws {
        let id = try engineID(payload)
        guard let index = controller.settings.translationEnginePreferences.firstIndex(where: { $0.id == id }) else {
            throw WebLibraryActionError.missingRecord
        }
        let up = payload["direction"] as? String == "up"
        let destination = up ? index - 1 : index + 2
        guard destination >= 0, destination <= controller.settings.translationEnginePreferences.count else { return }
        controller.settings.moveTranslationEngines(from: IndexSet(integer: index), to: destination)
    }

    private func deleteModel(_ payload: [String: Any]) throws {
        let id = try engineID(payload)
        guard case .model(let modelID) = id,
              let entry = entry(for: id) else {
            throw WebLibraryActionError.missingRecord
        }
        let alert = NSAlert()
        alert.messageText = "删除「\(entry.title)」？"
        alert.informativeText = "模型配置和对应密钥会一并移除。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "删除")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        try controller.translation.deleteModel(modelID)
    }

    private func setOfficialAPI(_ payload: [String: Any]) throws {
        let id = try engineID(payload)
        guard let entry = entry(for: id) else { throw WebLibraryActionError.missingRecord }
        let enabled = payload["enabled"] as? Bool == true
        switch entry.engine {
        case .youdao:
            controller.settings.youdaoUsesOfficialAPI = enabled
            if enabled, !controller.settings.youdaoTranslationConfigured {
                controller.openTranslationCredentialEditor(.youdao)
            }
        case .deepL:
            controller.settings.deepLUsesOfficialAPI = enabled
            if enabled, !controller.settings.deepLTranslationConfigured {
                controller.openTranslationCredentialEditor(.deepL)
            }
        case .apple, .online:
            break
        }
    }

    private func engineID(_ payload: [String: Any]) throws -> TranslationEngineID {
        guard let value = payload["id"] as? String,
              let id = TranslationEngineID(webID: value) else {
            throw WebLibraryActionError.invalidRequest
        }
        return id
    }

    private func entry(for id: TranslationEngineID) -> TranslationEnginePreference? {
        controller.settings.translationEnginePreferences.first { $0.id == id }
    }
}

@MainActor
final class WebEnginesMessageBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: WebEnginesController?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame else {
            return (["ok": false, "error": "subframe"], nil)
        }
        guard let owner else {
            return (["ok": false, "error": "closed"], nil)
        }
        return (await owner.handle(message.body), nil)
    }
}
