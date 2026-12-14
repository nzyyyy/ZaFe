import AppKit
import WebKit

/// The webpage paints the controls. The owner handles window state and every native command.
@MainActor
final class CaptureWebControls: NSView {
    enum Surface: String {
        case drop, recording, ball, ocr, playback, annotation, pin
    }

    private let fallback: NSView
    private let host: WebWorkspaceHost
    private let bridge = CaptureControlsBridge()
    private let interactive: Bool
    private var pendingSnapshot: [String: Any]?
    private var submittedSnapshot: [String: Any]?
    private var pushTask: Task<Void, Never>?
    private var loaded = false
    var onAction: ((String, String) -> Void)?
    var onPresentationChanged: ((Bool) -> Void)?
    var onFirstPaint: (() -> Void)?

    init(_ surface: Surface, frame: CGRect, fallback: NSView, interactive: Bool = true) {
        self.fallback = fallback
        self.interactive = interactive
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.ZAFE_BOOT={capture:'\(surface.rawValue)'};",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        if interactive {
            configuration.userContentController.add(bridge, contentWorld: .page, name: "zafeCapture")
        }
        host = WebWorkspaceHost(frame: CGRect(origin: .zero, size: frame.size), configuration: configuration)
        super.init(frame: frame)
        bridge.owner = self
        for view in [fallback, host.webView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        host.webView.isHidden = true
        host.webView.underPageBackgroundColor = .clear
        if !interactive { host.webView.unregisterDraggedTypes() }
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        interactive ? super.hitTest(point) : nil
    }

    func update(_ snapshot: [String: Any]) {
        if let previous = pendingSnapshot ?? submittedSnapshot, NSDictionary(dictionary: previous).isEqual(to: snapshot) {
            return
        }
        pendingSnapshot = snapshot
        guard pushTask == nil else { return }
        pushTask = Task { [weak self] in await self?.pushSnapshots() }
    }

    private func pushSnapshots() async {
        defer { pushTask = nil }
        do {
            if !loaded {
                try await host.loadProduct()
                loaded = true
            }
            while let snapshot = pendingSnapshot {
                pendingSnapshot = nil
                submittedSnapshot = snapshot
                try await host.evaluateAsync("window.ZaFeCapture.update(snapshot)", arguments: ["snapshot": snapshot])
                setWebVisible(true)
                if onFirstPaint != nil && pendingSnapshot == nil {
                    try await host.evaluateAsync("""
                    await Promise.race([
                      new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))),
                      new Promise(resolve => setTimeout(resolve, 100))
                    ])
                    """)
                }
            }
        } catch {
            loaded = false
            submittedSnapshot = nil
            setWebVisible(false)
        }
        // Reveal native content even when the web controls failed to load.
        onFirstPaint?()
        onFirstPaint = nil
    }

    private func setWebVisible(_ visible: Bool) {
        guard host.webView.isHidden == visible else { return }
        host.webView.isHidden = !visible
        fallback.isHidden = visible
        onPresentationChanged?(visible)
    }
}

@MainActor
private final class CaptureControlsBridge: NSObject, WKScriptMessageHandler {
    weak var owner: CaptureWebControls?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              message.frameInfo.request.url?.standardizedFileURL == WebResources.productIndex.standardizedFileURL,
              let body = message.body as? [String: Any],
              let action = body["action"] as? String, action.utf8.count <= 40,
              let value = body["value"] as? String, value.utf8.count <= 200 else { return }
        owner?.onAction?(action, value)
    }
}
