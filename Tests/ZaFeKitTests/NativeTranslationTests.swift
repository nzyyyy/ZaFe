import AppKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct NativeTranslationTests {
    @Test func shortcutsReuseNativePanelAndKeepFocusAndFrame() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        let translation = controller.translation
        #expect(env.pasteboard.setString("Original text", forType: .string))
        let existingWindows = Set(NSApp.windows.map(ObjectIdentifier.init))

        controller.performShortcut(.translateClipboard)
        translation.isPinned = true
        #expect(translation.model.text == "Original text")
        #expect(translation.model.runs.isEmpty)

        let panel = try #require(NSApp.windows.first {
            $0.title == "ZaFe 翻译" && !existingWindows.contains(ObjectIdentifier($0))
        })
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let host = try #require(translation.nativeHost)
        #expect(panel.frame.size == NSSize(width: 510, height: 560))
        let editor = try await waitForEditor(in: panel)
        #expect(editor.string == "Original text")
        #expect(editor.accessibilityLabel() == "原文")
        try await waitUntil { panel.firstResponder === editor }

        let frame = panel.frame
        controller.performShortcut(.translateInput)
        #expect(translation.model.text == "Original text")
        #expect(env.pasteboard.string(forType: .string) == "Original text")
        try await waitUntil { panel.firstResponder === editor }
        #expect(editor.selectedRange() == NSRange(location: 13, length: 0))
        #expect(host.editorFocused)
        #expect(panel.frame == frame)

        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertText(" more", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitUntil { translation.model.text == "Original text more" }
        #expect(editor.string == "Original text more")

        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 15, y: 90),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            panel.sendEvent(event)
        }
        #expect(panel.firstResponder !== editor)
        #expect(!host.editorFocused)
        #expect(translation.model.text == "Original text more")

        env.pasteboard.setString("Clipboard replacement", forType: .string)
        translation.open(.clipboard, from: nil, menuAnchor: nil)
        #expect(translation.model.text == "Clipboard replacement")
        try await waitUntil { editor.string == "Clipboard replacement" }
        #expect(panel.frame == frame)

        let id = TranslationEngineID.builtIn(.apple)
        translation.model.translate(id, service: nil)
        let job = try #require(translation.model.run(for: id)?.job)
        translation.model.complete(job, output: TranslationOutput(text: "译文"))
        translation.open(.clipboard, from: nil, menuAnchor: nil)
        #expect(translation.model.output(for: id)?.text == "译文")
        env.pasteboard.clearContents()
        translation.open(.clipboard, from: nil, menuAnchor: nil)
        #expect(translation.model.text == "Clipboard replacement")
        #expect(translation.model.output(for: id)?.text == "译文")
        #expect(host.clipboardHint == "剪贴板中没有文本")
        #expect(editor.string == "Clipboard replacement")
        editor.insertText("New text", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        try await waitUntil { translation.model.text == "New text" }
        #expect(host.clipboardHint == nil)

        var requested = false
        translation.requestSelectionAccess = { requested = true; return false }
        controller.performShortcut(.translateSelection)
        #expect(requested)
        #expect(panel.isVisible)
        #expect(translation.issue == .selectionDenied)
        #expect(translation.model.text == "New text")
        #expect(controller.mainSelection == nil)
    }

    @Test func oversizedReplacementAndUndoStayInCurrentSession() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let translation = env.controller.translation
        translation.open(.input, from: nil, menuAnchor: nil)
        translation.isPinned = true
        let host = try #require(translation.nativeHost)
        let editor = try await waitForEditor(in: host.panel)
        try await waitUntil { host.panel.firstResponder === editor }
        editor.insertText("old", replacementRange: NSRange(location: 0, length: 0))
        let large = String(repeating: "字", count: HistoryLimits.maximumItemBytes / 3 + 1)
        editor.insertText(large, replacementRange: NSRange(location: 0, length: 3))
        #expect(host.inputTooLong)
        #expect(editor.string == "old")
        #expect(translation.model.text == "old")
        editor.breakUndoCoalescing()
        editor.insertText("!", replacementRange: NSRange(location: 3, length: 0))
        #expect(!host.inputTooLong)
        #expect(translation.model.text == "old!")
        try await Task.sleep(for: .milliseconds(30))
        let undo = try #require(editor.undoManager)
        #expect(undo.canUndo)
        undo.undo()
        #expect(editor.string == translation.model.text)
        undo.redo()
        #expect(translation.model.text == "old!")
        env.pasteboard.clearContents()
        try #require(env.pasteboard.setString("replacement", forType: .string))
        translation.open(.clipboard, from: nil, menuAnchor: nil)
        try await waitUntil { editor.string == "replacement" }
        #expect(!undo.canUndo && !undo.canRedo)
    }

    @Test func languageMenusSelectSourceDetectedLanguageAndTarget() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let translation = env.controller.translation
        translation.open(.input, from: nil, menuAnchor: nil)
        translation.isPinned = true
        let host = try #require(translation.nativeHost)

        let sourceMenu = host.makeSourceLanguageMenu()
        #expect(sourceMenu.items.first?.title == "自动识别")
        #expect(sourceMenu.items.first?.state == .on)
        #expect(sourceMenu.items.count > 1)
        #expect(sourceMenu.items.first?.target === host)

        translation.model.text = "Hello world, this is a test."
        try await waitUntil { translation.model.detectedSource != nil }
        let detected = try #require(translation.model.detectedSource)
        #expect(host.sourceLabel() == "自动 · \(TranslationLanguages.label(detected))")
        #expect(host.makeSourceLanguageMenu().items.first?.title == "自动 · \(TranslationLanguages.label(detected))")

        host.selectSource(Locale.Language(identifier: "sr-Latn-BA"))
        host.selectTarget(.language(Locale.Language(identifier: "en-GB")))
        try await Task.sleep(for: .milliseconds(50))
        host.panel.contentView?.layoutSubtreeIfNeeded()
        let source = try #require(host.sourceAnchor)
        let target = try #require(host.targetAnchor)
        let left = source.convert(source.bounds, to: nil)
        let right = target.convert(target.bounds, to: nil)
        #expect(left.width > 0 && left.maxX < right.minX)
        #expect(right.maxX < host.panel.frame.width - 100)
        let japanese = Locale.Language(identifier: "ja")
        host.selectSource(Locale.Language(identifier: "en"))
        #expect(translation.model.source == Locale.Language(identifier: "en"))
        #expect(host.sourceLabel() == TranslationLanguages.label(Locale.Language(identifier: "en")))
        let selectedSourceMenu = host.makeSourceLanguageMenu()
        #expect(selectedSourceMenu.items.first?.state == .off)
        #expect(selectedSourceMenu.items.first { $0.representedObject as? String == "en" }?.state == .on)
        host.selectSource(nil)
        #expect(translation.model.source == nil)
        #expect(host.makeSourceLanguageMenu().items.first?.state == .on)

        host.selectTarget(.automatic)
        #expect(translation.model.target == .automatic)
        #expect(host.targetLabel() == "自动 · \(TranslationLanguages.label(translation.model.resolvedTarget))")
        let autoMenu = host.makeTargetLanguageMenu()
        #expect(autoMenu.items.first?.title == host.targetLabel())
        #expect(autoMenu.items.first?.state == .on)

        let choice = try #require(host.languageItems(.target, query: "ja").first { $0.representedObject as? String == "ja" })
        host.chooseLanguage(choice, side: .target)
        #expect(host.languageItems(.target, query: "").dropFirst().first?.representedObject as? String == "ja")
        #expect(translation.model.target == .language(japanese))
        #expect(host.targetLabel() == TranslationLanguages.label(japanese))
        let targetMenu = host.makeTargetLanguageMenu()
        #expect(targetMenu.items.first?.state == .off)
        #expect(targetMenu.items.first { $0.representedObject as? String == TranslationLanguages.identifier(japanese) }?.state == .on)
    }

    @Test func simulatedEnginesKeepOrderedResultsRetryAndIgnoreStaleText() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let settings = env.store.settings
        let mock = TranslationMockService()
        let model = TranslationModel { job, _ in try await mock.translate(job) }
        let translation = TranslationController(settings: settings, clipboard: env.controller.clipboard,
                                                model: model)
        defer { translation.stop() }
        let existingWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        translation.open(.input, from: nil, menuAnchor: nil)
        translation.isPinned = true
        let panel = try #require(NSApp.windows.first {
            $0.title == "ZaFe 翻译" && !existingWindows.contains(ObjectIdentifier($0))
        })
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let editor = try await waitForEditor(in: panel)
        try await waitUntil { panel.firstResponder === editor }

        let deepL = TranslationEngineID.builtIn(.deepL)
        let youdao = TranslationEngineID.builtIn(.youdao)
        let deepLEntry = try #require(settings.enabledTranslationEntries.first { $0.id == deepL })
        #expect(model.run(for: deepL) == nil)
        for blank in ["", "  \n"] {
            model.text = blank
            #expect(panel.makeFirstResponder(nil))
            #expect(panel.firstResponder !== editor)
            translation.toggleEngine(deepLEntry)
            try await waitUntil { panel.firstResponder === editor }
            #expect(model.runs.isEmpty)
        }
        model.text = "parallel"
        #expect(model.canTranslate)

        // Out-of-order responses: the faster engine finishes first, each keeps its own result.
        translation.translate(deepL)
        translation.translate(youdao)
        try await waitUntil { model.output(for: deepL) != nil && model.output(for: youdao) != nil }
        #expect(model.output(for: deepL) == TranslationOutput(text: "DeepL 译文"))
        #expect(model.output(for: youdao) == TranslationOutput(text: "有道译文"))
        #expect(model.runs.count == 2)
        let original = try #require(model.run(for: deepL))
        #expect(translation.isExpanded(original))
        translation.toggleEngine(deepLEntry)
        #expect(!translation.isExpanded(original))
        translation.toggleEngine(deepLEntry)
        #expect(translation.isExpanded(original))

        model.text = "edited"
        #expect(Set(translation.outdatedEntries.map(\.id)) == [deepL, youdao])
        model.text = "parallel"
        #expect(translation.outdatedEntries.isEmpty)
        translation.toggleEngine(deepLEntry)
        model.text = "edited"
        translation.toggleEngine(deepLEntry)
        #expect(model.run(for: deepL)?.job.text == "edited")
        #expect(model.run(for: youdao)?.job.text == "parallel")
        #expect(translation.outdatedEntries.map(\.id) == [youdao])
        try await waitUntil { !model.isRunning(deepL) }
        let refreshed = try #require(model.run(for: deepL))
        #expect(translation.isExpanded(refreshed))
        translation.updateOutdated()
        #expect(model.run(for: deepL)?.job == refreshed.job)
        #expect(model.run(for: youdao)?.job.text == "edited")
        try await waitUntil { !model.isRunning(youdao) }
        #expect(translation.outdatedEntries.isEmpty)

        let completed = model.runs
        for blank in ["", "  \n\t"] {
            model.text = blank
            translation.toggleEngine(deepLEntry)
            #expect(!translation.isExpanded(refreshed))
            #expect(!translation.shouldRefreshOnExpansion(refreshed))
            #expect(translation.outdatedEntries.isEmpty)
            #expect(panel.makeFirstResponder(nil))
            #expect(panel.firstResponder !== editor)
            translation.translate(deepL)
            try await waitUntil { panel.firstResponder === editor }
            #expect(!translation.isExpanded(refreshed))
            translation.copy(deepL)
            #expect(env.pasteboard.string(forType: .string) == "DeepL 译文")
            translation.toggleEngine(deepLEntry)
            #expect(translation.isExpanded(refreshed))
            translation.updateOutdated()
            #expect(model.runs == completed)
        }

        // Simulated timeout fails once and the same input can be retried.
        model.text = "timeout"
        translation.translate(deepL)
        try await waitUntil { model.run(for: deepL)?.failure != nil }
        #expect(model.run(for: deepL)?.failure == "在线翻译超时，请重试。")
        #expect(model.output(for: deepL)?.text == "DeepL 译文")
        translation.toggleEngine(deepLEntry)
        #expect(model.needsUpdate(deepL))
        translation.toggleEngine(deepLEntry)
        translation.translate(deepL)
        try await waitUntil { model.output(for: deepL) == TranslationOutput(text: "超时已恢复") }
        #expect(model.run(for: deepL)?.failure == nil)
        #expect(model.text == "timeout")

        // Old in-flight text is discarded after edits; the late response never overwrites the new text.
        model.text = "old"
        translation.translate(deepL)
        try await waitUntil { model.isRunning(deepL) }
        model.text = "new"
        #expect(!model.isRunning(deepL))
        #expect(model.output(for: deepL)?.text == "超时已恢复")
        translation.translate(deepL)
        try await waitUntil { model.output(for: deepL) == TranslationOutput(text: "新译文") }
        try await Task.sleep(for: .milliseconds(220))
        #expect(await mock.returnedOld)
        #expect(model.text == "new")
        #expect(model.output(for: deepL) == TranslationOutput(text: "新译文"))
        #expect(model.runs.map(\.id) == [deepL, youdao])

        // Dictionary output, copy without clipboard history and lookup all flow through the native panel.
        translation.lookUp("apple", engine: youdao)
        #expect(model.text == "apple")
        try await waitUntil { model.output(for: youdao)?.dictionary != nil }
        let dictionary = try #require(model.output(for: youdao)?.dictionary)
        #expect(dictionary.word == "apple")
        #expect(dictionary.definitions == ["n. 苹果"])
        #expect(dictionary.pronunciation.map(\.label) == ["美"])
        #expect(dictionary.forms == [.init(label: "复数", text: "apples")])
        #expect(dictionary.phrases == [.init(label: "apple pie", text: "苹果派")])

        model.text = "new"
        translation.translate(deepL)
        try await waitUntil { model.output(for: deepL) == TranslationOutput(text: "新译文") }
        translation.copy(deepL)
        #expect(env.pasteboard.string(forType: .string) == "新译文")
        #expect(model.copiedEngines.contains(deepL))
        #expect(model.copyErrors[deepL] == nil)

        model.copy(deepL) { _ in throw CocoaError(.fileWriteUnknown) }
        #expect(model.copyErrors[deepL] != nil)
        #expect(!model.copiedEngines.contains(deepL))
        translation.copy(deepL)
        #expect(model.copyErrors[deepL] == nil)
        #expect(model.copiedEngines.contains(deepL))
        model.text = "parallel"
        translation.translate(deepL)
        #expect(model.isRunning(deepL))
        translation.setEntry(deepL, enabled: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.run(for: deepL) == nil)
        translation.pronounce("apple", language: "en-US")
        translation.stopSpeaking()
    }

    @Test func expandingLongResultKeepsContentWidth() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let model = TranslationModel { _, _ in
            TranslationOutput(text: String(repeating: "长译文\n", count: 40))
        }
        let translation = TranslationController(settings: env.store.settings, clipboard: env.controller.clipboard, model: model)
        defer { translation.stop() }
        translation.open(.input, from: nil, menuAnchor: nil)
        translation.isPinned = true
        let host = try #require(translation.nativeHost)
        host.panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let editor = try await waitForEditor(in: host.panel)
        let field = try #require(editor.enclosingScrollView)
        let scroll = try #require(field.superview?.enclosingScrollView)
        let entry = try #require(env.store.settings.enabledTranslationEntries.first { $0.id == .builtIn(.deepL) })
        model.text = "hi"
        try await waitUntil { editor.string == "hi" }
        let width = field.bounds.width
        let viewport = scroll.contentSize.width
        translation.toggleEngine(entry)
        try await waitUntil { scroll.documentVisibleRect.height < (scroll.documentView?.bounds.height ?? 0) }
        #expect(field.bounds.width == width)
        #expect(scroll.contentSize.width == viewport)
        translation.toggleEngine(entry)
        try await waitUntil { (scroll.documentView?.bounds.height ?? 0) <= scroll.contentSize.height }
        #expect(field.bounds.width == width)
    }

    @Test func editorGrowsToLimitAndShrinksWithText() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let translation = env.controller.translation
        let longText = String(repeating: "长文本自动换行", count: 150)
        #expect(env.pasteboard.setString(longText, forType: .string))
        translation.open(.clipboard, from: nil, menuAnchor: nil)
        translation.isPinned = true
        let host = try #require(translation.nativeHost)
        host.panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let editor = try await waitForEditor(in: host.panel)
        let scroll = try #require(editor.enclosingScrollView)
        try await waitUntil { scroll.bounds.height == 200 }
        translation.model.text = ""
        try await waitUntil { scroll.bounds.height == 73 }
        #expect(editor.font?.pointSize == 14)
        editor.insertText(String(repeating: "原文\n", count: 5), replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil { scroll.bounds.height > 73 && scroll.bounds.height < 200 }
        translation.model.text = longText
        try await waitUntil { scroll.bounds.height == 200 }
        #expect(editor.bounds.height > scroll.contentSize.height)
        translation.model.text = ""
        try await waitUntil { scroll.bounds.height == 73 }
    }

    @Test func compositionStaysInEditorUntilCommit() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let translation = env.controller.translation
        translation.open(.input, from: nil, menuAnchor: nil)
        translation.isPinned = true
        let panel = try #require(NSApp.windows.first { $0.title == "ZaFe 翻译" })
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let host = try #require(translation.nativeHost)
        let editor = try await waitForEditor(in: panel)
        try await waitUntil { panel.firstResponder === editor }

        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())
        #expect(host.isComposing)
        #expect(translation.isComposing)
        #expect(translation.model.text.isEmpty)
        for code: UInt16 in [36, 53] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: code == 36 ? .command : [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: code == 36 ? "\r" : "\u{1b}",
                charactersIgnoringModifiers: code == 36 ? "\r" : "\u{1b}", isARepeat: false, keyCode: code))
            #expect(env.controller.handleKey(event) === event)
            #expect(panel.isVisible && translation.model.runs.isEmpty)
        }

        editor.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitUntil { !host.isComposing && translation.model.text == "你" }
        #expect(!editor.hasMarkedText())
        #expect(!translation.isComposing)
        #expect(editor.string == "你")
        editor.setMarkedText("hao", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: 1, length: 0))
        translation.dismiss(returnFocus: false)
        #expect(!editor.hasMarkedText() && !translation.isComposing)
        #expect(translation.model.text == "你")
        translation.open(.input, from: nil, menuAnchor: nil)
        try await waitUntil { panel.firstResponder === editor }
        #expect(editor.string == "你")
        editor.setMarkedText("hao", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: 1, length: 0))
        env.pasteboard.clearContents()
        try #require(env.pasteboard.setString("next", forType: .string))
        translation.open(.clipboard, from: nil, menuAnchor: nil)
        try await waitUntil { editor.string == "next" }
        #expect(!editor.hasMarkedText() && !translation.isComposing)
        #expect(translation.model.text == "next")
    }

    @Test func pinDismissAndManageEnginesMatchExistingBehavior() async throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        let translation = controller.translation
        translation.open(.input, from: nil, menuAnchor: nil)
        let panel = try #require(NSApp.windows.first { $0.title == "ZaFe 翻译" })
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let resign = Notification(name: NSWindow.didResignKeyNotification, object: panel)

        translation.model.text = "Keep this text"
        translation.isPinned = true
        NotificationCenter.default.post(resign)
        #expect(panel.isVisible)
        #expect(translation.model.text == "Keep this text")

        translation.isPinned = false
        NotificationCenter.default.post(resign)
        #expect(!panel.isVisible)
        #expect(translation.model.text == "Keep this text")

        translation.open(.input, from: nil, menuAnchor: nil)
        translation.onManageEngines?(nil)
        let settings = try #require(controller.windows.settingsHost as? NativeSettingsController)
        #expect(settings.page == .engines)
        #expect(controller.windows.settingsWindow?.isVisible == true)
        controller.settings.deepLUsesOfficialAPI = true
        controller.settings.deepLTranslationConfigured = false
        let entry = try #require(controller.settings.translationEnginePreferences.first { $0.engine == .deepL })
        translation.model.text = ""
        #expect(!translation.settings.isTranslationEngineAvailable(entry))
        translation.toggleEngine(entry)
        #expect(settings.page == .engineDetail)
        #expect(settings.selectedEngine == entry.id)
        #expect(translation.model.runs.isEmpty)
        translation.dismiss(returnFocus: false)
        #expect(!panel.isVisible)
        controller.windows.settingsHost?.close()
    }

    private func waitForEditor(in window: NSWindow) async throws -> NSTextView {
        for _ in 0..<120 {
            window.contentView?.layoutSubtreeIfNeeded()
            if let editor = findTextView(in: window.contentView) { return editor }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw TranslationTestError.editorNotFound
    }

    private func findTextView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let textView = view as? NSTextView { return textView }
        for subview in view.subviews {
            if let textView = findTextView(in: subview) { return textView }
        }
        if let scroll = view as? NSScrollView, let document = scroll.documentView {
            return findTextView(in: document)
        }
        return nil
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<240 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }

    enum TranslationTestError: Error {
        case editorNotFound
    }
}

