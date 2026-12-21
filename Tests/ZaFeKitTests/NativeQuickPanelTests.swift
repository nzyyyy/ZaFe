import AppKit
import SwiftData
import Testing
@testable import ZaFeKit

@MainActor
struct NativeQuickPanelTests {
    @Test(arguments: [ClipboardMonitor.AccessPolicy.allowed, .ask, .denied])
    func welcomeUsesRealShortcutAndDoesNotCaptureClipboard(policy: ClipboardMonitor.AccessPolicy) async throws {
        let env = try TestEnvironment(clipboardAccess: { policy })
        defer { env.cleanUp() }
        let controller = env.controller
        env.pasteboard.clearContents()
        try #require(env.pasteboard.setString("首次启动前的内容", forType: .string))
        controller.showingWelcome = true
        controller.showQuickPanel()
        let host = try #require(controller.quickHost as? NativeQuickPanelController)
        host.panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        try await Task.sleep(for: .milliseconds(100))
        #expect(host.isPresented && host.searchField == nil)
        #expect(env.store.records.isEmpty)
        controller.performShortcut(.quickPanel)
        try await Task.sleep(for: .milliseconds(240))
        #expect(!controller.showingWelcome && host.isPresented)
        #expect(host.searchField != nil && env.store.records.isEmpty)
        controller.performShortcut(.quickPanel)
        #expect(!host.isPresented)
        controller.performShortcut(.quickPanel)
        #expect(host.isPresented && !controller.showingWelcome)
        #expect(env.pasteboard.string(forType: .string) == "首次启动前的内容")
    }

