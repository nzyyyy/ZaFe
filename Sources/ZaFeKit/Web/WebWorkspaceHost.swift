import AppKit
import WebKit

/// 承载产品网页的最小 WKWebView 宿主。
///
/// 生产环境把 `webView` 放进现有 NSWindow/NSPanel；快照测试用 `attachesWindow` 创建一个
/// 屏幕外的窗口，保证 WebKit 有可合成的宿主而不打扰桌面。
@MainActor
final class WebWorkspaceHost: NSObject, WKNavigationDelegate {
    enum HostError: LocalizedError {
        case missingResource(String)
        case loadTimedOut(String)
        case elementNotFound(String)
        case snapshotFailed

        var errorDescription: String? {
            switch self {
            case .missingResource(let path): "缺少网页资源：\(path)"
            case .loadTimedOut(let url): "网页加载超时：\(url)"
            case .elementNotFound(let selector): "找不到网页元素：\(selector)"
            case .snapshotFailed: "WebKit 未返回快照"
            }
        }
    }

    let webView: WKWebView
    private var window: NSWindow?
    private var submittedSnapshot: (method: String, value: Any)?
    private var snapshotRevision = 0
    var onFilesDropped: (([URL], Bool) -> Bool)? {
        didSet { (webView as? WorkspaceDropWebView)?.onFilesDropped = onFilesDropped }
    }

    init(frame: NSRect = NSRect(x: 0, y: 0, width: 1110, height: 594), attachesWindow: Bool = false,
         configuration: WKWebViewConfiguration = WKWebViewConfiguration()) {
        Self.mark("init begin")
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        webView = WorkspaceDropWebView(frame: NSRect(origin: .zero, size: frame.size), configuration: configuration)

        if attachesWindow {
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = webView
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            window.orderFrontRegardless()
            self.window = window
        }
        super.init()
        webView.navigationDelegate = self
        Self.mark("init frame=\(frame)")
    }

    func close() {
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
    }

    func closeAndRemoveMessageHandler(named name: String = "zafe") {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: name)
        close()
    }

    func loadProduct() async throws {
        try await load(WebResources.productIndex, allowingReadAccessTo: WebResources.productDirectory)
        try await waitForProductReady()
    }

    /// 加载受控页面；调用方负责把读取范围限制在页面资源目录。
    func load(_ url: URL, allowingReadAccessTo directory: URL) async throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw HostError.missingResource(url.path)
        }
        Self.mark("load \(url.lastPathComponent)")
        submittedSnapshot = nil
        snapshotRevision += 1
        webView.loadFileURL(url, allowingReadAccessTo: directory)
        try await waitForDocument()
        Self.mark("load ready \(url.lastPathComponent)")
    }

    /// 执行受控脚本；后续 Swift → 网页的状态推送也从这里下发。
    func evaluateAsync(_ body: String, arguments: [String: Any] = [:]) async throws {
        Self.mark("evaluateAsync begin")
        _ = try await webView.callAsyncJavaScript(body, arguments: arguments, contentWorld: .page)
        Self.mark("evaluateAsync end")
    }

    func flushNoteEdits() async -> Bool {
        do {
            let saved = try await webView.callAsyncJavaScript(
                "return await window.ZaFeApp.flushPendingNote()", arguments: [:], contentWorld: .page)
            return saved as? Bool == true
        } catch { return false }
    }

    func applySnapshot<Snapshot: Encodable & Equatable>(_ snapshot: Snapshot, method: String,
                                                        force: Bool = false) async throws {
        if !force, let previous = submittedSnapshot, previous.method == method,
           previous.value as? Snapshot == snapshot {
            return
        }
        let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot))
        snapshotRevision += 1
        let revision = snapshotRevision
        submittedSnapshot = (method, snapshot)
        do {
            try await evaluateAsync("window.ZaFeApp[method](payload)", arguments: ["method": method, "payload": payload])
        } catch {
            if revision == snapshotRevision { submittedSnapshot = nil }
            throw error
        }
    }

    static func windowRect(in webView: WKWebView, selector: String = ".window") async throws -> CGRect {
        Self.mark("windowRect begin")
        let value = try await webView.callAsyncJavaScript(
            """
            const element = document.querySelector(selector);
            if (!element) return null;
            const rect = element.getBoundingClientRect();
            return { x: rect.x, y: rect.y, width: rect.width, height: rect.height };
            """,
            arguments: ["selector": selector], contentWorld: .page
        )
        guard let dictionary = value as? [String: Any],
              let x = dictionary["x"] as? Double,
              let y = dictionary["y"] as? Double,
              let width = dictionary["width"] as? Double,
              let height = dictionary["height"] as? Double else {
            throw HostError.elementNotFound(selector)
        }
        Self.mark("windowRect end \(CGRect(x: x, y: y, width: width, height: height))")
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func snapshot(in webView: WKWebView, rect: CGRect) async throws -> NSImage {
        Self.mark("snapshot begin \(rect)")
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        configuration.snapshotWidth = NSNumber(value: Double(rect.width))
        configuration.afterScreenUpdates = true
        let image: NSImage = try await withCheckedThrowingContinuation { continuation in
            webView.takeSnapshot(with: configuration) { image, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: HostError.snapshotFailed)
                }
            }
        }
        Self.mark("snapshot end")
        return image
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if url.isFileURL || url.scheme == ZaFeResourceSchemeHandler.scheme { return .allow }
        if navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }

    private func waitForDocument() async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        var attempts = 0
        while ContinuousClock.now < deadline {
            attempts += 1
            if attempts % 40 == 1 { Self.mark("waitForDocument attempt=\(attempts) loading=\(webView.isLoading) url=\(webView.url?.lastPathComponent ?? "nil")") }
            if !webView.isLoading {
                let value = try? await webView.evaluateJavaScript("document.readyState")
                if (value as? String) == "complete" {
                    Self.mark("waitForDocument complete at \(attempts)")
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw HostError.loadTimedOut(webView.url?.absoluteString ?? "about:blank")
    }

    private func waitForProductReady() async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let value = try? await webView.evaluateJavaScript("window.ZAFE_READY === true")
            if (value as? Bool) == true { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw HostError.loadTimedOut(webView.url?.absoluteString ?? "about:blank")
    }

    private static func mark(_ message: String) {
        guard ProcessInfo.processInfo.environment["ZAFE_WEB_DEBUG"] == "1" else { return }
        let url = URL(fileURLWithPath: "/tmp/zafe-web-progress.log")
        let line = "[ZaFeWeb] \(message)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}

/// 接管文件拖入，交给原生资料库处理，避免 WKWebView 把文件当作页面导航。
private final class WorkspaceDropWebView: WKWebView {
    var onFilesDropped: (([URL], Bool) -> Bool)?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileURLs(from: sender).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileURLs(from: sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else { return super.performDragOperation(sender) }
        // 文件拖入由此宿主处理；无论资料库是否接受（例如应用内拖出），都不要让 WebView 导航。
        guard let onFilesDropped else { return true }
        _ = onFilesDropped(urls, sender.draggingSource != nil)
        return true
    }

    private func fileURLs(from sender: NSDraggingInfo) -> [URL] {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
}
