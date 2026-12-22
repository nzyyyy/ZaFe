import AppKit
import Carbon
import ImageIO
import SwiftData
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct SettingsPreferenceTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func statusMenuUsesNativeShortcutColumn() {
        let item = NSMenuItem()
        for (index, action) in (HotKeyAction.captureActions + HotKeyAction.translationActions).enumerated() {
            item.title = action.title
            action.defaultShortcut.apply(to: item)
            #expect(item.title == action.title)
            #expect(item.keyEquivalent == String(index + 1))
            #expect(item.keyEquivalentModifierMask == .option)
        }
        HotKeyCombination(code: UInt32(kVK_F10), modifiers: UInt32(controlKey | shiftKey | cmdKey),
                          label: "⌃⇧⌘F10").apply(to: item)
        #expect(item.keyEquivalent == "\u{F70D}")
        #expect(item.keyEquivalentModifierMask == [.control, .shift, .command])
    }

    @Test func dockModeMigratesLegacyPreferenceAndPersists() {
        let defaults = MemoryDefaults()
        #expect(AppSettings(defaults: defaults).dockMode == .automatic)
        defaults.set(false, forKey: "showInDock")
        #expect(AppSettings(defaults: defaults).dockMode == .automatic)
        defaults.set(true, forKey: "showInDock")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.dockMode == .always)
        for mode in DockMode.allCases {
            settings.dockMode = mode
            #expect(AppSettings(defaults: defaults).dockMode == mode)
        }
    }

    @Test func dockModeTracksWindowsUntilLastClose() throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        var shown = false
        controller.onDockChange = { [weak controller] in shown = controller?.shouldShowDockIcon == true }
        #expect(!controller.shouldShowDockIcon)
        controller.showManager()
        controller.showManager()
        #expect(shown)
        controller.showSettings()
        controller.windows.mainWindow?.close()
        #expect(shown)
        controller.setDockMode(.never)
        #expect(!shown)
        controller.setDockMode(.automatic)
        #expect(shown)
        controller.openNoteEditor(try #require(env.store.newNote()))
        controller.windows.settingsWindow?.close()
        #expect(shown)
        controller.windows.noteEditorWindow?.close()
        #expect(!shown)
        controller.setDockMode(.always)
        #expect(shown)
        controller.setDockMode(.automatic)
        #expect(!shown)
        #expect(DockMode.automatic.showsIcon(hasWindow: false, hasMinimizedPreview: true))
        #expect(!DockMode.never.showsIcon(hasWindow: true, hasMinimizedPreview: true))
    }

    @Test func screenshotEntryHintIsRememberedAcrossLaunches() {
        let defaults = MemoryDefaults()
        let settings = AppSettings(defaults: defaults)
        #expect(!settings.hasCompletedScreenshotSelection)
        settings.hasCompletedScreenshotSelection = true
        #expect(AppSettings(defaults: defaults).hasCompletedScreenshotSelection)
    }

    @Test func captureShortcutPersistsIndependentlyFromQuickPanel() {
        let defaults = MemoryDefaults()
        let settings = AppSettings(defaults: defaults)
        let replacement = HotKeyCombination(code: 22, modifiers: 4608, label: "⌃⇧6")
        settings.setShortcut(replacement, for: .screenshot)
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.shortcut(for: .quickPanel) == HotKeyAction.quickPanel.defaultShortcut)
        let defaultPin = HotKeyCombination(code: UInt32(kVK_ANSI_2), modifiers: UInt32(optionKey), label: "⌥2")
        #expect(reloaded.shortcut(for: .pinClipboard) == defaultPin)
        #expect(reloaded.shortcut(for: .screenshot) == replacement)
    }

    @Test func translationShortcutAndPreferencesKeepExistingBindings() {
        let defaults = MemoryDefaults()
        let settings = AppSettings(defaults: defaults)
        let capture = HotKeyCombination(code: 22, modifiers: 4608, label: "⌃⇧6")
        let translation = HotKeyCombination(code: 25, modifiers: 4608, label: "⌃⇧9")
        settings.setShortcut(capture, for: .screenshot)
        settings.setShortcut(translation, for: .translateSelection)
        settings.translationTarget = "ja"
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.shortcut(for: .screenshot) == capture)
        #expect(reloaded.shortcut(for: .translateSelection) == translation)
        let defaultClipboard = HotKeyCombination(code: UInt32(kVK_ANSI_5), modifiers: UInt32(optionKey), label: "⌥5")
        #expect(reloaded.shortcut(for: .translateClipboard) == defaultClipboard)
        #expect(reloaded.translationTarget == "ja")
    }

    @Test func translationEngineOrderAndVisibilityPersist() {
        let defaults = MemoryDefaults()
        let settings = AppSettings(defaults: defaults)
        #expect(settings.enabledTranslationEngines == [.apple, .youdao, .deepL])
        settings.moveTranslationEngines(from: [2], to: 0)
        settings.setTranslationEntry(.builtIn(.apple), enabled: false)
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.translationEnginePreferences.map(\.engine) == [.deepL, .apple, .youdao])
        #expect(reloaded.enabledTranslationEngines == [.deepL, .youdao])
    }

    @Test func translationEnginePreferencesMigrateFromTheLegacyDefault() {
        let defaults = MemoryDefaults()
        defaults.set("deepL", forKey: "translationEngine")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.translationEnginePreferences.map(\.engine) == [.apple, .youdao, .deepL])
        #expect(settings.enabledTranslationEngines == [.apple, .youdao, .deepL])
    }

    @Test func translationProviderSetupIsIndependentOfModelConfiguration() {
        let defaults = MemoryDefaults()
        let settings = AppSettings(defaults: defaults)
        let youdao = TranslationEnginePreference(engine: .youdao, enabled: true)
        let deepL = TranslationEnginePreference(engine: .deepL, enabled: true)
        #expect(settings.translationEnginePreferences.allSatisfy(settings.isTranslationEngineAvailable))
        #expect(settings.remoteTranslationService(for: youdao) == .youdao(useOfficialAPI: false))
        #expect(settings.remoteTranslationService(for: deepL) == .deepL(useOfficialAPI: false))

        settings.youdaoTranslationConfigured = true
        settings.deepLTranslationConfigured = true
        settings.deepLUsesOfficialAPI = true
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.isTranslationEngineAvailable(youdao))
        #expect(reloaded.isTranslationEngineAvailable(deepL))
        #expect(reloaded.remoteTranslationService(for: youdao) == .youdao(useOfficialAPI: false))
        #expect(reloaded.remoteTranslationService(for: deepL) == .deepL(useOfficialAPI: true))
    }

    @Test func legacyModelMigratesOnceWithItsOriginalOrderAndCredential() throws {
        let defaults = MemoryDefaults()
        let address = "https://example.test/\(UUID())/v1/"
        let endpoint = try #require(URL(string: address + "chat/completions"))
        try TranslationKeychain.save("legacy-test-key", for: endpoint)
        defer { try? TranslationKeychain.delete(account: endpoint.absoluteString) }
        defaults.set(address, forKey: "translationBaseURL")
        defaults.set("legacy-model", forKey: "translationModel")
        defaults.set(Data(#"[{"engine":"deepL","enabled":true},{"engine":"online","enabled":false},{"engine":"apple","enabled":true}]"#.utf8),
                     forKey: "translationEnginePreferences")

        let settings = AppSettings(defaults: defaults)
        #expect(settings.translationEnginePreferences.map(\.engine) == [.deepL, .online, .apple, .youdao])
        let entry = settings.translationEnginePreferences[1]
        let configuration = try #require(entry.configuration)
        let service = try #require(configuration.service)
        #expect(!entry.enabled)
        #expect(configuration.model == "legacy-model")
        #expect(configuration.address == address)
        #expect(configuration.apiProtocol == .chatCompletions)
        #expect(service.endpoint == endpoint)
        #expect(try service.readKey() == "legacy-test-key")
        #expect(AppSettings(defaults: defaults).translationEnginePreferences[1].id == entry.id)

        try settings.deleteTranslationModel(configuration.id)
        #expect(!AppSettings(defaults: defaults).translationEnginePreferences.contains { $0.engine == .online })
        #expect(try TranslationKeychain.read(for: endpoint) == "legacy-test-key")
    }

    @Test func modelsKeepSeparateCredentialsAndPersistInTheSharedOrder() throws {
        let defaults = MemoryDefaults()
        let settings = AppSettings(defaults: defaults)
        let first = ModelTranslationConfiguration(name: "First", address: "https://example.test/v1", model: "model", apiProtocol: .responses)
        var second = ModelTranslationConfiguration(name: "Second", address: first.address, model: first.model, apiProtocol: .responses)
        let firstService = try #require(first.service)
        let oldSecondService = try #require(second.service)
        #expect(try settings.saveTranslationModel(first, key: "first-test-key"))
        defer { try? settings.deleteTranslationModel(first.id) }
        #expect(try settings.saveTranslationModel(second, key: "second-test-key"))
        defer { try? settings.deleteTranslationModel(second.id) }
        #expect(firstService.endpoint == oldSecondService.endpoint)
        #expect(try firstService.readKey() == "first-test-key")
        #expect(try oldSecondService.readKey() == "second-test-key")

        settings.moveTranslationEngines(from: [4], to: 0)
        settings.moveTranslationEngines(from: [4], to: 2)
        #expect(settings.firstAvailableTranslationEntry?.id == .model(second.id))
        settings.setTranslationEntry(.model(second.id), enabled: false)
        #expect(settings.firstAvailableTranslationEntry?.id == .builtIn(.apple))
        second.apiProtocol = .messages
        #expect(throws: OnlineTranslationError.missingKey) { try settings.saveTranslationModel(second, key: "") }
        #expect(try oldSecondService.readKey() == "second-test-key")
        #expect(settings.translationEnginePreferences[0].configuration?.apiProtocol == .responses)
        #expect(try settings.saveTranslationModel(second, key: "messages-test-key"))
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.translationEnginePreferences.map(\.id) == [
            .model(second.id), .builtIn(.apple), .model(first.id), .builtIn(.youdao), .builtIn(.deepL),
        ])
        #expect(!reloaded.translationEnginePreferences[0].enabled)
        let messagesService = try #require(reloaded.translationEnginePreferences[0].configuration?.service)
        #expect(messagesService.apiProtocol == .messages)
        #expect(try messagesService.readKey() == "messages-test-key")
        #expect(try firstService.readKey() == "first-test-key")
        #expect(throws: OnlineTranslationError.missingKey) { try oldSecondService.readKey() }
    }

    @Test func translationCardsSubmitRetryAndCopyWithIndependentState() async throws {
        actor Attempts {
            private var counts: [TranslationEngineID: Int] = [:]

            func next(for id: TranslationEngineID) -> Int {
                counts[id, default: 0] += 1
                return counts[id, default: 0]
            }
        }
        let attempts = Attempts()
        let library = try TestLibrary(); defer { library.clean() }
        let settings = library.settings
        let first = ModelTranslationConfiguration(address: "https://example.test/v1", model: "responses", apiProtocol: .responses)
        let second = ModelTranslationConfiguration(address: first.address, model: "messages", apiProtocol: .messages)
        #expect(try settings.saveTranslationModel(first, key: "responses-test-key"))
        defer { try? settings.deleteTranslationModel(first.id) }
        #expect(try settings.saveTranslationModel(second, key: "messages-test-key"))
        defer { try? settings.deleteTranslationModel(second.id) }
        settings.moveTranslationEngines(from: [4], to: 0)

        let firstID = TranslationEngineID.model(first.id)
        let secondID = TranslationEngineID.model(second.id)
        let model = TranslationModel { job, remote in
            guard case .model(let service) = remote else { throw OnlineTranslationError.invalidModelConfiguration }
            let request = try service.request(for: job, key: service.readKey())
            let count = await attempts.next(for: job.engineID)
            if job.engineID == firstID {
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer responses-test-key" else {
                    throw OnlineTranslationError.authentication
                }
                if count == 1 { throw OnlineTranslationError.rateLimited }
                let data = Data(#"{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Responses 译文"}]}]}"#.utf8)
                return TranslationOutput(text: try OnlineTranslationService.result(from: data, status: 200, apiProtocol: service.apiProtocol))
            }
            guard request.value(forHTTPHeaderField: "x-api-key") == "messages-test-key" else {
                throw OnlineTranslationError.authentication
            }
            let data = Data(#"{"stop_reason":"end_turn","content":[{"type":"text","text":"Messages 译文"}]}"#.utf8)
            return TranslationOutput(text: try OnlineTranslationService.result(from: data, status: 200, apiProtocol: service.apiProtocol))
        }
        let pasteboard = NSPasteboard(name: .init("ZaFeModelTranslationTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let clipboard = ClipboardMonitor(store: try library.store(), pasteboard: pasteboard)
        let controller = TranslationController(settings: settings, clipboard: clipboard, model: model)
        let firstEntry = try #require(settings.enabledTranslationEntries.first { $0.id == firstID })
        model.text = " \n\t"
        controller.toggleEngine(firstEntry)
        #expect(model.runs.isEmpty)

        model.begin(text: "Compare this", target: .language(.init(identifier: "zh-Hans")),
                    preferences: settings.translationLanguagePreferences)
        #expect(model.runs.isEmpty)
        controller.submit()
        #expect(model.runs.map(\.id) == [secondID])
        controller.toggleEngine(firstEntry)
        let firstRun = try #require(model.run(for: firstID))
        #expect(controller.isExpanded(firstRun))
        for _ in 0..<100 where model.runs.contains(where: \.isRunning) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.run(for: firstID)?.failure == OnlineTranslationError.rateLimited.errorDescription)
        #expect(model.output(for: secondID)?.text == "Messages 译文")

        controller.toggleEngine(firstEntry)
        #expect(!controller.isExpanded(firstRun))
        controller.toggleEngine(firstEntry)
        #expect(controller.isExpanded(firstRun))
        #expect(model.run(for: firstID)?.job == firstRun.job)

        controller.copy(secondID)
        #expect(pasteboard.string(forType: .string) == "Messages 译文")
        controller.translate(firstID)
        for _ in 0..<100 where model.isRunning(firstID) { try await Task.sleep(for: .milliseconds(5)) }
        controller.copy(firstID)
        #expect(pasteboard.string(forType: .string) == "Responses 译文")
        #expect(model.copiedEngines == [firstID, secondID])
        controller.translate(firstID)
        let stale = try #require(model.run(for: firstID)?.job)
        var edited = first
        edited.model = "updated-model"
        try controller.saveModel(edited, key: "")
        model.complete(stale, output: TranslationOutput(text: "已过期"))
        #expect(model.run(for: firstID) == nil)
        #expect(model.output(for: secondID)?.text == "Messages 译文")
        #expect(model.copiedEngines == [secondID])
        controller.setEntry(secondID, enabled: false)
        #expect(model.run(for: secondID) == nil)
        #expect(model.copiedEngines.isEmpty)
    }

    @Test func smartSelectionDefaultsOnAndPersistsWhenTurnedOff() {
        let defaults = MemoryDefaults()
        let settings = AppSettings(defaults: defaults)
        #expect(settings.smartSelectionEnabled)
        settings.smartSelectionEnabled = false
        #expect(!AppSettings(defaults: defaults).smartSelectionEnabled)
    }

    @Test func workspacePresetsKeepModeAndHaveDistinctAccents() {
        let defaults = MemoryDefaults()
        defaults.set("dark", forKey: "appearanceMode")
        defaults.set("unknown", forKey: "appearancePreset")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.workspaceTheme == .dark)

        for mode in WorkspaceTheme.Mode.allCases {
            let themes = WorkspaceTheme.allCases.filter { $0.mode == mode }
            #expect(themes.count == 5)
            for theme in themes {
                settings.workspaceTheme = theme
                #expect(defaults.string(forKey: "appearanceMode") == mode.rawValue)
                #expect(defaults.string(forKey: "appearancePreset") == theme.preset.rawValue)
                #expect(theme.appearanceName == WorkspaceTheme(mode: mode).appearanceName)
            }
            if mode != .native {
                #expect(Set(themes.map(\.nsAccent)).count == 5)
            }
        }
    }

    @Test func workspaceAppearancePreferencesRoundTripIndependently() {
        let defaults = MemoryDefaults()
        let settings = AppSettings(defaults: defaults)
        #expect(settings.workspaceTheme == .native)
        #expect(settings.sidebarVisible)
        #expect(settings.liquidGlassEnabled)
        for visible in [false, true] {
            settings.sidebarVisible = visible
            for theme in WorkspaceTheme.allCases {
                settings.workspaceTheme = theme
                for glass in [false, true] {
                    settings.liquidGlassEnabled = glass
                    let restored = AppSettings(defaults: defaults)
                    #expect(restored.sidebarVisible == visible)
                    #expect(restored.workspaceTheme == theme)
                    #expect(restored.liquidGlassEnabled == glass)
                }
            }
        }
    }

    @Test func foldMigratesOldPreferencesWithoutOverwritingThem() {
        for (mode, values) in [(WorkspaceTheme.light, ["paper", "comic", "geometry", "collage"]),
                               (.dark, ["graphite", "blueprint", "pixel", "deco"]),
                               (.native, ["native", "unknown"])] {
            for value in values {
                let defaults = MemoryDefaults()
                defaults.set(value, forKey: "workspaceTheme")
                defaults.set("dual", forKey: "workspaceLayout")
                let settings = AppSettings(defaults: defaults)
                #expect(settings.workspaceTheme == mode)
                #expect(!settings.sidebarVisible)
                settings.sidebarVisible = true
                settings.workspaceTheme = .native
                let restored = AppSettings(defaults: defaults)
                #expect(restored.sidebarVisible)
                #expect(restored.workspaceTheme == .native)
                #expect(defaults.string(forKey: "workspaceTheme") == value)
            }
        }
    }

    @Test func switchingWorkspaceAppearancePreservesSelectionAndSavesNote() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store(inMemory: false)
        let pasteboard = NSPasteboard(name: .init("ZaFeWorkspaceTests-" + UUID().uuidString))
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard)
        defer { controller.stop() }
        let note = try #require(store.newNote())
        let another = try #require(store.newNote())
        controller.mainFilter = .notes
        controller.mainQuery = "样例"
        controller.mainSelection = note.id
        controller.mainSelectedIDs.insert(another.id)
        controller.quickQuery = "最近"
        controller.quickSelection = another.id
        store.updateNote(note, title: "样例", body: "保留这段编辑")

        controller.setSidebarVisible(false)
        controller.changeWorkspaceTheme(.dark)

        #expect(controller.mainFilter == .notes)
        #expect(controller.mainQuery == "样例")
        #expect(controller.mainSelection == note.id)
        #expect(controller.mainSelectedIDs == [note.id, another.id])
        #expect(controller.quickQuery == "最近")
        #expect(controller.quickSelection == another.id)
        #expect(library.settings.sidebarVisible == false)
        #expect(library.settings.workspaceTheme == .dark)
        let reloaded = try library.store(inMemory: false)
        #expect(reloaded.records.first { $0.id == note.id }?.body == "保留这段编辑")
    }

    @Test func workspaceNoteHeightExpandsAndReflowsForEveryTheme() {
        let editor = NoteTextView(frame: .zero)
        editor.font = .systemFont(ofSize: 14)
        editor.textContainer?.widthTracksTextView = false
        editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.containerSize = NSSize(width: 240, height: CGFloat.greatestFiniteMagnitude)
        for theme in WorkspaceTheme.allCases {
            editor.workspaceTheme = theme
            editor.string = "短便签"
            #expect(editor.measuredHeight(forWidth: 330) == 140)
            editor.string = String(repeating: "需要折行的文本和附件下方的内容。", count: 35) + "\n\n"
            let wide = editor.measuredHeight(forWidth: 330)
            #expect(wide > 140)
            #expect(editor.measuredHeight(forWidth: 210) > wide)
        }
    }

    @Test func hotKeyConflictPreservesPreviousRegistration() throws {
        let bindings = GlobalHotKey()
        let probe = GlobalHotKey()
        defer { bindings.stop(); probe.stop() }
        let modifiers = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        var candidates = [kVK_F18, kVK_F19, kVK_F20, kVK_F17, kVK_F16, kVK_F15, kVK_F14, kVK_F13].makeIterator()
        func isConflict(_ error: Error) -> Bool {
            let error = error as NSError
            return error.domain == "ZaFe.HotKey" && error.code == Int(eventHotKeyExistsErr)
        }
        func registerAvailable(_ action: HotKeyAction) throws -> HotKeyCombination {
            while let code = candidates.next() {
                let shortcut = HotKeyCombination(code: UInt32(code), modifiers: modifiers, label: "Test-\(code)")
                do {
                    try bindings.register(action, shortcut: shortcut)
                    return shortcut
                } catch where isConflict(error) { continue }
            }
            throw NSError(domain: "ZaFe.HotKey", code: Int(eventHotKeyExistsErr),
                          userInfo: [NSLocalizedDescriptionKey: "测试需要两个可用的 ⌃⌥⇧⌘F13–F20 快捷键"])
        }

        let first = try registerAvailable(.quickPanel)
        let second = try registerAvailable(.screenshot)
        #expect { try bindings.register(.screenshot, shortcut: first) } throws: { isConflict($0) }
        #expect(bindings.registeredShortcut(for: .screenshot) == second)
        #expect { try probe.register(.pinClipboard, shortcut: second) } throws: { isConflict($0) }
        bindings.stop()
        try probe.register(.pinClipboard, shortcut: second)
    }

    @Test func quickPanelDefaultsToControlOptionSpace() {
        let shortcut = HotKeyAction.quickPanel.defaultShortcut
        #expect(shortcut.code == 49)
        #expect(shortcut.modifiers == 6144)
        #expect(shortcut.label == "⌃⌥Space")
    }

    @Test func rowPresentationAvoidsDuplicateTitlesAndUsesDeletionLabels() throws {
        let record = try LibraryRecord(kind: .text, isClipboard: true, body: "标题\n第二行\n第三行", now: now)
        #expect(record.displayTitle == "标题")
        #expect(record.subtitle == "第二行 第三行")
        #expect(record.deletionTitle == "彻底删除")
        record.isFavorite = true
        #expect(record.deletionTitle == "移到最近删除")
        let singleLine = try LibraryRecord(kind: .text, isClipboard: true, body: "只有一行", now: now)
        #expect(singleLine.subtitle.isEmpty)
    }

    @Test func focusedNoticeSurvivesUntilFocusLeaves() async throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try LibraryStore(directory: library.root.appendingPathComponent("Library"), settings: library.settings,
                                     inMemory: true, noticeSuccessDuration: .milliseconds(30))
        store.notify("完成", level: .success)
        let first = try #require(store.notice)
        store.setNoticeFocused(first, true)
        #expect(store.hasFocusedNotice)
        store.currentSurface = { .quick }
        #expect(!store.hasFocusedNotice)
        store.currentSurface = { .library }
        try await Task.sleep(for: .milliseconds(80))
        #expect(store.notice == first)
        store.setNoticeFocused(first, false)
        #expect(!store.hasFocusedNotice)
        store.notify("继续", level: .success, surface: .quick)
        try await Task.sleep(for: .milliseconds(120))
        #expect(store.notice == nil)
    }

    @Test func noticesExpireOnlyForLatestSuccess() async throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try LibraryStore(directory: library.root.appendingPathComponent("Library"), settings: library.settings,
                                     inMemory: true, noticeSuccessDuration: .milliseconds(50))
        store.notify("已复制", level: .success)
        #expect(store.notice?.level == .success)
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.notice == nil)
        store.notify("警告", level: .warning)
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.notice?.message == "警告")
        store.notify("短暂成功", level: .success)
        store.notify("新的错误", level: .error)
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.notice?.message == "新的错误")
        store.clearNotice()
        #expect(store.notice == nil)
    }
}
