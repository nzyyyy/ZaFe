import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import ZaFeKit

@MainActor
struct NativeLibraryTests {
    @Test func listResizePreservesBothPanes() {
        #expect(NativeLibraryView.listWidth(120, available: 886) == 285)
        #expect(NativeLibraryView.listWidth(410, available: 886) == 410)
        #expect(NativeLibraryView.listWidth(700, available: 886) == 462)
        #expect(NativeLibraryView.listWidth(410, available: 709) == 285)
    }

    // Only dispatch to the fixture window. Coordinates are in points at the fixed test sizes below.
    private func click(_ window: NSWindow, x: CGFloat, y: CGFloat) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    private func fixturePNG() throws -> Data {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try Data(contentsOf: repo.appendingPathComponent("Resources/IconDesign/ZaFe-AppIcon.png"))
    }

    @Test func filterPopoverDoesNotFocusControlsOnOpenOrDismiss() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        env.controller.showManager()
        let host = try #require(env.controller.windows.libraryHost as? NativeLibraryController)
        let window = host.window
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        try await Task.sleep(for: .milliseconds(120))
        let field = try #require(host.searchField)
        let frame = field.convert(field.bounds, to: nil)
        #expect(window.firstResponder === window)
        for action in ["取消", "应用", "重置"] {
            if action == "重置" { try #require(host.applyScope(.init(source: .manual, favoritesOnly: true))) }
            let existing = NSApp.windows.filter(\.isVisible)
            try click(window, x: frame.maxX + 12 + 8 + 15, y: frame.midY) // 搜索框右边距、间距和筛选按钮半宽
            try await Task.sleep(for: .milliseconds(350))
            let popover = try #require(NSApp.windows.first { !existing.contains($0) && $0.isVisible && $0.canBecomeKey })
            #expect(popover.firstResponder === popover)
            if action == "取消" {
                popover.selectNextKeyView(nil)
                #expect(popover.firstResponder !== popover)
                popover.cancelOperation(nil)
            } else {
                let content = try #require(popover.contentView)
                if action == "重置" {
                    try click(popover, x: 50, y: 38)
                    try await Task.sleep(for: .milliseconds(80))
                    #expect(popover.isVisible)
                    #expect(env.controller.mainOptions.favoritesOnly)
                }
                try click(popover, x: content.bounds.width - 50, y: 38)
            }
            try await Task.sleep(for: .milliseconds(350))
            #expect(!popover.isVisible)
            #expect(!host.hasScope)
            #expect(window.firstResponder === window, "\(action)")
        }
        host.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        field.selectText(nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(field.currentEditor() != nil)
    }

    @Test func imageDetailToolbarReceivesMouseEvents() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let image = try #require(try env.seedNativeBaseline().first { $0.kind == .image })
        env.controller.showManager()
        let host = try #require(env.controller.windows.libraryHost as? NativeLibraryController)
        let window = host.window
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        host.select(image.id)
        let content = try #require(window.contentView)
        let frame = try #require(content.superview)
        for visible in [true, false] {
            env.controller.setSidebarVisible(visible)
            try await Task.sleep(for: .milliseconds(200))
            let right = content.bounds.width
            let y = content.bounds.height - 33
            // The image scroll view used to intercept all four button centers.
            let preview = try #require(frame.hitTest(NSPoint(x: right - 151, y: y - 100)))
            #expect(preview is NSScrollView || preview.enclosingScrollView != nil)
            for inset: CGFloat in [151, 114, 77, 40] {
                #expect(frame.hitTest(NSPoint(x: right - inset, y: y)) === content)
            }
            let favorite = image.isFavorite
            try click(window, x: right - 151, y: y)
            #expect(image.isFavorite != favorite)
        }
    }

    @Test func nativeWindowFiltersScopeAndSearch() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let rows = try env.seedNativeBaseline()
        let controller = env.controller
        controller.showManager()
        let host = try #require(controller.windows.libraryHost as? NativeLibraryController)
        let window = host.window
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        #expect(window.isVisible)
        try await Task.sleep(for: .milliseconds(120))
        #expect(host.rows.count == 6)
        #expect(host.count(for: .all) == 6)
        #expect(host.count(for: .text) == 2)
        #expect(host.count(for: .images) == 1)
        #expect(host.count(for: .files) == 2)
        #expect(host.count(for: .notes) == 1)
        #expect(host.count(for: .favorites) == 1)
        #expect(host.count(for: .trash) == 1)

        #expect(host.setFilter(.favorites))
        #expect(host.rows.map(\.id) == [rows[0].id])
        #expect(host.setFilter(.images))
        #expect(host.rows.map(\.id) == [rows[2].id])
        #expect(host.setFilter(.files))
        #expect(Set(host.rows.map(\.id)) == [rows[3].id, rows[4].id])
        #expect(host.setFilter(.notes))
        #expect(host.rows.map(\.id) == [rows[5].id])
        #expect(host.setFilter(.trash))
        #expect(controller.mainOptions == .init())
        #expect(host.rows.count == 1 && host.trashSelection == host.rows.first?.id)
        #expect(host.setFilter(.all))

