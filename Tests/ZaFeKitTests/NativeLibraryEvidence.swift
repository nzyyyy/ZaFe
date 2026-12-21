import AppKit
import SwiftData
import Testing
@testable import ZaFeKit

@MainActor
struct NativeLibraryEvidence {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M2_COMPARE"] == "1"))
    func compareLibrary() async throws {
        let output = repo.appendingPathComponent(".build/m6/m2-compare")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let records = try env.seedNativeBaseline(imageData: Data(contentsOf: repo.appendingPathComponent("Resources/IconDesign/ZaFe-AppIcon.png")))
        let c = env.controller
        c.showManager()
        let window = try #require(c.windows.mainWindow)
        window.setContentSize(NSSize(width: 1110, height: 594))
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        let root = try #require(window.contentView)
        let model = try #require(c.windows.libraryHost as? NativeLibraryController)
        func capture(_ label: String, in root: NSView) async throws {
            try await Task.sleep(for: .milliseconds(260))
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()
            let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: rep)
            let image = NSImage(cgImage: try #require(rep.cgImage), size: root.bounds.size)
            let pixels = try PixelImage(image: image)
            try pixels.pngData().write(to: output.appendingPathComponent("\(label)-native.png"))
            print("M2SNAPSHOT", label, pixels.width, pixels.height, model.rows.count)
        }
        for theme in WorkspaceTheme.allCases {
            c.changeWorkspaceTheme(theme)
            try await capture(theme.rawValue, in: root)
        }
        c.mainSelection = records[2].id
        // Include the actual title bar, which is outside the hosting view.
        let frameView = try #require(root.superview)
        try await capture("window-expanded", in: frameView)
        c.setSidebarVisible(false)
        try await capture("window-collapsed", in: frameView)
        c.setSidebarVisible(true)
        c.setLiquidGlass(false)
        for theme in [WorkspaceTheme.light, .dark] {
            c.changeWorkspaceTheme(theme)
            try await capture("\(theme.rawValue)-solid", in: root)
        }
        c.setLiquidGlass(true)
        c.changeWorkspaceTheme(.dark)
        c.mainQuery = "refused"
        c.mainSelection = records[2].id
        try await capture("ocr", in: root)
        c.mainQuery = "无匹配项"
        c.mainSelection = nil
        c.changeWorkspaceTheme(.light)
        try await capture("empty", in: root)
        c.mainQuery = ""
        c.changeWorkspaceTheme(.native)
        window.setContentSize(NSSize(width: 900, height: 520))
        c.mainSelection = records[5].id
        try await capture("note", in: root)
        c.setSidebarVisible(false)
        c.mainSelection = records[4].id
        try await capture("missing", in: root)
        c.mainSelectedIDs = Set(records.prefix(3).map(\.id))
        try await capture("multi", in: root)
        c.setSidebarVisible(true)
        window.setContentSize(NSSize(width: 1110, height: 594))
        c.mainSelectedIDs = Set(records.prefix(5).map(\.id))
        try await capture("multi-expanded", in: root)
        c.mainFilter = .trash
        try await capture("trash", in: root)
        model.toggleTrashAll(true)
        c.changeWorkspaceTheme(.dark)
        try await capture("trash-checked", in: root)
        let doc = try NoteDocument.decode(#require(records[5].noteDocumentData))
        c.previewNoteAttachment(records[5], attachmentID: try #require(doc.images.first).id, origin: .manager)
        let preview = try #require(c.windows.notePreviewWindow)
        preview.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        let content = try #require(preview.contentView)
        for theme in WorkspaceTheme.allCases {
            c.changeWorkspaceTheme(theme)
            try await capture("preview-" + theme.rawValue, in: content)
        }
        preview.close()
    }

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

    private func wakeups() -> Double {
        var info = task_power_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        return Double(info.task_interrupt_wakeups)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M2_BENCH"] == "native"))
    func measureLibrary() async throws {
        let name = "native"
        let mode = ProcessInfo.processInfo.environment["ZAFE_M2_DATA"] ?? "short"
        let mixed = mode == "mixed"
        for count in [8, 1_000, 10_000] {
            let env = try TestEnvironment()
            defer { env.cleanUp() }
            try env.seedList(count, mixed: mixed)
            let c = env.controller
            func sample(_ label: String, _ value: Double) {
                print("M2BENCH", name, mode, count, label, value)
            }
            sample("before_mb", residentMB())
            let start = CACurrentMediaTime()
            c.showManager()
            let window = try #require(c.windows.mainWindow)
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            let root = try #require(window.contentView)
            let model = try #require(c.windows.libraryHost as? NativeLibraryController)
            func waitForRows(_ expected: Int) async throws {
                let deadline = CACurrentMediaTime() + 180
                while CACurrentMediaTime() < deadline {
                    if model.rows.count == expected {
                        root.layoutSubtreeIfNeeded()
                        root.displayIfNeeded()
                        return
                    }
                    try await Task.sleep(for: .milliseconds(5))
                }
                throw LibraryError.invalidRequest
            }
            try await waitForRows(count)
            sample("first_ms", (CACurrentMediaTime() - start) * 1000)
            if mode == "cold" { return }
            sample("open_mb", residentMB())
            for query in ["周五", "", "周五", "", "周五", ""] {
                let t = CACurrentMediaTime()
                model.search(query)
                try await waitForRows(query.isEmpty ? count : count / 8 + (mixed ? 1 : 0))
                sample(query.isEmpty ? "reset_ms" : "search_ms", (CACurrentMediaTime() - t) * 1000)
            }
            if count == 8 {
                let before = wakeups()
                let cpu = clock()
                for i in 1...30 {
                    window.orderOut(nil)
                    let t = CACurrentMediaTime()
                    c.showManager()
                    try await waitForRows(count)
                    sample("warm_ms", (CACurrentMediaTime() - t) * 1000)
                    try await Task.sleep(for: .milliseconds(50))
                    if i == 20 {
                        sample("repeat20_mb", residentMB())
                        sample("repeat20_wakeups", wakeups() - before)
                        sample("repeat20_cpu_ms", Double(clock() - cpu) * 1000 / Double(CLOCKS_PER_SEC))
                    }
                }
            } else {
                try await Task.sleep(for: .milliseconds(300))
                let before = wakeups()
                let cpu = clock()
                for i in 1...40 {
                    let t = CACurrentMediaTime()
                    let y = (i <= 20 ? i : 40 - i) * 120
                    let scroll = try #require(model.listScroll)
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    root.layoutSubtreeIfNeeded()
                    root.displayIfNeeded()
                    sample("step_ms", (CACurrentMediaTime() - t) * 1000)
                    try await Task.sleep(for: .milliseconds(16))
                }
                sample("scroll_wakeups", wakeups() - before)
                sample("scroll_cpu_ms", Double(clock() - cpu) * 1000 / Double(CLOCKS_PER_SEC))
            }
            let t = CACurrentMediaTime()
            model.setFilter(.text)
            try await waitForRows((count - (mixed ? 7 : 1)) / 2 + (mixed ? 2 : 0))
            sample("filter_ms", (CACurrentMediaTime() - t) * 1000)
            window.orderOut(nil)
            try await Task.sleep(for: .milliseconds(300))
            sample("hidden_mb", residentMB())
        }
    }
}

@MainActor
extension TestEnvironment {
    func seedList(_ count: Int, mixed: Bool) throws {
        if mixed { _ = try seedNativeBaseline() }
        let context = ModelContext(store.container)
        for row in try SpikeDemo.records(count - (mixed ? 7 : 1)) { context.insert(row) }
        try context.save()
        try #require(store.newNote() != nil)
        try #require(store.records.count == count + (mixed ? 1 : 0))
    }
}
