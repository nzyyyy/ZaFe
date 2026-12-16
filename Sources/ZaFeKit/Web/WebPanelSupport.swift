import AppKit
import Observation
import WebKit

@MainActor
protocol WebMessageHandling: AnyObject {
    func handle(_ body: Any) async -> [String: Any]
}

@MainActor
final class WebMessageBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: (any WebMessageHandling)?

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

/// 各 Web 窗口共用的配置、启动注入和资源 scheme 安装。
@MainActor
enum WebPanelSupport {
    static func configuration(mode: String, window: String, bridge: WebMessageBridge,
                              schemeHandler: ZaFeResourceSchemeHandler? = nil) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        if let schemeHandler {
            configuration.setURLSchemeHandler(schemeHandler, forURLScheme: ZaFeResourceSchemeHandler.scheme)
        }
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "zafe")
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.ZAFE_BOOT={mode:'\(mode)',window:'\(window)'};",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        return configuration
    }
}

/// 20ms 防抖后再向网页推送快照，并在关闭时取消未完成的任务。
@MainActor
final class WebSnapshotScheduler {
    private let delay: Duration
    private var task: Task<Void, Never>?

    init(delay: Duration = .milliseconds(20)) {
        self.delay = delay
    }

    func schedule(_ push: @escaping @MainActor () async -> Void) {
        task?.cancel()
        let delay = delay
        task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await push()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

/// 统一 withObservationTracking 的 onChange 重订阅流程。
@MainActor
final class WebObservation {
    private let read: @MainActor () -> Void
    private let onChange: @MainActor () -> Void

    init(read: @escaping @MainActor () -> Void, onChange: @escaping @MainActor () -> Void) {
        self.read = read
        self.onChange = onChange
    }

    func start() {
        withObservationTracking({ [weak self] in
            self?.read()
        }, onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.onChange()
                self.start()
            }
        })
    }
}