        #expect(host.applyScope(LibraryOptions(source: .clipboard, favoritesOnly: true)))
        #expect(host.rows.map(\.id) == [rows[0].id])
        #expect(host.hasScope)
        #expect(host.searchPrompt == "搜索筛选结果")
        #expect(host.applyScope(.init()))
        #expect(host.rows.count == 6)
        host.search("周五")
        #expect(host.setFilter(.files, source: .manual, favoritesOnly: true))
        #expect(host.rows.isEmpty)
        #expect(host.setFilter(.all, source: .all, favoritesOnly: false))
        #expect(!host.hasScope && controller.mainQuery == "周五")
        #expect(host.searchPrompt == "搜索全部记录")
        #expect(host.rows.map(\.id) == [rows[0].id])
        host.search("refused")
        #expect(host.rows.map(\.id) == [rows[2].id])
        host.search("")
        #expect(host.rows.count == 6)

        let field = try #require(host.searchField)
        #expect(field.contentType?.rawValue == "dev.zafe.local.search")
        field.selectText(nil)
        try #require(field.currentEditor() != nil)
        let prompt = try #require(field.placeholderAttributedString)
        #expect((prompt.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 14)
        let center = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        let inside = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: center,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(host.searchFocused)
        host.dismissSearchIfNeeded(inside)
        #expect(field.currentEditor() != nil)
        try click(window, x: 10, y: 80)
        #expect(!host.searchFocused)
        #expect(field.currentEditor() == nil)
        controller.setLiquidGlass(false)
        #expect(window.isOpaque)
        controller.setLiquidGlass(true)
        #expect(!window.isOpaque)
        controller.setSidebarVisible(false)
        #expect(!controller.settings.sidebarVisible)
        window.setContentSize(NSSize(width: 900, height: 520))
        window.contentView?.layoutSubtreeIfNeeded()
        controller.setSidebarVisible(true)
        #expect(controller.settings.sidebarVisible)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(host.searchField === field)
        controller.changeWorkspaceTheme(.dark)
        #expect(controller.settings.workspaceTheme == .dark)
        controller.changeWorkspaceTheme(.native)
    }

    @Test func batchContextAndToolbarShareSelectionAndRejectStaleActions() throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let rows = try env.seedNativeBaseline()
        let host = NativeLibraryController(controller: env.controller)
        defer { host.close() }
        host.select(rows[0].id)
        host.select(rows[2].id, shift: true)
        let batch = try #require(host.batch)
        for row in rows.prefix(3) {
            #expect(host.prepareContextMenu(for: row.id))
            #expect(host.batch == batch)
        }
        #expect(host.recordMenu.makeMenu(for: batch).items.filter { !$0.isSeparatorItem }.map(\.title)
                == ["已选择 3 项", "收藏剩余 2 项", "删除 3 项…"])
        host.perform(.delete, batch: batch)
        #expect(env.controller.pendingDeletion?.ids == batch.ids)
        #expect(env.controller.pendingDeletion?.permanentCount == 2)
        env.controller.pendingDeletion = nil
        host.perform(.star, batch: batch)
        let favorites = try #require(host.batch)
        #expect(favorites.actionTitle == "取消收藏 3 项")
        #expect(favorites.deleteTitle == "移到最近删除（3 项）…")
        host.perform(.delete, batch: batch)
        #expect(env.controller.pendingDeletion == nil)
        #expect(host.prepareContextMenu(for: rows[3].id))
        #expect(host.multiIDs.isEmpty && host.selectedID == rows[3].id)
        host.perform(.star, batch: favorites)
        #expect(rows.prefix(3).allSatisfy { $0.isFavorite })
        host.select(rows[4].id, command: true)
        #expect(host.batch?.deleteTitle == "永久删除 2 项…")
        host.clearSelection()
        _ = try env.store.capture(.text("refresh"))
        host.refresh()
        #expect(host.selectedID == nil && host.multiIDs.isEmpty)
    }

    @Test func trashSelectionUsesOneRangeForChecksAndMenu() throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let records = try env.seedNativeBaseline()
        #expect(env.store.delete([records[0].id, records[5].id]))
        let host = NativeLibraryController(controller: env.controller)
        defer { host.close() }
        try #require(host.setFilter(.trash))
        let rows = host.rows
        try #require(rows.count == 3)
        host.toggleTrashCheck(rows[0].id, checked: true)
        host.select(rows[2].id, shift: true)
        #expect(host.allTrashChecked)
        host.select(rows[1].id, command: true)
        let batch = try #require(host.batch)
        #expect(batch.ids == [rows[0].id, rows[2].id])
        #expect(host.prepareContextMenu(for: rows[0].id))
        #expect(host.recordMenu.makeMenu(for: batch).items.filter { !$0.isSeparatorItem }.map(\.title)
                == ["已选择 2 项", "恢复 2 项", "彻底删除 2 项…"])
        host.perform(.delete, batch: batch)
        #expect(host.pendingPurge == batch.ids)
        host.pendingPurge = nil
        host.perform(.restore, batch: batch)
        #expect(host.rows.map(\.id) == [rows[1].id] && host.checkedTrashIDs.isEmpty)
        host.toggleTrashAll(true)
        #expect(host.checkedTrashIDs == [rows[1].id])
        host.toggleTrashAll(false)
        #expect(host.selectedID == nil)
    }

    @Test func batchKeysAndBlankSpaceClicks() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        _ = try env.seedNativeBaseline()
        env.controller.showManager()
        let host = try #require(env.controller.windows.libraryHost as? NativeLibraryController)
        let window = host.window
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        host.setFilter(.files)
        func key(_ code: UInt16, _ letter: String = "") throws -> Bool {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: letter.isEmpty ? [] : .command, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code))
            return host.handleKey(event)
        }
        let changes = env.pasteboard.changeCount
        #expect(try key(0, "a"))
        #expect(host.multiIDs.count == 2)
        let primary = host.selectedID
        #expect(try key(8, "c"))
        _ = try key(36)
        #expect(env.pasteboard.changeCount == changes)
        #expect(try key(53))
        #expect(host.multiIDs.isEmpty && host.selectedID == primary)
        for x: CGFloat in [300, 740] {
            host.selectAll()
            try await Task.sleep(for: .milliseconds(260))
            try click(window, x: x, y: 110)
            #expect(host.selectedID == nil && host.multiIDs.isEmpty)
        }
        host.selectAll()
        host.search("txt")
        #expect(host.multiIDs.isEmpty)
    }

    @Test func multiSelectionTrashAndFileReferences() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let rows = try env.seedNativeBaseline()
        let controller = env.controller
        controller.showManager()
        let host = try #require(controller.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        try await Task.sleep(for: .milliseconds(100))

        host.select(rows[0].id)
        #expect(controller.mainSelection == rows[0].id)
        host.select(rows[1].id, command: true)
        #expect(controller.mainSelectedIDs == [rows[0].id, rows[1].id])
        #expect(host.multiIDs.count == 2)
        host.select(rows[0].id)
        host.select(rows[2].id, shift: true)
        #expect(controller.mainSelectedIDs == Set(rows[0...2].map(\.id)))
        #expect(host.multiIDs.count == 3)
        host.perform(.star, batch: try #require(host.batch))
        let allFavorite = rows[0...2].allSatisfy { $0.isFavorite }
        #expect(allFavorite)
        host.select(rows[0].id)
        host.toggleFavorite([rows[0].id])
        #expect(!rows[0].isFavorite)

        let validPath = try #require(rows[3].references.first?.path)
        #expect(FileManager.default.fileExists(atPath: validPath))
        host.select(rows[3].id)
        host.select(rows[4].id, command: true)
        host.perform(.delete, batch: try #require(host.batch))
        let request = try #require(controller.pendingDeletion)
        #expect(request.origin == .manager && request.permanentCount == 2 && request.includesFiles)
        controller.pendingDeletion = nil
        #expect(rows[3].deletedAt == nil && rows[4].deletedAt == nil)
        host.perform(.delete, batch: try #require(host.batch))
        host.confirmPendingDeletion()
        #expect(!env.store.records.contains { $0.id == rows[3].id || $0.id == rows[4].id })
        #expect(FileManager.default.fileExists(atPath: validPath))

        #expect(host.setFilter(.trash))
        let restored = try #require(host.rows.first)
        host.restore([restored.id])
        #expect(env.store.records.first { $0.id == restored.id }?.deletedAt == nil)
        #expect(host.setFilter(.trash))
        #expect(host.rows.isEmpty)
        #expect(host.setFilter(.all))
        host.perform(.delete, id: rows[5].id)
        #expect(rows[5].deletedAt != nil)
        #expect(host.setFilter(.trash))
        let purged = try #require(host.rows.first { $0.id == rows[5].id })
        host.toggleTrashCheck(purged.id, checked: true)
        #expect(host.multiIDs == [purged.id])
        host.perform(.delete, batch: try #require(host.batch))
        #expect(host.pendingPurge == [purged.id])
        host.confirmPurge()
        #expect(!env.store.records.contains { $0.id == purged.id })
        host.toggleTrashAll(true)
        #expect(host.checkedTrashIDs.isEmpty)
    }

    @Test func sharedDetailOCRPreviewAndFileActions() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let rows = try env.seedNativeBaseline(imageData: fixturePNG())
        let controller = env.controller
        controller.showManager()
        let host = try #require(controller.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        try await Task.sleep(for: .milliseconds(120))

        controller.changeWorkspaceTheme(.dark)
        host.window.setContentSize(NSSize(width: 1110, height: 594))
        host.search("refused")
        host.select(rows[2].id)
        #expect(host.selectedRecord === rows[2])
        let hit = try #require(ImageOCRHit.make(rows[2], query: "refused", selected: true, index: 0))
        #expect(hit.match == "Refused")
        #expect(hit.boxes.first?.width ?? 0 > 0)
        try await Task.sleep(for: .milliseconds(300))
        // Compare the image alone, excluding the counter, buttons and list.
        func overlay() throws -> PixelImage {
            let view = try #require(host.window.contentView)
            let rect = view.convert(NSRect(x: 690, y: 141, width: 250, height: 329), from: nil)
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
            view.cacheDisplay(in: rect, to: bitmap)
            return try PixelImage(image: NSImage(cgImage: #require(bitmap.cgImage), size: rect.size))
        }
        let first = try overlay()
        try click(host.window, x: 712, y: 519) // 下一处
        try await Task.sleep(for: .milliseconds(120))
        let diff = try PixelComparison.compare(reference: first, candidate: overlay())
        let bounds = try #require(diff.differenceBounds)
        #expect(bounds.minY < first.height / 3 && bounds.maxY > first.height * 2 / 3)
        try click(host.window, x: 774, y: 519) // 复制匹配行
        for _ in 0..<100 where env.pasteboard.string(forType: .string) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(env.pasteboard.string(forType: .string) == "Connection refused!")

        host.search("")
        host.perform(.path, id: rows[3].id)
        let path = try #require(rows[3].references.first?.path)
        #expect(env.pasteboard.string(forType: .string) == path)
        host.perform(.copy, id: rows[0].id)
        #expect(env.pasteboard.string(forType: .string) == rows[0].body)

        let note = rows[5]
        let document = try NoteDocument.decode(#require(note.noteDocumentData))
        let attachment = try #require(document.images.first)
        controller.previewNoteAttachment(note, attachmentID: attachment.id, origin: .manager)
        #expect(controller.windows.previewHost is NativeNotePreviewController)
        let preview = try #require(controller.windows.notePreviewWindow)
        for _ in 0..<100 where preview.title != "插图.png" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(preview.title == "插图.png")
        preview.close()
        try await Task.sleep(for: .milliseconds(50))
        #expect(controller.windows.previewHost == nil)
    }

    @Test func noteEditingConflictAndSaveFailureProtection() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let rows = try env.seedNativeBaseline()
        let note = rows[5]
        let controller = env.controller
        controller.showManager()
        let host = try #require(controller.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        host.select(note.id)
        try await Task.sleep(for: .milliseconds(120))

        let title = try #require(host.titleField)
        let detail = try #require(title.enclosingScrollView)
        let titleRect = title.convert(title.alignmentRect(forFrame: title.bounds), to: detail)
        #expect(abs(titleRect.minX - 24) <= 0.5)
        #expect(abs(detail.bounds.width - titleRect.maxX - 24) <= 0.5)
        #expect(title.contentType == .zafeNoteTitle)
        title.selectText(nil)
        let original = try #require(title.currentEditor() as? NSTextView)
        let checks = original.enabledTextCheckingTypes
        let search = try #require(host.searchField)
        search.selectText(nil)
        let queryEditor = try #require(search.currentEditor() as? NSTextView)
        #expect(!queryEditor.isAutomaticSpellingCorrectionEnabled)
        #expect(!queryEditor.isAutomaticTextReplacementEnabled)
        #expect(!queryEditor.isAutomaticTextCompletionEnabled)
        title.selectText(nil)
        #expect((title.currentEditor() as? NSTextView)?.enabledTextCheckingTypes == checks)
        try #require(host.window.makeFirstResponder(nil))
        title.stringValue = "内容库标题"
        title.dirty = true
        #expect(host.finishEditing())
        #expect(note.title == "内容库标题")

        let editor = try #require(host.editor)
        env.store.updateNote(note, body: "来自另一个窗口")
        editor.content.append(NSAttributedString(string: "追加"))
        editor.commitDocument()
        #expect(note.body == "来自另一个窗口")
        let copy = try #require(env.store.records.first { $0.title.hasPrefix("冲突副本") })
        #expect(copy.body == "图文便签追加")
        let copyData = try #require(copy.noteDocumentData)
        let copyImage = try #require(try NoteDocument.decode(copyData).images.first)
        #expect(env.store.delete(note))
        env.store.permanentlyDeleteTrashed([note.id])
        #expect(try !env.store.noteAttachmentData(for: copy, image: copyImage).isEmpty)

        host.select(copy.id)
        try await Task.sleep(for: .milliseconds(120))
        let copyTitle = try #require(host.titleField)
        env.store.updateNote(copy, title: "外部标题")
        copyTitle.stringValue = "草稿标题"
        copyTitle.dirty = true
        #expect(host.finishEditing())
        #expect(copy.title == "外部标题")
        #expect(env.store.records.contains { $0.title.hasPrefix("冲突副本") && $0.title.contains("草稿标题") })
        copyTitle.stringValue = String(repeating: "字", count: 4000)
        copyTitle.dirty = true
        #expect(!host.finishEditing())
        #expect(!host.windowShouldClose(host.window))
        #expect(env.store.records.contains { $0.id == copy.id && $0.deletedAt == nil })
        copyTitle.stringValue = "已修复"
        #expect(host.finishEditing())
        #expect(copy.title == "已修复")
        #expect(await controller.flushNoteEditors())
    }

    @Test func rowTargetReceivesClicks() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        _ = try env.seedNativeBaseline()
        let controller = env.controller
        controller.showManager()
        let host = try #require(controller.windows.libraryHost as? NativeLibraryController)
        let window = host.window
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        try await Task.sleep(for: .milliseconds(150))
        let root = try #require(window.contentView)
        func targets(_ view: NSView) -> [LibraryRowTarget.Target] {
            if let target = view as? LibraryRowTarget.Target { return [target] }
            return view.subviews.flatMap(targets)
        }
        let all = targets(root)
        #expect(all.count >= 5)
        func click(_ target: LibraryRowTarget.Target, modifiers: NSEvent.ModifierFlags = [], time: Bool = false) throws {
            let x = time ? target.bounds.maxX - 31 : target.bounds.midX
            let point = target.convert(NSPoint(x: x, y: target.bounds.midY), to: nil)
            #expect(root.hitTest(point) === target)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
            }
        }
        let first = try #require(all.first)
        let list = try #require(first.enclosingScrollView)
        let rowRect = first.convert(first.bounds, to: list)
        #expect(abs(rowRect.minX + 8 - PanelScrollStyling.columnInset) <= 0.5)
        #expect(abs(list.bounds.width - rowRect.maxX - PanelScrollStyling.columnInset) <= 0.5)
        try click(first)
        #expect(controller.mainSelection == first.row.id)
        let second = try #require(targets(root).first { $0.row.id != first.row.id })
        try click(second, time: true)
        #expect(controller.mainSelection == first.row.id)
        #expect(controller.copiedRecordID == second.row.id)
        let originalFrame = first.convert(first.bounds, to: nil)
        try click(second, modifiers: .command)
        #expect(controller.mainSelectedIDs == [first.row.id, second.row.id])
        try await Task.sleep(for: .milliseconds(220))
        let firstAgain = try #require(targets(root).first { $0.row.id == first.row.id })
        #expect(firstAgain.convert(firstAgain.bounds, to: nil) == originalFrame)
        try click(firstAgain, modifiers: .command)
        #expect(controller.mainSelectedIDs == [second.row.id])
        try click(firstAgain, modifiers: .shift)
        let before = env.pasteboard.changeCount
        try click(firstAgain, time: true)
        #expect(controller.mainSelectedIDs == [first.row.id])
        #expect(env.pasteboard.changeCount == before)
        try await Task.sleep(for: .milliseconds(220))
        let after = try #require(targets(root).first { $0.row.id == first.row.id })
        #expect(after.convert(after.bounds, to: nil) == originalFrame)
    }
}

extension NativeLibraryTests {
    @Test func draftSurvivesNavigationAndCrossWindowDeletion() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let note = try env.seedNativeBaseline()[5]
        let c = env.controller
        c.showManager()
        let host = try #require(c.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        host.select(note.id)
        try await Task.sleep(for: .milliseconds(120))
        func invalidate(_ field: QuickInput.Field) {
            field.stringValue = String(repeating: "字", count: 4000)
            field.dirty = true
        }
        let field = try #require(host.titleField)
        invalidate(field)
        let count = env.store.records.count
        host.search("周五")
        #expect(!host.setFilter(.images))
        #expect(!host.applyScope(.init(source: .clipboard, favoritesOnly: true)))
        c.newNote(origin: .manager)
        c.requestDeletion(of: [note], origin: .manager)
        #expect(env.store.records.count == count && note.deletedAt == nil)
        #expect(c.mainSelection == note.id && c.mainQuery.isEmpty && field.dirty)
        field.stringValue = "内容库"
        try #require(host.finishEditing())

        c.openNoteEditor(note)
        c.windows.noteEditorWindow?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        try await Task.sleep(for: .milliseconds(120))
        let independent = try #require(c.windows.noteEditorHost?.titleField)
        invalidate(independent)
        #expect(!env.store.delete(note))
        c.showDesktopNote(note)
        #expect(c.windows.noteEditorID == note.id && c.desktopNotes.panels.isEmpty)
        independent.stringValue = "独立编辑"
        c.showDesktopNote(note)
        let panel = try #require(c.desktopNotes.panels[note.id])
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        try await Task.sleep(for: .milliseconds(120))
        let desktop = try #require(panel.inputHost.titleField)
        invalidate(desktop)
        panel.toggleCollapse()
        panel.performClose(nil)
        #expect(!panel.state.collapsed && panel.isVisible)
        #expect(!env.store.delete(note))
        #expect(!(await c.flushNoteEditors()))
        desktop.stringValue = "桌面"
        host.retry(try #require(env.store.notice))
        #expect(note.title == "桌面" && !desktop.dirty)
        #expect(await c.flushNoteEditors())
        #expect(env.store.delete(note))
        #expect(c.desktopNotes.panels[note.id] == nil)
    }

    @Test func changedProtectionRequiresNewConsentEvenWithSameCount() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let records = try env.seedNativeBaseline()
        let c = env.controller
        let a = records[0], b = records[1]
        c.requestDeletion(of: [a, b], origin: .manager)
        let original = try #require(c.pendingDeletion)
        #expect(original.permanentIDs == [b.id])
        env.store.setFavorite(b, true)
        env.store.setFavorite(a, false)
        c.confirmPendingDeletion()
        try await Task.sleep(for: .milliseconds(50))
        let updated = try #require(c.pendingDeletion)
        #expect(original.id != updated.id && updated.permanentIDs == [a.id])
        #expect(env.store.records.contains(a) && env.store.records.contains(b))
        #expect(a.deletedAt == nil && b.deletedAt == nil)
        c.pendingDeletion = nil
        c.confirmPendingDeletion()
        #expect(env.store.records.contains(a))
        c.requestDeletion(of: [a, b], origin: .manager)
        c.confirmPendingDeletion()
        #expect(!env.store.records.contains(a) && b.deletedAt != nil)
    }

    @Test func conflictAttachmentRetryAndIndependentQueries() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let note = try env.seedNativeBaseline()[5]
        let c = env.controller
        c.showManager()
        let host = try #require(c.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        host.search("图文")
        c.quickQuery = "周五"
        c.showQuickDetail(note)
        let quick = try #require(c.quickHost as? NativeQuickPanelController)
        quick.panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        try await Task.sleep(for: .milliseconds(150))
        #expect(c.mainQuery == "图文" && c.quickQuery == "周五")
        let editor = try #require(host.editor)
        let other = try #require(quick.editor)
        let doc = try NoteDocument.decode(#require(note.noteDocumentData))
        let image = try #require(doc.images.first)
        let source = try env.store.noteAttachmentURL(for: note, image: image)
        let backup = env.root.appendingPathComponent("paused.png")
        other.content.append(NSAttributedString(string: "快捷面板"))
        other.commitDocument()
        try FileManager.default.moveItem(at: source, to: backup)
        editor.content.append(NSAttributedString(string: "内容库"))
        editor.commitDocument()
        #expect(editor.hasPendingEdit && !host.finishEditing())
        #expect(!env.store.delete(note))
        #expect(!env.store.records.contains { $0.title.hasPrefix("冲突副本") })
        let notice = try #require(env.store.notice)
        try FileManager.default.moveItem(at: backup, to: source)
        host.retry(notice)
        #expect(!editor.hasPendingEdit && note.body == "图文便签快捷面板")
        let copy = try #require(env.store.records.first { $0.title.hasPrefix("冲突副本") })
        #expect(copy.body == "图文便签内容库")
        #expect(try env.store.noteAttachmentData(for: copy, image: image) == Data(contentsOf: source))
    }

    @Test func diskSaveFailureBlocksCloseAndRetryPersists() async throws {
        let library = try TestLibrary()
        defer { library.clean() }
        var failSave = false
        let store = try LibraryStore(directory: library.root.appendingPathComponent("Library"),
                                     settings: library.settings, saveNoteChanges: { context in
            if failSave { throw CocoaError(.fileWriteOutOfSpace) }
            try context.save()
        })
        let note = try #require(store.newNote())
        let board = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        let c = AppController(store: store, settings: library.settings, pasteboard: board)
        defer { c.stop() }
        c.showManager()
        let host = try #require(c.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        try await Task.sleep(for: .milliseconds(120))
        failSave = true
        store.updateNote(note, title: "重试后仍在")
        #expect(!host.windowShouldClose(host.window))
        let notice = try #require(store.notice)
        #expect(notice.action == .retrySave)
        failSave = false
        host.retry(notice)
        #expect(store.notice == nil)
        #expect(try library.store(inMemory: false).records.first?.title == "重试后仍在")
    }

    @Test func keyboardRangeScrollAndImageResolution() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        for i in 0..<24 { _ = try env.store.capture(.text("键盘测试 \(i)")) }
        let c = env.controller
        c.showManager()
        let host = try #require(c.windows.libraryHost as? NativeLibraryController)
        host.window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        try await Task.sleep(for: .milliseconds(120))
        func step(_ code: UInt16) throws {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
                timestamp: 0, windowNumber: host.window.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
            try #require(host.handleKey(key))
        }
        for _ in 0..<18 { try step(125) }
        #expect(host.multiIDs == Set(host.rows.prefix(19).map(\.id)))
        try step(126)
        #expect(host.multiIDs == Set(host.rows.prefix(18).map(\.id)))
        try await Task.sleep(for: .milliseconds(300))
        let scroll = try #require(host.listScroll)
        #expect(scroll.contentView.bounds.minY > 0)
        host.search("键盘测试 21")
        #expect(host.multiIDs.isEmpty && host.rows.count == 1)
        #expect([1, 1.5, 3, 8].map { ZoomableImageView.decodeSize(for: $0) } == [2048, 4096, 8192, 8192])
    }

    @Test func imagePinchKeepsPointerOverTheSamePixel() {
        let viewport = CGSize(width: 400, height: 300)
        let fit = CGSize(width: 400, height: 200)
        let initial = ImagePinch(zoom: 1, offset: .zero, anchor: UnitPoint(x: 0.75, y: 0.5))
        let enlarged = initial.target(magnification: 2, fit: fit, viewport: viewport)
        #expect(enlarged.zoom == 2)
        #expect(enlarged.offset == CGPoint(x: 300, y: 50))
        let panned = ImagePinch(zoom: 2, offset: CGPoint(x: 150, y: 80), anchor: .center)
        #expect(panned.target(magnification: 1.5, fit: fit, viewport: viewport).offset == CGPoint(x: 325, y: 195))
        let small = panned.target(magnification: 0.1, fit: fit, viewport: viewport)
        #expect(small.zoom == 0.25 && small.offset == .zero)
        #expect(panned.target(magnification: 10, fit: fit, viewport: viewport).zoom == 8)
        let original = ImagePinch(zoom: 12, offset: .zero, anchor: .center)
        #expect(original.target(magnification: 0.9, fit: fit, viewport: viewport).zoom == 10.8)
    }

    @Test func zoomedOCRMovesBothScrollAxes() async throws {
        let png = try samplePNG()
        let bitmap = try #require(NSBitmapImageRep(data: png)?.cgImage)
        let image = RecordImage(image: bitmap, pixelWidth: 1600, pixelHeight: 1200)
        func content(_ origin: CGFloat) -> ZoomableImageView {
            ZoomableImageView(image: image, zoom: .constant(4),
                              boxes: [CGRect(x: origin, y: origin, width: 0.06, height: 0.05)])
        }
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 560, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: content(0.05))
        host.sizingOptions = []
        window.contentView = host
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(120))
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = findScroll(child) { return scroll }
            }
            return nil
        }
        let scroll = try #require(findScroll(host))
        host.rootView = content(0.8)
        try await Task.sleep(for: .milliseconds(200))
        let far = scroll.contentView.bounds.origin
        #expect(far.x > 500 && far.y > 400)
        host.rootView = content(0.05)
        try await Task.sleep(for: .milliseconds(200))
        let near = scroll.contentView.bounds.origin
        #expect(near.x < 10 && near.y < 10)

        #expect(!scroll.usesPredominantAxisScrolling)
        for phase in [NSEvent.Phase.began, .changed, .ended] {
            let pan = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                           wheel1: -80, wheel2: -120, wheel3: 0))
            pan.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
            let event = try #require(NSEvent(cgEvent: pan))
            scroll.scrollWheel(with: event)
            try await Task.sleep(for: .milliseconds(60))
        }
        let moved = scroll.contentView.bounds.origin
        #expect(moved.x > near.x)
        #expect(moved.y > near.y)
    }
}

