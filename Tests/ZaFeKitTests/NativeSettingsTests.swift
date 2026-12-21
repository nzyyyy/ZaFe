import AppKit
import Carbon
import ServiceManagement
import SwiftUI
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct NativeSettingsTests {
    @Test func foldWindowControlsStayInsideTheShell() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        controller.showManager()
        let library = try #require(controller.windows.mainWindow)
        library.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        controller.showSettings()
        let settings = try #require(controller.windows.settingsWindow)
        settings.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))

        for visible in [true, false] {
            controller.setSidebarVisible(visible)
            let size = visible ? NSSize(width: 1110, height: 594) : NSSize(width: 900, height: 520)
            library.setContentSize(size)
            try await Task.sleep(for: .milliseconds(80))
            for window in [library, settings] {
                window.layoutIfNeeded()
                let content = try #require(window.contentView)
                #expect(content.bounds.height == window.frame.height)
                let close = try #require(window.standardWindowButton(.closeButton))
                let rect = close.convert(close.bounds, to: nil)
                #expect((20...32).contains(rect.midX))
                #expect((20...32).contains(window.frame.height - rect.midY))
                let zoom = try #require(window.standardWindowButton(.zoomButton))
                #expect(zoom.convert(zoom.bounds, to: nil).maxX < 96)
            }
        }
    }

    @Test func nativeSettingsHostsPagesAndSyncsTheme() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        controller.showManager()
        let libraryWindow = try #require(controller.windows.mainWindow)
        libraryWindow.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        controller.showSettings()
        let window = try #require(controller.windows.settingsWindow)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let model = try #require(controller.windows.settingsHost as? NativeSettingsController)
        #expect(window === model.window)
        #expect(window.title == "设置")
        #expect(window.isVisible)
        #expect(window.contentMinSize == NSSize(width: 620, height: 460))
        #expect(model.page == .general)
        #expect(window.firstResponder === window)

        model.setAutoPinNotes(false)
        #expect(!env.store.settings.autoPinNotes)
        #expect(!AppSettings(defaults: env.defaults).autoPinNotes)
        model.setSmartSelection(false)
        #expect(!env.store.settings.smartSelectionEnabled)
        #expect(!AppSettings(defaults: env.defaults).smartSelectionEnabled)
        model.setDesktopFloatingBall(true)
        #expect(env.store.settings.desktopFloatingBallEnabled)
        model.setDesktopFloatingBall(false)
        #expect(!env.store.settings.desktopFloatingBallEnabled)

        controller.setSidebarVisible(false)
        model.setTheme(.light)
        #expect(env.store.settings.sidebarVisible == false)
        #expect(env.store.settings.workspaceTheme == .light)
        #expect(AppSettings(defaults: env.defaults).sidebarVisible == false)
        #expect(AppSettings(defaults: env.defaults).workspaceTheme == .light)
        #expect(window.appearance?.name == .aqua)
        #expect(controller.windows.mainWindow === libraryWindow)
        #expect(libraryWindow.appearance?.name == .aqua)

        controller.showSettings()
        #expect(controller.windows.settingsWindow === window)
        #expect(controller.windows.settingsHost as? NativeSettingsController === model)

        controller.openTranslationSettings()
        #expect(model.page == .engines)
        #expect(model.selectedEngine == nil)
        window.orderOut(nil)
    }

    @Test func recordsHotKeysCancelsAndSurfacesConflicts() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        controller.showSettings()
        let window = try #require(controller.windows.settingsWindow)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let model = try #require(controller.windows.settingsHost as? NativeSettingsController)

        let combo = try availableCombination(modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey))
        model.beginRecording(.quickPanel)
        let flags: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "x",
            charactersIgnoringModifiers: "x", isARepeat: false, keyCode: UInt16(combo.code)
        ))
        window.sendEvent(key)
        #expect(model.recordingAction == nil)
        let expected = "⌃⌥⇧⌘" + keyLabel(for: combo.code)
        #expect(controller.settings.hotKeyLabel == expected)
        #expect(controller.hotKey.registeredShortcut(for: .quickPanel)?.label == expected)

        let screenshotCombo = try availableCombination(modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey))
        #expect(controller.changeHotKey(HotKeyCombination(code: screenshotCombo.code, modifiers: screenshotCombo.modifiers,
                                                          label: screenshotCombo.label), for: .screenshot))
        let original = try #require(controller.hotKey.registeredShortcut(for: .screenshot))
        model.beginRecording(.screenshot)
        let escape = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ))
        let shiftOnly = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "X",
            charactersIgnoringModifiers: "X", isARepeat: false, keyCode: 7
        ))
        window.sendEvent(shiftOnly)
        #expect(model.recordingAction == .screenshot)
        #expect(controller.settings.shortcut(for: .screenshot) == original)
        window.sendEvent(escape)
        #expect(model.recordingAction == nil)
        #expect(controller.settings.shortcut(for: .screenshot) == original)

        let occupied = try availableCombination(modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey))
        let probe = GlobalHotKey()
        defer { probe.stop() }
        try probe.register(.pinClipboard, shortcut: HotKeyCombination(
            code: occupied.code, modifiers: occupied.modifiers, label: occupied.label))
        model.beginRecording(.screenshot)
        let conflict = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "x",
            charactersIgnoringModifiers: "x", isARepeat: false, keyCode: UInt16(occupied.code)
        ))
        window.sendEvent(conflict)
        #expect(model.recordingAction == nil)
        #expect(controller.settings.shortcut(for: .screenshot) == original)
        #expect(controller.hotKey.registeredShortcut(for: .screenshot) == original)
        #expect(model.shortcutError?.action == .screenshot)
        #expect(model.shortcutError?.message.contains("快捷键") == true)

        let screenshot = try #require(controller.hotKey.registeredShortcut(for: .screenshot))
        var received: [HotKeyAction] = []
        controller.hotKey.onPress = { received.append($0) }
        window.makeKeyAndOrderFront(nil)
        let screenshotEvent = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: screenshot.flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "x",
            charactersIgnoringModifiers: "x", isARepeat: false, keyCode: UInt16(screenshot.code)
        ))
        window.sendEvent(screenshotEvent)
        #expect(received == [.screenshot])

        let menu = NSMenu()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        #expect(controller.captureTools.trackingMenu === menu)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        #expect(controller.captureTools.trackingMenu == nil)
        window.orderOut(nil)
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        #expect(controller.captureTools.trackingMenu == nil)
    }

    @Test func loginFailureAndApprovalRefresh() throws {
        var status = SMAppService.Status.notRegistered
        var fail = true
        let login = LoginItemSettings(readStatus: { status }, update: { enabled in
            if fail { throw CocoaError(.fileWriteNoPermission) }
            status = enabled ? .requiresApproval : .notRegistered
        })
        let env = try TestEnvironment(loginItems: login)
        defer { env.cleanUp() }
        env.controller.showSettings()
        let model = try #require(env.controller.windows.settingsHost as? NativeSettingsController)
        model.setLogin(true)
        #expect(!login.enabled && login.error != nil)
        fail = false
        model.setLogin(true)
        #expect(login.needsApproval && login.error == nil)
        status = .enabled
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(login.enabled && !login.needsApproval)
        model.setLogin(false)
        #expect(!login.enabled)
    }

    @Test func historyConfirmsOnlyCurrentUnprotectedRecords() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let rows = try env.seedNativeBaseline()
        let image = try #require(env.store.imageURL(for: rows[2]))
        let original = env.root.appendingPathComponent("有效.txt")
        env.controller.showSettings(imageOCR: true)
        let model = try #require(env.controller.windows.settingsHost as? NativeSettingsController)
        let window = model.window
        let previous = env.store.settings.historyCount
        let originalIDs = Set(env.store.records.map(\.id))
        let protected = [rows[0].id, rows[1].id, rows[5].id]
        model.historyCountDraft = "1"
        func apply(_ response: NSApplication.ModalResponse, whileOpen: () -> Void = {}) async throws {
            let task = Task { await model.applyHistoryDrafts() }
            let sheet = try await waitForSheet(in: window)
            #expect(env.store.settings.historyCount == previous)
            whileOpen()
            window.endSheet(sheet, returnCode: response)
            await task.value
        }
        try await apply(.alertFirstButtonReturn)
        #expect(Set(env.store.records.map(\.id)) == originalIDs)
        #expect(env.store.settings.historyCount == previous)
        try await apply(.alertSecondButtonReturn) { env.store.setFavorite(rows[2], true) }
        #expect(model.errorMessage?.contains("变化") == true)
        #expect(env.store.settings.historyCount == previous)
        #expect(FileManager.default.fileExists(atPath: image.path))
        env.store.setFavorite(rows[2], false)
        try await apply(.alertSecondButtonReturn)
        #expect(AppSettings(defaults: env.defaults).historyCount == 1)
        #expect(Set(env.store.records.filter { $0.deletedAt == nil }.map(\.id)) == Set(protected))
        #expect(!FileManager.default.fileExists(atPath: image.path))
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func historyRetentionAndOCRControlsApplyPreferences() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        controller.showSettings()
        let window = try #require(controller.windows.settingsWindow)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let model = try #require(controller.windows.settingsHost as? NativeSettingsController)
        model.navigate(.history)
        #expect(model.page == .history)
        try await Task.sleep(for: .milliseconds(120))
        func fields(in view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField, field.isEditable { return [field] }
            return view.subviews.flatMap { fields(in: $0) }
        }
        let inputs = fields(in: try #require(window.contentView))
        #expect(inputs.count == 3)
        #expect(inputs.allSatisfy { $0.contentType == .zafeSetting })
        let field = try #require(inputs.first)
        field.selectText(nil)
        let editor = try #require(field.currentEditor() as? NSTextView)
        #expect(!editor.isAutomaticSpellingCorrectionEnabled)
        #expect(!editor.isAutomaticTextReplacementEnabled)
        try #require(window.makeFirstResponder(nil))

        model.historyDaysDraft = "45"
        model.historyCountDraft = "2000"
        model.historyMegabytesDraft = "500"
        await model.applyHistoryDrafts()
        #expect(env.store.settings.historyDays == 45)
        #expect(env.store.settings.historyCount == 2_000)
        #expect(env.store.settings.historyMegabytes == 500)
        let reloaded = AppSettings(defaults: env.defaults)
        #expect(reloaded.historyDays == 45)
        #expect(reloaded.historyCount == 2_000)
        #expect(reloaded.historyMegabytes == 500)

        model.historyDaysDraft = "abc"
        await model.applyHistoryDrafts()
        #expect(model.errorMessage != nil)
        #expect(env.store.settings.historyDays == 45)
        for (days, count, mb) in [(0, 1, 1), (3651, 1, 1), (1, 0, 1), (1, 100001, 1),
                                  (1, 1, -5), (1, 1, 100001)] {
            model.historyDaysDraft = String(days)
            model.historyCountDraft = String(count)
            model.historyMegabytesDraft = String(mb)
            await model.applyHistoryDrafts()
            #expect(model.errorMessage != nil)
            #expect(env.store.settings.historyDays == 45)
            #expect(env.store.settings.historyCount == 2000)
            #expect(env.store.settings.historyMegabytes == 500)
        }
        controller.showSettings(imageOCR: true)
        #expect(model.page == .imageOCR)
        #expect(model.path(for: model.page) == [.history, .imageOCR])
        #expect(model.goBack())
        #expect(model.page == .history && model.historyChanged)
        #expect(model.historyMegabytesDraft == "100001")
        window.close()
        controller.showSettings()
        #expect(model.historyMegabytesDraft == "500")
        #expect(!model.historyChanged)
        #expect(model.errorMessage == nil)

        let image = try env.store.capture(.image(try samplePNG()))
        env.store.imageOCR.recognize = { _ in
            try await Task.sleep(for: .seconds(30))
            throw CancellationError()
        }
        #expect(env.store.imageOCR.stats.missing == 1)
        model.setAutomaticImageOCR(true)
        #expect(env.store.settings.automaticImageOCR)
        env.store.imageOCR.enqueue(image.id, source: .automatic)
        model.setAutomaticImageOCR(false)
        #expect(!env.store.settings.automaticImageOCR)
        for _ in 0..<100 where env.store.imageOCR.pending > 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(env.store.imageOCR.pending == 0)

        env.store.imageOCR.setPaused(false)
        model.togglePauseImages()
        #expect(env.store.imageOCR.paused)
        model.togglePauseImages()
        #expect(!env.store.imageOCR.paused)

        env.store.saveOCR(image, result: nil, layout: nil)
        model.backfillImages(failed: true)
        #expect(window.attachedSheet == nil)
        for _ in 0..<100 where env.store.imageOCR.pending == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(env.store.imageOCR.pending == 1)
        model.setAutomaticImageOCR(true)
        model.requestClearImageIndex()
        window.endSheet(try await waitForSheet(in: window), returnCode: .alertFirstButtonReturn)
        try await Task.sleep(for: .milliseconds(100))
        #expect(env.store.settings.automaticImageOCR)
        #expect(image.ocrStateRaw == "failed")
        model.requestClearImageIndex()
        window.endSheet(try await waitForSheet(in: window), returnCode: .alertSecondButtonReturn)
        for _ in 0..<100 where env.store.settings.automaticImageOCR { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!env.store.settings.automaticImageOCR)
        #expect(image.ocrStateRaw == nil)
        #expect(controller.store.notice?.message == "已清除图片文字识别结果")
    }

    @Test func engineManagementReordersEditsAndProtectsDrafts() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        controller.openTranslationSettings()
        let window = try #require(controller.windows.settingsWindow)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let model = try #require(controller.windows.settingsHost as? NativeSettingsController)
        #expect(model.page == .engines)
        #expect(model.engineEntries.count == 3)
        #expect(model.engineEntries.first?.engine == .apple)
        #expect(model.engineTag(model.engineEntries[0]) == "A")
        #expect(model.engineStatus(model.engineEntries[0]) == "设备端")

        let firstID = model.engineEntries[0].id
        let unknown = TranslationEngineID.model(UUID())
        #expect(throws: AppActionError.self) { try model.moveEngine(unknown, up: true) }
        #expect(throws: AppActionError.self) { try model.beginEditModel(unknown) }
        let initialOrder = model.engineEntries
        try model.moveEngine(firstID, up: true)
        try model.moveEngine(try #require(initialOrder.last).id, up: false)
        #expect(model.engineEntries == initialOrder)
        try model.setEngineEnabled(firstID, enabled: false)
        #expect(controller.settings.translationEnginePreferences.first?.enabled == false)
        try model.setEngineEnabled(firstID, enabled: true)
        #expect(controller.settings.translationEnginePreferences.first?.enabled == true)

        try model.moveEngine(firstID, up: false)
        #expect(controller.settings.translationEnginePreferences.first?.id != firstID)
        #expect(AppSettings(defaults: env.defaults).translationEnginePreferences == model.engineEntries)
        #expect(controller.settings.translationEnginePreferences.contains { $0.id == firstID })
        try model.moveEngine(firstID, up: true)
        #expect(controller.settings.translationEnginePreferences.first?.id == firstID)

        let deepLID = TranslationEngineID.builtIn(.deepL)
        model.openEngine(deepLID)
        #expect(model.page == .engineDetail)
        #expect(model.selectedEngine == deepLID)
        #expect(model.activeEntry?.title == "DeepL")
        #expect(controller.windows.settingsHost as? NativeSettingsController === model)

        try model.setOfficialAPI(deepLID, enabled: true)
        #expect(env.store.settings.deepLUsesOfficialAPI)
        #expect(model.page == .credentials)
        #expect(model.editor == .credentials(.deepL))

        model.editorChanged(true)
        model.navigate(.general)
        #expect(model.page == .credentials)
        let sheet = try await waitForSheet(in: window)
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        #expect(model.page == .credentials)
        #expect(model.editor == .credentials(.deepL))

        model.navigate(.engines)
        let abandon = try await waitForSheet(in: window)
        window.endSheet(abandon, returnCode: .alertSecondButtonReturn)
        for _ in 0..<100 where model.page != .engines || model.editor != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.page == .engines)
        #expect(model.editor == nil)
        #expect(env.store.settings.deepLUsesOfficialAPI)

        model.beginAddModel()
        #expect(model.page == .addModel)
        let address = "https://example.test/\(UUID().uuidString)/v1"
        guard case .addModel(var draft) = model.editor else { Issue.record("缺少模型编辑器"); return }
        model.setTheme(.light)
        #expect(model.editor == .addModel(draft))
        draft.name = "测试模型"
        draft.model = "sample-model"
        draft.address = "http://example.test"
        #expect(throws: OnlineTranslationError.invalidModelConfiguration) { try model.saveModel(draft, key: "") }
        draft.address = address
        #expect(throws: OnlineTranslationError.missingKey) { try model.saveModel(draft, key: "") }
        #expect(throws: OnlineTranslationError.invalidAPIKey) { try model.saveModel(draft, key: "dummy\ninvalid") }
        #expect(model.page == .addModel)
        #expect(throws: OnlineTranslationError.keychain) {
            try controller.settings.saveTranslationModel(draft, key: "test-only") { _, _ in
                throw OnlineTranslationError.keychain
            }
        }
        #expect(model.engineEntries.count == 3)
        #expect(AppSettings(defaults: env.defaults).translationEnginePreferences.count == 3)
        defer { try? env.controller.settings.deleteTranslationModel(draft.id) }
        try model.saveModel(draft, key: "native-test-key")
        #expect(model.editor == nil)
        #expect(model.page == .engines)
        let saved = try #require(env.controller.settings.translationEnginePreferences.first { $0.id == .model(draft.id) })
        #expect(saved.title == "测试模型")
        #expect(saved.configuration?.apiProtocol == .chatCompletions)
        let savedService = try #require(saved.configuration?.service)
        #expect(try savedService.readKey() == "native-test-key")
        let reloaded = AppSettings(defaults: env.defaults)
        #expect(reloaded.translationEnginePreferences.contains { $0.id == .model(draft.id) })

        model.openEngine(.model(draft.id))
        #expect(model.page == .engineDetail)
        try model.beginEditModel(.model(draft.id))
        draft.name = "重命名"
        try model.saveModel(draft, key: "")
        #expect(model.activeEntry?.title == "重命名")
        model.requestDeleteModel(.model(draft.id))
        window.endSheet(try await waitForSheet(in: window), returnCode: .alertFirstButtonReturn)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try savedService.readKey() == "native-test-key")
        model.requestDeleteModel(.model(draft.id))
        window.endSheet(try await waitForSheet(in: window), returnCode: .alertSecondButtonReturn)
        for _ in 0..<100 where model.page != .engines { try await Task.sleep(for: .milliseconds(10)) }
        #expect(throws: OnlineTranslationError.missingKey) { try savedService.readKey() }
        #expect(model.page == .engines)
        #expect(model.selectedEngine == nil)
        #expect(!env.controller.settings.translationEnginePreferences.contains { $0.id == .model(draft.id) })
        window.close()
    }

    @Test func annotationPagesReadAndValidatePreferences() async throws {
        let original = CaptureAnnotationPreferences.current
        defer { CaptureAnnotationPreferences.current = original }
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        controller.showSettings()
        let window = try #require(controller.windows.settingsWindow)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let model = try #require(controller.windows.settingsHost as? NativeSettingsController)

        model.navigate(.annotation)
        #expect(model.page == .annotation)
        #expect(model.annotationRows.isEmpty)
        model.navigate(.annotationGeneral)
        #expect(model.page == .annotationGeneral)
        #expect(!model.annotationRows.isEmpty)
        let allowOutside = try #require(model.annotationRows.first { $0.title == "标注可以延伸至选区外" })
        model.applyAnnotation(allowOutside.title, value: allowOutside.value == "true" ? "false" : "true")
        #expect(CaptureAnnotationPreferences.current.allowOutside != (allowOutside.value == "true"))
        #expect(model.errorMessage == nil)

        model.navigate(.behavior)
        #expect(model.annotationRows.contains { $0.title == "画笔直线规则" })
        model.applyAnnotation("画笔直线规则", value: "1")
        #expect(CaptureAnnotationPreferences.current.angles == 45)
        model.applyAnnotation("画笔直线规则", value: "99")
        #expect(model.errorMessage != nil)
        #expect(CaptureAnnotationPreferences.current.angles == 45)

        model.navigate(.style)
        #expect(model.annotationRows.contains { $0.title == "矩形线宽" })
        model.applyAnnotation("矩形线宽", value: "12")
        #expect(CaptureAnnotationPreferences.current.sizes[.rectangle] == 12)
        window.close()
        CaptureAnnotationPreferences.current.sizes[.rectangle] = 17
        controller.showSettings()
        #expect(model.annotationRows.first { $0.title == "矩形线宽" }?.value == "17")

        model.navigate(.tools)
        #expect(model.annotationRows.contains { $0.title == MarkupTool.rectangle.title && $0.kind == "toggle" })
        let rectangle = try #require(model.annotationRows.first { $0.title == MarkupTool.rectangle.title })
        let rectangleEnabled = rectangle.value == "true"
        model.applyAnnotation(rectangle.title, value: rectangleEnabled ? "false" : "true")
        #expect((CaptureAnnotationPreferences.current.groups ?? CaptureToolbar.defaultGroups).flatMap { $0 }.contains(.rectangle) == !rectangleEnabled)

        model.navigate(.palette)
        #expect(model.annotationRows.contains { $0.title == "常用色板" && $0.kind == "palette" })
        let paletteBefore = CaptureAnnotationPreferences.current.palette
        model.applyAnnotation("常用色板", value: "not-a-color")
        #expect(model.errorMessage != nil)
        #expect(CaptureAnnotationPreferences.current.palette == paletteBefore)
        model.applyAnnotation("常用色板", value: "#FF0000 #00FF00")
        #expect(model.errorMessage == nil)
        #expect(CaptureAnnotationPreferences.current.palette?.map(\.hex) == ["#FF0000", "#00FF00"])
        let ten = Array(repeating: "#10203080", count: 10).joined(separator: " ")
        model.applyAnnotation("荧光笔色板", value: ten)
        let highlighter = try #require(CaptureAnnotationPreferences.current.highlighterPalette)
        #expect(highlighter.count == 10 && highlighter.first?.hex == "#10203080")
        #expect(CaptureToolbar.swatchTitle(highlighter[0].appKit) == "#10203080")
        #expect(CaptureToolbar.swatchTitle(.systemBlue) == "蓝")
        for invalid in ["", ten + " #FFFFFF"] {
            model.applyAnnotation("荧光笔色板", value: invalid)
            #expect(model.errorMessage != nil)
            #expect(CaptureAnnotationPreferences.current.highlighterPalette == highlighter)
        }
        model.applyAnnotation("恢复荧光笔色板", value: "")
        #expect(CaptureAnnotationPreferences.current.highlighterPalette == nil)
        #expect(CaptureAnnotationPreferences.current.palette?.map(\.hex) == ["#FF0000", "#00FF00"])

        model.navigate(.shortcuts)
        #expect(model.annotationRows.contains { $0.title == MarkupTool.rectangle.title && $0.kind == "menu" })
        model.applyAnnotation(MarkupTool.rectangle.title, value: "2")
        #expect(CaptureAnnotationPreferences.current.shortcuts?[.rectangle] == 19)

        // Cmd+[ returns to the annotation directory from a subpage.
        model.navigate(.annotationGeneral)
        let back = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "[",
            charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33
        ))
        #expect(window.performKeyEquivalent(with: back))
        #expect(model.page == .annotation)
        window.close()
    }

    @Test func dirtyEditorProtectsCloseAndLibraryNavigation() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        env.controller.openTranslationSettings()
        let model = try #require(env.controller.windows.settingsHost as? NativeSettingsController)
        let window = model.window
        model.beginAddModel()
        model.editorChanged(true)
        window.performClose(nil)
        window.endSheet(try await waitForSheet(in: window), returnCode: .alertFirstButtonReturn)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.editorDirty && window.isVisible)
        model.returnToLibrary()
        window.endSheet(try await waitForSheet(in: window), returnCode: .alertFirstButtonReturn)
        try await Task.sleep(for: .milliseconds(100))
        #expect(env.controller.windows.mainWindow == nil)
        #expect(model.editorDirty && window.isVisible)
        window.performClose(nil)
        window.endSheet(try await waitForSheet(in: window), returnCode: .alertSecondButtonReturn)
        for _ in 0..<100 where window.isVisible { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!window.isVisible && model.editor == nil)
    }

    @Test func returnToLibraryReusesWindowAndPreservesSearch() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        controller.mainQuery = "保留搜索"
        controller.showSettings()
        let settings = try #require(controller.windows.settingsWindow)
        settings.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let model = try #require(controller.windows.settingsHost as? NativeSettingsController)
        model.returnToLibrary()
        for _ in 0..<200 where settings.isVisible { try await Task.sleep(for: .milliseconds(25)) }
        let library = try #require(controller.windows.mainWindow)
        #expect(library.isVisible && !settings.isVisible)
        #expect(controller.mainQuery == "保留搜索")
    }


    @Test func rendersEverySettingsPageAndTheme() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        controller.showSettings()
        let window = try #require(controller.windows.settingsWindow)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let model = try #require(controller.windows.settingsHost as? NativeSettingsController)

        let pages: [SettingsPage] = [
            .general, .history, .imageOCR, .capture, .translate, .appearance, .annotation,
            .annotationGeneral, .tools, .style, .behavior, .palette, .shortcuts, .engines,
        ]
        for page in pages {
            model.navigate(page)
            window.contentView?.layoutSubtreeIfNeeded()
            window.contentView?.displayIfNeeded()
            #expect(model.page == page)
            if page.parent == .annotation {
                #expect(!model.annotationRows.isEmpty)
            }
        }
        model.openEngine(.builtIn(.deepL))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(model.page == .engineDetail)
        try model.beginCredentials(.builtIn(.deepL))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(model.page == .credentials)
        model.finishEditing()
        #expect(model.page == .engineDetail)
        model.navigate(.engines)
        model.beginAddModel()
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(model.page == .addModel)
        model.finishEditing()
        #expect(model.page == .engines)

        for theme in WorkspaceTheme.allCases {
            controller.changeWorkspaceTheme(theme)
            window.contentView?.layoutSubtreeIfNeeded()
            window.contentView?.displayIfNeeded()
            if let name = theme.appearanceName {
                #expect(window.appearance?.name == name)
            }
            #expect(controller.windows.settingsWindow === window)
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.contentMinSize == NSSize(width: 620, height: 460))
        window.close()
    }

    private func waitForSheet(in window: NSWindow) async throws -> NSWindow {
        for _ in 0..<100 {
            if let sheet = window.attachedSheet { return sheet }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TestError.sheetNotFound
    }

    private struct Combination {
        let code: UInt32
        let modifiers: UInt32
        let label: String
    }

    private func availableCombination(modifiers: UInt32) throws -> Combination {
        let probe = GlobalHotKey()
        defer { probe.stop() }
        for code in [kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20] {
            let combination = Combination(code: UInt32(code), modifiers: modifiers,
                                          label: "test-\(code)")
            do {
                try probe.register(.pinClipboard, shortcut: HotKeyCombination(
                    code: combination.code, modifiers: combination.modifiers, label: combination.label))
                return combination
            } catch {}
        }
        throw TestError.noAvailableCombination
    }

    private func keyLabel(for code: UInt32) -> String {
        switch Int(code) {
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        default: return "X"
        }
    }

    enum TestError: Error {
        case sheetNotFound, noAvailableCombination
    }
}