    @Test func scopedSearchCanExpandOrClearWithoutChangingLibrary() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let c = env.controller
        let record = try env.store.capture(.text("搜索范围"))
        c.mainFilter = .notes
        c.performShortcut(.quickPanel)
        let host = try #require(c.quickHost as? NativeQuickPanelController)
        host.panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        host.setFilter(.files)
        host.search("范围")
        try await Task.sleep(for: .milliseconds(150))
        let field = try #require(host.searchField)
        #expect(field.placeholderAttributedString?.string == "搜索文件名或路径")
        #expect(field.accessibilityLabel() == "搜索文件名或路径")
        #expect(host.rows.isEmpty)
        host.setFilter(.all)
        try await Task.sleep(for: .milliseconds(150))
        #expect(field.placeholderAttributedString?.string == "搜索全部记录")
        #expect(c.quickQuery == "范围")
        #expect(host.rows.map(\.id) == [record.id])
        host.setFilter(.images)
        host.search("")
        #expect(c.quickFilter == .images && c.quickQuery.isEmpty)
        #expect(c.mainFilter == .notes)
    }

    @Test func copyingDoesNotDismissAnotherWindowsSaveError() throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let record = try env.store.capture(.text("隔离复制"))
        env.store.notify("未保存", action: .retrySave, surface: .library)
        let failure = try #require(env.store.notice(for: .library))
        env.controller.copyQuickRecord(record)
        env.store.notify("已导出", level: .success, surface: .library)
        #expect(env.store.notice(for: .library) == failure)
        #expect(env.store.toast(for: .library)?.message == "已导出")
        #expect(env.store.notice(for: .quick) == nil)
        env.store.notify("输入过长", surface: .quick)
        env.store.clearNotice(failure)
        #expect(env.store.notice(for: .quick)?.message == "输入过长")
        #expect(env.store.notice(for: .settings) == nil)
    }

    @Test func copyTrackingFollowsRowWidth() {
        let target = QuickRowTarget.Target()
        for width: CGFloat in [320, 490, 720] {
            target.setFrameSize(NSSize(width: width, height: 48))
            target.updateTrackingAreas()
            let areas = target.trackingAreas.filter { $0.owner === target }
            #expect(areas.map(\.rect) == [CGRect(x: width - 57, y: 9, width: 46, height: 30)])
        }
    }

    @Test func shortcutSearchBackAndCopy() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let c = env.controller
        let other = try env.store.capture(.text("内容库"))
        c.mainSelection = other.id
        for index in 0..<32 { _ = try env.store.capture(.text("滚动记录 \(index)")) }
        c.performShortcut(.quickPanel)
        let host = try #require(c.quickHost as? NativeQuickPanelController)
        let panel = host.panel
        c.isPinned = true
        panel.setFrame(NSRect(x: -20000, y: -20000, width: 444, height: 472), display: true)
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
        func checkColumn() throws {
            let point = list.contentView.convert(NSPoint(x: 60, y: 24), to: nil)
            let row = try #require(panel.contentView?.hitTest(point) as? QuickRowTarget.Target)
            let rect = row.convert(row.bounds, to: list)
            #expect(rect.minX + 8 == PanelScrollStyling.columnInset)
            #expect(list.bounds.width - rect.maxX == PanelScrollStyling.columnInset)
            #expect(rect.maxX <= list.contentView.frame.maxX)
        }
        try checkColumn()
        host.search("内容库")
        try await Task.sleep(for: .milliseconds(150))
        #expect(host.rows.count == 1)
        try checkColumn()
        host.search("滚动")
        try await Task.sleep(for: .milliseconds(150))
        let rowHeight: CGFloat = 48
        let stride = rowHeight + 3
        #expect(list.contentView.bounds.height >= 4 * stride + rowHeight)
        list.contentView.scroll(to: NSPoint(x: 0, y: 350))
        try await Task.sleep(for: .milliseconds(80))
        let row = try #require(host.rows.dropFirst(9).first)
        try #require(host.listScroll === list)
        func click(_ x: CGFloat, atCopyEdge: Bool = false) throws {
            let point = list.contentView.convert(NSPoint(x: x, y: 9 * stride + rowHeight / 2), to: nil)
            let view = try #require(panel.contentView)
            let target = try #require(view.hitTest(point) as? QuickRowTarget.Target)
            // Exercise the added 6 pt on the left of the time label.
            let location = atCopyEdge
                ? target.convert(NSPoint(x: target.bounds.maxX - 54, y: target.bounds.midY), to: nil)
                : point
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                if type == .leftMouseDown {
                    target.mouseDown(with: event)
                    #expect(target.row.copyPressed == atCopyEdge)
                } else {
                    target.mouseUp(with: event)
                    #expect(!target.row.copyPressed)
                }
            }
        }
        try click(list.contentView.bounds.width - 35, atCopyEdge: true)
        #expect(c.copiedRecordID == row.id)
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
        #expect(list.contentView.bounds.minY == 350 + stride)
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
        let env = try TestEnvironment()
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
        let env = try TestEnvironment()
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
            .deletingLastPathComponent().appendingPathComponent(".build/m6/m1-compare")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var policy = ClipboardMonitor.AccessPolicy.allowed
        let env = try TestEnvironment(clipboardAccess: { policy })
        defer { env.cleanUp() }
        let records = try env.seedNativeBaseline()
        let c = env.controller
        let start = CACurrentMediaTime()
        c.performShortcut(.quickPanel)
        let host = try #require(c.quickHost)
        let panel = host.panel
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        for _ in 0..<500 where !host.isPresented { try await Task.sleep(for: .milliseconds(10)) }
        try #require(host.isPresented)
        let root = try #require(panel.contentView)
        root.layoutSubtreeIfNeeded()
        print("M1", "native", "presented_ms", (CACurrentMediaTime() - start) * 1000)
        func capture(_ label: String) async throws {
            try await Task.sleep(for: .milliseconds(260))
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()
            let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: rep)
            let image = NSImage(cgImage: try #require(rep.cgImage), size: root.bounds.size)
            let pixels = try PixelImage(image: image)
            try pixels.pngData().write(to: output.appendingPathComponent("\(label)-native.png"))
            print("M1", label, pixels.width, pixels.height)
        }
        for theme in WorkspaceTheme.allCases {
            c.changeWorkspaceTheme(theme)
            try await capture(theme.rawValue)
        }
        c.changeWorkspaceTheme(.dark)
        c.quickQuery = "refused"
        try await capture("search")
        c.showQuickDetail(records[2])
        try await capture("ocr")
        c.closeQuickDetail()
        c.quickQuery = "无匹配项"
        c.changeWorkspaceTheme(.light)
        try await capture("empty")
        c.quickQuery = ""
        c.changeWorkspaceTheme(.native)
        panel.setContentSize(QuickPanel.minimumSize)
        try await capture("minimum")
        c.showingWelcome = true
        try await capture("welcome")
        policy = .ask
        c.clipboard.poll()
        try await capture("welcome-consent")
        policy = .denied
        c.clipboard.poll()
        try await capture("welcome-denied")
        policy = .allowed
        c.clipboard.poll()
        c.performShortcut(.quickPanel)
        try await Task.sleep(for: .milliseconds(200))
        c.showQuickDetail(records[2])
        try await capture("image-minimum")
        c.closeQuickDetail()
        c.showQuickDetail(records[5])
        try await capture("note")
    }

    @Test func noteAutoPinRespectsPreferenceAndManualPin() throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        controller.settings.autoPinNotes = false
        controller.newNote()
        let note = try #require(controller.quickDetail)
        #expect(!controller.isPinned)
        controller.closeQuickDetail()
        controller.isPinned = true
        controller.showQuickDetail(note)
        #expect(controller.isPinned)
        controller.closeQuickDetail()
        controller.isPinned = false
        controller.settings.autoPinNotes = true
        controller.showQuickDetail(note)
        #expect(controller.isPinned)
        controller.closeQuickPanel(returnFocus: false)
    }

    @Test func opensNativeNoteEditorWindow() throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let note = try #require(env.store.newNote())
        env.store.updateNote(note, title: "富便签", body: "正文")
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        env.controller.openNoteEditor(note)
        let window = try #require(NSApp.windows.first {
            $0.title == "富便签" && !existing.contains(ObjectIdentifier($0))
        })
        #expect(window.isVisible)
        window.close()
    }

    @Test func quickCopyLeavesListOpenAndConfirmsOnlySuccessfulWrites() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        let text = try env.store.capture(.text("快捷复制全文"))
        let note = try #require(env.store.newNote())
        controller.toggleQuickPanel()
        let host = try #require(controller.quickHost as? NativeQuickPanelController)
        controller.isPinned = true
        host.panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        host.copy(text.id)
        #expect(env.pasteboard.string(forType: .string) == text.body)
        #expect(controller.quickDetail == nil)
        #expect(host.panel.isVisible)
        #expect(controller.copiedRecordID == text.id)
        let count = env.pasteboard.changeCount
        controller.copyQuickRecord(note)
        #expect(env.pasteboard.changeCount == count)
        #expect(controller.copiedRecordID == text.id)
        env.store.updateNote(note, title: "标题", body: "正文")
        controller.copyQuickRecord(note)
        #expect(env.pasteboard.string(forType: .string) == "正文")
        #expect(controller.copiedRecordID == note.id)
        controller.closeQuickPanel(returnFocus: false)
    }

    @Test func quickPanelShowsImageSearchAndClearsStaleResults() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let image = try env.store.capture(.image(samplePNG()))
        let result = ImageOCRTests.sample
        env.controller.toggleQuickPanel()
        let host = try #require(env.controller.quickHost as? NativeQuickPanelController)
        host.panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        host.refresh()
        #expect(host.rows.contains { $0.id == image.id })
        host.search("连接")
        host.refresh()
        #expect(host.rows.isEmpty)
        env.store.saveOCR(image, result: result, layout: try result.encodedLayout())
        host.refresh()
        #expect(host.rows.map(\.id) == [image.id])
        env.store.clearOCR()
        host.refresh()
        #expect(host.rows.isEmpty)
        env.controller.closeQuickPanel(returnFocus: false)
    }
}

