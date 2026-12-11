import AppKit
import WebKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WebLibraryIntegrationTests {
    @Test func rendersRealRecordsAndSavesSimpleNoteEdits() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let text = try environment.store.capture(.text("网页列表标题"))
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
          document.getElementById('record-detail').textContent.includes('网页列表标题');
        """)
        #expect(selected)
        #expect(text.kind == .text)
    }

    @Test func richNotesRenderReadOnlyBlocksAndLoadAttachments() async throws {
        let environment = try makeEnvironment()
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
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let image = try environment.store.capture(.image(try samplePNG()))
        let url = try #require(environment.controller.prepareDragURL(for: image))
        #expect(url.pathExtension == "png")
        #expect(FileManager.default.fileExists(atPath: url.path))
        let note = try #require(environment.store.newNote())
        #expect(environment.controller.prepareDragURL(for: note) == nil)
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
            .appendingPathComponent("ZaFeWebIntegration-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "ZaFeWebIntegration-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = AppSettings(defaults: defaults)
        let store = try LibraryStore(directory: root, settings: settings, inMemory: true)
        let pasteboard = NSPasteboard(name: .init("ZaFeWebIntegration-\(UUID().uuidString)"))
        let controller = AppController(store: store, settings: settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        store.clearNotice()
        return Environment(root: root, suite: suite, defaults: defaults, store: store,
                           controller: controller, pasteboard: pasteboard)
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

    private func waitForString(_ webView: WKWebView, script: String) async throws -> String? {
        for _ in 0..<120 {
            if let value = try? await webView.evaluateJavaScript(script), let string = value as? String, !string.isEmpty {
                return string
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return nil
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

    private func samplePNG() throws -> Data {
        let representation = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32
        ))
        representation.bitmapData?.initialize(repeating: 255, count: 16)
        return try #require(representation.representation(using: .png, properties: [:]))
    }
}
