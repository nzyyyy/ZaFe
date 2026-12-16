import AppKit
import Carbon
import ImageIO
import SwiftData
import SwiftUI
import Testing
import UniformTypeIdentifiers
import WebKit
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct LibraryQuickPanelTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func statusMenuConsumesOnlyTheQueuedScreenshotPressOnce() throws {
        var event: EventRef?
        let status = CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                                 GetCurrentEventTime(), 0, &event)
        try #require(status == noErr)
        let press = try #require(event)
        defer { ReleaseEvent(press) }
        var key = EventHotKeyID(signature: 0x5A614665, id: 98765)
        let result = SetEventParameter(press, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                       MemoryLayout<EventHotKeyID>.size, &key)
        try #require(result == noErr)
        try #require(PostEventToQueue(GetMainEventQueue(), press, Int16(kEventPriorityStandard)) == noErr)
        defer { RemoveEventFromQueue(GetMainEventQueue(), press) }
        #expect(!GlobalHotKey.takeQueuedPress(id: key.id + 1))
        #expect(GlobalHotKey.takeQueuedPress(id: key.id))
        #expect(!GlobalHotKey.takeQueuedPress(id: key.id))
    }

    @Test func screenshotPreservesPanelsAndBlocksCompetingShortcutsUntilCancelled() async throws {
        let application = NSApplication.shared
        let library = try TestLibrary(); defer { library.clean() }
        let pasteboard = NSPasteboard(name: .init("ZaFeCapture-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let controller = AppController(store: try library.store(), settings: library.settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        defer { controller.stop() }
        controller.toggleQuickPanel()
        let panel = try #require(application.windows.first { $0 is QuickPanel && $0.delegate === controller })
        try await waitForQuickPanelPresentation(controller, panel: panel)
        controller.quickQuery = "keep me"
        controller.translation.requestSelectionAccess = { Issue.record("unexpected authorization request"); return false }
        for pinned in [false, true] {
            controller.isPinned = pinned
            controller.captureTools.prepareSelection()
            #expect(controller.captureTools.isSelecting)
            controller.windowDidResignKey(.init(name: NSWindow.didResignKeyNotification, object: panel))
            for action in HotKeyAction.allCases where action != .screenshot { controller.performShortcut(action) }
            #expect(panel.isVisible)
            #expect(controller.quickQuery == "keep me")
            #expect(controller.isPinned == pinned)
            controller.performShortcut(.screenshot)
            #expect(!controller.captureTools.isCapturing)
            #expect(panel.isVisible)
        }
        controller.performShortcut(.translateInput)
        let translation = try #require(application.windows.first { $0.delegate === controller.translation })
        controller.captureTools.prepareSelection()
        controller.translation.windowDidResignKey(.init(name: NSWindow.didResignKeyNotification, object: translation))
        #expect(translation.isVisible)
        controller.performShortcut(.screenshot)
        #expect(!controller.translation.isSelectingScreen)
        #expect(translation.isVisible)
    }

    @Test func translationShortcutsReuseThePanelWithoutSubmittingOnlineText() async throws {
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let pasteboard = NSPasteboard(name: .init("ZaFeTranslationTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        #expect(pasteboard.setString("Original text", forType: .string))
        let model = ModelTranslationConfiguration(address: "https://example.test", model: "test-model")
        #expect(try library.settings.saveTranslationModel(model, key: "shortcut-test-key"))
        defer { try? library.settings.deleteTranslationModel(model.id) }
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        defer { controller.stop() }

        controller.performShortcut(.translateClipboard)
        // Keep the panel visible when other tests running in parallel take key status.
        controller.translation.isPinned = true
        #expect(controller.translation.model.origin == .clipboard)
        #expect(controller.translation.model.text == "Original text")
        #expect(controller.translation.model.runs.isEmpty)
        let panel = try #require(application.windows.first {
            $0.title == "ZaFe 翻译" && !existingWindows.contains(ObjectIdentifier($0))
        })
        try await Task.sleep(for: .milliseconds(50))
        #expect(panel.isVisible)
        let webView = try #require(findWebView(in: panel.contentView))
        let clipboardFocus = try? await webView.evaluateJavaScript(
            "document.activeElement?.matches('[data-field=\"translationText\"]') ?? false"
        )
        #expect((clipboardFocus as? Bool) != true)

        controller.performShortcut(.translateInput)
        #expect(controller.translation.model.origin == .input)
        #expect(controller.translation.model.text == "Original text")
        #expect(pasteboard.string(forType: .string) == "Original text")
        let focused = try await waitForBool(webView, attempts: 200, script: "document.activeElement?.matches('[data-field=\"translationText\"]') ?? false")
        #expect(focused)
        let caret = try? await webView.evaluateJavaScript("""
        (() => { const el = document.querySelector('[data-field="translationText"]');
          return el ? el.selectionStart + ',' + el.selectionEnd : ''; })()
        """)
        #expect(caret as? String == "13,13")

        var requested = false
        controller.translation.requestSelectionAccess = { requested = true; return false }
        controller.performShortcut(.translateSelection)
        #expect(requested)
        #expect(!panel.isVisible)
        #expect(controller.translation.model.text == "Original text")
    }

    @Test func translationPanelDismissesOnFocusLossUnlessPinnedOrPresentingASheet() throws {
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        let library = try TestLibrary(); defer { library.clean() }
        let pasteboard = NSPasteboard(name: .init("ZaFeTranslationTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let clipboard = ClipboardMonitor(store: try library.store(), pasteboard: pasteboard)
        let translation = TranslationController(settings: library.settings, clipboard: clipboard)
        defer { translation.stop() }

        translation.open(.input, from: nil, menuAnchor: nil)
        let panel = try #require(application.windows.first {
            $0.title == "ZaFe 翻译" && !existingWindows.contains(ObjectIdentifier($0))
        })
        let resignKey = Notification(name: NSWindow.didResignKeyNotification, object: panel)

        translation.model.text = "Keep this text"
        translation.isPinned = true
        NotificationCenter.default.post(resignKey)
        #expect(panel.isVisible)
        #expect(translation.model.text == "Keep this text")

        translation.isPinned = false
        NotificationCenter.default.post(resignKey)
        #expect(!panel.isVisible)
        #expect(translation.model.text == "Keep this text")

        translation.open(.input, from: nil, menuAnchor: nil)
        translation.model.text = "Keep this text"
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 100),
                             styleMask: [.titled], backing: .buffered, defer: false)
        panel.beginSheet(sheet)
        defer { panel.endSheet(sheet) }
        try #require(panel.attachedSheet === sheet)
        NotificationCenter.default.post(resignKey)
        #expect(panel.isVisible)
        #expect(translation.model.text == "Keep this text")
    }

    @Test func quickNotesStayInPanelAndEditingKeysDoNotActivateListActions() async throws {
        let application = NSApplication.shared
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("保留剪贴板", forType: .string)
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        defer {
            controller.stop()
            for window in application.windows where !existingWindows.contains(ObjectIdentifier(window)) { window.close() }
        }
        controller.newNote()
        let note = try #require(controller.quickDetail)
        #expect(controller.isPinned)
        let panel = try #require(application.windows.first {
            $0 is QuickPanel && $0.delegate === controller && !existingWindows.contains(ObjectIdentifier($0))
        })
        try await waitForQuickPanelPresentation(controller, panel: panel)
        #expect(panel.isVisible)
        try #require(application.keyWindow === panel)
        #expect(controller.quickSelection == note.id)
        for adjusting in [false, true] {
            controller.isAdjustingPanelAppearance = adjusting
            for code: UInt16 in [36, 76, 125, 126] {
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                        windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code))
                #expect(controller.handleKey(event) === event)
                #expect(controller.quickDetail?.id == note.id)
            }
        }
        let appearanceEscape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                           windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(controller.handleKey(appearanceEscape) == nil)
        #expect(!controller.isAdjustingPanelAppearance)
        #expect(controller.quickDetail?.id == note.id)
        store.updateNote(note, title: "标题", body: "正文\n第二行")
        controller.closeQuickDetail()
        #expect(controller.quickDetail == nil)
        #expect(panel.isVisible)
        controller.activateFromQuick(note)
        #expect(controller.quickDetail?.body == "正文\n第二行")
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(controller.handleKey(escape) == nil)
        #expect(controller.quickDetail == nil)
        #expect(panel.isVisible)
        controller.showQuickDetail(note)
        store.delete(note)
        #expect(controller.quickDetail == nil)
        #expect(store.visibleRecords(query: "", filter: .notes).isEmpty)
        #expect(store.visibleRecords(query: "", filter: .trash).first?.id == note.id)
        #expect(pasteboard.string(forType: .string) == "保留剪贴板")
    }

    @Test func fileAndClipboardDetailsStayInPanelAndCopyRequiresAnAction() async throws {
        let application = NSApplication.shared
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let text = try store.capture(.text("标题\n完整正文"))
        let image = try store.capture(.image(samplePNG()))
        let files = try store.capture(.files([library.file()]))
        let manualFile = try #require(store.addFiles([library.file("manual.txt")]))
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("保留剪贴板", forType: .string)
        let changeCount = pasteboard.changeCount
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        defer {
            controller.stop()
            for window in application.windows where window.delegate === controller { window.close() }
        }
        controller.isPinned = true
        controller.toggleQuickPanel()
        let panel = try #require(application.windows.first { $0 is QuickPanel && $0.delegate === controller })
        try await waitForQuickPanelPresentation(controller, panel: panel)
        for (record, filter) in [(image, LibraryFilter.images), (files, .files), (manualFile, .files)] {
            controller.quickFilter = filter
            controller.showQuickDetail(record)
            #expect(controller.quickDetail?.id == record.id)
            #expect(panel.isVisible)
            #expect(pasteboard.changeCount == changeCount)
            controller.closeQuickDetail()
            #expect(controller.quickDetail == nil)
            #expect(controller.quickSelection == nil)
        }

        controller.quickFilter = .text
        controller.quickQuery = "完整正文"
        controller.showQuickDetail(text)
        #expect(controller.quickDetail?.id == text.id)
        #expect(application.windows.filter { $0.delegate === controller } == [panel])
        #expect(pasteboard.string(forType: .string) == "保留剪贴板")
        try #require(application.keyWindow === panel)
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(controller.handleKey(enter) === enter)
        #expect(pasteboard.changeCount == changeCount)
        #expect(controller.handleKey(escape) == nil)
        #expect(controller.quickDetail == nil)
        #expect(controller.quickSelection == nil)
        #expect(controller.quickFilter == .text)
        #expect(controller.quickQuery == "完整正文")
        #expect(panel.isVisible)
        #expect(controller.handleKey(enter) === enter)
        #expect(pasteboard.changeCount == changeCount)
        controller.activateFromQuick(text)
        #expect(pasteboard.string(forType: .string) == text.body)

        controller.showQuickDetail(text)
        store.delete(text)
        #expect(controller.quickDetail == nil)
        #expect(panel.isVisible)
    }

    @Test func quickPanelFrameValidationAndScreenConstraints() {
        let defaults = MemoryDefaults()
        #expect(QuickPanel.savedFrame(in: defaults) == nil)
        for value in ["invalid", "{{0, 0}, {0, 600}}", "{{nan, 0}, {460, 600}}", "{{0, 0}, {-460, 600}}"] {
            defaults.set(value, forKey: QuickPanel.frameKey)
            #expect(QuickPanel.savedFrame(in: defaults) == nil)
        }
        let main = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let secondary = NSRect(x: -1280, y: 100, width: 1280, height: 800)
        let frame = NSRect(x: -1000, y: 200, width: 600, height: 650)
        defaults.set(NSStringFromRect(frame), forKey: QuickPanel.frameKey)
        #expect(QuickPanel.savedFrame(in: defaults) == frame)
        #expect(QuickPanel.constrainedFrame(frame, visibleFrames: [main, secondary], fallback: main) == frame)
        let recovered = QuickPanel.constrainedFrame(frame, visibleFrames: [main], fallback: main)
        #expect(main.insetBy(dx: 8, dy: 8).contains(recovered))
        #expect(recovered.size == frame.size)
        let oversized = QuickPanel.constrainedFrame(NSRect(x: -50, y: -50, width: 3000, height: 2000), visibleFrames: [main], fallback: main)
        #expect(oversized == main.insetBy(dx: 8, dy: 8))
        let small = QuickPanel.constrainedFrame(NSRect(x: 200, y: 200, width: 100, height: 100), visibleFrames: [main], fallback: main)
        #expect(small.size == QuickPanel.minimumSize)
        let partial = QuickPanel.constrainedFrame(NSRect(x: 1300, y: 800, width: 460, height: 600), visibleFrames: [main], fallback: main)
        #expect(main.insetBy(dx: 8, dy: 8).contains(partial))
    }

    @Test func quickPanelRestoresFrameWithoutAutomaticallySelectingRecords() async throws {
        let application = NSApplication.shared
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        _ = try store.capture(.text("first"))
        _ = try store.capture(.text("second"))
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        defer {
            for window in application.windows where !existingWindows.contains(ObjectIdentifier(window)) { window.close() }
        }
        let screen = try #require(NSScreen.main).visibleFrame
        let target = QuickPanel.constrainedFrame(NSRect(x: (screen.midX - 260).rounded(.down), y: (screen.midY - 240).rounded(.down),
                                                        width: 520, height: 480),
                                                visibleFrames: [screen], fallback: screen)
        do {
            let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard)
            controller.clipboard.stop()
            defer { controller.stop() }
            controller.toggleQuickPanel()
            #expect(controller.quickSelection == nil)
            let panel = try #require(application.windows.first { $0 is QuickPanel && $0.delegate === controller } as? QuickPanel)
            #expect(panel.styleMask.contains(.resizable))
            #expect(!panel.isOpaque)
            #expect(panel.backgroundColor == .clear)
            try await waitForQuickPanelPresentation(controller, panel: panel)
            #expect(panel.alphaValue == 1)
            #expect(panel.glassView == nil)
            let container = try #require(panel.contentView)
            #expect(!container.isOpaque)
            #expect(container.layer?.cornerRadius == QuickPanel.cornerRadius)
            let webView = try #require(findWebView(in: container))
            #expect(webView.alphaValue == 1)
            panel.setFrame(target, display: false)
            container.layoutSubtreeIfNeeded()
            #expect(webView.frame == container.bounds)
            controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: panel))
            #expect(QuickPanel.savedFrame(in: library.settings.defaults) == target)
            controller.newNote()
            #expect(panel.frame == target)
            controller.closeQuickDetail()
            #expect(panel.frame == target)
            controller.isAdjustingPanelAppearance = true
            let selection = controller.quickSelection
            for code: UInt16 in [36, 76, 123, 124, 125, 126] {
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                        windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code))
                #expect(controller.handleKey(event) === event)
                #expect(controller.quickSelection == selection)
                #expect(panel.isVisible)
                #expect(pasteboard.types?.isEmpty != false)
            }
            let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            #expect(controller.handleKey(escape) == nil)
            #expect(!controller.isAdjustingPanelAppearance)
            #expect(panel.isVisible)
            let down = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125))
            #expect(controller.handleKey(down) === down)
            #expect(controller.quickSelection == selection)
            controller.isAdjustingPanelAppearance = true
            controller.closeQuickPanel(returnFocus: false)
            #expect(!controller.isAdjustingPanelAppearance)
            controller.toggleQuickPanel()
            #expect(!controller.isAdjustingPanelAppearance)
            #expect(panel.frame == target)
            #expect(controller.quickSelection == nil)
            controller.quickFilter = .text
            controller.quickQuery = "first"
            controller.isPinned = false
            controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
            #expect(!panel.isVisible)
            controller.toggleQuickPanel()
            #expect(controller.quickQuery.isEmpty)
            #expect(controller.quickFilter == .all)
            #expect(controller.quickRecords.count == store.visibleRecords(query: "", filter: .all).count)
            controller.closeQuickPanel(returnFocus: false)
        }
        let settings = AppSettings(defaults: library.settings.defaults)
        let controller = AppController(store: store, settings: settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        defer { controller.stop() }
        controller.toggleQuickPanel()
        #expect(controller.quickSelection == nil)
        let panel = try #require(application.windows.first { $0 is QuickPanel && $0.delegate === controller })
        #expect(panel.frame == target)
        controller.closeQuickPanel(returnFocus: false)
    }

    @Test func quickPanelOpensWithoutFocusingControls() async throws {
        let application = NSApplication.shared
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        _ = try store.capture(.text("first"))
        let files = try store.capture(.files([library.file()]))
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        defer {
            controller.stop()
            for window in application.windows where window.delegate === controller { window.close() }
        }
        controller.toggleQuickPanel()
        let panel = try #require(application.windows.first { $0 is QuickPanel && $0.delegate === controller })
        controller.quickQuery = "first"

        try await waitForQuickPanelPresentation(controller, panel: panel)

        final class ClickProbe: NSView {
            var receivedClick = false
            override var mouseDownCanMoveWindow: Bool { false }
            override func mouseDown(with event: NSEvent) { receivedClick = true }
        }
        let content = try #require(panel.contentView)
        let probe = ClickProbe(frame: NSRect(x: 60, y: 60, width: 40, height: 40))
        content.addSubview(probe)
        controller.isPinned = true
        panel.resignKey()
        #expect(panel.isVisible)
        #expect(!panel.isKeyWindow)
        let location = probe.convert(NSPoint(x: 20, y: 20), to: nil)
        let mouseDown = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
                                                        windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        panel.sendEvent(mouseDown)
        #expect(panel.isKeyWindow)
        #expect(probe.receivedClick)
        probe.removeFromSuperview()
        controller.isPinned = false

        for _ in 0..<2 {
            controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
            #expect(!panel.isVisible)
            try await Task.sleep(for: .milliseconds(50))
            controller.toggleQuickPanel()
            try await waitForQuickPanelPresentation(controller, panel: panel)
            try #require(panel.isKeyWindow)
            #expect(!(panel.firstResponder is NSTextView))
            #expect(!(panel.firstResponder is NSTextField))
            #expect(!(panel.firstResponder is NSButton))
        }

        controller.quickFilter = .text
        controller.toggleQuickPanelAppearance()
        try await Task.sleep(for: .milliseconds(50))
        #expect(controller.isAdjustingPanelAppearance)
        #expect(panel.firstResponder === panel || panel.firstResponder is WKWebView)
        controller.toggleQuickPanelAppearance()
        #expect(!controller.isAdjustingPanelAppearance)
        #expect(panel.firstResponder === panel || panel.firstResponder is WKWebView)
        try await Task.sleep(for: .milliseconds(50))
        #expect(panel.firstResponder === panel || panel.firstResponder is WKWebView)
        #expect(controller.quickFilter == .text)

        controller.showQuickDetail(files)
        try await Task.sleep(for: .milliseconds(50))
        #expect(controller.quickDetail?.id == files.id)
        #expect(panel.firstResponder === panel || panel.firstResponder is WKWebView)
        controller.closeQuickDetail()

        controller.newNote()
        try await Task.sleep(for: .milliseconds(50))
        #expect(controller.quickDetail != nil)
        #expect(!(panel.firstResponder is NSTextView))
        #expect(!(panel.firstResponder is NSTextField))
        #expect(!(panel.firstResponder is NSButton))
        controller.closeQuickDetail()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!(panel.firstResponder is NSTextView))
        #expect(!(panel.firstResponder is NSTextField))
        #expect(!(panel.firstResponder is NSButton))
    }

    @Test func statusDropPanelStaysBelowIconAndFitsTheActiveDisplay() {
        let screen = NSRect(x: -1440, y: 60, width: 1440, height: 840)
        let center = NSRect(x: -500, y: screen.maxY, width: 30, height: 28)
        let centered = StatusDropPanel.frame(below: center, in: screen)
        #expect(centered.midX == center.midX)
        #expect(centered.maxY == center.minY)
        for x in [screen.minX, screen.maxX - 30] {
            let anchor = NSRect(x: x, y: center.minY, width: 30, height: 28)
            let frame = StatusDropPanel.frame(below: anchor, in: screen)
            #expect(screen.insetBy(dx: 8, dy: 0).contains(frame))
            #expect(frame.maxY == anchor.minY)
        }
    }

    @Test func statusDropPanelCanActivateOnApproachFromBelow() {
        let screen = NSRect(x: -1440, y: 60, width: 1440, height: 840)
        let anchor = NSRect(x: -35, y: screen.maxY, width: 30, height: 28)
        let panel = StatusDropPanel.frame(below: anchor, in: screen)
        let trigger = StatusDropPanel.activationFrame(below: anchor, in: screen)
        #expect(trigger.contains(panel))
        #expect(trigger.contains(NSPoint(x: anchor.midX, y: panel.minY - 40)))
        #expect(!trigger.contains(NSPoint(x: anchor.midX, y: panel.minY - 80)))
        #expect(screen.contains(trigger))
    }

    @Test func managerNoteCreationStaysInManager() throws {
        let application = NSApplication.shared
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard,
                                       temporaryContent: TemporaryContentStore(directory: library.root.appendingPathComponent("Content")))
        controller.clipboard.stop()
        defer {
            controller.stop()
            for window in application.windows where !existingWindows.contains(ObjectIdentifier(window)) { window.close() }
        }
        controller.newNote(origin: .manager)
        let note = try #require(store.records.first)
        #expect(controller.quickDetail == nil)
        #expect(controller.mainFilter == .notes)
        #expect(controller.mainSelection == note.id)
        #expect(controller.mainSelectedIDs == [note.id])
        #expect(!application.windows.contains { $0 is QuickPanel && $0.delegate === controller })
        controller.editNote(note, origin: .manager)
        #expect(controller.quickDetail == nil)
        #expect(controller.mainSelection == note.id)
    }

    @Test func addingFilesReturnsToTheOriginatingView() throws {
        let application = NSApplication.shared
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard,
                                       temporaryContent: TemporaryContentStore(directory: library.root.appendingPathComponent("Content")))
        controller.clipboard.stop()
        defer {
            controller.stop()
            for window in application.windows where !existingWindows.contains(ObjectIdentifier(window)) { window.close() }
        }
        controller.quickFilter = .favorites
        controller.quickQuery = "旧搜索"
        let quickFile = try library.file("quick.txt")
        #expect(controller.addFiles([quickFile], origin: .quickPanel))
        #expect(store.records.contains { $0.references.first?.path == quickFile.path })
        #expect(controller.quickFilter == .files)
        #expect(controller.quickQuery.isEmpty)
        #expect(controller.quickSelection == nil)
        #expect(application.windows.contains { $0 is QuickPanel && $0.delegate === controller && $0.isVisible })

        let managerFile = try library.file("manager.txt")
        #expect(controller.addFiles([managerFile], origin: .manager))
        let managerRecord = try #require(store.records.first { $0.references.first?.path == managerFile.path })
        #expect(controller.mainFilter == .files)
        #expect(controller.mainSelection == managerRecord.id)
        #expect(!application.windows.contains { $0 is QuickPanel && $0.delegate === controller && $0.isVisible })
    }
}