private actor TranslationMockService {
    private var timeoutAttempts = 0
    private(set) var returnedOld = false

    func translate(_ job: TranslationJob) async throws -> TranslationOutput {
        switch job.text {
        case "timeout":
            timeoutAttempts += 1
            if timeoutAttempts == 1 { throw URLError(.timedOut) }
            return TranslationOutput(text: "超时已恢复")
        case "old":
            // Simulate a provider which still returns after cancellation.
            await Task.detached { try? await Task.sleep(for: .milliseconds(160)) }.value
            returnedOld = true
            return TranslationOutput(text: "过期译文")
        case "new":
            try await Task.sleep(for: .milliseconds(20))
            return TranslationOutput(text: "新译文")
        case "parallel":
            if job.engineID == .builtIn(.youdao) {
                try await Task.sleep(for: .milliseconds(10))
                return TranslationOutput(text: "有道译文")
            }
            try await Task.sleep(for: .milliseconds(80))
            return TranslationOutput(text: "DeepL 译文")
        default:
            if job.text == "apple", job.engineID == .builtIn(.youdao) {
                return TranslationOutput(dictionary: TranslationDictionaryEntry(
                    word: "apple",
                    language: "en-US",
                    definitions: ["n. 苹果"],
                    pronunciation: [.init(label: "美", phonetic: "ˈæpəl", language: "en-US")],
                    forms: [.init(label: "复数", text: "apples")],
                    phrases: [.init(label: "apple pie", text: "苹果派")]
                ))
            }
            return TranslationOutput(text: job.engineID == .builtIn(.deepL) ? "DeepL 译文" : "有道译文")
        }
    }
}
