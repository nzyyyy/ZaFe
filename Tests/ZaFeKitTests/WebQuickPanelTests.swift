import AppKit
import WebKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WebQuickPanelTests {
    @Test func noteAutoPinRespectsPreferenceAndManualPin() throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let controller = environment.controller
        controller.settings.autoPinNotes = false
        controller.newNote()
        let note = try #require(controller.quickDetail)
        #expect(!controller.isPinned)
        controller.closeQuickDetail()
        controller.isPinned = true
        controller.showQuickDetail(note)
        #expect(controller.isPinned)
        controller.closeQuickDetail()
        controller.isPinned = false
        controller.settings.autoPinNotes = true
        controller.showQuickDetail(note)
        #expect(controller.isPinned)
    }

    @Test func quickSnapshotMapsFilterCountsAndAppearance() throws {
        let environment = try WebTestEnvironment()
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
        #expect(snapshot.pinned)
        #expect(snapshot.appearance)
        #expect(snapshot.theme == "paper")
        #expect(snapshot.records.count == 1)
        #expect(snapshot.records.first?.type == "note")
    }

    @Test func opensNativeNoteEditorWindow() throws {
        let environment = try WebTestEnvironment()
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

    @Test func returningFromDetailRestoresQuickListPositionAndRowWidth() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        for index in 0..<32 {
            _ = try environment.store.capture(.text("滚动记录 \(index)"))
        }
        environment.controller.toggleQuickPanel()
        let panel = try await waitForPanel(for: environment.controller)
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let view = try #require(findWebView(in: panel.contentView))
        try #require(try await waitForBool(view, script: "document.querySelectorAll('.record-row').length === 32"))
        let offset = try await view.evaluateJavaScript("""
        (() => {
          const list = document.querySelector('.rows');
          list.scrollTop = 350;
          document.querySelectorAll('.record-row')[9].click();
          return list.scrollTop;
        })()
        """) as? Int
        try #require(offset == 350)
        try #require(try await waitForBool(view, script: "!!document.querySelector('[data-act=quick-back]')"))
        _ = try await view.evaluateJavaScript("document.querySelector('[data-act=quick-back]').click()")
        #expect(try await waitForBool(view, script: """
        (() => {
          const row = document.querySelectorAll('.record-row')[9];
          if (document.querySelector('.record-row[aria-pressed]')) return false;
          return row && document.querySelector('.rows').scrollTop === 350 &&
            row.offsetWidth === row.parentElement.clientWidth &&
            getComputedStyle(row.querySelector('strong')).webkitUserSelect === 'none';
        })()
        """))
    }

    @Test func quickCopyLeavesListOpenAndConfirmsOnlySuccessfulWrites() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let controller = environment.controller
        let text = try environment.store.capture(.text("快捷复制全文"))
        let note = try #require(environment.store.newNote())
        controller.toggleQuickPanel()
        let panel = try await waitForPanel(for: controller)
        controller.isPinned = true
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let view = try #require(findWebView(in: panel.contentView))
        try #require(try await waitForBool(view, script: "document.querySelectorAll('.record-row + .quick-copy').length === 2"))
        let button = "document.querySelector('.record-row[data-kind=text] + .quick-copy')"
        #expect(try await waitForBool(view, script: """
        (() => {
          const copy = \(button);
          const row = copy.previousElementSibling;
          const time = row.querySelector('time').getBoundingClientRect();
          const hit = (x) => document.elementFromPoint(x, time.y + time.height / 2);
          return hit(time.x + time.width / 2)?.closest('.quick-copy') === copy &&
            hit(row.getBoundingClientRect().x + 50)?.closest('.record-row') === row;
        })()
        """))
        _ = try await view.evaluateJavaScript("\(button).click()")
        #expect(try await waitForBool(view, script: "\(button)?.title === '已复制'"))
        #expect(environment.pasteboard.string(forType: .string) == text.body)
        #expect(controller.quickDetail == nil)
        #expect(panel.isVisible)
        #expect(try await waitForBool(view, script: "\(button)?.title === '复制'"))
        let count = environment.pasteboard.changeCount
        controller.copyQuickRecord(note)
        #expect(environment.pasteboard.changeCount == count)
        #expect(controller.copiedRecordID == nil)
        environment.store.updateNote(note, title: "标题", body: "正文")
        controller.copyQuickRecord(note)
        #expect(environment.pasteboard.string(forType: .string) == "正文")
        #expect(controller.copiedRecordID == note.id)
    }

    @Test func quickPanelRendersRealRecordsAndSavesSimpleNote() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let note = try #require(environment.store.newNote())
        environment.store.updateNote(note, title: "快捷便签", body: "快捷正文")
        _ = try environment.store.capture(.text("快捷列表文本"))

        environment.controller.quickFilter = .all
        environment.controller.toggleQuickPanel()

        let panel = try await waitForPanel(for: environment.controller)
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let webView = try #require(findWebView(in: panel.contentView))

        let hasText = try await waitForBool(webView, attempts: 240, script: "document.body.textContent.includes('快捷列表文本')")
        #expect(hasText)
        let hasNote = try await waitForBool(webView, attempts: 240, script: "document.body.textContent.includes('快捷便签')")
        #expect(hasNote)
        #expect(try await waitForBool(webView, script: """
          [...document.querySelectorAll('.quick-filter button')].map(b=>b.dataset.value).join(',') === 'all,text,image,file,note,star' &&
          !document.querySelector('.list-title') && document.querySelector('.quick-count')?.textContent === '2 项'
        """))
        try await checkWorkspaceContextMenu(webView)
        await writeDebugSnapshot(webView, name: "zafe-web-quick-list")

        _ = try await webView.evaluateJavaScript("""
        [...document.querySelectorAll('.record-row')]
          .find(row => row.textContent.includes('快捷便签'))?.click();
        """)
        let title = try await waitForString(webView, attempts: 240, script: "document.querySelector('.note-title')?.value")
        #expect(title == "快捷便签")
        #expect(try await waitForBool(webView, script: "!!document.querySelector('[data-act=desktop-note] svg rect')"))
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
        let showsRetry = try await waitForBool(webView, attempts: 240, script: """
        document.querySelector('#quick-feedback')?.textContent.includes('测试保存失败') &&
          !!document.querySelector('[data-act="quick-notice-action"]')
        """)
        try #require(showsRetry)
        _ = try await webView.evaluateJavaScript("document.querySelector('[data-act=\"quick-notice-action\"]').click()")
        let retryClearsNotice = try await waitForBool(webView, attempts: 240, script: """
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
        let environment = try WebTestEnvironment()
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
        let ready = try await waitForBool(webView, attempts: 240, script: """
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
        #expect(try await waitForBool(webView, attempts: 240, script: """
        document.querySelector('[data-act="quick-filter"][data-value="star"]').getAttribute('aria-pressed') === 'true';
        """))

        controller.toggleQuickPanel()
        controller.toggleQuickPanel()
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        #expect(try await waitForBool(webView, attempts: 240, script: """
          document.activeElement === document.getElementById('app') &&
          document.querySelector('.quick-filter [data-value="all"]')?.getAttribute('aria-pressed') === 'true'
        """))
    }

    @Test func clearsQuickSearchAndUpdatesFocusedAppearanceWithoutListNavigation() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        _ = try environment.store.capture(.text("快捷列表"))
        let controller = environment.controller
        controller.isPinned = true
        controller.isAdjustingPanelAppearance = true
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        controller.toggleQuickPanel()
        controller.quickFilter = .text
        controller.quickQuery = "找不到"
        let panel = try #require(NSApp.windows.first {
            $0 is QuickPanel && !existing.contains(ObjectIdentifier($0))
        })
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let webView = try #require(findWebView(in: panel.contentView))
        let ready = try await waitForBool(webView, attempts: 240, script: """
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
        let restored = try await waitForBool(webView, attempts: 240, script: """
        document.querySelector('.record-row')?.textContent.includes('快捷列表') &&
          document.querySelector('[data-field="quickQuery"]').value === ''
        """)
        #expect(restored)
        #expect(controller.quickQuery.isEmpty)
        #expect(controller.quickFilter == .text)

        let permitsDefaultKeys = try await webView.evaluateJavaScript("""
        ['ArrowDown', 'Enter'].every(key => document.body.dispatchEvent(
          new KeyboardEvent('keydown', {key, bubbles: true, cancelable: true})
        ));
        """)
        #expect(permitsDefaultKeys as? Bool == true)
        #expect(controller.quickSelection == nil)

        controller.changeWorkspaceTheme(.paper)
        let themeApplied = try await waitForBool(webView, attempts: 240, script: """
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

    @Test func quickPanelShowsImageSearchAndClearsStaleResults() async throws {
        let env = try WebTestEnvironment()
        defer { env.cleanUp() }
        let image = try env.store.capture(.image(samplePNG()))
        let result = ImageOCRTests.sample
        env.controller.toggleQuickPanel()
        let panel = try await waitForPanel(for: env.controller)
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let view = try #require(findWebView(in: panel.contentView))
        try #require(try await waitForBool(view, script: "!!document.querySelector('.record-row')"))
        env.controller.quickQuery = "连接"
        try #require(try await waitForBool(view, script: "!document.querySelector('.record-row')"))
        env.store.saveOCR(image, result: result, layout: try result.encodedLayout())
        try #require(try await waitForBool(view, script: "document.querySelector('mark')?.textContent === '连接'"))
        _ = try await view.evaluateJavaScript("document.querySelector('.record-row').click()")
        try #require(try await waitForBool(view, script: "document.querySelector('.ocr-layer span')?.getBoundingClientRect().width > 0"))
        env.store.clearOCR()
        #expect(try await waitForBool(view, script: "!document.querySelector('.ocr-layer, .row-summary mark, [data-act=ocr-view]')"))
    }

    private func waitForPanel(for controller: AppController) async throws -> QuickPanel {
        for _ in 0..<240 {
            if let panel = NSApp.windows.first(where: { $0 is QuickPanel && $0.delegate === controller }) as? QuickPanel {
                return panel
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw TestError.panelNotFound
    }

    enum TestError: Error {
        case panelNotFound
    }
}
