import AppKit
import WebKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WebQuickPanelTests {
    @Test func quickSnapshotMapsFilterCountsAndAppearance() throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        _ = try environment.store.capture(.text("alpha"))
        let note = try #require(environment.store.newNote())
        environment.store.updateNote(note, title: "note", body: "body")

        let controller = environment.controller
        controller.quickFilter = .notes
        controller.quickQuery = ""
        controller.quickSelection = note.id
        controller.isPinned = true
        controller.isAdjustingPanelAppearance = true
        controller.settings.workspaceTheme = .paper

        let snapshot = WebQuickSnapshotBuilder.make(controller: controller)
        #expect(snapshot.filter == "note")
        #expect(snapshot.selection == note.id.uuidString)
        #expect(snapshot.counts?["note"] == 1)
        #expect(snapshot.pinned)
        #expect(snapshot.appearance)
        #expect(snapshot.theme == "paper")
        #expect(snapshot.records.count == 1)
        #expect(snapshot.records.first?.type == "note")
    }

    @Test func opensNativeNoteEditorWindow() throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let note = try #require(environment.store.newNote())
        environment.store.updateNote(note, title: "富便签", body: "正文")

        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        environment.controller.openNoteEditor(note)
        let window = try #require(NSApp.windows.first {
            $0.title == "富便签" && !existing.contains(ObjectIdentifier($0))
        })
        #expect(window.isVisible)
        window.close()
    }

    @Test func quickPanelRendersRealRecordsAndSavesSimpleNote() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let note = try #require(environment.store.newNote())
        environment.store.updateNote(note, title: "快捷便签", body: "快捷正文")
        _ = try environment.store.capture(.text("快捷列表文本"))

        environment.controller.quickFilter = .all
        environment.controller.toggleQuickPanel()

        let panel = try await waitForPanel(for: environment.controller)
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let webView = try #require(findWebView(in: panel.contentView))

        let hasText = try await waitForBool(webView, script: "document.body.textContent.includes('快捷列表文本')")
        #expect(hasText)
        let hasNote = try await waitForBool(webView, script: "document.body.textContent.includes('快捷便签')")
        #expect(hasNote)
        await writeDebugSnapshot(webView, name: "zafe-web-quick-list")

        _ = try await webView.evaluateJavaScript("""
        [...document.querySelectorAll('.record-row')]
          .find(row => row.textContent.includes('快捷便签'))?.click();
        """)
        let title = try await waitForString(webView, script: "document.querySelector('.note-title')?.value")
        #expect(title == "快捷便签")
        await writeDebugSnapshot(webView, name: "zafe-web-quick-detail")

        _ = try await webView.evaluateJavaScript("""
        const body = document.querySelector('[data-field="note-body"]');
        body.value = '快捷更新正文';
        body.dispatchEvent(new Event('input', { bubbles: true }));
        body.dispatchEvent(new Event('blur', { bubbles: true }));
        """)
        for _ in 0..<100 where note.body != "快捷更新正文" {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(note.body == "快捷更新正文")

        environment.store.notify("测试保存失败", action: .retrySave)
        let showsRetry = try await waitForBool(webView, script: """
        document.querySelector('#quick-feedback')?.textContent.includes('测试保存失败') &&
          !!document.querySelector('[data-act="quick-notice-action"]')
        """)
        try #require(showsRetry)
        _ = try await webView.evaluateJavaScript("document.querySelector('[data-act=\"quick-notice-action\"]').click()")
        let retryClearsNotice = try await waitForBool(webView, script: """
        !document.querySelector('#quick-feedback')?.textContent.includes('测试保存失败')
        """)
        #expect(retryClearsNotice)

        let snapshot = WebQuickSnapshotBuilder.make(controller: environment.controller)
        let payload = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
        let showsPermission = try await webView.callAsyncJavaScript("""
        window.ZaFeApp.applyQuickSnapshot({...snapshot, clipboard: 'waiting'});
        return !!document.querySelector('#quick-feedback [data-act="clipboard-ready"]') &&
          !!document.querySelector('#quick-feedback [data-act="permission"]');
        """, arguments: ["snapshot": payload], contentWorld: .page)
        #expect(showsPermission as? Bool == true)
    }

    @Test func firstPresentationWaitsForRecordsAndMouseDoesNotFocusFilters() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let controller = environment.controller
        controller.isPinned = true
        _ = try environment.store.capture(.text("首屏记录"))
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))

        controller.toggleQuickPanel()
        let panel = try #require(NSApp.windows.first {
            $0 is QuickPanel && !existing.contains(ObjectIdentifier($0))
        })
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        #expect(panel.alphaValue == 0)
        #expect(panel.ignoresMouseEvents)
        controller.toggleQuickPanel()
        #expect(!panel.isVisible)
        controller.toggleQuickPanel()
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))

        let webView = try #require(findWebView(in: panel.contentView))
        let ready = try await waitForBool(webView, script: """
        document.querySelector('.record-row')?.textContent.includes('首屏记录') &&
          document.activeElement === document.getElementById('app');
        """)
        #expect(ready)
        for _ in 0..<100 where panel.ignoresMouseEvents {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(panel.alphaValue == 1)
        #expect(!panel.ignoresMouseEvents)

        let dragPoints = try await webView.evaluateJavaScript("""
        [...document.querySelectorAll('.titlebar > .space, .titlebar button')].map(element => {
          const rect = element.getBoundingClientRect();
          return [rect.x + rect.width / 2, rect.y + rect.height / 2];
        })
        """)
        let points = try #require(dragPoints as? [[Double]])
        let quickPanel = try #require(panel as? QuickPanel)
        let content = try #require(panel.contentView)
        let windowPoints = points.map {
            content.convert(CGPoint(x: $0[0], y: content.bounds.height - $0[1]), to: nil)
        }
        let dragPoint = try #require(windowPoints.first)
        for _ in 0..<50 where !quickPanel.isInTitlebarDragRegion(dragPoint) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(quickPanel.isInTitlebarDragRegion(dragPoint))
        #expect(windowPoints.count > 1)
        #expect(windowPoints.dropFirst().allSatisfy { !quickPanel.isInTitlebarDragRegion($0) })

        let neutralOnMouse = try await webView.evaluateJavaScript("""
        (() => {
          const button = document.querySelector('[data-act="quick-filter"][data-value="star"]');
          button.focus();
          const down = new MouseEvent('mousedown', {button: 0, bubbles: true, cancelable: true});
          button.dispatchEvent(down);
          const anchor = document.getElementById('app');
          const row = document.querySelector('.record-row');
          const dragDown = new MouseEvent('mousedown', {button: 0, bubbles: true, cancelable: true});
          row.dispatchEvent(dragDown);
          button.dispatchEvent(new MouseEvent('click', {detail: 1, bubbles: true, cancelable: true}));
          return down.defaultPrevented && !dragDown.defaultPrevented && document.activeElement === anchor &&
            getComputedStyle(anchor).outlineStyle === 'none';
        })();
        """)
        #expect(neutralOnMouse as? Bool == true)
        #expect(try await waitForBool(webView, script: """
        document.querySelector('[data-act="quick-filter"][data-value="star"]').getAttribute('aria-pressed') === 'true';
        """))

        controller.toggleQuickPanel()
        controller.toggleQuickPanel()
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        #expect(try await waitForBool(webView, script: "document.activeElement === document.getElementById('app')"))
    }

    @Test func clearsQuickSearchAndUpdatesFocusedAppearanceWithoutListNavigation() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        _ = try environment.store.capture(.text("快捷列表"))
        let controller = environment.controller
        controller.quickFilter = .clipboard
        controller.quickQuery = "找不到"
        controller.isPinned = true
        controller.isAdjustingPanelAppearance = true
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        controller.toggleQuickPanel()
        let panel = try #require(NSApp.windows.first {
            $0 is QuickPanel && !existing.contains(ObjectIdentifier($0))
        })
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let webView = try #require(findWebView(in: panel.contentView))
        let ready = try await waitForBool(webView, script: """
        !!document.querySelector('[data-act="clear-search"]') &&
          !!document.querySelector('#quick-controls [aria-haspopup="menu"]')
        """)
        try #require(ready)
        let compact = try await webView.evaluateJavaScript("""
        document.querySelector('#quick-controls').getBoundingClientRect().height <= 40 &&
          !document.querySelector('#quick-controls input[type=range], #quick-controls select')
        """)
        #expect(compact as? Bool == true)
        _ = try await webView.evaluateJavaScript("document.querySelector('[data-act=\"clear-search\"]').click()")
        let restored = try await waitForBool(webView, script: """
        document.querySelector('.record-row')?.textContent.includes('快捷列表') &&
          document.querySelector('[data-field="quickQuery"]').value === ''
        """)
        #expect(restored)
        #expect(controller.quickQuery.isEmpty)
        #expect(controller.quickFilter == .clipboard)

        let permitsDefaultKeys = try await webView.evaluateJavaScript("""
        ['ArrowDown', 'Enter'].every(key => document.body.dispatchEvent(
          new KeyboardEvent('keydown', {key, bubbles: true, cancelable: true})
        ));
        """)
        #expect(permitsDefaultKeys as? Bool == true)
        #expect(controller.quickSelection == nil)

        controller.changeWorkspaceTheme(.paper)
        let themeApplied = try await waitForBool(webView, script: """
        document.documentElement.dataset.theme === 'paper' &&
          document.querySelector('[data-act="quick-theme-menu"]').textContent.includes('暖纸')
        """)
        #expect(themeApplied)
    }

    @Test func themeMenuUsesTheAvailableSpaceOnItsDisplay() {
        let screen = CGRect(x: -800, y: 30, width: 800, height: 560)
        let size = CGSize(width: 140, height: 220)
        let top = CGRect(x: -88, y: 520, width: 84, height: 28)
        let bottom = CGRect(x: -795, y: 56, width: 84, height: 28)
        #expect(WebQuickPanelController.themeMenuOrigin(anchor: top, menuSize: size, visibleFrame: screen)
                == CGPoint(x: -144, y: 516))
        #expect(WebQuickPanelController.themeMenuOrigin(anchor: bottom, menuSize: size, visibleFrame: screen)
                == CGPoint(x: -800, y: 308))
        let right = top.offsetBy(dx: 12, dy: 0)
        #expect(WebQuickPanelController.themeMenuOrigin(anchor: right, menuSize: size, visibleFrame: screen).x == -140)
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
            .appendingPathComponent("ZaFeWebQuick-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "ZaFeWebQuick-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = AppSettings(defaults: defaults)
        let store = try LibraryStore(directory: root, settings: settings, inMemory: true)
        let pasteboard = NSPasteboard(name: .init("ZaFeWebQuick-\(UUID().uuidString)"))
        let controller = AppController(store: store, settings: settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        store.clearNotice()
        return Environment(root: root, suite: suite, defaults: defaults, store: store,
                           controller: controller, pasteboard: pasteboard)
    }

    private func waitForPanel(for controller: AppController) async throws -> QuickPanel {
        for _ in 0..<120 {
            if let panel = NSApp.windows.first(where: { $0 is QuickPanel && $0.delegate === controller }) as? QuickPanel {
                return panel
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw TestError.panelNotFound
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
        for _ in 0..<240 {
            if let value = try? await webView.evaluateJavaScript(script),
               let string = value as? String, !string.isEmpty {
                return string
            }
            try await Task.sleep(for: .milliseconds(50))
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
        case panelNotFound
    }
}
