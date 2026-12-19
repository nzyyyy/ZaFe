import AppKit
import WebKit
import Testing
@testable import ZaFeKit

@MainActor
struct WebTestEnvironment {
    let root: URL
    let suite: String
    let defaults: UserDefaults
    let store: LibraryStore
    let controller: AppController
    let pasteboard: NSPasteboard

    func cleanUp() {
        controller.stop()
        pasteboard.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    init(nativeQuick: Bool = false, nativeLibrary: Bool = false, nativeSettings: Bool = false,
         nativeTranslation: Bool = false, nativeCaptureControls: Bool = false,
         loginItems: LoginItemSettings = LoginItemSettings()) throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZaFeWebTest-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "ZaFeWebTest-\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        let settings = AppSettings(defaults: defaults)
        store = try LibraryStore(directory: root, settings: settings, inMemory: true)
        pasteboard = NSPasteboard(name: .init("ZaFeWebTest-\(UUID().uuidString)"))
        controller = AppController(store: store, settings: settings, pasteboard: pasteboard,
                                   nativeQuick: nativeQuick, nativeLibrary: nativeLibrary,
                                   nativeSettings: nativeSettings, nativeTranslation: nativeTranslation,
                                   nativeCaptureControls: nativeCaptureControls, loginItems: loginItems)
        controller.clipboard.stop()
        store.clearNotice()
    }
}

@MainActor
func checkWorkspaceContextMenu(_ webView: WKWebView) async throws {
    let handled = try await webView.evaluateJavaScript("""
      (() => {
        const allowsDefault = selector => document.querySelector(selector).dispatchEvent(
          new MouseEvent('contextmenu', { bubbles: true, cancelable: true, button: 2 })
        );
        if (allowsDefault('.searchbar') || !allowsDefault('.searchbar input[type="search"]')) return false;
        const bridge = window.webkit.messageHandlers.zafe;
        const post = bridge.postMessage;
        let message;
        try {
          bridge.postMessage = request => { message = request; };
          const title = '.record-row strong';
          const row = document.querySelector(title).closest('.record-row');
          return !allowsDefault(title) && message?.action === 'recordMenu' &&
            message.payload.id === row.dataset.value;
        } finally {
          bridge.postMessage = post;
        }
      })()
    """)
    #expect(handled as? Bool == true)
}

@MainActor
func findWebView(in view: NSView?) -> WKWebView? {
    guard let view else { return nil }
    if let webView = view as? WKWebView { return webView }
    for subview in view.subviews {
        if let webView = findWebView(in: subview) { return webView }
    }
    return nil
}

@MainActor
func waitForBool(_ webView: WKWebView, attempts: Int = 240, script: String) async throws -> Bool {
    for _ in 0..<attempts {
        if let value = try? await webView.evaluateJavaScript(script), (value as? Bool) == true {
            return true
        }
        try await Task.sleep(for: .milliseconds(50))
    }
    return false
}

@MainActor
func waitForString(_ webView: WKWebView, attempts: Int = 240, script: String) async throws -> String? {
    for _ in 0..<attempts {
        if let value = try? await webView.evaluateJavaScript(script),
           let string = value as? String, !string.isEmpty {
            return string
        }
        try await Task.sleep(for: .milliseconds(50))
    }
    return nil
}

@MainActor
func writeDebugSnapshot(_ webView: WKWebView, name: String) async {
    guard ProcessInfo.processInfo.environment["ZAFE_WEB_DEBUG"] == "1" else { return }
    let configuration = WKSnapshotConfiguration()
    configuration.afterScreenUpdates = true
    let image: NSImage? = await withCheckedContinuation { continuation in
        webView.takeSnapshot(with: configuration) { image, _ in
            continuation.resume(returning: image)
        }
    }
    guard let image,
          let tiff = image.tiffRepresentation,
          let representation = NSBitmapImageRep(data: tiff),
          let png = representation.representation(using: .png, properties: [:]) else { return }
    try? png.write(to: URL(fileURLWithPath: "/tmp/\(name).png"))
}

@MainActor
func samplePNG() throws -> Data {
    let representation = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32
    ))
    representation.bitmapData?.initialize(repeating: 255, count: 16)
    return try #require(representation.representation(using: .png, properties: [:]))
}