extension NativeLibraryTests {
    @Test func feedbackFitsNarrowWindowsWithoutChangingFocus() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let c = env.controller
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 380, height: 232),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        env.store.notify("已移到最近删除，保留 7 天", level: .success, action: .undoDelete([], .now), surface: .quick)
        env.store.notify("保存失败：可用空间不足，请释放空间后重试。", action: .retrySave, surface: .library)
        env.store.notify("未找到文件，请重新选择。", level: .warning, action: .relocate(recordID: UUID(), referenceID: UUID()), surface: .settings)
        let undo = try #require(env.store.notice(for: .quick))
        let error = try #require(env.store.notice(for: .library))
        let warning = try #require(env.store.notice(for: .settings))
        for theme in WorkspaceTheme.allCases {
            let root = NSHostingView(rootView: VStack(spacing: 8) {
                WorkspaceFeedback(controller: c, notice: undo).frame(width: 236)
                WorkspaceFeedback(controller: c, notice: error)
                WorkspaceFeedback(controller: c, notice: warning)
            }.padding(8).frame(width: 380, height: 232).background(theme.surface).workspaceTheme(theme))
            window.contentView = root
            theme.apply(to: window, opaque: true)
            window.orderFrontRegardless()
            let responder = window.firstResponder
            try await Task.sleep(for: .milliseconds(90))
            root.layoutSubtreeIfNeeded()
            #expect(window.firstResponder === responder)
            let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: rep)
            let bitmap = try #require(rep.cgImage)
            #expect(bitmap.width >= 380 && bitmap.height >= 232)
            if ProcessInfo.processInfo.environment["ZAFE_FEEDBACK_SNAPSHOTS"] == "1" {
                let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                let png = try #require(rep.representation(using: .png, properties: [:]))
                try png.write(to: repo.appendingPathComponent(".build/feedback-\(theme.rawValue).png"))
            }
        }
    }

    @Test func undoOnlyRestoresTheOriginalDeletion() throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let c = env.controller
        let record = try env.store.capture(.text("撤销"), favorite: true)
        env.store.notify("保存失败", action: .retrySave, surface: .quick)
        c.requestDeletion(of: [record], origin: .quickPanel)
        let undo = try #require(env.store.toast(for: .quick))
        #expect(undo.action?.title == "撤销")
        c.handleNotice(undo)
        #expect(record.deletedAt == nil)
        c.requestDeletion(of: [record], origin: .quickPanel)
        #expect(env.store.notice(for: .quick)?.action == .retrySave)
        let stale = try #require(env.store.toast(for: .quick))
        env.store.restore(record)
        try #require(env.store.delete(record, now: .now.addingTimeInterval(1)))
        c.handleNotice(stale)
        #expect(record.deletedAt != nil)
    }

    @Test func recordMenuTracksKindFavoriteAndDeletion() throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let text = try env.store.capture(.text("菜单测试"), favorite: true)
        let menu = RecordMenu()
        let items = menu.makeMenu(for: text).items
        #expect(items.compactMap { $0.representedObject as? String } == ["copy", "open-preview", "pin-record", "convert", "star", "delete"])
        #expect(items.contains { $0.title == "取消收藏" })
        try #require(env.store.delete(text))
        #expect(menu.makeMenu(for: text).items.map(\.title) == ["恢复", "彻底删除…"])
        let note = try #require(env.store.newNote())
        #expect(menu.makeMenu(for: note).items.compactMap { $0.representedObject as? String } == ["copy", "open-native-note", "desktop-note", "star", "delete"])
    }

    @Test func pinRecordsWithoutCopying() throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let store = env.store
        let file = env.root.appendingPathComponent("reference.txt")
        try Data("file".utf8).write(to: file)
        let text = try store.capture(.text("原文"))
        let image = try store.capture(.image(samplePNG()))
        let files = try store.capture(.files([file]))
        let changeCount = env.pasteboard.changeCount
        for record in [text, image, files] {
            try env.controller.pinRecord(record)
        }
        #expect(env.pasteboard.changeCount == changeCount)
        try #require(store.delete(text))
        #expect(throws: AppActionError.self) { try env.controller.pinRecord(text) }
        let pins = try PinArchive(directory: env.root.appendingPathComponent("Pins")).load()
        try #require(pins.count == 3)
        guard case .text("原文") = pins[0].content, case .image = pins[1].content,
              case .file = pins[2].content else {
            Issue.record("贴图内容与原记录不符")
            return
        }
    }

    @Test func notePreviewShowsAttachmentNameAndTheme() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let note = try #require(env.store.newNote())
        let attachment = try env.store.addNoteAttachment(to: note, data: fixturePNG(), originalName: "pixel.png")
        #expect(env.store.updateNote(note, document: NoteDocument(blocks: [.image(attachment)])))
        env.controller.previewNoteAttachment(note, attachmentID: attachment.id, origin: .manager)
        let preview = try #require(env.controller.windows.notePreviewWindow)
        preview.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        #expect(preview.title == "pixel.png")
        #expect(preview.level == .statusBar)
        #expect(preview.contentView is PanelHostingView<NoteAttachmentPreview>)
        preview.setContentSize(NSSize(width: 710, height: 506))
        func imageScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = imageScroll(child) { return scroll }
            }
            return nil
        }
        let root = try #require(preview.contentView)
        for _ in 0..<100 where imageScroll(root) == nil { try await Task.sleep(for: .milliseconds(20)) }
        let scroll = try #require(imageScroll(root))
        let doc = try #require(scroll.documentView)
        let height = doc.frame.height
        try #require(height > 400)
        try click(preview, x: root.bounds.midX, y: 30) // 放大图片
        try await Task.sleep(for: .milliseconds(180))
        #expect(abs(doc.frame.height - height * 1.25) < 2)
        env.controller.changeWorkspaceTheme(.light)
        #expect(preview.appearance?.name == .aqua)
        preview.close()
        try await Task.sleep(for: .milliseconds(50))
        #expect(env.controller.windows.previewHost == nil)
    }
}
