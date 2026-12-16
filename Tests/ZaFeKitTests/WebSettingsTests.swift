import AppKit
import WebKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WebSettingsTests {
    @Test func settingsSnapshotMapsRealPreferences() throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let controller = environment.controller
        controller.settings.historyDays = 45
        controller.settings.historyCount = 2_000
        controller.settings.historyMegabytes = 500
        controller.settings.workspaceTheme = .paper
        controller.settings.workspaceLayout = .dual
        controller.settings.smartSelectionEnabled = false
        controller.clipboard.stop()

        let snapshot = WebSettingsSnapshotBuilder.make(controller: controller, tab: "history")
        #expect(snapshot.tab == "history")
        #expect(snapshot.theme == "paper")
        #expect(snapshot.layout == "dual")
        #expect(snapshot.historyDays == 45)
        #expect(snapshot.historyCount == 2_000)
        #expect(snapshot.historyMegabytes == 500)
        #expect(snapshot.smartSelection == false)
        #expect(snapshot.hotkeys.count == HotKeyAction.allCases.count)
        #expect(snapshot.hotkeys.contains { $0.action == HotKeyAction.quickPanel.rawValue && !$0.label.isEmpty })
    }

    @Test func settingsPanelSwitchesTabsAndAppliesPreferences() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        environment.controller.showSettings()
        let window = try await waitForWindow(existing: existing)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let webView = try #require(findWebView(in: window.contentView))

        let general = try await waitForBool(webView, script: "document.body.textContent.includes('通用')")
        #expect(general)
        #expect(try await waitForBool(webView, script: "document.querySelector('[data-field=autoPinNotes]')?.checked === true"))
        _ = try await webView.evaluateJavaScript("document.querySelector('[data-field=autoPinNotes]').click()")
        for _ in 0..<100 where environment.controller.settings.autoPinNotes {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!AppSettings(defaults: environment.defaults).autoPinNotes)
        #expect(!WebSettingsSnapshotBuilder.make(controller: environment.controller, tab: "general").autoPinNotes)
        await writeDebugSnapshot(webView, name: "zafe-web-settings-general")

        _ = try await webView.evaluateJavaScript("""
        [...document.querySelectorAll('[data-act="settings-tab"]')]
          .find(button => button.textContent.includes('外观'))?.click();
        """)
        let hasTheme = try await waitForBool(webView, script: "document.querySelector('[data-field=\"theme\"]') !== null")
        #expect(hasTheme)
        let appearanceSliders = try await webView.evaluateJavaScript("document.querySelectorAll('.setting-group input[type=range]').length")
        #expect(appearanceSliders as? Int == 0)
        _ = try await webView.evaluateJavaScript("""
        const theme = document.querySelector('[data-field="theme"]');
        theme.value = 'paper';
        theme.dispatchEvent(new Event('change', { bubbles: true }));
        const layout = document.querySelector('[data-field="layout"]');
        if ([...layout.options].map(option => option.value).join(',') !== 'columns,dual') throw new Error('Unexpected layouts');
        layout.value = 'dual';
        layout.dispatchEvent(new Event('change', { bubbles: true }));
        """)
        for _ in 0..<100 where environment.controller.settings.workspaceTheme != .paper {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(environment.controller.settings.workspaceTheme == .paper)
        #expect(environment.controller.settings.workspaceLayout == .dual)
        let themeApplied = try await waitForBool(webView, script: "document.documentElement.dataset.theme === 'paper'")
        #expect(themeApplied)
        await writeDebugSnapshot(webView, name: "zafe-web-settings-appearance")

        _ = try await webView.evaluateJavaScript("""
        [...document.querySelectorAll('[data-act="settings-tab"]')]
          .find(button => button.textContent.includes('剪贴板历史'))?.click();
        """)
        let hasDays = try await waitForBool(webView, script: "document.querySelector('[data-field=\"historyDays\"]') !== null")
        #expect(hasDays)
        #expect(!environment.controller.settings.automaticImageOCR)
        _ = try await webView.evaluateJavaScript("document.querySelector('[data-field=automaticImageOCR]').click()")
        for _ in 0..<100 where !environment.controller.settings.automaticImageOCR {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(AppSettings(defaults: environment.defaults).automaticImageOCR)
        #expect(try await waitForBool(webView, script: "document.querySelector('[data-act=backfill-images]')?.disabled === true"))
        _ = try await webView.evaluateJavaScript("""
        document.querySelector('[data-field="historyDays"]').value = '45';
        document.querySelector('[data-field="historyCount"]').value = '2000';
        document.querySelector('[data-field="historyMegabytes"]').value = '500';
        document.querySelector('[data-act="apply-history"]').click();
        """)
        for _ in 0..<100 where environment.controller.settings.historyDays != 45 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(environment.controller.settings.historyDays == 45)
        #expect(environment.controller.settings.historyCount == 2_000)
        #expect(environment.controller.settings.historyMegabytes == 500)
    }

    @Test func recordsAWebHotKey() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        environment.controller.showSettings()
        let window = try await waitForWindow(existing: existing)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let webView = try #require(findWebView(in: window.contentView))
        #expect(try await waitForBool(webView, script: "document.querySelector('[data-act=\"record-hotkey\"]') !== null"))

        _ = try await webView.evaluateJavaScript("""
        document.querySelector('[data-act="record-hotkey"]').click();
        document.dispatchEvent(new KeyboardEvent('keydown', {
          key: 'F12', code: 'F12', ctrlKey: true, altKey: true, shiftKey: true, bubbles: true
        }));
        """)
        for _ in 0..<100 where environment.controller.settings.hotKeyLabel != "⌃⌥⇧F12" {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(environment.controller.settings.hotKeyLabel == "⌃⌥⇧F12")
    }

    @Test func opensWebTranslationEnginesWindow() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        environment.controller.openTranslationSettings()
        let window = try #require(NSApp.windows.first {
            $0.title == "翻译引擎管理" && !existing.contains(ObjectIdentifier($0))
        })
        #expect(window.isVisible)
        let webView = try #require(findWebView(in: window.contentView))
        let rendered = try await waitForBool(webView, script: "document.querySelector('.engine-window') !== null")
        #expect(rendered)
        window.close()
    }

    private func waitForWindow(existing: Set<ObjectIdentifier>) async throws -> NSWindow {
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
