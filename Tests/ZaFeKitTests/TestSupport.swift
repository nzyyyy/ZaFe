import AppKit
import Testing
@testable import ZaFeKit

@MainActor
struct TestEnvironment {
    let root: URL
    let suite: String
    let defaults: UserDefaults
    let store: LibraryStore
    let controller: AppController
    let pasteboard: NSPasteboard

    func cleanUp() {
        controller.stop()
        pasteboard.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    init(loginItems: LoginItemSettings = LoginItemSettings(), clipboardAccess: (() -> ClipboardMonitor.AccessPolicy)? = nil) throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZaFeTest-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "ZaFeTest-\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        let settings = AppSettings(defaults: defaults)
        store = try LibraryStore(directory: root, settings: settings, inMemory: true)
        pasteboard = NSPasteboard(name: .init("ZaFeTest-\(UUID().uuidString)"))
        controller = AppController(store: store, settings: settings, pasteboard: pasteboard,
                                   clipboardAccess: clipboardAccess, loginItems: loginItems)
        controller.clipboard.stop()
        store.clearNotice()
    }
}

@MainActor
func samplePNG() throws -> Data {
    let representation = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32
    ))
    representation.bitmapData?.initialize(repeating: 255, count: 16)
    return try #require(representation.representation(using: .png, properties: [:]))
}
