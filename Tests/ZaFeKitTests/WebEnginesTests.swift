import AppKit
import WebKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WebEnginesTests {
    @Test func snapshotMapsEngineOrderAndStatus() throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let settings = environment.store.settings

        let snapshot = WebEnginesSnapshotBuilder.make(settings: settings)
        #expect(snapshot.engines.count == 3)
        #expect(snapshot.engines.map(\.id).count == Set(snapshot.engines.map(\.id)).count)
        #expect(snapshot.engines.first?.canMoveUp == false)
        #expect(snapshot.engines.last?.canMoveDown == false)
        #expect(snapshot.engines.allSatisfy { !$0.title.isEmpty && !$0.tag.isEmpty })
        #expect(snapshot.engines.first?.status == "设备端")
        #expect(snapshot.theme == settings.workspaceTheme.rawValue)
    }

    @Test func engineWindowRendersTogglesAndReorders() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let settings = environment.store.settings
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        environment.controller.openTranslationSettings()
        let window = try await waitForEnginesWindow(existing: existing)
        let webView = try #require(findWebView(in: window.contentView))

        let rendered = try await waitForBool(webView, script: "document.querySelectorAll('.rail button').length >= 3")
        #expect(rendered)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        await writeDebugSnapshot(webView, name: "zafe-web-engines")

        _ = try await webView.evaluateJavaScript("""
        const toggle = document.querySelector('[data-field="engine-enabled"]');
        toggle.checked = false;
        toggle.dispatchEvent(new Event('change', { bubbles: true }));
        """)
        for _ in 0..<100 where settings.translationEnginePreferences.first?.enabled != false {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(settings.translationEnginePreferences.first?.enabled == false)

        let firstID = settings.translationEnginePreferences.first?.id
        _ = try await webView.evaluateJavaScript("""
        document.querySelector('[data-act="engine-down"]')?.click();
        """)
        for _ in 0..<100 where settings.translationEnginePreferences.first?.id == firstID {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(settings.translationEnginePreferences.first?.id != firstID)
        window.close()
    }

    @Test func addModelOpensTheNativeSecureEditor() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        environment.controller.openTranslationSettings()
        let window = try await waitForEnginesWindow(existing: existing)
        let webView = try #require(findWebView(in: window.contentView))
        let rendered = try await waitForBool(webView, script: """
        window.ZAFE_READY === true && !!document.querySelector('.engine-grid') &&
          !!document.querySelector('[data-act="model-add"]')
        """)
        try #require(rendered)

        _ = try await webView.evaluateJavaScript("document.querySelector('[data-act=\"model-add\"]')?.click();")
        let editor = try await waitForWindow(title: "添加翻译模型", existing: existing)
        #expect(editor.isVisible)
        editor.close()
        window.close()
    }

    @Test func credentialsButtonOpensTheNativeSecureEditor() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        environment.controller.openTranslationSettings()
        let window = try await waitForEnginesWindow(existing: existing)
        let webView = try #require(findWebView(in: window.contentView))
        let rendered = try await waitForBool(webView, script: "window.ZAFE_READY === true && document.querySelectorAll('.rail button').length >= 3")
        try #require(rendered)
        _ = try await webView.evaluateJavaScript("""
        [...document.querySelectorAll('.rail button')].find(button => button.textContent.includes('DeepL'))?.click();
        """)
        let hasCredentials = try await waitForBool(webView, script: "document.querySelector('[data-act=\"engine-credentials\"]') !== null")
        try #require(hasCredentials)
        _ = try await webView.evaluateJavaScript("document.querySelector('[data-act=\"engine-credentials\"]')?.click();")
        let editor = try await waitForWindow(title: "DeepL 凭据", existing: existing)
        #expect(editor.isVisible)
        editor.close()
        window.close()
    }

    private struct Environment {
        let root: URL
        let suite: String
        let defaults: UserDefaults
        let store: LibraryStore
        let controller: AppController
        let pasteboard: NSPasteboard

        @MainActor func cleanUp() {
            controller.stop()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func makeEnvironment() throws -> Environment {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZaFeWebEngines-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "ZaFeWebEngines-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = AppSettings(defaults: defaults)
        let store = try LibraryStore(directory: root, settings: settings, inMemory: true)
        let pasteboard = NSPasteboard(name: .init("ZaFeWebEngines-\(UUID().uuidString)"))
        let controller = AppController(store: store, settings: settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        store.clearNotice()
        return Environment(root: root, suite: suite, defaults: defaults, store: store,
                           controller: controller, pasteboard: pasteboard)
    }

    private func waitForEnginesWindow(existing: Set<ObjectIdentifier>) async throws -> NSWindow {
        for _ in 0..<120 {
            if let window = NSApp.windows.first(where: {
                $0.title == "翻译引擎管理" && !existing.contains(ObjectIdentifier($0))
            }) {
                return window
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw TestError.windowNotFound
    }

    private func waitForWindow(title: String, existing: Set<ObjectIdentifier>) async throws -> NSWindow {
        for _ in 0..<120 {
            if let window = NSApp.windows.first(where: {
                $0.title == title && !existing.contains(ObjectIdentifier($0))
            }) {
                return window
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw TestError.windowNotFound
    }

    private func findWebView(in view: NSView?) -> WKWebView? {
        guard let view else { return nil }
        if let webView = view as? WKWebView { return webView }
        for subview in view.subviews {
            if let webView = findWebView(in: subview) { return webView }
        }
        return nil
    }

    private func waitForBool(_ webView: WKWebView, script: String) async throws -> Bool {
        for _ in 0..<240 {
            if let value = try? await webView.evaluateJavaScript(script), (value as? Bool) == true {
                return true
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func writeDebugSnapshot(_ webView: WKWebView, name: String) async {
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

    enum TestError: Error {
        case windowNotFound
    }
}
