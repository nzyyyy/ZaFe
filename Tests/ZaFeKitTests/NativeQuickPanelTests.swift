import AppKit
import SwiftData
import WebKit
import Testing
@testable import ZaFeKit

@MainActor
struct NativeQuickPanelTests {
    @Test func shortcutSearchBackAndCopy() async throws {
        let env = try WebTestEnvironment(nativeQuick: true)
        defer { env.cleanUp() }
        let c = env.controller
        let other = try env.store.capture(.text("内容库"))
        c.mainSelection = other.id
        for index in 0..<32 { _ = try env.store.capture(.text("滚动记录 \(index)")) }
        c.performShortcut(.quickPanel)
        let host = try #require(c.quickHost as? NativeQuickPanelController)
        let panel = host.panel
        c.isPinned = true
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        #expect(findWebView(in: panel.contentView) == nil)
        host.search("滚动")
        try await Task.sleep(for: .milliseconds(150))
        #expect(host.rows.count == 32)
        func scroll(in view: NSView?) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view?.subviews ?? [] {
                if let result = scroll(in: child) { return result }
            }
            return nil
        }
        let list = try #require(scroll(in: panel.contentView))
        list.contentView.scroll(to: NSPoint(x: 0, y: 350))
        try await Task.sleep(for: .milliseconds(80))
        let row = try #require(host.rows.dropFirst(9).first)
        try #require(host.listScroll === list)
        func click(_ x: CGFloat) throws {
            let point = list.contentView.convert(NSPoint(x: x, y: 9 * 55 + 26), to: nil)
            let view = try #require(panel.contentView)
            let target = try #require(view.hitTest(point) as? QuickRowTarget.Target)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
            }
        }
        try click(list.contentView.bounds.width - 35)
        #expect(env.pasteboard.string(forType: .string) == row.body)
        #expect(c.quickDetail == nil)
        try click(60)
        try await Task.sleep(for: .milliseconds(80))
        #expect(c.quickDetail === row)
        c.closeQuickDetail()
        try await Task.sleep(for: .milliseconds(80))
        #expect(list.contentView.bounds.minY == 350)
        #expect(c.quickSelection == nil && c.mainSelection == other.id)
        c.showQuickDetail(row)
        _ = try env.store.capture(.text("滚动记录 新增"))
        c.closeQuickDetail()
        try await Task.sleep(for: .milliseconds(100))
        #expect(list.contentView.bounds.minY == 405)
        host.hovered = row.id
        host.withHoveredRecord { $0.copyQuickRecord($1) }
        #expect(env.pasteboard.string(forType: .string) == row.body)
        #expect(c.isQuickPanelPresented)
        c.closeQuickPanel(returnFocus: false)
        #expect(!panel.isVisible)
    }
}

extension NativeQuickPanelTests {
    @Test func mixedRecordsAndCommands() async throws {
        let env = try WebTestEnvironment(nativeQuick: true)
        defer { env.cleanUp() }
        let rows = try env.seedNativeBaseline()
        let c = env.controller
        c.toggleQuickPanel()
        let host = try #require(c.quickHost as? NativeQuickPanelController)
        host.panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        for (filter, count) in zip(LibraryFilter.quickFilters, [6, 2, 1, 2, 1, 1]) {
            c.quickFilter = filter
            host.refresh()
            #expect(host.rows.count == count)
        }
        c.quickFilter = .all
        host.search("refused")
        host.refresh()
        #expect(host.rows.map(\.id) == [rows[2].id])
        #expect(host.navigate(125))
        #expect(host.navigate(36))
        #expect(c.quickDetail === rows[2])
        try await Task.sleep(for: .milliseconds(80))
        _ = try await c.imageOCRAction("copyImageLine", record: rows[2], revision: env.store.revision,
                                       requestedQuery: "refused", index: 0, quick: true, selection: c.quickSelection)
        #expect(env.pasteboard.string(forType: .string)?.localizedCaseInsensitiveContains("refused") == true)
        c.closeQuickDetail()
        host.search("")
        host.refresh()
        host.copy(rows[5].id)
        #expect(env.pasteboard.string(forType: .string) == "图文便签")
        #expect(env.pasteboard.data(forType: .rtfd) == nil)
        host.perform(.path, id: rows[3].id)
        let file = try #require(rows[3].references.first)
        #expect(env.pasteboard.string(forType: .string) == file.path)
        host.perform(.delete, id: rows[3].id)
        #expect(c.pendingDeletion != nil)
        c.pendingDeletion = nil
        #expect(host.active(rows[3].id) != nil)
        host.perform(.star, id: rows[3].id)
        host.perform(.delete, id: rows[3].id)
        #expect(host.active(rows[3].id) == nil)
        #expect(FileManager.default.fileExists(atPath: file.path))
        env.store.restore(rows[3])
        #expect(host.active(rows[3].id) === rows[3])
        host.perform(.convert, id: rows[0].id)
        #expect(c.quickDetail?.kind == .note && c.isPinned)
        #expect(host.active(rows[0].id) === rows[0])
        try await Task.sleep(for: .milliseconds(100))
        let title = try #require(host.titleField)
        title.stringValue = String(repeating: "字", count: 4000)
        title.dirty = true
        #expect(!c.closeQuickPanel(returnFocus: false))
        #expect(await c.flushNoteEditors() == false)
        let note = try #require(c.quickDetail)
        #expect(!env.store.delete(note))
        c.showQuickDetail(rows[0])
        #expect(c.quickDetail === note && c.isQuickPanelPresented)
        let stale = try #require(env.store.notice)
        env.store.notify("新提示")
        host.retry(stale)
        #expect(env.store.notice?.message == "新提示")
        title.stringValue = "已修复"
        #expect(await c.flushNoteEditors())
        #expect(note.title == "已修复")
        #expect(env.store.delete(note))
        try await Task.sleep(for: .milliseconds(50))
        #expect(c.quickDetailID == nil && c.quickSelection == nil)
    }

