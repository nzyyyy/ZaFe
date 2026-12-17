import AppKit
import WebKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WebLibraryIntegrationTests {
    @Test func recordMenuTracksKindFavoriteAndDeletion() throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let text = try environment.store.capture(.text("菜单测试"), favorite: true)
        let menu = WebRecordMenu()
        let items = menu.makeMenu(for: text).items
        #expect(items.compactMap { $0.representedObject as? String } == ["copy", "open-preview", "pin-record", "convert", "star", "delete"])
        #expect(items.contains { $0.title == "取消收藏" })
        try #require(environment.store.delete(text))
        #expect(menu.makeMenu(for: text).items.map(\.title) == ["恢复", "彻底删除…"])
        let note = try #require(environment.store.newNote())
        #expect(menu.makeMenu(for: note).items.compactMap { $0.representedObject as? String } == ["open-native-note", "desktop-note", "star", "delete"])
    }

    @Test func pinRecordsWithoutCopying() throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let actions = WebRecordActions(controller: environment.controller)
        let store = environment.store
        let file = environment.root.appendingPathComponent("reference.txt")
        try Data("file".utf8).write(to: file)
        let text = try store.capture(.text("原文"))
        let image = try store.capture(.image(samplePNG()))
        let files = try store.capture(.files([file]))
        let changeCount = environment.pasteboard.changeCount
        for record in [text, image, files] {
            try actions.pinRecord(["id": record.id.uuidString])
        }
        #expect(environment.pasteboard.changeCount == changeCount)
        try #require(store.delete(text))
        #expect(throws: WebActionError.self) { try actions.pinRecord(["id": text.id.uuidString]) }
        let pins = try PinArchive(directory: environment.root.appendingPathComponent("Pins")).load()
        try #require(pins.count == 3)
        guard case .text("原文") = pins[0].content, case .image = pins[1].content,
              case .file = pins[2].content else {
            Issue.record("贴图内容与原记录不符")
            return
        }
    }

    @Test func filtersBySourceAndFavoriteAndSearchesAcrossTypes() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let controller = environment.controller
        let text = try environment.store.capture(.text("搜索目标"), favorite: true)
        _ = try environment.store.capture(.image(samplePNG()))
        _ = try #require(environment.store.newNote())
        controller.settings.workspaceLayout = .columns
        let web = WebLibraryController(controller: controller)
        defer { web.close() }
        web.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        web.show()
        let view = try #require(web.window.contentView as? WKWebView)
        try #require(try await waitForBool(view, script: """
          document.querySelector('.row-thumb.loaded')?.naturalWidth > 0 &&
          document.querySelector('.rail [data-value="all"] .nav-count')?.textContent === '3'
        """))
        _ = try await view.evaluateJavaScript("""
          document.querySelector('[popovertarget="scope-menu"]').click();
          document.querySelector('#scope-menu select').value = 'clipboard';
          document.querySelector('#scope-menu input').checked = true;
          document.querySelector('#scope-menu [data-value="apply"]').click();
        """)
        try #require(try await waitForBool(view, script: """
          document.querySelectorAll('.record-row').length === 1 &&
          document.querySelector('.record-row').dataset.kind === 'text' &&
          document.querySelectorAll('.scope-tags button').length === 3
        """))
        #expect(controller.mainSelection == text.id)
        controller.mainQuery = "搜索目标"
        _ = try await view.evaluateJavaScript("document.querySelector('.rail [data-value=image]').click()")
        try #require(try await waitForBool(view, script: "!!document.querySelector('[data-value=global]')"))
        _ = try await view.evaluateJavaScript("document.querySelector('[data-value=global]').click()")
        #expect(try await waitForBool(view, script: "!!document.querySelector('.record-row[data-kind=text]')"))
        #expect(controller.mainOptions == .init())
        #expect(controller.mainFilter == .all)
        #expect(controller.mainQuery == "搜索目标")
    }

    @Test func rendersRealRecordsAndSavesSimpleNoteEdits() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let text = try environment.store.capture(.text("网页列表标题\n第二行正文"))
        let note = try #require(environment.store.newNote())
        environment.store.updateNote(note, title: "网页便签", body: "原始正文")
        environment.controller.mainFilter = .all
        environment.controller.mainSelection = note.id

        let web = WebLibraryController(controller: environment.controller)
        defer { web.close() }
        web.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        web.show()
        let webView = try #require(web.window.contentView as? WKWebView)

        let containsText = try await waitForBool(webView, script: "document.body.textContent.includes('网页列表标题')")
        #expect(containsText)
        let title = try await waitForString(webView, script: "document.querySelector('.note-title')?.value")
        #expect(title == "网页便签")
        try await checkWorkspaceContextMenu(webView)
        await writeDebugSnapshot(webView, name: "zafe-web-library-live")

        _ = try await webView.evaluateJavaScript("""
        const body = document.querySelector('[data-field="note-body"]');
        body.value = '更新后的正文';
        body.dispatchEvent(new Event('input', { bubbles: true }));
        body.dispatchEvent(new Event('blur', { bubbles: true }));
        """)
        for _ in 0..<100 where note.body != "更新后的正文" {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(note.body == "更新后的正文")
        let noteSaved = try await waitForBool(webView, script: """
        document.querySelector('.rows .record-row[aria-pressed="true"]')?.textContent.includes('网页便签');
        """)
        try #require(noteSaved)
        _ = try await webView.evaluateJavaScript("""
        (() => {
          const apply = window.ZaFeApp.applySnapshot;
          window.ZaFeApp.applySnapshot = snapshot => {
            window.latestLibraryUpdate = snapshot;
            apply(snapshot);
          };
          document.querySelector('[data-record="\(text.id.uuidString)"]').click();
        })();
        """)
        let selected = try await waitForBool(webView, script: """
        window.latestLibraryUpdate?.selection === '\(text.id.uuidString)' &&
          document.querySelector('.record-row[data-record="\(text.id.uuidString)"] .row-summary')?.textContent === '第二行正文' &&
          document.querySelector('#record-detail .detail-content')?.textContent === '网页列表标题\\n第二行正文';
        """)
        #expect(selected)
        #expect(text.kind == .text)
    }

    @Test func desktopActionFlushesDraftAndReflectsNativeChanges() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let note = try #require(environment.store.newNote())
        environment.controller.mainSelection = note.id
        let web = WebLibraryController(controller: environment.controller)
        defer { web.close() }
        web.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        web.show()
        let view = try #require(web.window.contentView as? WKWebView)
        try #require(try await waitForBool(view, script: "!!document.querySelector('[data-act=desktop-note]')"))
        _ = try await view.evaluateJavaScript("""
            const field = document.querySelector('.note-edit');
            field.value = '打开前的草稿';
            field.dispatchEvent(new Event('input', { bubbles: true }));
            document.querySelector('[data-act=desktop-note]').click();
        """)
        let manager = environment.controller.desktopNotes
        for _ in 0..<100 where manager.panels[note.id] == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(manager.panels[note.id] != nil)
        #expect(note.body == "打开前的草稿")
        environment.store.updateNote(note, body: "桌面新内容")
        try #require(try await waitForBool(view, script: "document.querySelector('.note-edit').value === '桌面新内容'"))
        _ = try await view.evaluateJavaScript("""
            field.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
            field.value = '尚未提交的网页草稿';
            field.dispatchEvent(new Event('input', { bubbles: true }));
        """)
        let image = try environment.store.addNoteAttachment(to: note, data: samplePNG(), originalName: "note.png")
        #expect(environment.store.updateNote(note, document: NoteDocument(blocks: [.image(image)])))
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await view.evaluateJavaScript("field.isConnected") as? Bool == true)
        _ = try await view.evaluateJavaScript("field.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }))")
        #expect(await web.flushWebNote())
        #expect(try await waitForBool(view, script: "!!document.querySelector('.note-inline-image')"))
        #expect(environment.store.records.contains { $0.id != note.id && $0.body == "尚未提交的网页草稿" })
        #expect(try NoteDocument.decode(#require(note.noteDocumentData)).images.count == 1)
    }

    @Test func richNotesRenderReadOnlyBlocksAndLoadAttachments() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let png = try samplePNG()
        let note = try #require(environment.store.newNote())
        let attachment = try environment.store.addNoteAttachment(to: note, data: png, originalName: "pixel.png")
        let text = String(repeating: "带图片的便签\n", count: 35)
        #expect(environment.store.updateNote(note, document: NoteDocument(blocks: [.text(text), .image(attachment)])))
        environment.controller.settings.workspaceTheme = .paper
        environment.controller.mainFilter = .notes
        environment.controller.mainSelection = note.id

        let web = WebLibraryController(controller: environment.controller)
        defer { web.close() }
        web.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        web.show()
        let webView = try #require(web.window.contentView as? WKWebView)

        let readOnly = try await waitForBool(webView, script: "document.querySelector('.note-readonly') !== null")
        try #require(readOnly)
        let usesRuledPaper = try await webView.evaluateJavaScript("""
        const text = document.querySelector('.note-sheet.note-readonly .note-text-block');
        const detail = text.closest('.detail-content');
        detail.scrollTop = detail.scrollHeight;
        !document.querySelector('[data-field="note-body"]') &&
          getComputedStyle(text).lineHeight === '28px' &&
          getComputedStyle(text).backgroundImage.startsWith('repeating-linear-gradient') &&
          detail.scrollTop > 0;
        """)
        #expect(usesRuledPaper as? Bool == true)
        let hasNativeButton = try await waitForBool(webView, script: "document.querySelector('[data-act=\"open-native-note\"]') !== null")
        #expect(hasNativeButton)
        let width = try await waitForNumber(webView, script: "document.querySelector('.note-inline-image')?.naturalWidth || 0")
        #expect(width > 0)
        await writeDebugSnapshot(webView, name: "zafe-web-library-rich-note")
    }

    @Test func preparesImageDragFileForTheWebList() throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let image = try environment.store.capture(.image(try samplePNG()))
        let url = try #require(environment.controller.prepareDragURL(for: image))
        #expect(url.pathExtension == "png")
        #expect(FileManager.default.fileExists(atPath: url.path))
        let note = try #require(environment.store.newNote())
        #expect(environment.controller.prepareDragURL(for: note) == nil)
    }

    private func waitForNumber(_ webView: WKWebView, script: String) async throws -> Double {
        for _ in 0..<120 {
            if let value = try? await webView.evaluateJavaScript(script), let number = value as? NSNumber,
               number.doubleValue > 0 {
                return number.doubleValue
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return 0
    }

    @Test func libraryHighlightsAndCopiesNextLine() async throws {
        let env = try WebTestEnvironment()
        defer { env.cleanUp() }
        let image = try env.store.capture(.image(samplePNG()))
        env.store.saveOCR(image, result: ImageOCRTests.sample, layout: try ImageOCRTests.sample.encodedLayout())
        env.controller.mainSelection = image.id
        env.controller.mainQuery = "refused"
        let web = WebLibraryController(controller: env.controller)
        defer { web.close() }
        web.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        web.show()
        let view = try #require(web.window.contentView as? WKWebView)
        try #require(try await waitForBool(view, script: """
          document.querySelector('.row-summary mark')?.textContent === 'Refused' &&
          !document.querySelector('.row-summary i') &&
          document.querySelector('.ocr-layer span')?.getBoundingClientRect().width > 0
        """))
        _ = try await view.evaluateJavaScript("document.querySelector('[data-act=ocr-next]').click()")
        try #require(try await waitForBool(view, script: "document.querySelector('.ocr-controls')?.textContent.includes('2 / 2')"))
        _ = try await view.evaluateJavaScript("document.querySelector('[data-act=ocr-copy]').click()")
        for _ in 0..<100 where env.pasteboard.string(forType: .string) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(env.pasteboard.string(forType: .string) == "Connection refused!")
    }
}