extension NativeQuickPanelTests {
    @Test(.enabled(if: ["1", "native"].contains(ProcessInfo.processInfo.environment["ZAFE_M1_BENCH"] ?? "")))
    func measureQuickList() async throws {
        for count in [8, 1_000, 10_000] {
            let env = try TestEnvironment()
            defer { env.cleanUp() }
            let mode = ProcessInfo.processInfo.environment["ZAFE_M1_DATA"] ?? "short"
            let mixed = mode == "mixed"
            try env.seedList(count, mixed: mixed)
            let c = env.controller
            let name = "native"
            let start = CACurrentMediaTime()
            c.performShortcut(.quickPanel)
            let host = try #require(c.quickHost)
            let panel = host.panel
            panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            let root = try #require(panel.contentView)
            func waitForRows(_ expected: Int) async throws {
                let deadline = CACurrentMediaTime() + 180
                while CACurrentMediaTime() < deadline {
                    if host.isPresented, let model = host as? NativeQuickPanelController, model.rows.count == expected {
                        root.layoutSubtreeIfNeeded()
                        root.displayIfNeeded()
                        return
                    }
                    try await Task.sleep(for: .milliseconds(5))
                }
                throw LibraryError.invalidRequest
            }
            try await waitForRows(count)
            print("LIST", name, mode, count, "first_ms", (CACurrentMediaTime() - start) * 1000)
            if mode == "cold" { return }
            if count == 8 {
                for _ in 1...30 {
                    try #require(c.closeQuickPanel(returnFocus: false))
                    let t = CACurrentMediaTime()
                    c.performShortcut(.quickPanel)
                    try await waitForRows(count)
                    print("LIST", name, mode, count, "warm_ms", (CACurrentMediaTime() - t) * 1000)
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
            for query in ["周五", "", "周五", "", "周五", ""] {
                let t = CACurrentMediaTime()
                c.quickQuery = query
                try await waitForRows(query.isEmpty ? count : count / 8 + (mixed ? 1 : 0))
                print("LIST", name, mode, count, query.isEmpty ? "reset_ms" : "search_ms", (CACurrentMediaTime() - t) * 1000)
            }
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

extension NativeQuickPanelTests {
    @Test func searchCompositionAndReopen() async throws {
        let env = try TestEnvironment()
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
        #expect(host.searchFocused)
        try #require(panel.makeFirstResponder(nil))
        #expect(!host.searchFocused)
        field.selectText(nil)
        #expect(host.searchFocused)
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