    @Test func staleRichEditPreservesAttachment() async throws {
        let env = try WebTestEnvironment(nativeQuick: true)
        defer { env.cleanUp() }
        let note = try env.seedNativeBaseline()[5]
        let c = env.controller
        c.showQuickDetail(note)
        let host = try #require(c.quickHost as? NativeQuickPanelController)
        host.panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        try await Task.sleep(for: .milliseconds(120))
        let editor = try #require(host.editor)
        env.store.updateNote(note, body: "来自另一个窗口")
        editor.content.append(NSAttributedString(string: "追加"))
        editor.commitDocument()
        #expect(note.body == "来自另一个窗口")
        let copy = try #require(env.store.records.first { $0.title.hasPrefix("冲突副本") })
        #expect(copy.body == "图文便签追加")
        let data = try #require(copy.noteDocumentData)
        let image = try #require(try NoteDocument.decode(data).images.first)
        #expect(env.store.delete(note))
        env.store.permanentlyDeleteTrashed([note.id])
        #expect(try !env.store.noteAttachmentData(for: copy, image: image).isEmpty)
    }
}

extension NativeQuickPanelTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M1_COMPARE"] == "1"))
    func compareQuickHosts() async throws {
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/m1-compare")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for native in [false, true] {
            let env = try WebTestEnvironment(nativeQuick: native)
            defer { env.cleanUp() }
            let records = try env.seedNativeBaseline()
            let c = env.controller
            let name = native ? "native" : "web"
            let start = CACurrentMediaTime()
            c.performShortcut(.quickPanel)
            let host = try #require(c.quickHost)
            let panel = host.panel
            panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            for _ in 0..<500 where !host.isPresented { try await Task.sleep(for: .milliseconds(10)) }
            try #require(host.isPresented)
            let root = try #require(panel.contentView)
            root.layoutSubtreeIfNeeded()
            print("M1", name, "presented_ms", (CACurrentMediaTime() - start) * 1000)
            func capture(_ label: String) async throws {
                try await Task.sleep(for: .milliseconds(260))
                root.layoutSubtreeIfNeeded()
                let image: NSImage
                if let web = findWebView(in: root) {
                    image = try await WebWorkspaceHost.snapshot(in: web, rect: web.bounds)
                } else {
                    root.displayIfNeeded()
                    let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
                    root.cacheDisplay(in: root.bounds, to: rep)
                    image = NSImage(cgImage: try #require(rep.cgImage), size: root.bounds.size)
                }
                let pixels = try PixelImage(image: image)
                try pixels.pngData().write(to: output.appendingPathComponent("\(label)-\(name).png"))
                if native {
                    let web = try #require(NSImage(contentsOf: output.appendingPathComponent("\(label)-web.png")))
                    let reference = try PixelImage(image: web)
                    try #require(reference.width == pixels.width && reference.height == pixels.height)
                    let diff = PixelComparison.compare(reference: reference, candidate: pixels)
                    print("M1", label, pixels.width, pixels.height, diff.differenceCount)
                    try diff.differenceImage(reference: reference, candidate: pixels).pngData()
                        .write(to: output.appendingPathComponent("\(label)-diff.png"))
                }
            }
            for theme in WorkspaceTheme.allCases {
                c.changeWorkspaceTheme(theme)
                try await capture(theme.rawValue)
            }
            c.changeWorkspaceTheme(.graphite)
            c.quickQuery = "refused"
            try await capture("search")
            c.showQuickDetail(records[2])
            try await capture("ocr")
            c.closeQuickDetail()
            c.quickQuery = "无匹配项"
            c.changeWorkspaceTheme(.comic)
            try await capture("empty")
            c.quickQuery = ""
            c.changeWorkspaceTheme(.native)
            panel.setContentSize(QuickPanel.minimumSize)
            try await capture("minimum")
            c.showQuickDetail(records[5])
            try await capture("note")
        }
    }
}

