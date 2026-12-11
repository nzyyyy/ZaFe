import AppKit
import WebKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WebSettingsTests {
    @Test func settingsSnapshotMapsRealPreferences() throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let controller = environment.controller
        controller.settings.historyDays = 45
        controller.settings.historyCount = 2_000
        controller.settings.historyMegabytes = 500
        controller.settings.workspaceTheme = .paper
        controller.settings.workspaceLayout = .stack
        controller.settings.quickPanelTransparency = 0.4
        controller.settings.smartSelectionEnabled = false
        controller.clipboard.stop()

        let snapshot = WebSettingsSnapshotBuilder.make(controller: controller, tab: "history")
        #expect(snapshot.tab == "history")
        #expect(snapshot.theme == "paper")
        #expect(snapshot.layout == "stack")
        #expect(snapshot.transparency == 40)
        #expect(snapshot.historyDays == 45)
        #expect(snapshot.historyCount == 2_000)
        #expect(snapshot.historyMegabytes == 500)
        #expect(snapshot.smartSelection == false)
        #expect(snapshot.hotkeys.count == HotKeyAction.allCases.count)
        #expect(snapshot.hotkeys.contains { $0.action == HotKeyAction.quickPanel.rawValue && !$0.label.isEmpty })
    }

    @Test func settingsPanelSwitchesTabsAndAppliesPreferences() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        environment.controller.showSettings()
        let window = try await waitForWindow(existing: existing)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let webView = try #require(findWebView(in: window.contentView))

        let general = try await waitForBool(webView, script: "document.body.textContent.includes('通用')")
        #expect(general)
        await writeDebugSnapshot(webView, name: "zafe-web-settings-general")

        _ = try await webView.evaluateJavaScript("""
        [...document.querySelectorAll('[data-act="settings-tab"]')]
          .find(button => button.textContent.includes('外观'))?.click();
        """)
        let hasTheme = try await waitForBool(webView, script: "document.querySelector('[data-field=\"theme\"]') !== null")
        #expect(hasTheme)
        _ = try await webView.evaluateJavaScript("""
        const theme = document.querySelector('[data-field="theme"]');
        theme.value = 'paper';
        theme.dispatchEvent(new Event('change', { bubbles: true }));
        const layout = document.querySelector('[data-field="layout"]');
        layout.value = 'stack';
        layout.dispatchEvent(new Event('change', { bubbles: true }));
        """)
        for _ in 0..<100 where environment.controller.settings.workspaceTheme != .paper {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(environment.controller.settings.workspaceTheme == .paper)
        #expect(environment.controller.settings.workspaceLayout == .stack)
        _ = try await webView.evaluateJavaScript("""
        window.settingsSlider = document.querySelector('[data-field="transparency"]');
        window.settingsSlider.focus();
        """)
        environment.controller.settings.quickPanelTransparency = 0.42
        let sliderRetained = try await waitForBool(webView, script: """
        window.settingsSlider === document.querySelector('[data-field="transparency"]') &&
          document.activeElement === window.settingsSlider &&
          window.settingsSlider.value === '42' &&
          document.querySelector('#transparency-value').textContent === '42%';
        """)
        #expect(sliderRetained)
        let themeApplied = try await waitForBool(webView, script: "document.documentElement.dataset.theme === 'paper'")
        #expect(themeApplied)
        await writeDebugSnapshot(webView, name: "zafe-web-settings-appearance")

        _ = try await webView.evaluateJavaScript("""
        [...document.querySelectorAll('[data-act="settings-tab"]')]
          .find(button => button.textContent.includes('剪贴板历史'))?.click();
        """)
        let hasDays = try await waitForBool(webView, script: "document.querySelector('[data-field=\"historyDays\"]') !== null")
        #expect(hasDays)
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
        let environment = try makeEnvironment()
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
        let environment = try makeEnvironment()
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
            .appendingPathComponent("ZaFeWebSettings-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "ZaFeWebSettings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = AppSettings(defaults: defaults)
        let store = try LibraryStore(directory: root, settings: settings, inMemory: true)
        let pasteboard = NSPasteboard(name: .init("ZaFeWebSettings-\(UUID().uuidString)"))
        let controller = AppController(store: store, settings: settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        store.clearNotice()
        return Environment(root: root, suite: suite, defaults: defaults, store: store,
                           controller: controller, pasteboard: pasteboard)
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

    private func findWebView(in view: NSView?) -> WKWebView? {
        guard let view else { return nil }
        if let webView = view as? WKWebView { return webView }
        for subview in view.subviews {
            if let webView = findWebView(in: subview) { return webView }
        }
        return nil
    }

    private func waitForString(_ webView: WKWebView, script: String) async throws -> String? {
        for _ in 0..<120 {
            if let value = try? await webView.evaluateJavaScript(script),
               let string = value as? String, !string.isEmpty {
                return string
            }
            try await Task.sleep(for: .milliseconds(50))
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
