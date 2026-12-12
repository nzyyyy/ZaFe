import AppKit
import Carbon
import ImageIO
import SwiftData
import SwiftUI
import Testing
import UniformTypeIdentifiers
import WebKit
@testable import ZaFeKit

private final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}

@MainActor
private struct TestLibrary {
    let root: URL
    let settings = AppSettings(defaults: MemoryDefaults())
    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("ZaFeTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func store(inMemory: Bool = true) throws -> LibraryStore {
        try LibraryStore(directory: root.appendingPathComponent("Library"), settings: settings, inMemory: inMemory)
    }
    func file(_ name: String = "example.txt", text: String = "original") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
}

@Suite(.serialized) @MainActor
struct LibraryTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func captureFavoriteReusesAnExistingClipboardRecordAndSurvivesCleanup() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let first = try store.capture(.text("选中的 OCR 文字"), now: now)
        let favorite = try store.capture(.text("选中的 OCR 文字"), now: now.addingTimeInterval(1), favorite: true)
        #expect(first.id == favorite.id)
        #expect(favorite.isFavorite)
        store.cleanup(now: now.addingTimeInterval(60 * 60 * 24 * 365))
        #expect(store.records.map(\.id) == [favorite.id])
    }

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
        try await waitForQuickPanelPresentation(panel)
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

    @Test func dockIconDefaultsToHiddenAndPersistsChanges() {
        let defaults = MemoryDefaults()
        let settings = AppSettings(defaults: defaults)
        #expect(!settings.showInDock)
        settings.showInDock = true
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.showInDock)
        reloaded.showInDock = false
        #expect(!AppSettings(defaults: defaults).showInDock)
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

        model.begin(.input, text: "Compare this", target: .language(.init(identifier: "zh-Hans")),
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

    @Test func workspaceAppearancePreferencesRoundTripIndependently() {
        let defaults = MemoryDefaults()
        let settings = AppSettings(defaults: defaults)
        #expect(settings.workspaceTheme == .native)
        #expect(settings.workspaceLayout == .columns)
        for layout in WorkspaceLayout.allCases {
            settings.workspaceLayout = layout
            for theme in WorkspaceTheme.allCases {
                settings.workspaceTheme = theme
                let restored = AppSettings(defaults: defaults)
                #expect(restored.workspaceLayout == layout)
                #expect(restored.workspaceTheme == theme)
            }
        }
        defaults.set("unrecognized", forKey: "workspaceTheme")
        defaults.set("unknown-layout", forKey: "workspaceLayout")
        #expect(AppSettings(defaults: defaults).workspaceTheme == .native)
        #expect(AppSettings(defaults: defaults).workspaceLayout == .columns)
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

        controller.changeWorkspaceLayout(.stack)
        controller.changeWorkspaceTheme(.blueprint)

        #expect(controller.mainFilter == .notes)
        #expect(controller.mainQuery == "样例")
        #expect(controller.mainSelection == note.id)
        #expect(controller.mainSelectedIDs == [note.id, another.id])
        #expect(controller.quickQuery == "最近")
        #expect(controller.quickSelection == another.id)
        #expect(library.settings.workspaceLayout == .stack)
        #expect(library.settings.workspaceTheme == .blueprint)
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

    @Test func duplicateClipboardUpdatesExistingButNeverMergesNotes() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let first = try store.capture(.text("hello"), now: now)
        #expect(first.lastCopiedAt == now)
        let note = try #require(store.newNote())
        #expect(note.lastCopiedAt == nil)
        store.updateNote(note, body: "hello")
        let next = try store.capture(.text("hello"), now: now.addingTimeInterval(5))
        #expect(first.id == next.id)
        #expect(next.touchedAt == now.addingTimeInterval(5))
        #expect(next.lastCopiedAt == now.addingTimeInterval(5))
        #expect(store.records.count == 2)
        #expect(note.body == "hello")
        store.delete(next)
        let replacement = try store.capture(.text("hello"), now: now.addingTimeInterval(10))
        #expect(replacement.id != first.id)
    }

    @Test func clipboardCopyTimeSurvivesRestoreAndReopening() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let firstCopy = Date.now.addingTimeInterval(-60)
        let lastCopy = firstCopy.addingTimeInterval(10)
        try autoreleasepool {
            let store = try library.store(inMemory: false)
            try store.capture(.text("重复文本"), now: firstCopy)
            let record = try store.capture(.text("重复文本"), now: lastCopy)
            store.setFavorite(record, true)
            store.delete(record)
            store.restore(record)
            #expect(record.touchedAt > lastCopy)
            #expect(record.lastCopiedAt == lastCopy)

            let legacy = try store.capture(.text("旧记录"), now: firstCopy)
            legacy.lastCopiedAt = nil
            store.setFavorite(legacy, true)
            store.delete(legacy)
            store.restore(legacy)
            #expect(legacy.lastCopiedAt == firstCopy)
        }
        try autoreleasepool {
            let store = try library.store(inMemory: false)
            #expect(store.records.count == 2)
            #expect(store.records.first { $0.body == "重复文本" }?.lastCopiedAt == lastCopy)
            #expect(store.records.first { $0.body == "旧记录" }?.lastCopiedAt == firstCopy)
        }
    }

    @Test func cleanupEnforcesAgeCountAndBytesAndProtectsManualContent() throws {
        let old = try LibraryRecord(kind: .text, isClipboard: true, body: "old", byteCount: 1, now: now.addingTimeInterval(-31 * 86_400))
        let recent = try LibraryRecord(kind: .text, isClipboard: true, body: "new", byteCount: 6, now: now)
        let older = try LibraryRecord(kind: .text, isClipboard: true, body: "older", byteCount: 5, now: now.addingTimeInterval(-1))
        let oldest = try LibraryRecord(kind: .text, isClipboard: true, body: "oldest", byteCount: 1, now: now.addingTimeInterval(-2))
        let favorite = try LibraryRecord(kind: .image, isClipboard: true, byteCount: 1_000_000, now: old.createdAt)
        favorite.isFavorite = true
        let note = try LibraryRecord(kind: .note, isClipboard: false, body: "keep", now: old.createdAt)
        let file = try LibraryRecord(kind: .files, isClipboard: false, now: old.createdAt)
        let records = [old, recent, older, oldest, favorite, note, file]
        #expect(RetentionPolicy.removals(in: records, limits: HistoryLimits(), now: now) == [old.id])
        #expect(RetentionPolicy.removals(in: records, limits: HistoryLimits(count: 1), now: now) == [old.id, older.id, oldest.id])
        #expect(RetentionPolicy.removals(in: records, limits: HistoryLimits(bytes: 10), now: now) == [old.id, older.id, oldest.id])
    }

    @Test func deletingAndRestoringProtectedItemsAndExpiringTrash() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        store.updateNote(note, title: "keep", body: "important")
        store.delete(note, now: now)
        #expect(store.visibleRecords(query: "", filter: .notes).isEmpty)
        #expect(store.visibleRecords(query: "", filter: .trash).count == 1)
        store.restore(note)
        #expect(note.deletedAt == nil)
        #expect(note.body == "important")
        store.delete(note, now: now)
        store.cleanup(now: now.addingTimeInterval(7 * 86_400))
        #expect(store.records.isEmpty)
    }

    @Test func batchTrashActionsOnlyAffectSelectedTrashedRecords() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let first = try #require(store.newNote())
        let second = try #require(store.newNote())
        let unselected = try #require(store.newNote())
        let original = try library.file()
        let fileRecord = try #require(store.addFiles([original]))
        let fileID = fileRecord.id
        let firstID = first.id

        store.delete(first)
        store.delete(second)
        store.delete(unselected)
        let fileTimestamp = fileRecord.touchedAt
        store.restore([firstID, second.id, fileID, UUID()])
        #expect(first.deletedAt == nil)
        #expect(second.deletedAt == nil)
        #expect(unselected.deletedAt != nil)
        #expect(fileRecord.touchedAt == fileTimestamp)

        store.delete(first)
        store.delete(fileRecord)
        store.delete(second)
        let confirmedIDs = Set([firstID, fileID, second.id, UUID()])
        store.restore(second)
        store.permanentlyDeleteTrashed(confirmedIDs)
        #expect(Set(store.records.map(\.id)) == Set([second.id, unselected.id]))
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func ordinaryHistoryIsDeletedImmediatelyAndFavoriteGoesToTrash() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let ordinary = try store.capture(.text("temporary"), now: now)
        store.delete(ordinary)
        #expect(store.records.isEmpty)
        let favorite = try store.capture(.text("saved"), now: now)
        store.setFavorite(favorite, true)
        store.delete(favorite, now: now)
        #expect(store.records.count == 1)
        #expect(favorite.deletedAt == now)
    }

    @Test func cancellingFavoriteReappliesRetention() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let record = try store.capture(.text("keep"))
        store.setFavorite(record, true)
        record.touchedAt = Date.now.addingTimeInterval(-31 * 86_400)
        #expect(store.flush())
        store.cleanup()
        #expect(store.records.count == 1)
        store.setFavorite(record, false)
        #expect(store.records.isEmpty)
    }

    @Test func savedNotesAndImagesSurviveReopening() throws {
        let library = try TestLibrary(); defer { library.clean() }
        var noteID: UUID!
        var imageID: UUID!
        let png = try samplePNG()
        try autoreleasepool {
            let store = try library.store(inMemory: false)
            let note = try #require(store.newNote())
            store.updateNote(note, title: "标题", body: "长期内容\n第二行")
            noteID = note.id
            let image = try store.capture(.image(png))
            store.setFavorite(image, true)
            imageID = image.id
        }
        try autoreleasepool {
            let store = try library.store(inMemory: false)
            let note = try #require(store.records.first { $0.id == noteID })
            #expect(note.title == "标题")
            #expect(note.body == "长期内容\n第二行")
            store.updateNote(note, title: "修改后的标题", body: "再次编辑\n保留换行")
            #expect(store.flush())
            let image = try #require(store.records.first { $0.id == imageID })
            #expect(try store.imageData(for: image) == png)
        }
        try autoreleasepool {
            let store = try library.store(inMemory: false)
            let note = try #require(store.records.first { $0.id == noteID })
            #expect(note.title == "修改后的标题")
            #expect(note.body == "再次编辑\n保留换行")
        }
    }

    @Test func failedImageWriteLeavesNoRecordOrAttachment() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let directory = library.root.appendingPathComponent("Library")
        let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: true) { data, url in
            try data.write(to: url)
            throw CocoaError(.fileWriteOutOfSpace)
        }
        #expect(throws: (any Error).self) { try store.capture(.image(try samplePNG())) }
        #expect(store.records.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Images").path).isEmpty)
    }

    @Test func imageDeletionOnlyPurgesAttachmentAfterPermanentDelete() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let record = try store.capture(.image(try samplePNG()))
        let url = try #require(store.imageURL(for: record))
        store.setFavorite(record, true)
        store.delete(record)
        #expect(FileManager.default.fileExists(atPath: url.path))
        store.restore(record)
        #expect(try store.imageData(for: record) == samplePNG())
        store.permanentlyDelete([record])
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func missingFileCanBeReassociatedAndDeletingReferenceKeepsOriginal() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let original = try library.file()
        let record = try #require(store.addFiles([original]))
        let reference = try #require(record.references.first)
        try FileManager.default.removeItem(at: original)
        #expect(throws: (any Error).self) { try store.resolvedFiles(for: record) }
        #expect(record.references.first?.path == original.path)
        let replacement = try library.file("replacement.txt")
        store.relocate(record, referenceID: reference.id, to: replacement)
        let resolved = try store.resolvedFiles(for: record)
        #expect(resolved.first?.path == replacement.path)
        #expect(record.references.first?.id == reference.id)
        store.delete(record)
        store.permanentlyDelete([record])
        #expect(try String(contentsOf: replacement, encoding: .utf8) == "original")
    }

    @Test func movedFileBookmarkFindsOriginalAndRefreshesPath() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let original = try library.file()
        let record = try #require(store.addFiles([original]))
        let moved = library.root.appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: original, to: moved)
        let resolved = try store.readableFiles(for: record)
        #expect(resolved.first?.path == moved.path)
        #expect(record.references.first?.path == moved.path)
    }

    @Test func filesForSharingIncludeFoldersAndRequireEveryReferencedItem() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let file = try library.file("文件 with spaces.txt")
        let folder = library.root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = try store.capture(.files([file, folder]))

        #expect(try store.readableFiles(for: record).map(\.path) == [file.path, folder.path])

        try FileManager.default.removeItem(at: file)
        #expect(throws: (any Error).self) { try store.readableFiles(for: record) }
    }

    @Test func searchIncludesTextTitlesAndPathsButNotTrash() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        store.updateNote(note, title: "旅行", body: "Café\nbooking")
        #expect(store.visibleRecords(query: "cafe", filter: .notes).count == 1)
        #expect(store.visibleRecords(query: "旅行", filter: .all).count == 1)
        let file = try library.file("project.pdf")
        _ = store.addFiles([file])
        #expect(store.visibleRecords(query: "project.pdf", filter: .files).count == 1)
        #expect(store.visibleRecords(query: library.root.path, filter: .files).count == 1)
        store.delete(note)
        #expect(store.visibleRecords(query: "旅行", filter: .all).isEmpty)
        #expect(store.visibleRecords(query: "旅行", filter: .trash).count == 1)
    }

    @Test func duplicateManualFilesRemainSeparateFromTemporaryClipboardHistory() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let url = try library.file()
        let first = try #require(store.addFiles([url]))
        let second = try #require(store.addFiles([url]))
        #expect(first.id == second.id)
        let history = try store.capture(.files([url]))
        #expect(first.id != history.id)
        store.delete(history)
        #expect(store.records.count == 1)
        #expect(first.isProtected)
    }

    @Test func oversizedOrInvalidImagesNeverEnterLibrary() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        #expect(throws: (any Error).self) { try store.capture(.text(String(repeating: "a", count: HistoryLimits.maximumItemBytes + 1))) }
        #expect(throws: (any Error).self) { try store.capture(.image(Data(repeating: 1, count: HistoryLimits.maximumItemBytes + 1))) }
        #expect(throws: (any Error).self) { try store.capture(.image(Data("invalid".utf8))) }
        #expect(store.records.isEmpty)
    }

    @Test func clipboardChangeTrackerSuppressesOwnWritesAndAllowsLaterUserCopies() {
        var tracker = ClipboardChangeTracker(initialCount: 1)
        #expect(tracker.shouldCapture(changeCount: 1) == false)
        #expect(tracker.shouldCapture(changeCount: 2) == true)
        tracker.didWrite(changeCount: 3)
        #expect(tracker.shouldCapture(changeCount: 3) == false)
        #expect(tracker.shouldCapture(changeCount: 4) == true)
        #expect(tracker.shouldCapture(changeCount: 4) == false)
    }

    @Test func suspendedClipboardCaptureIgnoresTemporaryCopies() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard, accessPolicy: { .allowed })

        monitor.suspendCapture()
        pasteboard.clearContents()
        #expect(pasteboard.setString("forced copy", forType: .string))
        monitor.poll()
        #expect(store.records.isEmpty)
        monitor.resumeCapture()
        monitor.poll()
        #expect(store.records.isEmpty)

        pasteboard.clearContents()
        #expect(pasteboard.setString("user copy", forType: .string))
        monitor.poll()
        #expect(store.records.count == 1)
    }

    @Test func clipboardRoundTripSupportsTextImageAndFileGroups() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard)
        let text = try store.capture(.text("text\n链接 https://example.com"))
        #expect(monitor.copy(text))
        #expect(pasteboard.string(forType: .string) == text.body)
        if case .text(let value) = try ClipboardMonitor.read(from: pasteboard) { #expect(value == text.body) }
        else { Issue.record("Expected a text clipboard snapshot") }
        monitor.poll()
        #expect(store.records.count == 1)
        let png = try samplePNG()
        let image = try store.capture(.image(png))
        #expect(monitor.copy(image))
        #expect(pasteboard.data(forType: .png) == png)
        if case .image(let data) = try ClipboardMonitor.read(from: pasteboard) { #expect(data == png) }
        else { Issue.record("Expected an image clipboard snapshot") }
        let folder = library.root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = try [library.file("文件 with spaces.txt"), library.file("two.txt"), folder]
        let files = try store.capture(.files(urls))
        let copiedFiles = monitor.copy(files)
        #expect(copiedFiles)
        let pasted = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(pasted?.map { $0.standardizedFileURL.resolvingSymlinksInPath().path } == urls.map(\.path))
        if case .files(let files) = try ClipboardMonitor.read(from: pasteboard) {
            #expect(files.map { $0.standardizedFileURL.resolvingSymlinksInPath().path } == urls.map(\.path))
        } else { Issue.record("Expected a grouped file clipboard snapshot") }
        #expect(monitor.copy(files, pathsOnly: true))
        #expect(pasteboard.string(forType: .string) == urls.map(\.path).joined(separator: "\n"))
    }

    @Test func translationUsesPlainTextAndCopyStaysOutOfClipboardHistory() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let pasteboard = NSPasteboard(name: .init("ZaFeTranslationTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard, accessPolicy: { .allowed })
        #expect(pasteboard.setString("Original text", forType: .string))
        #expect(try monitor.readTranslationText() == "Original text")
        #expect(store.records.isEmpty)
        try monitor.copyTranslation("译文")
        #expect(pasteboard.string(forType: .string) == "译文")
        monitor.poll()
        #expect(store.records.isEmpty)
        let denied = ClipboardMonitor(store: store, pasteboard: pasteboard, accessPolicy: { .denied })
        #expect(throws: CocoaError.self) { try denied.readTranslationText() }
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
        let focused = try await waitForWeb(webView, script: "document.activeElement?.matches('[data-field=\"translationText\"]') ?? false")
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
        try await waitForQuickPanelPresentation(panel)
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
        try await waitForQuickPanelPresentation(panel)
        for (record, filter) in [(image, LibraryFilter.clipboard), (files, .files), (manualFile, .files)] {
            controller.quickFilter = filter
            controller.showQuickDetail(record)
            #expect(controller.quickDetail?.id == record.id)
            #expect(panel.isVisible)
            #expect(pasteboard.changeCount == changeCount)
            controller.closeQuickDetail()
            #expect(controller.quickDetail == nil)
            #expect(controller.quickSelection == record.id)
        }

        controller.quickFilter = .clipboard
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
        #expect(controller.quickSelection == text.id)
        #expect(controller.quickFilter == .clipboard)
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
            try await waitForQuickPanelPresentation(panel)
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
            controller.quickFilter = .clipboard
            controller.quickQuery = "first"
            controller.isPinned = false
            controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
            #expect(!panel.isVisible)
            controller.toggleQuickPanel()
            #expect(controller.quickQuery == "first")
            #expect(controller.quickRecords.map(\.body) == ["first"])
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

    private func waitForQuickPanelPresentation(_ panel: NSWindow) async throws {
        for _ in 0..<150 where panel.ignoresMouseEvents {
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try #require(panel.isVisible && !panel.ignoresMouseEvents ? panel : nil)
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

        try await waitForQuickPanelPresentation(panel)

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
            try await waitForQuickPanelPresentation(panel)
            try #require(panel.isKeyWindow)
            #expect(!(panel.firstResponder is NSTextView))
            #expect(!(panel.firstResponder is NSTextField))
            #expect(!(panel.firstResponder is NSButton))
        }

        controller.quickFilter = .clipboard
        controller.toggleQuickPanelAppearance()
        try await Task.sleep(for: .milliseconds(50))
        #expect(controller.isAdjustingPanelAppearance)
        #expect(panel.firstResponder === panel || panel.firstResponder is WKWebView)
        controller.toggleQuickPanelAppearance()
        #expect(!controller.isAdjustingPanelAppearance)
        #expect(panel.firstResponder === panel || panel.firstResponder is WKWebView)
        try await Task.sleep(for: .milliseconds(50))
        #expect(panel.firstResponder === panel || panel.firstResponder is WKWebView)
        #expect(controller.quickFilter == .clipboard)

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

    @Test func addingFilesReportsSuccessWithoutOpeningQuickPanel() throws {
        let application = NSApplication.shared
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        defer { controller.stop() }

        #expect(!controller.addFiles([library.root.appendingPathComponent("missing.txt")]))
        let file = try library.file()
        #expect(controller.addFiles([file]))
        let record = try #require(store.records.first)
        #expect(record.references.first?.path == file.path)
        #expect(controller.mainSelection == record.id)
        #expect(!application.windows.contains { $0 is QuickPanel && $0.delegate === controller })
    }

    @Test func droppedFilesRejectLocalDragsAndAcceptTheSameFileFromOutside() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let file = try library.file()
        let clipboardRecord = try store.capture(.files([file]))
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        defer { controller.stop() }

        #expect(!controller.addDroppedFiles([file], isLocal: true))
        #expect(store.records.map(\.id) == [clipboardRecord.id])
        #expect(controller.mainSelection == nil)

        #expect(controller.addDroppedFiles([file], isLocal: false))
        #expect(store.records.count == 2)
        #expect(store.records.first { !$0.isClipboard }?.references.first?.path == file.path)
    }

    @Test func notesDoNotWriteToClipboard() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard, accessPolicy: { .allowed })
        pasteboard.setString("保留剪贴板", forType: .string)
        let changeCount = pasteboard.changeCount
        store.updateNote(note, title: "标题", body: "正文\n第二行")
        #expect(!monitor.copy(note))
        #expect(pasteboard.changeCount == changeCount)
        #expect(pasteboard.string(forType: .string) == "保留剪贴板")
    }

    @Test func invalidCopyDoesNotEraseCurrentClipboard() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("keep clipboard", forType: .string)
        let file = try library.file()
        let record = try #require(store.addFiles([file]))
        try FileManager.default.removeItem(at: file)
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard)
        #expect(!monitor.copy(record))
        #expect(pasteboard.string(forType: .string) == "keep clipboard")
    }

    @Test func unreadableFileCopyPreservesClipboardAndRecoversWhenAccessReturns() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let file = try library.file()
        let record = try #require(store.addFiles([file]))
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("keep clipboard", forType: .string)
        let changeCount = pasteboard.changeCount
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard, accessPolicy: { .allowed })
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        try #require(!FileManager.default.isReadableFile(atPath: file.path))
        let copiedWithoutAccess = monitor.copy(record)
        #expect(!copiedWithoutAccess)
        #expect(pasteboard.changeCount == changeCount)
        #expect(pasteboard.string(forType: .string) == "keep clipboard")
        #expect(store.notice != nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(monitor.copy(record))
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(urls?.map { $0.standardizedFileURL.resolvingSymlinksInPath().path } == [file.path])
        monitor.poll()
        #expect(store.records.count == 1)
    }

    @Test func deniedAndAskPoliciesNeverReadAutomaticallyAndCanRecover() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        var policy: ClipboardMonitor.AccessPolicy = .denied
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard, accessPolicy: { policy })
        pasteboard.clearContents()
        pasteboard.setString("not yet", forType: .string)
        monitor.poll()
        #expect(monitor.state == .denied)
        #expect(store.records.isEmpty)
        policy = .ask
        monitor.poll()
        #expect(monitor.state == .needsConsent)
        #expect(store.records.isEmpty)
        policy = .allowed
        monitor.poll()
        #expect(monitor.state == .running)
        #expect(store.records.first?.body == "not yet")
    }

    @Test func capturedClipboardOutputUsesExistingHistoryPermission() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let pasteboard = NSPasteboard(name: .init("ZaFeCaptureTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        var policy: ClipboardMonitor.AccessPolicy = .denied
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard, accessPolicy: { policy })
        try monitor.copyCapture(.text("OCR result"))
        #expect(pasteboard.string(forType: .string) == "OCR result")
        monitor.poll()
        #expect(store.records.isEmpty)
        policy = .allowed
        monitor.poll()
        #expect(store.records.first?.body == "OCR result")
    }

    @Test func hotKeyConflictPreservesPreviousRegistration() throws {
        let bindings = GlobalHotKey()
        let probe = GlobalHotKey()
        defer { bindings.stop(); probe.stop() }
        let first = HotKeyCombination(code: 79, modifiers: 6912, label: "F18")
        let second = HotKeyCombination(code: 80, modifiers: 6912, label: "F19")
        try bindings.register(.quickPanel, shortcut: first)
        try bindings.register(.screenshot, shortcut: second)
        #expect(throws: (any Error).self) { try bindings.register(.screenshot, shortcut: first) }
        #expect(throws: (any Error).self) { try probe.register(.pinClipboard, shortcut: second) }
        bindings.stop()
        try probe.register(.pinClipboard, shortcut: second)
    }

    @Test func hotKeyRecorderUsesStandardButtonActionAndDoesNotPostKeyboardEvents() throws {
        let button = RecorderButton(frame: .zero)
        button.label = "⌃⌥Space"
        var captured: HotKeyCombination?
        button.onChange = { captured = $0; return true }
        button.performClick(nil)
        #expect(button.recording)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .option], timestamp: 0,
                                                windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        button.keyDown(with: event)
        #expect(captured?.code == 49)
        #expect(captured?.modifiers == 6144)
        #expect(captured?.label == "⌃⌥Space")
        #expect(!button.recording)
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

    @Test func textToNotePreservesSourceAndClipboardDeduplication() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let source = try store.capture(.text("标题\n完整正文"), now: now)
        let note = try #require(store.makeNote(from: source))
        #expect(note.id != source.id)
        #expect(note.kind == .note)
        #expect(!note.isClipboard)
        #expect(note.body == source.body)
        #expect(store.records.count == 2)
        #expect(store.makeNote(from: note) == nil)
        let copiedAgain = try store.capture(.text("标题\n完整正文"), now: now.addingTimeInterval(30))
        #expect(copiedAgain.id == source.id)
        #expect(store.records.count == 2)
    }

    @Test func batchFavoriteAndMixedDeleteKeepUnselectedRecordsAndOriginalFiles() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let ordinary = try store.capture(.text("ordinary"))
        let note = try #require(store.newNote())
        let unselected = try #require(store.newNote())
        let original = try library.file()
        let file = try #require(store.addFiles([original]))
        store.setFavorite([ordinary.id, note.id], true)
        #expect(ordinary.isFavorite && note.isFavorite)
        store.setFavorite([ordinary.id, note.id], false)
        #expect(!ordinary.isFavorite && !note.isFavorite)

        store.delete([ordinary.id, note.id, file.id], now: now)
        #expect(!store.records.contains { $0.id == ordinary.id })
        #expect(note.deletedAt == now)
        #expect(file.deletedAt == now)
        #expect(unselected.deletedAt == nil)
        #expect(FileManager.default.fileExists(atPath: original.path))
        store.restore([note.id, file.id])
        #expect(note.deletedAt == nil && file.deletedAt == nil)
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
        let quickRecord = try #require(store.records.first { $0.references.first?.path == quickFile.path })
        #expect(controller.quickFilter == .files)
        #expect(controller.quickQuery.isEmpty)
        #expect(controller.quickSelection == quickRecord.id)
        #expect(application.windows.contains { $0 is QuickPanel && $0.delegate === controller && $0.isVisible })

        let managerFile = try library.file("manager.txt")
        #expect(controller.addFiles([managerFile], origin: .manager))
        let managerRecord = try #require(store.records.first { $0.references.first?.path == managerFile.path })
        #expect(controller.mainFilter == .files)
        #expect(controller.mainSelection == managerRecord.id)
        #expect(!application.windows.contains { $0 is QuickPanel && $0.delegate === controller && $0.isVisible })
    }

    @Test func explicitCopyUpdatesCopyTimeWithoutReorderingAndFailurePreservesIt() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store(inMemory: false)
        let captured = Date.now.addingTimeInterval(-60)
        let text = try store.capture(.text("copy timestamp"), now: captured)
        let originalTouch = text.touchedAt
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard)
        #expect(monitor.copy(text))
        #expect(try #require(text.lastCopiedAt) > captured)
        #expect(text.touchedAt == originalTouch)
        let persistedCopyTime = try #require(text.lastCopiedAt)
        let reopened = try library.store(inMemory: false)
        #expect(reopened.records.first { $0.id == text.id }?.lastCopiedAt == persistedCopyTime)
        monitor.poll()
        #expect(store.records.count == 1)

        let file = try library.file()
        let files = try store.capture(.files([file]), now: captured)
        let failedCopyTime = files.lastCopiedAt
        try FileManager.default.removeItem(at: file)
        #expect(!monitor.copy(files))
        #expect(files.lastCopiedAt == failedCopyTime)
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

    @Test func noteChangesSaveAfterDebounceAndFlushImmediately() async throws {
        let library = try TestLibrary(); defer { library.clean() }
        let directory = library.root.appendingPathComponent("Library")
        let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: false,
                                     noteSaveDelay: .milliseconds(20))
        let note = try #require(store.newNote())
        store.updateNote(note, title: "第一版")
        store.updateNote(note, title: "最终标题", body: "防抖正文")
        try await Task.sleep(for: .milliseconds(80))
        let reopened = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
        #expect(reopened.records.first?.title == "最终标题")
        #expect(reopened.records.first?.body == "防抖正文")
        let reopenedNote = try #require(reopened.records.first)
        reopened.updateNote(reopenedNote, body: "立即保存")
        #expect(reopened.flush())
        let reopenedAgain = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
        #expect(reopenedAgain.records.first?.body == "立即保存")
    }

    @Test func noteDocumentKeepsInlineImagesTextAndSizeAcrossReopening() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let directory = library.root.appendingPathComponent("Library")
        var noteID: UUID!
        var attachmentURL: URL!
        let png = try samplePNG()
        try autoreleasepool {
            let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
            let note = try #require(store.newNote())
            noteID = note.id
            var image = try store.addNoteAttachment(to: note, data: png, originalName: "inline.png")
            image.displayWidthRatio = 0.4
            attachmentURL = try store.noteAttachmentURL(for: note, image: image)
            let document = NoteDocument(blocks: [.text("前文"), .image(image), .text("后文")])
            #expect(store.updateNote(note, document: document))
            store.updateNote(note, title: "图文便签")
            #expect(store.flush())
            #expect(note.body == "前文后文")
            #expect(!note.body.contains("\u{FFFC}"))
            #expect(store.visibleRecords(query: "后文", filter: .notes).count == 1)
            #expect(try Data(contentsOf: attachmentURL) == png)
        }
        try autoreleasepool {
            let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
            let note = try #require(store.records.first { $0.id == noteID })
            let data = try #require(note.noteDocumentData)
            let document = try NoteDocument.decode(data)
            #expect(document.blocks.count == 3)
            #expect(document.images.first?.displayWidthRatio == 0.4)
            #expect(document.images.first?.originalName == "inline.png")
            #expect(try store.noteAttachmentData(for: note, image: document.images[0]) == png)
            store.updateNote(note, title: "只改标题")
            #expect(store.flush())
        }
        try autoreleasepool {
            let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
            let note = try #require(store.records.first { $0.id == noteID })
            #expect(note.title == "只改标题")
            #expect(note.noteDocumentData != nil)
            #expect(try NoteDocument.decode(note.noteDocumentData!).images.first?.displayWidthRatio == 0.4)
        }
    }

    @Test func noteDocumentAttributedStringRoundTripPreservesInlineOrder() throws {
        let image = NoteImageMetadata(id: UUID(), storedName: UUID().uuidString + ".png", originalName: "inline.png",
                                      typeIdentifier: UTType.png.identifier, pixelWidth: 200, pixelHeight: 100,
                                      byteCount: 10, displayWidthRatio: 0.4)
        let attributed = NSMutableAttributedString(string: "前文")
        attributed.append(NSAttributedString(attachment: NoteImageAttachment(metadata: image, image: nil)))
        attributed.append(NSAttributedString(string: "后文"))
        let document = try NoteDocument(attributedString: attributed)
        #expect(document.plainText == "前文后文")
        #expect(document.images == [image])
        let rendered = NoteDocument.attributedString(for: document, availableWidth: 400) { _ in nil }
        let roundTrip = try NoteDocument(attributedString: rendered)
        #expect(roundTrip == document)
        var resized = image
        resized.displayWidthRatio = 0.8
        #expect(document.hasSameStructure(as: NoteDocument(blocks: [.text("前文"), .image(resized), .text("后文")])))

        let invalid = NSMutableAttributedString()
        invalid.append(NSAttributedString(attachment: NSTextAttachment()))
        #expect(throws: (any Error).self) { try NoteDocument(attributedString: invalid) }
    }

    @Test func noteTextViewInsertsAtCaretAndRelayoutDoesNotRewriteDocument() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        let textView = NoteTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        textView.store = store
        textView.record = note
        textView.isEditable = true
        textView.textContainer?.containerSize = NSSize(width: 400, height: 300)
        textView.string = "前后"
        textView.selectedRange = NSRange(location: 1, length: 0)
        _ = try textView.insertImageData(samplePNG(), originalName: "inline.png")
        textView.commitDocument()
        #expect(textView.content.length == 3)
        #expect(note.body == "前后")
        let data = try #require(note.noteDocumentData)
        let document = try NoteDocument.decode(data)
        #expect(document.blocks.count == 3)
        if case .text(let prefix) = document.blocks.first { #expect(prefix == "前") }
        else { Issue.record("Expected text before image") }
        if case .text(let suffix) = document.blocks.last { #expect(suffix == "后") }
        else { Issue.record("Expected text after image") }

        var resizedImage = try #require(document.images.first)
        resizedImage.displayWidthRatio = 0.5
        var resizedDocument = document
        resizedDocument.blocks[1] = .image(resizedImage)
        textView.applyExternalRatios(resizedDocument)
        textView.commitDocument()
        let beforeLayout = note.noteDocumentData
        textView.textContainer?.containerSize = NSSize(width: 200, height: 300)
        textView.layout()
        #expect(note.noteDocumentData == beforeLayout)
        let attachment = try #require(textView.content.attribute(.attachment, at: 1, effectiveRange: nil) as? NoteImageAttachment)
        let availableWidth = 200 - 2 * (textView.textContainer?.lineFragmentPadding ?? 0)
        #expect(attachment.bounds.width == resizedImage.displaySize(availableWidth: availableWidth).width)
    }

    @Test func noteTextViewRichPasteKeepsTextAndImagesOnly() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        let textView = NoteTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        textView.store = store
        textView.record = note
        textView.isEditable = true
        textView.string = "old"
        let richText = NSMutableAttributedString(string: "富")
        let attachment = NSTextAttachment()
        attachment.image = NSImage(data: try samplePNG())
        richText.append(NSAttributedString(attachment: attachment))
        richText.append(NSAttributedString(string: "文本"))
        try textView.insertRichText(richText, replacing: NSRange(location: 0, length: 3))
        textView.commitDocument()
        #expect(note.body == "富文本")
        let data = try #require(note.noteDocumentData)
        #expect(try NoteDocument.decode(data).images.count == 1)

        let invalidRichText = NSMutableAttributedString()
        invalidRichText.append(NSAttributedString(attachment: NSTextAttachment()))
        #expect(throws: (any Error).self) {
            try textView.insertRichText(invalidRichText, replacing: NSRange(location: 0, length: 0))
        }
        #expect(note.noteDocumentData == data)
    }

    @Test func noteTextViewCornerDragCommitsAndEscapeCancellation() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        let textView = NoteTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        textView.store = store
        textView.record = note
        textView.isEditable = true
        textView.textContainer?.containerSize = NSSize(width: 400, height: 300)
        _ = try textView.insertImageData(samplePNG(), originalName: "inline.png")
        textView.commitDocument()
        textView.layout()
        func savedRatio() throws -> Double {
            let data = try #require(note.noteDocumentData)
            return try #require(NoteDocument.decode(data).images.first?.displayWidthRatio)
        }
        let initialRatio = try savedRatio()

        func attachmentPoint() throws -> NSPoint {
            let layout = try #require(textView.layoutManager)
            let container = try #require(textView.textContainer)
            layout.ensureLayout(for: container)
            let frame = layout.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: container)
                .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
            return NSPoint(x: frame.maxX, y: frame.minY)
        }
        let start = try attachmentPoint()
        let end = NSPoint(x: start.x + 40, y: start.y)
        _ = try #require(textView.attachmentHit(at: start))
        #expect(textView.beginImageResize(at: start))
        #expect(textView.isResizingImage)
        textView.updateImageResize(to: end)
        #expect(note.noteDocumentData != nil)
        textView.finishImageResize()
        #expect(!textView.isResizingImage)
        let resizedRatio = try savedRatio()
        #expect(resizedRatio > initialRatio)

        let beforeCancellation = note.noteDocumentData

        let secondStart = try attachmentPoint()
        #expect(textView.beginImageResize(at: secondStart))
        textView.updateImageResize(to: NSPoint(x: secondStart.x + 20, y: secondStart.y))
        textView.cancelImageResize()
        #expect(!textView.isResizingImage)
        #expect(note.noteDocumentData == beforeCancellation)
    }

    @Test func noteTextViewSingleSelectsAndDoubleOpensAttachmentViewer() throws {
        let application = NSApplication.shared
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        defer {
            controller.stop()
            for window in application.windows where !existingWindows.contains(ObjectIdentifier(window)) { window.close() }
        }
        let textView = NoteTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        textView.store = store
        textView.record = note
        textView.appController = controller
        textView.isEditable = true
        textView.textContainer?.containerSize = NSSize(width: 400, height: 300)
        let metadata = try textView.insertImageData(samplePNG(), originalName: "inline.png")
        textView.commitDocument()
        textView.layout()
        let layout = try #require(textView.layoutManager)
        let container = try #require(textView.textContainer)
        layout.ensureLayout(for: container)
        let frame = layout.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: container)
            .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        let center = NSPoint(x: frame.midX, y: frame.midY)

        #expect(textView.handleImageClick(at: center, clickCount: 1))
        #expect(textView.selectedAttachmentID == metadata.id)
        #expect(!application.windows.contains { $0.title == "inline.png" })
        textView.clearImageSelection()
        #expect(textView.selectedAttachmentID == nil)
        #expect(textView.handleImageClick(at: center, clickCount: 1))
        textView.reloadFromRecord()
        #expect(textView.selectedAttachmentID == nil)
        #expect(textView.handleImageClick(at: center, clickCount: 1))
        #expect(!textView.handleImageClick(at: NSPoint(x: 390, y: 290), clickCount: 1))
        #expect(textView.selectedAttachmentID == nil)

        #expect(textView.handleImageClick(at: center, clickCount: 1))
        #expect(textView.handleImageClick(at: center, clickCount: 2))
        let previewWindow = try #require(application.windows.first { $0.title == "inline.png" && !existingWindows.contains(ObjectIdentifier($0)) })
        #expect(previewWindow.title == "inline.png")
        #expect(findWebView(in: previewWindow.contentView) != nil)
        #expect(previewWindow.level == .statusBar)
        #expect(controller.windowShouldClose(previewWindow))
        previewWindow.close()
    }

    @Test func noteImageSizingNormalizesRatioForEachAvailableWidth() throws {
        var image = NoteImageMetadata(id: UUID(), storedName: "image.png", originalName: "image.png",
                                      typeIdentifier: UTType.png.identifier, pixelWidth: 200, pixelHeight: 100,
                                      byteCount: 10, displayWidthRatio: .nan)
        #expect(image.displaySize(availableWidth: 400) == CGSize(width: 400, height: 200))
        image.displayWidthRatio = -1
        #expect(image.displaySize(availableWidth: 400) == CGSize(width: 40, height: 20))
        image.displayWidthRatio = 2
        #expect(image.displaySize(availableWidth: 400) == CGSize(width: 400, height: 200))
        image.displayWidthRatio = 0.25
        #expect(image.displaySize(availableWidth: 400) == CGSize(width: 100, height: 50))
        #expect(image.displaySize(availableWidth: 200) == CGSize(width: 50, height: 25))
        #expect(NoteImageMetadata.initialRatio(pixelWidth: 800, availableWidth: 400) == 1)
        #expect(NoteImageMetadata.initialRatio(pixelWidth: 100, availableWidth: 400) == 0.25)
        let document = NoteDocument(blocks: [.image(image)])
        let decoded = try NoteDocument.decode(document.encoded())
        #expect(decoded.images.first?.displayWidthRatio == 0.25)
    }

    @Test func failedOrInvalidNoteImageDoesNotChangeDocument() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let directory = library.root.appendingPathComponent("Library")
        let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: true) { data, url in
            try data.write(to: url)
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let note = try #require(store.newNote())
        let original = NoteDocument(blocks: [.text("原正文")])
        #expect(store.updateNote(note, document: original))
        let originalData = note.noteDocumentData
        #expect(throws: (any Error).self) { try store.addNoteAttachment(to: note, data: samplePNG(), originalName: "failed.png") }
        #expect(throws: (any Error).self) { try store.addNoteAttachment(to: note, data: Data("bad".utf8), originalName: "bad.png") }
        #expect(throws: (any Error).self) {
            try store.addNoteAttachment(to: note, data: Data(repeating: 1, count: HistoryLimits.maximumItemBytes + 1), originalName: "large.png")
        }
        #expect(note.noteDocumentData == originalData)
        #expect(note.body == "原正文")
        let attachmentRoot = directory.appendingPathComponent("NoteAttachments")
        if FileManager.default.fileExists(atPath: attachmentRoot.path) {
            for directory in try FileManager.default.contentsOfDirectory(at: attachmentRoot, includingPropertiesForKeys: nil) {
                #expect(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).isEmpty)
            }
        }
    }

    @Test func noteAttachmentSurvivesTrashAndIsRemovedOnlyWithItsNote() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        let image = try store.addNoteAttachment(to: note, data: samplePNG(), originalName: "inline.png")
        let url = try store.noteAttachmentURL(for: note, image: image)
        #expect(store.updateNote(note, document: NoteDocument(blocks: [.image(image)])))
        let independent = try store.capture(.image(samplePNG()))
        let independentURL = try #require(store.imageURL(for: independent))
        store.delete(note)
        #expect(FileManager.default.fileExists(atPath: url.path))
        store.restore(note)
        #expect(note.noteDocumentData != nil)
        #expect(FileManager.default.fileExists(atPath: url.path))
        store.delete(note)
        store.permanentlyDeleteTrashed([note.id])
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(FileManager.default.fileExists(atPath: independentURL.path))
    }

    @Test func startupCleansOnlyUnreferencedValidNoteAttachments() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let directory = library.root.appendingPathComponent("Library")
        let png = try samplePNG()
        var referencedURL: URL!
        var orphanURL: URL!
        var corruptURL: URL!
        var legacyURL: URL!
        try autoreleasepool {
            let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
            let note = try #require(store.newNote())
            let image = try store.addNoteAttachment(to: note, data: png, originalName: "inline.png")
            #expect(store.updateNote(note, document: NoteDocument(blocks: [.image(image)])))
            referencedURL = try store.noteAttachmentURL(for: note, image: image)
            orphanURL = referencedURL.deletingLastPathComponent().appendingPathComponent("orphan.png")
            try png.write(to: orphanURL)

            let corrupt = try #require(store.newNote())
            store.updateNote(corrupt, body: "损坏文档回退")
            corrupt.noteDocumentData = Data("invalid".utf8)
            let corruptDirectory = directory.appendingPathComponent("NoteAttachments").appendingPathComponent(corrupt.id.uuidString)
            try FileManager.default.createDirectory(at: corruptDirectory, withIntermediateDirectories: true)
            corruptURL = corruptDirectory.appendingPathComponent("keep.png")
            try png.write(to: corruptURL)

            let legacy = try #require(store.newNote())
            let legacyImage = try store.addNoteAttachment(to: legacy, data: png, originalName: "legacy.png")
            #expect(store.updateNote(legacy, document: NoteDocument(blocks: [.image(legacyImage)])))
            legacyURL = try store.noteAttachmentURL(for: legacy, image: legacyImage)
            store.updateNote(legacy, body: "旧便签")
            #expect(legacy.noteDocumentData == nil)
            #expect(FileManager.default.fileExists(atPath: legacyURL.path))
            #expect(store.flush())
        }
        _ = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
        #expect(FileManager.default.fileExists(atPath: referencedURL.path))
        #expect(!FileManager.default.fileExists(atPath: orphanURL.path))
        #expect(FileManager.default.fileExists(atPath: corruptURL.path))
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path))
    }

    @Test func previewDragAndImageExportUseExternalRepresentations() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let text = try store.capture(.text("标题\n正文"))
        let png = try samplePNG()
        let image = try store.capture(.image(png))
        let original = try library.file()
        let files = try store.capture(.files([original]))
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("保留剪贴板", forType: .string)
        let temporary = TemporaryContentStore(directory: library.root.appendingPathComponent("Content"))
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard, temporaryContent: temporary)
        controller.clipboard.stop()
        defer { controller.stop() }

        let textPreview = try #require(controller.previewItemURLs(for: text).first)
        #expect(textPreview.pathExtension == "txt")
        #expect(try String(contentsOf: textPreview, encoding: .utf8) == text.body)
        let imagePreview = try #require(controller.previewItemURLs(for: image).first)
        #expect(imagePreview.pathExtension == "png")
        #expect(try Data(contentsOf: imagePreview) == png)
        #expect(try controller.previewItemURLs(for: files) == [original])

        let textWriter = try #require(controller.draggingWriters(for: text).first as? NSString)
        #expect(textWriter as String == text.body)
        let imageWriter = try #require(controller.draggingWriters(for: image).first as? NSPasteboardItem)
        #expect(imageWriter.data(forType: .png) == png)
        #expect(imageWriter.string(forType: .fileURL) == imagePreview.absoluteString)
        #expect(try controller.draggingWriters(for: files).count == 1)
        #expect(pasteboard.string(forType: .string) == "保留剪贴板")

        let exported = library.root.appendingPathComponent("exported.png")
        let metadata = try temporary.exportImage(image, to: exported, store: store)
        #expect(metadata.fileExtension == "png")
        #expect(try Data(contentsOf: exported) == png)
        #expect(store.records.count == 3)
        #expect(pasteboard.string(forType: .string) == "保留剪贴板")
    }

    @Test func selectionReconciliationAndDeletionRequestsAreScoped() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let text = try store.capture(.text("visible"))
        let note = try #require(store.newNote())
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard,
                                       temporaryContent: TemporaryContentStore(directory: library.root.appendingPathComponent("Content")))
        controller.clipboard.stop()
        defer { controller.stop() }
        controller.quickSelection = text.id
        controller.reconcileMainSelection()
        #expect(controller.mainSelectedIDs.count == 1)
        #expect(controller.quickSelection == text.id)
        controller.mainSelectedIDs = [text.id]
        #expect(controller.mainSelection == text.id)
        controller.mainSelectedIDs = [note.id]
        #expect(controller.mainSelection == note.id)
        controller.mainSelectedIDs = [text.id, note.id]
        controller.reconcileMainSelection()
        #expect(controller.mainSelectedIDs == [text.id, note.id])
        #expect(controller.mainSelection == note.id)
        controller.mainQuery = "no matches"
        controller.reconcileMainSelection()
        #expect(controller.mainSelectedIDs.isEmpty)
        #expect(controller.mainSelection == nil)

        controller.requestDeletion(of: [text], origin: .quickPanel)
        #expect(controller.pendingDeletion?.origin == .quickPanel)
        #expect(store.records.contains { $0.id == text.id })
        controller.confirmPendingDeletion()
        #expect(!store.records.contains { $0.id == text.id })
        #expect(controller.pendingDeletion == nil)
    }

    @Test func failedSecondFileReferenceTargetsThatReferenceForRelocation() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let first = try library.file("first.txt")
        let second = try library.file("second.txt")
        let record = try store.capture(.files([first, second]))
        let secondReference = try #require(record.references.last)
        try FileManager.default.removeItem(at: second)
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard)
        #expect(!monitor.copy(record))
        guard case let .relocate(recordID, referenceID)? = store.notice?.action else {
            Issue.record("Expected a relocation action for the failed reference, got \(String(describing: store.notice))")
            return
        }
        #expect(recordID == record.id)
        #expect(referenceID == secondReference.id)
    }

    @Test func orientedImageCacheUsesTransformedDimensions() async throws {
        let library = try TestLibrary(); defer { library.clean() }
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 4, bitsPerSample: 8,
                                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                               bytesPerRow: 8, bitsPerPixel: 32))
        rep.bitmapData?.initialize(repeating: 255, count: 32)
        let raw = try #require(rep.representation(using: .tiff, properties: [:]))
        let source = try #require(CGImageSourceCreateWithData(raw as CFData, nil))
        let cgImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: 6]
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let data = output as Data
        let url = library.root.appendingPathComponent("oriented.tiff")
        try data.write(to: url)
        let image = try #require(await RecordImageCache.shared.image(name: UUID().uuidString, url: url, maximumPixelSize: 100))
        #expect(image.pixelWidth == 4)
        #expect(image.pixelHeight == 2)
        #expect(image.image.width > image.image.height)
    }

    private func findWebView(in view: NSView?) -> WKWebView? {
        guard let view else { return nil }
        if let webView = view as? WKWebView { return webView }
        for subview in view.subviews {
            if let webView = findWebView(in: subview) { return webView }
        }
        return nil
    }

    private func waitForWeb(_ webView: WKWebView, script: String) async throws -> Bool {
        for _ in 0..<200 {
            if let value = try? await webView.evaluateJavaScript(script), (value as? Bool) == true {
                return true
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func samplePNG() throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32))
        rep.bitmapData?.initialize(repeating: 255, count: 16)
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}
