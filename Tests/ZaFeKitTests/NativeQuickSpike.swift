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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_SPIKE"] == "windows"))
    func freezeWindows() async throws {
        let directory = output.appendingPathComponent("windows")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for page in [WebSnapshotHarness.Page.library, .quick, .settings, .engines, .preview, .translation] {
            for theme in WorkspaceTheme.allCases {
                let harness = try await WebSnapshotHarness(page: page, theme: theme)
                defer { harness.close() }
                let pixels = try await harness.productBaseline()
                print("WINDOW", page.rawValue, theme.rawValue, pixels.width, pixels.height)
                try pixels.pngData().write(to: directory.appendingPathComponent("\(page.rawValue)-\(theme.rawValue).png"))
            }
        }
    }

    @Test(.enabled(if: ["web", "swift", "demo"].contains(ProcessInfo.processInfo.environment["ZAFE_SPIKE"] ?? "")))
    func comparePanel() async throws {
        let mode = try #require(ProcessInfo.processInfo.environment["ZAFE_SPIKE"])
        let env = try WebTestEnvironment()
        defer { env.cleanUp() }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let size = Int(ProcessInfo.processInfo.environment["ZAFE_ROWS"] ?? "") ?? 8
        try #require([8, 1000, 10000].contains(size))
        var all = try SpikeDemo.records(size)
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
        var view: PanelHostingView<SpikePanel>?
        var window: NSWindow?
        defer { window?.orderOut(nil) }
        defer { host?.closeAndRemoveMessageHandler() }
        if mode == "web" {
            let configuration = WebPanelSupport.configuration(mode: "quick", window: "panel", bridge: WebMessageBridge())
            host = WebWorkspaceHost(frame: frame, attachesWindow: true, configuration: configuration)
            try await host?.loadProduct()
        }
        var fileSummaries: [UUID: String] = [:]
        func render(_ theme: WorkspaceTheme, _ query: String) async throws -> NSImage {
            let queryStart = CACurrentMediaTime()
            let rows = all.filter { $0.matches(query, filter: .all) }
            let filtered = CACurrentMediaTime()
            if let host {
                let payload = WebQuickSnapshot(records: WebSnapshotSupport.recordPayloads(
                    records: rows, selectedID: nil, store: env.store, query: query),
                    ocrPending: 0, selectionOnly: false, filter: "all", query: query, selection: nil,
                    detail: false, theme: theme.rawValue, clipboard: "ready", notice: nil, copiedID: nil,
                    pinned: false, appearance: false, reduceTransparency: false, focus: nil)
                try await host.applySnapshot(payload, method: "applyQuickSnapshot")
                let count = try await host.webView.evaluateJavaScript("document.querySelectorAll('.record-row').length") as? Int
                try #require(count == rows.count)
                print("PHASE", mode, rows.count, "filter_ms", (filtered-queryStart)*1000, "apply_ms", (CACurrentMediaTime()-filtered)*1000)
                return try await WebWorkspaceHost.snapshot(in: host.webView, rect: frame)
            }
            let panel = SpikePanel(theme: theme, rows: rows, query: .constant(query), fileSummaries: fileSummaries)
            if let view {
                view.rootView = panel
            } else {
                let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
                let root = PanelHostingView(rootView: panel)
                root.sizingOptions = []
                w.contentView = root
                w.setFrameOrigin(NSPoint(x: -20000, y: -20000))
                w.orderFrontRegardless()
                window = w
                view = root
            }
            let root = try #require(view)
            root.themeProvider = { theme }
            root.needsLayout = true
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()
            print("PHASE", mode, rows.count, "filter_ms", (filtered-queryStart)*1000, "apply_ms", (CACurrentMediaTime()-filtered)*1000)
            let bitmap = try #require(root.bitmapImageRepForCachingDisplay(in: frame))
            root.cacheDisplay(in: frame, to: bitmap)
            return NSImage(cgImage: try #require(bitmap.cgImage), size: frame.size)
        }
        let first = try await render(.native, "")
        print("SPIKE", mode, all.count, "firstSnapshot_ms", (CACurrentMediaTime()-start)*1000, "hostRSS_delta_MiB", residentMB()-baseline)
        for query in ["周五", "", "周五", "", "周五", ""] {
            let t = CACurrentMediaTime()
            _ = try await render(.native, query)
            print("SPIKE", mode, query.isEmpty ? "reset" : "search", (CACurrentMediaTime()-t)*1000)
        }
        guard all.count == 8 else { return }
        func save(_ image: NSImage, _ label: String) throws {
            let pixels = try PixelImage(image: image)
            print("SNAPSHOT", mode, label, pixels.width, pixels.height, "scale", CGFloat(pixels.width) / frame.width)
            if mode == "swift" {
                let reference = try #require(NSImage(contentsOf: output.appendingPathComponent("\(label)-web.png")))
                let source = try PixelImage(image: reference)
                try #require(source.width == pixels.width && source.height == pixels.height)
                let diff = PixelComparison.compare(reference: source, candidate: pixels)
                print("DIFF", label, diff.differenceCount, "/", diff.totalPixels)
                try diff.differenceImage(reference: source, candidate: pixels).pngData()
                    .write(to: output.appendingPathComponent("\(label)-diff.png"))
            }
            try pixels.pngData().write(to: output.appendingPathComponent("\(label)-\(mode).png"))
        }
        for theme in WorkspaceTheme.allCases {
            try save(theme == .native ? first : try await render(theme, ""), theme.rawValue)
        }
        all = try env.seedNativeBaseline()
        for file in all where file.kind == .files {
            fileSummaries[file.id] = env.store.listSummary(for: file)
        }
        try save(try await render(.native, ""), "mixed")
        try save(try await render(.graphite, "refused"), "ocr")
        try save(try await render(.comic, "无匹配"), "empty")
    }
}
