import AppKit
import WebKit

/// 便签附件预览窗的 Web 宿主：系统标题栏 + 原型 preview 页面。
@MainActor
final class WebPreviewController: NSObject {
    private let store: LibraryStore
    private let settings: AppSettings
    private let bridge = WebPreviewMessageBridge()
    private let schemeHandler: ZaFeResourceSchemeHandler
    private let host: WebWorkspaceHost
    let window: NoteImagePreviewWindow

    private var snapshot: WebPreviewSnapshot?
    private var isLoading = false
    private var isLoaded = false

    init(store: LibraryStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
        schemeHandler = ZaFeResourceSchemeHandler(store: store)

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: ZaFeResourceSchemeHandler.scheme)
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "zafe")
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.ZAFE_BOOT={mode:'preview',window:'native'};",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        host = WebWorkspaceHost(
            frame: NSRect(x: 0, y: 0, width: 710, height: 506),
            configuration: configuration
        )
        window = NoteImagePreviewWindow(
            contentRect: NSRect(x: 0, y: 0, width: 710, height: 506),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()

        bridge.owner = self
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.level = .statusBar
        window.minSize = NSSize(width: 480, height: 360)
        host.webView.autoresizingMask = [.width, .height]
        window.contentView = host.webView
        settings.workspaceTheme.apply(to: window)
        window.center()
        startObserving()
    }

    func show(record: LibraryRecord, image: NoteImageMetadata) {
        snapshot = WebPreviewSnapshotBuilder.make(record: record, image: image, settings: settings)
        window.title = image.originalName
        settings.workspaceTheme.apply(to: window)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        loadIfNeeded()
    }

    func applyTheme() {
        settings.workspaceTheme.apply(to: window)
        pushSnapshot()
    }

    func close() {
        window.close()
    }

    private func loadIfNeeded() {
        if isLoaded {
            pushSnapshot()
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
                pushSnapshot()
                window.makeFirstResponder(host.webView)
            } catch {
                isLoading = false
                store.notify("预览网页加载失败：\(error.localizedDescription)")
            }
        }
    }

    private func pushSnapshot() {
        guard isLoaded, let snapshot else { return }
        Task { @MainActor in
            do {
                let data = try JSONEncoder().encode(snapshot)
                let object = try JSONSerialization.jsonObject(with: data)
                try await host.evaluateAsync(
                    "if (window.ZaFeApp) window.ZaFeApp.applyPreviewSnapshot(payload); return true;",
                    arguments: ["payload": object]
                )
            } catch {}
        }
    }

    private func startObserving() {
        withObservationTracking {
            _ = settings.workspaceTheme
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.applyTheme()
                self.startObserving()
            }
        }
    }
}

@MainActor
final class WebPreviewMessageBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: WebPreviewController?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame else {
            return (["ok": false, "error": "subframe"], nil)
        }
        guard let owner else {
            return (["ok": false, "error": "closed"], nil)
        }
        return (owner.handle(message.body), nil)
    }
}

extension WebPreviewController {
    func handle(_ body: Any) -> [String: Any] {
        guard let message = body as? [String: Any],
              let action = message["action"] as? String else {
            return ["ok": false, "error": "无效的请求"]
        }
        switch action {
        case "closePreview":
            close()
            return ["ok": true]
        default:
            return ["ok": false, "error": "未知操作：\(action)"]
        }
    }
}