extension NativeQuickPanelTests {
    @Test(.enabled(if: ["1", "native"].contains(ProcessInfo.processInfo.environment["ZAFE_M1_BENCH"] ?? "")))
    func measureQuickList() async throws {
        for count in [8, 1_000, 10_000] {
            for native in [true, false] {
                if !native && ProcessInfo.processInfo.environment["ZAFE_M1_BENCH"] == "native" { continue }
                let env = try WebTestEnvironment(nativeQuick: native)
                defer { env.cleanUp() }
                let context = ModelContext(env.store.container)
                for row in try SpikeDemo.records(count - 1) { context.insert(row) }
                try context.save()
                // One regular write reloads the batch through LibraryStore's own context.
                try #require(env.store.newNote() != nil)
                try #require(env.store.records.count == count)
                let c = env.controller
                let name = native ? "native" : "web"
                let start = CACurrentMediaTime()
                c.performShortcut(.quickPanel)
                let host = try #require(c.quickHost)
                let panel = host.panel
                panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
                let root = try #require(panel.contentView)
                let web = findWebView(in: root)
                func waitForRows(_ expected: Int) async throws {
                    let deadline = CACurrentMediaTime() + 180
                    while CACurrentMediaTime() < deadline {
                        if host.isPresented {
                            if let web {
                                if try await web.evaluateJavaScript("document.querySelectorAll('.record-row').length") as? Int == expected { return }
                            } else if let model = host as? NativeQuickPanelController, model.rows.count == expected {
                                root.layoutSubtreeIfNeeded()
                                root.displayIfNeeded()
                                return
                            }
                        }
                        try await Task.sleep(for: .milliseconds(5))
                    }
                    throw LibraryError.invalidRequest
                }
                try await waitForRows(count)
                print("LIST", name, count, "first_ms", (CACurrentMediaTime() - start) * 1000)
                for query in ["周五", "", "周五", "", "周五", ""] {
                    let t = CACurrentMediaTime()
                    c.quickQuery = query
                    try await waitForRows(query.isEmpty ? count : count / 8)
                    print("LIST", name, count, query.isEmpty ? "reset_ms" : "search_ms", (CACurrentMediaTime() - t) * 1000)
                }
                if native {
                    func targets(_ view: NSView) -> Int {
                        if view is QuickRowTarget.Target { return 1 }
                        return view.subviews.reduce(0) { $0 + targets($1) }
                    }
                    let t = CACurrentMediaTime()
                    let visible = c.quickRecords
                    let fetched = CACurrentMediaTime()
                    let ids = visible.map(\.id)
                    let mapped = CACurrentMediaTime()
                    try #require(ids.count == count)
                    print("PHASE", count, "repeat_query_ms", (fetched - t) * 1000, "ids_ms", (mapped - fetched) * 1000,
                          "mounted_rows", targets(root))
                }
            }
        }
    }
}

extension NativeQuickPanelTests {
    @Test func searchCompositionAndReopen() async throws {
        let env = try WebTestEnvironment(nativeQuick: true)
        defer { env.cleanUp() }
        let c = env.controller
        _ = try env.store.capture(.text("周五"))
        c.toggleQuickPanel()
        let host = try #require(c.quickHost as? NativeQuickPanelController)
        let panel = host.panel
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        panel.setContentSize(NSSize(width: 660, height: 720))
        try await Task.sleep(for: .milliseconds(120))
        #expect(!(panel.firstResponder is NSTextView))
        func input(in view: NSView) -> QuickInput.Field? {
            if let field = view as? QuickInput.Field { return field }
            for child in view.subviews {
                if let field = input(in: child) { return field }
            }
            return nil
        }
        let root = try #require(panel.contentView)
        let field = try #require(input(in: root))
        try #require(panel.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        let replacement = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("zhou", selectedRange: NSRange(location: 4, length: 0), replacementRange: replacement)
        #expect(field.composing)
        #expect(c.quickQuery.isEmpty)
        editor.insertText("周", replacementRange: replacement)
        #expect(c.quickQuery == "周")
        #expect(c.quickDetail == nil)
        #expect(c.closeQuickPanel(returnFocus: false))
        c.performShortcut(.quickPanel)
        #expect(c.quickHost?.panel === panel)
        #expect(panel.frame.size == NSSize(width: 660, height: 720))
        #expect(c.quickQuery.isEmpty)
        c.isPinned = true
        c.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        #expect(panel.isVisible)
        c.isPinned = false
        c.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        #expect(!panel.isVisible)
    }
}
