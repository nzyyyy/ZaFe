import AppKit
import SwiftUI
import Translation
import WebKit

/// 翻译浮窗的 Web 宿主；Apple 翻译仍由隐藏的 SwiftUI `translationTask` 驱动。
@MainActor
final class WebTranslationPanelController: NSObject {
    private weak var translation: TranslationController?
    private let bridge = WebTranslationMessageBridge()
    private let host: WebWorkspaceHost
    let panel: QuickPanel

    private var snapshotTask: Task<Void, Never>?
    private var isLoading = false
    private var isLoaded = false
    private(set) var isComposing = false
    private var systemLanguages: [Locale.Language] = []

    init(translation: TranslationController, panel: QuickPanel) {
        self.translation = translation
        self.panel = panel
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "zafe")
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.ZAFE_BOOT={mode:'translation',window:'panel'};",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        host = WebWorkspaceHost(
            frame: NSRect(x: 0, y: 0, width: 510, height: 560),
            configuration: configuration
        )
        super.init()
        bridge.owner = self

        let bounds = panel.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 510, height: 560)
        let container = NSView(frame: bounds)
        container.wantsLayer = true
        container.layer?.cornerRadius = QuickPanel.cornerRadius
        container.layer?.masksToBounds = true
        host.webView.frame = container.bounds
        host.webView.autoresizingMask = [.width, .height]
        host.webView.underPageBackgroundColor = .clear
        container.addSubview(host.webView)

        let appleHost = NSHostingView(rootView: TranslationAppleSessionHost(model: translation.model))
        appleHost.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        appleHost.alphaValue = 0
        container.addSubview(appleHost)

        panel.contentView = container
        panel.backgroundColor = .clear

        Task { @MainActor in
            systemLanguages = await TranslationLanguages.supported()
        }
        startObserving()
    }

    func prepare() {
        if isLoaded {
            panel.makeFirstResponder(host.webView)
            scheduleSnapshot()
            focusSource()
            return
        }
        guard !isLoading, let translation else { return }
        isLoading = true
        Task { @MainActor in
            do {
                try await host.loadProduct()
                isLoaded = true
                isLoading = false
                await pushSnapshot()
                panel.makeFirstResponder(host.webView)
                focusSource()
            } catch {
                isLoading = false
                translation.dismiss(returnFocus: false)
            }
        }
    }

    private func focusSource() {
        guard translation?.model.focusOnOpen == true else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(40))
            try? await host.evaluateAsync("""
            const source = document.querySelector('[data-field="translationText"]');
            if (source) {
                source.focus();
                source.setSelectionRange(source.value.length, source.value.length);
            }
            return true;
            """)
        }
    }

    func close() {
        snapshotTask?.cancel()
        snapshotTask = nil
        host.webView.configuration.userContentController.removeScriptMessageHandler(forName: "zafe")
        host.close()
        panel.orderOut(nil)
        panel.contentView = nil
    }

    // MARK: - Observation

    private func startObserving() {
        withObservationTracking {
            if let translation {
                _ = translation.model.text
                _ = translation.model.source
                _ = translation.model.target
                _ = translation.model.detectedSource
                _ = translation.model.runs
                _ = translation.model.copiedEngines
                _ = translation.model.copyErrors
                _ = translation.model.origin
                _ = translation.model.canTranslate
                _ = translation.issue
                _ = translation.isPinned
                _ = translation.settings.enabledTranslationEntries
                _ = translation.settings.translationEnginePreferences
                _ = translation.settings.workspaceTheme
                _ = translation.settings.quickPanelTransparency
            }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.scheduleSnapshot()
                self.startObserving()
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
        guard isLoaded, let translation else { return }
        let snapshot = WebTranslationSnapshotBuilder.make(translation)
        do {
            let data = try JSONEncoder().encode(snapshot)
            let object = try JSONSerialization.jsonObject(with: data)
            try await host.evaluateAsync(
                "if (window.ZaFeApp) window.ZaFeApp.applyTranslationSnapshot(payload); return true;",
                arguments: ["payload": object]
            )
        } catch {}
    }

    // MARK: - Messages

    func handle(_ body: Any) async -> [String: Any] {
        guard let message = body as? [String: Any],
              let action = message["action"] as? String,
              let translation else {
            return ["ok": false, "error": "无效的请求"]
        }
        let payload = message["payload"] as? [String: Any] ?? [:]
        do {
            switch action {
            case "setTranslationText":
                let text = payload["text"] as? String ?? ""
                guard text.utf8.count <= HistoryLimits.maximumItemBytes else {
                    throw WebLibraryActionError.invalidRequest
                }
                translation.model.text = text
            case "translateEngine", "retryTranslation":
                let id = try engineID(payload)
                if action == "translateEngine", let entry = entry(for: id) {
                    translation.toggleEngine(entry)
                } else {
                    translation.translate(id)
                }
            case "translateFirst": translation.submit()
            case "switchTranslationMode":
                let mode = payload["mode"] as? String
                switch mode {
                case "input": translation.open(.input, from: nil, menuAnchor: nil)
                case "clipboard": translation.open(.clipboard, from: nil, menuAnchor: nil)
                case "selection": translation.open(.selection, from: NSWorkspace.shared.frontmostApplication, menuAnchor: nil)
                default: throw WebLibraryActionError.invalidRequest
                }
            case "translationExample":
                translation.model.text = payload["text"] as? String ?? "Release checklist"
            case "copyTranslation": translation.copy(try engineID(payload))
            case "toggleTranslationPin": translation.isPinned.toggle()
            case "closeTranslation": translation.dismiss()
            case "manageTranslationEngines": translation.onManageEngines?()
            case "chooseSourceLanguage": showSourceLanguageMenu(translation)
            case "chooseTargetLanguage": showTargetLanguageMenu(translation)
            case "pronounce":
                guard let word = payload["word"] as? String,
                      let language = payload["language"] as? String else {
                    throw WebLibraryActionError.invalidRequest
                }
                translation.pronounce(word, language: language)
            case "lookUp":
                guard let word = payload["word"] as? String else {
                    throw WebLibraryActionError.invalidRequest
                }
                translation.lookUp(word, engine: try engineID(payload))
            case "openAccessibilitySettings":
                translation.dismiss(returnFocus: false)
                TranslationController.openAccessibilitySettings()
            case "translationComposition":
                isComposing = payload["composing"] as? Bool == true
            default: return ["ok": false, "error": "未知操作：\(action)"]
            }
            scheduleSnapshot()
            return ["ok": true]
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    // MARK: - Language menus

    private func showSourceLanguageMenu(_ translation: TranslationController) {
        let menu = NSMenu()
        let automatic = NSMenuItem(title: sourceAutomaticTitle(translation), action: #selector(selectSource(_:)), keyEquivalent: "")
        automatic.target = self
        automatic.representedObject = ""
        automatic.state = translation.model.source == nil ? .on : .off
        menu.addItem(automatic)
        let choices = TranslationLanguages.options(
            TranslationLanguages.choices(
                for: translation.settings.enabledTranslationEngines,
                system: systemLanguages,
                isTarget: false
            ),
            including: translation.model.source
        )
        for language in choices {
            let item = NSMenuItem(title: TranslationLanguages.label(language), action: #selector(selectSource(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = TranslationLanguages.identifier(language)
            item.state = translation.model.source.map { TranslationLanguages.identifier($0) } == item.representedObject as? String ? .on : .off
            menu.addItem(item)
        }
        popUp(menu)
    }

    private func showTargetLanguageMenu(_ translation: TranslationController) {
        let menu = NSMenu()
        let automatic = NSMenuItem(
            title: "自动 · \(TranslationLanguages.label(translation.model.resolvedTarget))",
            action: #selector(selectTarget(_:)), keyEquivalent: ""
        )
        automatic.target = self
        automatic.representedObject = "auto"
        automatic.state = translation.model.target == .automatic ? .on : .off
        menu.addItem(automatic)
        let current = translation.model.target == .automatic ? nil : translation.model.resolvedTarget
        let choices = TranslationLanguages.options(
            TranslationLanguages.choices(for: translation.settings.enabledTranslationEngines, system: systemLanguages),
            including: current
        )
        for language in choices {
            let item = NSMenuItem(title: TranslationLanguages.label(language), action: #selector(selectTarget(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = TranslationLanguages.identifier(language)
            item.state = translation.model.target == .language(language) ? .on : .off
            menu.addItem(item)
        }
        popUp(menu)
    }

    private func sourceAutomaticTitle(_ translation: TranslationController) -> String {
        if let detected = translation.model.detectedSource {
            return "自动 · \(TranslationLanguages.label(detected))"
        }
        return "自动识别"
    }

    @objc private func selectSource(_ sender: NSMenuItem) {
        guard let translation, let value = sender.representedObject as? String else { return }
        translation.model.source = value.isEmpty ? nil : Locale.Language(identifier: value)
        scheduleSnapshot()
    }

    @objc private func selectTarget(_ sender: NSMenuItem) {
        guard let translation, let value = sender.representedObject as? String else { return }
        translation.model.target = value == "auto" ? .automatic : .language(Locale.Language(identifier: value))
        scheduleSnapshot()
    }

    private func popUp(_ menu: NSMenu) {
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    // MARK: - Helpers

    private func engineID(_ payload: [String: Any]) throws -> TranslationEngineID {
        guard let value = payload["id"] as? String,
              let id = TranslationEngineID(webID: value) else {
            throw WebLibraryActionError.invalidRequest
        }
        return id
    }

    private func entry(for id: TranslationEngineID) -> TranslationEnginePreference? {
        translation?.settings.enabledTranslationEntries.first { $0.id == id }
    }
}

@MainActor
final class WebTranslationMessageBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: WebTranslationPanelController?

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

/// 保留系统 Apple 翻译的 `translationTask`，Web 只负责展示状态和结果。
struct TranslationAppleSessionHost: View {
    @Bindable var model: TranslationModel

    var body: some View {
        Group {
            if let run = model.run(for: .builtIn(.apple)), run.isRunning {
                Color.clear
                    .frame(width: 1, height: 1)
                    .translationTask(
                        source: run.job.source,
                        target: run.job.target,
                        action: Self.translate(run.job, model: model)
                    )
                    .id(run.job.id)
                    .accessibilityHidden(true)
            }
        }
    }

    private nonisolated static func translate(_ job: TranslationJob, model: TranslationModel) -> @Sendable (TranslationSession) async -> Void {
        { session in
            guard !Task.isCancelled, await model.run(for: job.engineID)?.job == job else { return }
            do {
                let response = try await session.translate(job.text)
                await model.complete(job, output: TranslationOutput(text: response.targetText))
            } catch {
                await model.fail(job, error: error)
            }
        }
    }
}
