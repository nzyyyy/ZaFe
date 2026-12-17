import AppKit
import WebKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WebEnginesTests {
    @Test func snapshotMapsEngineOrderAndStatus() throws {
        let environment = try WebTestEnvironment()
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
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let settings = environment.store.settings
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        environment.controller.openTranslationSettings()
        let window = try await waitForEnginesWindow(existing: existing)
        let webView = try #require(findWebView(in: window.contentView))

        let rendered = try await waitForBool(webView, attempts: 240, script: "document.querySelectorAll('.engine-entry').length >= 3")
        #expect(rendered)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        _ = try await webView.evaluateJavaScript("document.getAnimations().forEach(animation=>animation.finish())")
        await writeDebugSnapshot(webView, name: "zafe-web-engines")

        _ = try await webView.evaluateJavaScript("""
        document.querySelector('.engine-entry').click();
        """)
        try #require(try await waitForBool(webView, script: "!!document.querySelector('[data-field=engine-enabled]')"))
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
        try #require(try await waitForBool(webView, script: "document.querySelector('[data-act=engine-up]')?.disabled === false"))
        _ = try await webView.evaluateJavaScript("document.querySelector('nav button').click()")
        #expect(try await waitForBool(webView, script: "document.querySelectorAll('.engine-entry')[1]?.textContent.includes('未启用')"))
        window.close()
    }

    @Test func addModelOpensTheNativeSecureEditor() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        environment.controller.openTranslationSettings()
        let window = try await waitForEnginesWindow(existing: existing)
        let webView = try #require(findWebView(in: window.contentView))
        let rendered = try await waitForBool(webView, attempts: 240, script: """
        window.ZAFE_READY === true && !!document.querySelector('.settings-engines') &&
          !!document.querySelector('[data-act="model-add"]')
        """)
        try #require(rendered)

        _ = try await webView.evaluateJavaScript("document.querySelector('[data-act=\"model-add\"]')?.click();")
        try #require(try await waitForBool(webView, script: "!!document.querySelector('[data-page=addModel]')"))
        #expect(window.contentView?.subviews.contains { $0 is PanelHostingView<TranslationModelEditor> } == true)
        #expect(!NSApp.windows.contains { $0.title == "添加翻译模型" && $0.isVisible })
        let settings = try #require(environment.controller.windows.settingsWeb)
        settings.editorChanged(true)
        window.performClose(nil)
        let sheet = try #require(window.attachedSheet)
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        #expect(window.isVisible)
        #expect(window.contentView?.subviews.contains { $0 is PanelHostingView<TranslationModelEditor> } == true)
        settings.editorChanged(false)
        _ = try await webView.evaluateJavaScript("document.querySelector('nav button').click()")
        #expect(try await waitForBool(webView, script: "!!document.querySelector('.settings-engines')"))
        #expect(window.contentView?.subviews.contains { $0 is PanelHostingView<TranslationModelEditor> } == false)
        window.close()
    }

    @Test func credentialsButtonOpensTheNativeSecureEditor() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        environment.controller.openTranslationSettings()
        let window = try await waitForEnginesWindow(existing: existing)
        let webView = try #require(findWebView(in: window.contentView))
        let rendered = try await waitForBool(webView, attempts: 240, script: "window.ZAFE_READY === true && document.querySelectorAll('.engine-entry').length >= 3")
        try #require(rendered)
        _ = try await webView.evaluateJavaScript("""
        [...document.querySelectorAll('.engine-entry')].find(item=>item.textContent.includes('DeepL')).click();
        """)
        let hasCredentials = try await waitForBool(webView, attempts: 240, script: "document.querySelector('[data-act=\"engine-credentials\"]') !== null")
        try #require(hasCredentials)
        _ = try await webView.evaluateJavaScript("document.querySelector('[data-act=\"engine-credentials\"]')?.click();")
        try #require(try await waitForBool(webView, script: "!!document.querySelector('[data-page=credentials]')"))
        #expect(window.contentView?.subviews.contains { $0 is PanelHostingView<TranslationEngineDetail> } == true)
        #expect(!NSApp.windows.contains { $0.title == "DeepL 凭据" && $0.isVisible })
        window.close()
    }

    private func waitForEnginesWindow(existing: Set<ObjectIdentifier>) async throws -> NSWindow {
        for _ in 0..<120 {
            if let window = NSApp.windows.first(where: {
                $0.title == "设置" && !existing.contains(ObjectIdentifier($0))
            }) {
                return window
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw TestError.windowNotFound
    }

    enum TestError: Error {
        case windowNotFound
    }
}
