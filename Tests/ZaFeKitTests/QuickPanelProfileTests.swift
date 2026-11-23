import AppKit
import QuartzCore
import SwiftUI
import Testing
@testable import ZaFeKit

@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_PROFILE"] == "1"))
func profileQuickPanelScrollingAndFilterChanges() async throws {
    let application = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ZaFeQuickProfile-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "ZaFeQuickProfile-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    let store = try LibraryStore(directory: root, settings: settings, inMemory: true)
    let start = Date.now
    for index in 0..<400 {
        _ = try store.capture(.text("记录 \(index)\n用于快捷面板滚动性能测量"), now: start.addingTimeInterval(Double(index)))
    }
    let pasteboard = NSPasteboard(name: .init("ZaFeQuickProfile-" + UUID().uuidString))
    defer { pasteboard.releaseGlobally() }
    let controller = AppController(store: store, settings: settings, pasteboard: pasteboard)
    controller.clipboard.stop()
    let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
    defer {
        controller.stop()
        for window in application.windows where !existingWindows.contains(ObjectIdentifier(window)) { window.close() }
    }
    controller.isPinned = true
    controller.toggleQuickPanel()
    try await Task.sleep(for: .milliseconds(250))
    let panel = try #require(application.windows.first { $0 is QuickPanel && $0.delegate === controller })
    let contentView = try #require(panel.contentView)
    let pointer = NSEvent.mouseLocation
    panel.setFrameOrigin(NSPoint(x: pointer.x - panel.frame.width / 2, y: pointer.y - panel.frame.height / 2))
    try await Task.sleep(for: .milliseconds(100))
    let scrollView = try #require(firstScrollView(in: contentView))
    let clipView = scrollView.contentView

    func render() async {
        await Task.yield()
        contentView.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        CATransaction.flush()
    }

    let maximumOffset = max(0, (scrollView.documentView?.bounds.height ?? 0) - clipView.bounds.height)
    #expect(maximumOffset > 0)
    for index in 0..<12 {
        clipView.scroll(to: NSPoint(x: 0, y: maximumOffset * Double(index % 2)))
        scrollView.reflectScrolledClipView(clipView)
        await render()
    }

    if let tableView = scrollView.documentView as? NSTableView {
        let realizedRows = (0..<tableView.numberOfRows).filter { tableView.rowView(atRow: $0, makeIfNecessary: false) != nil }.count
        print("QUICK TABLE rows: \(tableView.numberOfRows), realized: \(realizedRows), rowHeight: \(tableView.rowHeight), style: \(tableView.rowSizeStyle.rawValue)")
    } else {
        print("QUICK DOCUMENT: \(type(of: scrollView.documentView))")
    }

    var samples = [Double]()
    for index in 0..<80 {
        let progress = Double(index % 41) / 40
        let started = CACurrentMediaTime()
        clipView.scroll(to: NSPoint(x: 0, y: maximumOffset * progress))
        scrollView.reflectScrolledClipView(clipView)
        await render()
        samples.append((CACurrentMediaTime() - started) * 1_000)
    }
    let sorted = samples.sorted()
    let median = sorted[sorted.count / 2]
    let p95 = sorted[Int(Double(sorted.count - 1) * 0.95)]
    print(String(format: "QUICK SCROLL ms median: %.3f, p95: %.3f, max: %.3f", median, p95, sorted.last ?? 0))

    for filter in [LibraryFilter.clipboard, .all, .notes, .files, .clipboard, .all] {
        let started = CACurrentMediaTime()
        controller.quickFilter = filter
        await render()
        print("QUICK FILTER \(filter.rawValue): \((CACurrentMediaTime() - started) * 1_000) ms")
    }
}

@MainActor
private func firstScrollView(in view: NSView) -> NSScrollView? {
    if let scrollView = view as? NSScrollView { return scrollView }
    for subview in view.subviews {
        if let scrollView = firstScrollView(in: subview) { return scrollView }
    }
    return nil
}
