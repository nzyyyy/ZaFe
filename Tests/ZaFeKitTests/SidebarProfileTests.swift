import AppKit
import QuartzCore
import SwiftUI
import Testing
@testable import ZaFeKit

@MainActor
@Test func profileSidebarFilterChanges() async throws {
    let path = "/tmp/zafe-sidebar-profile.MrlKMD"
    let suite = "ZaFeSidebarProfile-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    let store = try LibraryStore(directory: URL(fileURLWithPath: path), settings: settings)
    let controller = AppController(store: store, settings: settings, pasteboard: NSPasteboard(name: .init("ZaFeSidebarProfile")))
    defer { controller.stop() }
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1140, height: 740), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    let hosting = NSHostingView(rootView: ManagerView(controller: controller))
    window.contentView = hosting
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(200))

    for filter in [LibraryFilter.notes, .files, .clipboard, .all, .notes, .clipboard, .files, .all] {
        let start = CACurrentMediaTime()
        controller.mainFilter = filter
        await Task.yield()
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        CATransaction.flush()
        print("PROFILE \(filter.rawValue): \((CACurrentMediaTime() - start) * 1000) ms, records: \(controller.mainRecords.count)")
        try await Task.sleep(for: .milliseconds(50))
    }
}