extension NativeSettingsTests {
    @Test func settingsRoutesScreenshotBeforeMenusAndTracksPopupMenus() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        let keys = controller.hotKey
        let modifiers = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        for key in [kVK_F18, kVK_F19, kVK_F20, kVK_F17] {
            let combo = HotKeyCombination(code: UInt32(key), modifiers: modifiers, label: "Test")
            if (try? keys.register(.screenshot, shortcut: combo)) != nil { break }
        }
        let combo = try #require(keys.registeredShortcut(for: .screenshot))
        var received: [HotKeyAction] = []
        keys.onPress = { received.append($0) }
        controller.showSettings()
        let window = try #require(controller.windows.settingsWindow)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: combo.flags,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "x",
            charactersIgnoringModifiers: "x", isARepeat: false, keyCode: UInt16(combo.code)))
        window.sendEvent(key)
        #expect(received == [.screenshot])
        let menu = NSMenu()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        #expect(controller.captureTools.trackingMenu === menu)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        #expect(controller.captureTools.trackingMenu == nil)
        window.orderOut(nil)
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        #expect(controller.captureTools.trackingMenu == nil)
    }

    @Test func oneSettingsRequestRestoresWindowOrderAfterMenuDismissal() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        controller.showSettings()
        let window = try #require(controller.windows.settingsWindow)
        let other = NSWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        func isInFront() -> Bool {
            let numbers = NSWindow.windowNumbers(options: [])?.map(\.intValue) ?? []
            guard let settingsIndex = numbers.firstIndex(of: window.windowNumber),
                  let otherIndex = numbers.firstIndex(of: other.windowNumber) else { return false }
            return settingsIndex < otherIndex
        }
        other.orderFrontRegardless()
        controller.showSettings()
        #expect(isInFront())
        other.makeKeyAndOrderFront(nil)
        other.orderFrontRegardless()
        #expect(!isInFront())
        try await Task.sleep(for: .milliseconds(450))
        #expect(isInFront())
        #expect(controller.windows.settingsWindow === window)
        controller.showSettings()
        window.close()
        try await Task.sleep(for: .milliseconds(350))
        #expect(!window.isVisible)
    }
}
