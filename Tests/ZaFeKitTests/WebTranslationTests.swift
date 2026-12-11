import AppKit
import WebKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WebTranslationTests {
    @Test func translationSnapshotMapsModelAndEngines() throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let translation = environment.controller.translation
        translation.model.text = "Hello world"
        translation.model.target = .language(Locale.Language(identifier: "zh-Hans"))
        translation.isPinned = true

        let snapshot = WebTranslationSnapshotBuilder.make(translation)
        #expect(snapshot.text == "Hello world")
        #expect(snapshot.mode == "input")
        #expect(snapshot.targetLabel == "简体中文")
        #expect(snapshot.sourceLabel == "自动识别")
        #expect(snapshot.pinned)
        #expect(snapshot.canTranslate)
        #expect(!snapshot.engines.isEmpty)
        #expect(snapshot.engines.allSatisfy { !$0.id.isEmpty && !$0.title.isEmpty })
    }

    @Test func translationPanelRendersAndSavesSourceText() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let translation = environment.controller.translation
        translation.open(.input, from: nil, menuAnchor: nil)

        let window = try await waitForWindow()
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let webView = try #require(findWebView(in: window.contentView))

        let ready = try await waitForBool(webView, script: "document.querySelector('[data-field=\"translationText\"]') !== null")
        #expect(ready)
        let cardsReady = try await waitForBool(webView, script: "document.querySelectorAll('.engine-card').length > 0")
        #expect(cardsReady)
        let engineCount = try? await webView.evaluateJavaScript("document.querySelectorAll('.engine-card').length")
        #expect((engineCount as? NSNumber)?.intValue ?? 0 > 0)
        await writeDebugSnapshot(webView, name: "zafe-web-translation")

        _ = try await webView.evaluateJavaScript("""
        const source = document.querySelector('[data-field="translationText"]');
        source.value = 'Strength through adversity';
        source.dispatchEvent(new Event('input', { bubbles: true }));
        """)
        for _ in 0..<100 where translation.model.text != "Strength through adversity" {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(translation.model.text == "Strength through adversity")
        let editorRetained = try await webView.evaluateJavaScript("""
        (() => {
          const source = document.querySelector('[data-field="translationText"]');
          const card = document.querySelector('.engine-card');
          const engine = card.querySelector('[data-act="translate-engine"]').dataset.value;
          source.focus();
          source.value = '正在输入';
          source.setSelectionRange(1, 2);
          window.ZaFeApp.applyTranslationSnapshot({
            mode: 'input', text: 'Strength through adversity', canTranslate: true,
            engines: [{id: engine, title: '引擎', tag: 'T', state: 'running', expanded: true}]
          });
          return document.activeElement === source && source.value === '正在输入' &&
            source.selectionStart === 1 && source.selectionEnd === 2 &&
            document.querySelector('.engine-card') === card && !!card.querySelector('.engine-result');
        })();
        """)
        #expect(editorRetained as? Bool == true)
        let permissions = try await webView.evaluateJavaScript("""
        document.querySelector('[data-field="translationText"]').focus();
        window.ZaFeApp.applyTranslationSnapshot({mode: 'selection', issue: 'accessibility'});
        !!document.querySelector('[data-act="translate-accessibility"]') &&
          !document.querySelector('[data-act="translate-permission"]');
        """)
        #expect(permissions as? Bool == true)
        translation.dismiss(returnFocus: false)
    }

    @Test func switchingModeKeepsTheWindowFrame() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        #expect(environment.pasteboard.setString("Clipboard text", forType: .string))
        let translation = environment.controller.translation
        translation.isPinned = true
        let existingWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        translation.open(.input, from: nil, menuAnchor: nil)

        let window = try #require(NSApp.windows.first {
            $0.title == "ZaFe 翻译" && !existingWindows.contains(ObjectIdentifier($0))
        })
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let frame = window.frame
        let webView = try #require(findWebView(in: window.contentView))
        for mode in ["clipboard", "input", "clipboard"] {
            let button = "document.querySelector('[data-act=\"translate-mode\"][data-value=\"\(mode)\"]')"
            try #require(try await waitForBool(webView, script: "!!\(button)"))
            _ = try await webView.evaluateJavaScript("\(button).click()")
            try #require(try await waitForBool(webView, script: "\(button).getAttribute('aria-pressed') === 'true'"))
            #expect(window.frame == frame)
        }
        #expect(translation.model.text == "Clipboard text")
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
            .appendingPathComponent("ZaFeWebTranslation-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "ZaFeWebTranslation-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = AppSettings(defaults: defaults)
        let store = try LibraryStore(directory: root, settings: settings, inMemory: true)
        let pasteboard = NSPasteboard(name: .init("ZaFeWebTranslation-\(UUID().uuidString)"))
        let controller = AppController(store: store, settings: settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        store.clearNotice()
        return Environment(root: root, suite: suite, defaults: defaults, store: store,
                           controller: controller, pasteboard: pasteboard)
    }

    private func waitForWindow() async throws -> NSWindow {
        for _ in 0..<120 {
            if let window = NSApp.windows.first(where: { $0.title == "ZaFe 翻译" }) {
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
        for _ in 0..<120 {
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
