import SwiftUI
import Testing
import WebKit
@testable import ZaFeKit

@MainActor
struct NativeQuickSpike {
    private let frame = NSRect(x: 0, y: 0, width: 466, height: 590)
    private let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/quick-spike")

    private func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        return Double(info.resident_size) / 1048576
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_SPIKE"] != nil))
    func comparePanel() async throws {
        let mode = try #require(ProcessInfo.processInfo.environment["ZAFE_SPIKE"])
        let env = try WebTestEnvironment()
        defer { env.cleanUp() }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let size = Int(ProcessInfo.processInfo.environment["ZAFE_ROWS"] ?? "") ?? 8
        try #require([8, 1000, 10000].contains(size))
        let all = try SpikeDemo.records(size)
        if mode == "demo" {
            let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "ZaFe 原生样板 · 点击左上标题切换主题"
            window.contentView = NSHostingView(rootView: SpikeDemo(rows: all))
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            while window.isVisible { try await Task.sleep(for: .milliseconds(100)) }
            return
        }
        try #require(mode == "web" || mode == "swift")
        let baseline = residentMB()
        let start = CACurrentMediaTime()
        var host: WebWorkspaceHost?
        var view: NSHostingView<SpikePanel>?
        var window: NSWindow?
        defer { window?.orderOut(nil) }
        defer { host?.closeAndRemoveMessageHandler() }
        if mode == "web" {
            let configuration = WebPanelSupport.configuration(mode: "quick", window: "panel", bridge: WebMessageBridge())
            host = WebWorkspaceHost(frame: frame, attachesWindow: true, configuration: configuration)
            try await host?.loadProduct()
        }
        func render(_ theme: WorkspaceTheme, _ query: String) async throws -> NSImage {
            let rows = all.filter { $0.matches(query, filter: .all) }
            if let host {
                let payload = WebQuickSnapshot(records: WebSnapshotSupport.recordPayloads(
                    records: rows, selectedID: nil, store: env.store, query: query),
                    ocrPending: 0, selectionOnly: false, filter: "all", query: query, selection: nil,
                    detail: false, theme: theme.rawValue, clipboard: "ready", notice: nil, copiedID: nil,
                    pinned: false, appearance: false, reduceTransparency: false, focus: nil)
                try await host.applySnapshot(payload, method: "applyQuickSnapshot")
                let count = try await host.webView.evaluateJavaScript("document.querySelectorAll('.record-row').length") as? Int
                try #require(count == rows.count)
                return try await WebWorkspaceHost.snapshot(in: host.webView, rect: frame)
            }
            let panel = SpikePanel(theme: theme, rows: rows, query: .constant(query))
            if let view {
                view.rootView = panel
            } else {
                let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
                let root = NSHostingView(rootView: panel)
                root.sizingOptions = []
                w.contentView = root
                w.setFrameOrigin(NSPoint(x: -20000, y: -20000))
                w.orderFrontRegardless()
                window = w
                view = root
            }
            let root = try #require(view)
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()
            let bitmap = try #require(root.bitmapImageRepForCachingDisplay(in: frame))
            root.cacheDisplay(in: frame, to: bitmap)
            return NSImage(cgImage: try #require(bitmap.cgImage), size: frame.size)
        }
        let first = try await render(.native, "")
        print("SPIKE", mode, all.count, "firstSnapshot_ms", (CACurrentMediaTime()-start)*1000, "hostRSS_delta_MiB", residentMB()-baseline)
        if all.count > 8 {
            for query in ["周五", "", "周五", "", "周五", ""] {
                let t = CACurrentMediaTime()
                _ = try await render(.native, query)
                print("SPIKE", mode, query.isEmpty ? "reset" : "search", (CACurrentMediaTime()-t)*1000)
            }
            return
        }
        for theme in WorkspaceTheme.allCases {
            let image = theme == .native ? first : try await render(theme, "")
            let pixels = try PixelImage(image: image)
            if mode == "swift", let reference = NSImage(contentsOf: output.appendingPathComponent("\(theme.rawValue)-web.png")) {
                let diff = PixelComparison.compare(reference: try PixelImage(image: reference), candidate: pixels)
                try #require(diff.totalPixels == pixels.width * pixels.height)
                print("DIFF", theme.rawValue, diff.differenceCount, "/", diff.totalPixels)
            }
            try pixels.pngData().write(to: output.appendingPathComponent("\(theme.rawValue)-\(mode).png"))
        }
    }
}
