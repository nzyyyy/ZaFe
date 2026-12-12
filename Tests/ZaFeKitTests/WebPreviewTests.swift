import AppKit
import WebKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WebPreviewTests {
    @Test func snapshotPointsAtTheRestrictedNoteResource() throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let note = try #require(environment.store.newNote())
        let attachment = try environment.store.addNoteAttachment(
            to: note, data: try samplePNG(), originalName: "pixel.png"
        )
        let snapshot = WebPreviewSnapshotBuilder.make(
            record: note, image: attachment, settings: environment.store.settings
        )
        #expect(snapshot.name == "pixel.png")
        #expect(snapshot.detail.hasPrefix("2 × 2"))
        #expect(snapshot.url == "zafe-resource://note/\(note.id.uuidString)/\(attachment.id.uuidString)")
        #expect(snapshot.theme == environment.store.settings.workspaceTheme.rawValue)
    }

    @Test func previewWindowRendersAttachmentAndZooms() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let note = try #require(environment.store.newNote())
        let attachment = try environment.store.addNoteAttachment(
            to: note, data: try samplePNG(), originalName: "pixel.png"
        )
        #expect(environment.store.updateNote(note, document: NoteDocument(blocks: [.image(attachment)])))

        let web = WebPreviewController(store: environment.store, settings: environment.store.settings)
        defer { web.close() }
        web.show(record: note, image: attachment)
        let webView = try #require(web.window.contentView as? WKWebView)

        let hasImage = try await waitForBool(webView, attempts: 240, script: """
        (() => { const img = document.querySelector('.preview-image');
          return Boolean(img && img.complete && img.naturalWidth > 0); })()
        """)
        #expect(hasImage)
        web.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let name = try await waitForString(webView, script: "document.querySelector('.status')?.textContent")
        #expect(name?.contains("pixel.png") == true)
        await writeDebugSnapshot(webView, name: "zafe-web-preview")

        _ = try await webView.evaluateJavaScript(
            "document.querySelector('[data-act=\"preview-zoom\"][data-value=\"10\"]')?.click();"
        )
        let zoom = try await waitForString(webView, script: "document.querySelector('.preview-zoom-label')?.textContent")
        #expect(zoom == "110%")
        let scale = try await webView.evaluateJavaScript("""
        const image = document.querySelector('.preview-image');
        image.getBoundingClientRect().width / image.offsetWidth;
        """)
        #expect(abs((scale as? Double ?? 0) - 1.1) < 0.01)
    }

    @Test func appControllerRoutesNoteAttachmentToTheWebPreview() async throws {
        let environment = try WebTestEnvironment()
        defer { environment.cleanUp() }
        let note = try #require(environment.store.newNote())
        let attachment = try environment.store.addNoteAttachment(
            to: note, data: try samplePNG(), originalName: "route.png"
        )
        #expect(environment.store.updateNote(note, document: NoteDocument(blocks: [.image(attachment)])))

        environment.controller.previewNoteAttachment(note, attachmentID: attachment.id, origin: .manager)
        let window = try await waitForWindow(named: "route.png")
        let webView = try #require(findWebView(in: window.contentView))
        let hasImage = try await waitForBool(webView, attempts: 240, script: """
        (() => { const img = document.querySelector('.preview-image');
          return Boolean(img && img.complete && img.naturalWidth > 0); })()
        """)
        #expect(hasImage)
        window.close()
    }

    private func waitForWindow(named title: String) async throws -> NSWindow {
        for _ in 0..<120 {
            if let window = NSApp.windows.first(where: { $0.title == title }) {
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
