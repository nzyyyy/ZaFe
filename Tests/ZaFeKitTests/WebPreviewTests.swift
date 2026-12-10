import AppKit
import WebKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WebPreviewTests {
    @Test func snapshotPointsAtTheRestrictedNoteResource() throws {
        let environment = try makeEnvironment()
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
        let environment = try makeEnvironment()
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

        let hasImage = try await waitForBool(webView, script: """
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
        let environment = try makeEnvironment()
        defer { environment.cleanUp() }
        let note = try #require(environment.store.newNote())
        let attachment = try environment.store.addNoteAttachment(
            to: note, data: try samplePNG(), originalName: "route.png"
        )
        #expect(environment.store.updateNote(note, document: NoteDocument(blocks: [.image(attachment)])))

        environment.controller.previewNoteAttachment(note, attachmentID: attachment.id, origin: .manager)
        let window = try await waitForWindow(named: "route.png")
        let webView = try #require(findWebView(in: window.contentView))
        let hasImage = try await waitForBool(webView, script: """
        (() => { const img = document.querySelector('.preview-image');
          return Boolean(img && img.complete && img.naturalWidth > 0); })()
        """)
        #expect(hasImage)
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
            .appendingPathComponent("ZaFeWebPreview-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "ZaFeWebPreview-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = AppSettings(defaults: defaults)
        let store = try LibraryStore(directory: root, settings: settings, inMemory: true)
        let pasteboard = NSPasteboard(name: .init("ZaFeWebPreview-\(UUID().uuidString)"))
        let controller = AppController(store: store, settings: settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        store.clearNotice()
        return Environment(root: root, suite: suite, defaults: defaults, store: store,
                           controller: controller, pasteboard: pasteboard)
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

    private func findWebView(in view: NSView?) -> WKWebView? {
        guard let view else { return nil }
        if let webView = view as? WKWebView { return webView }
        for subview in view.subviews {
            if let webView = findWebView(in: subview) { return webView }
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

    private func samplePNG() throws -> Data {
        let representation = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32
        ))
        representation.bitmapData?.initialize(repeating: 255, count: 16)
        return try #require(representation.representation(using: .png, properties: [:]))
    }

    enum TestError: Error {
        case windowNotFound
    }
}
