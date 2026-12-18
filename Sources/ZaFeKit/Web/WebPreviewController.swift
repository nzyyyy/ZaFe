import AppKit
import WebKit

/// 便签附件预览窗的 Web 宿主：系统标题栏 + 原型 preview 页面。
@MainActor
final class WebPreviewController: NSObject, WebMessageHandling, NotePreviewHost {
    private let store: LibraryStore
    private let settings: AppSettings
    private let bridge = WebMessageBridge()
    private let schemeHandler: ZaFeResourceSchemeHandler
    private let host: WebWorkspaceHost
    let window: NoteImagePreviewWindow

    private var observation: WebObservation?
    private var snapshot: WebPreviewSnapshot?
    private var isLoading = false
    private var isLoaded = false

    init(store: LibraryStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
        schemeHandler = ZaFeResourceSchemeHandler(store: store)

        let configuration = WebPanelSupport.configuration(mode: "preview", window: "native", bridge: bridge, schemeHandler: schemeHandler)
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
                try await host.applySnapshot(snapshot, method: "applyPreviewSnapshot")
            } catch {}
        }
    }

    private func startObserving() {
        observation = WebObservation(read: { [weak self] in
            _ = self?.settings.workspaceTheme
        }, onChange: { [weak self] in
            self?.applyTheme()
        })
        observation?.start()
    }
}

extension WebPreviewController {
    func handle(_ body: Any) async -> [String: Any] {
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
