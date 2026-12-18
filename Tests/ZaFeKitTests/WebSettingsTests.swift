import AppKit
import Carbon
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
        for _ in 0..<100 where environment.controller.settings.workspaceTheme != .paper || environment.controller.settings.workspaceLayout != .dual {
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

    @Test func settingsRoutesScreenshotBeforeWebKitAndTracksPopupMenus() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let controller = environment.controller
        let keys = controller.hotKey
        let modifiers = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        for key in [kVK_F18, kVK_F19, kVK_F20, kVK_F17] {
            let combo = HotKeyCombination(code: UInt32(key), modifiers: modifiers, label: "Test")
            if (try? keys.register(.screenshot, shortcut: combo)) != nil { break }
        }
        let combo = try #require(keys.registeredShortcut(for: .screenshot))
        var received: [HotKeyAction] = []
        keys.onPress = { received.append($0) }
        controller.showSettings()
        let window = try #require(controller.windows.settingsWindow)
        let web = try #require(findWebView(in: window.contentView))
        try #require(try await waitForBool(web, script: "window.ZaFeViews?.state.settingsInitialized"))
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(web)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: combo.flags,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "x",
            charactersIgnoringModifiers: "x", isARepeat: false, keyCode: UInt16(combo.code)))
        window.sendEvent(key)
        #expect(received == [.screenshot])
        let menu = NSMenu()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        #expect(controller.captureTools.trackingMenu === menu)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        #expect(controller.captureTools.trackingMenu == nil)
        window.orderOut(nil)
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        #expect(controller.captureTools.trackingMenu == nil)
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

    @Test func opensEnginesInSettings() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        environment.controller.openTranslationSettings()
        let window = try #require(NSApp.windows.first {
            $0.title == "设置" && !existing.contains(ObjectIdentifier($0))
        })
        #expect(window.isVisible)
        let webView = try #require(findWebView(in: window.contentView))
        let rendered = try await waitForBool(webView, script: "document.querySelector('.settings-engines') !== null")
        #expect(rendered)
        window.close()
    }

    @Test func annotationNavigationStaysInOneWindow() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let controller = environment.controller
        controller.showSettings()
        let window = try #require(controller.windows.settingsWindow)
        window.setContentSize(window.contentMinSize)
        let view = try #require(findWebView(in: window.contentView))
        try #require(try await waitForBool(view, script: "window.ZaFeViews?.state.settingsInitialized"))
        func visit(_ page: String) async throws {
            _ = try await view.evaluateJavaScript("document.querySelector('[data-act=settings-tab][data-value=\(page)]').click()")
            try #require(try await waitForBool(view, script: "window.ZaFeViews.state.settingsTab === '\(page)'"))
        }
        try await visit("capture")
        try await visit("annotation")
        for page in ["tools", "style", "annotationGeneral", "behavior", "palette", "shortcuts"] {
            try await visit(page)
            #expect(try await waitForBool(view, script: """
            document.querySelectorAll('.rail').length===1 &&
            document.querySelector('.form-area').clientWidth>=450 &&
            !!document.querySelector('.form-area [data-field]') &&
            [...document.querySelectorAll('.form-area,.form-row,.settings-detail nav')].every(el=>el.scrollWidth<=el.clientWidth+1)
            """))
            if page == "tools" {
                _ = try await view.evaluateJavaScript("document.getAnimations().forEach(animation=>animation.finish())")
                await writeDebugSnapshot(view, name: "zafe-settings-tools")
                for theme in WorkspaceTheme.allCases {
                    controller.settings.workspaceTheme = theme
                    try #require(try await waitForBool(view, script: """
                    document.documentElement.dataset.theme === '\(theme.rawValue)' &&
                    [...document.querySelectorAll('.form-row strong')].every(el => el.offsetHeight < 30)
                    """))
                }
                _ = try await view.evaluateJavaScript("document.querySelector('.form-area').scrollTop=110")
                window.orderOut(nil)
                controller.showSettings()
                #expect(controller.windows.settingsWindow === window && window.isVisible)
                #expect(try await waitForBool(view, script: "document.querySelector('.form-area').scrollTop===110"))
            }
            try await visit("annotation")
        }
        try await visit("tools")
        #expect(try await waitForBool(view, script: "document.querySelector('.form-area').scrollTop===110"))
        #expect(window.contentView?.bounds.size == window.contentMinSize)
        let back = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "[",
            charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33))
        #expect(window.performKeyEquivalent(with: back))
        try #require(try await waitForBool(view, script: "window.ZaFeViews.state.settingsTab === 'annotation'"))
        try await visit("translate")
        try await visit("engines")
        #expect(try await waitForBool(view, script: "!!document.querySelector('.settings-engines')"))
        #expect(controller.windows.settingsWindow === window)
        window.performClose(nil)
        #expect(controller.windows.mainWindow == nil)
    }

    @Test(arguments: [false, true])
    func oneSettingsRequestRestoresWindowOrderAfterMenuDismissal(native: Bool) async throws {
        let environment = try WebTestEnvironment(nativeSettings: native)
        defer { environment.cleanUp() }
        let controller = environment.controller
        controller.showSettings()
        let window = try #require(controller.windows.settingsWindow)
        if !native {
            let view = try #require(findWebView(in: window.contentView))
            try #require(try await waitForBool(view, script: "window.ZaFeViews?.state.settingsInitialized"))
        }
        let other = NSWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        func isInFront() -> Bool {
            let numbers = NSWindow.windowNumbers(options: [])?.map(\.intValue) ?? []
            guard let settingsIndex = numbers.firstIndex(of: window.windowNumber),
                  let otherIndex = numbers.firstIndex(of: other.windowNumber) else { return false }
            return settingsIndex < otherIndex
        }
        other.orderFrontRegardless()
        controller.showSettings()
        #expect(isInFront())
        // Simulate the competing window becoming frontmost as menu tracking unwinds.
        other.makeKeyAndOrderFront(nil)
        other.orderFrontRegardless()
        #expect(!isInFront())
        try await Task.sleep(for: .milliseconds(450))
        #expect(isInFront())
        #expect(controller.windows.settingsWindow === window)
        controller.showSettings()
        window.close()
        try await Task.sleep(for: .milliseconds(350))
        #expect(!window.isVisible)
    }

    @Test func returningFromSettingsOpensOrReusesLibrary() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let controller = environment.controller
        controller.mainQuery = "保留搜索"
        for _ in 0..<2 {
            let previous = controller.windows.mainWindow
            previous?.orderOut(nil)
            controller.showSettings()
            let settings = try #require(controller.windows.settingsWindow)
            let view = try #require(findWebView(in: settings.contentView))
            try #require(try await waitForBool(view, script: "window.ZaFeViews?.state.settingsInitialized"))
            _ = try await view.evaluateJavaScript("document.querySelector('[data-act=close-settings]').click()")
            for _ in 0..<200 where settings.isVisible { try await Task.sleep(for: .milliseconds(25)) }
            let library = try #require(controller.windows.mainWindow)
            #expect(library.isVisible && library.alphaValue == 1 && !settings.isVisible)
            if let previous { #expect(library === previous) }
            #expect(controller.mainQuery == "保留搜索")
        }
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
