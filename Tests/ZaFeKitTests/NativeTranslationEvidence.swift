import AppKit
import Testing
import WebKit
@testable import ZaFeKit

@MainActor
struct NativeTranslationEvidence {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M4_COMPARE"] == "1"))
    func compareTranslation() async throws {
        let full = ProcessInfo.processInfo.environment["ZAFE_M4_ALL_THEMES"] == "1"
        let output = repo.appendingPathComponent(full ? ".build/m4-compare" : ".build/m4-smoke")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let nativeEnv = try WebTestEnvironment(nativeQuick: true, nativeLibrary: true,
                                               nativeSettings: true, nativeTranslation: true)
        let webEnv = try WebTestEnvironment()
        defer {
            nativeEnv.cleanUp()
            webEnv.cleanUp()
        }
        nativeEnv.pasteboard.clearContents()
        webEnv.pasteboard.clearContents()

        nativeEnv.controller.translation.open(.input, from: nil, menuAnchor: nil)
        let nativeTranslation = nativeEnv.controller.translation
        nativeTranslation.isPinned = true
        let nativeWindow = try #require(NSApp.windows.first { $0.title == "ZaFe 翻译" })
        nativeWindow.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let nativeRoot = try #require(nativeWindow.contentView)

        webEnv.controller.translation.open(.input, from: nil, menuAnchor: nil)
        let webTranslation = webEnv.controller.translation
        webTranslation.isPinned = true
        let webWindow = try #require(NSApp.windows.first {
            $0.title == "ZaFe 翻译" && $0 !== nativeWindow
        })
        webWindow.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let webView = try #require(findWebView(in: webWindow.contentView))
        try #require(await waitForBool(webView, script: "document.querySelector('[data-field=\"translationText\"]') !== null"))
        try #require(await waitForBool(webView, script: "document.querySelectorAll('.engine-card').length > 0"))

        func capture(theme: WorkspaceTheme, label: String) async throws {
            guard full || (theme == .native && label == "input") ||
                  (theme == .pixel && label == "dictionary") else { return }
            nativeEnv.controller.changeWorkspaceTheme(theme)
            webEnv.controller.changeWorkspaceTheme(theme)
            try #require(await waitForBool(webView, script: "document.documentElement.dataset.theme === '\(theme.rawValue)'"))
            try await Task.sleep(for: .milliseconds(260))
            nativeRoot.layoutSubtreeIfNeeded()
            nativeRoot.displayIfNeeded()
            let name = "\(label)-\(theme.rawValue)"
            let candidate = try captureNative(nativeRoot, name: "\(name)-native", output: output)
            let reference = try await captureWeb(webView, name: "\(name)-web", output: output)
            #expect(reference.width == candidate.width && reference.height == candidate.height)
            if reference.width == candidate.width, reference.height == candidate.height {
                let diff = PixelComparison.compare(reference: reference, candidate: candidate)
                print("M4DIFF", name, candidate.width, candidate.height, diff.differenceCount)
                try diff.differenceImage(reference: reference, candidate: candidate).pngData()
                    .write(to: output.appendingPathComponent("\(name)-diff.png"))
            }
        }

        for theme in WorkspaceTheme.allCases {
            try await capture(theme: theme, label: "input")
        }

        // Results: one successful translation and one failure card.
        let target = Locale.Language(identifier: "zh-Hans")
        func setText(_ text: String) async throws {
            nativeTranslation.model.text = text
            let literal = try #require(String(data: JSONEncoder().encode(text), encoding: .utf8))
            _ = try await webView.evaluateJavaScript("""
            (() => {
              const source = document.querySelector('[data-field="translationText"]');
              source.value = \(literal);
              source.dispatchEvent(new Event('input', { bubbles: true }));
            })()
            """)
            let deadline = CACurrentMediaTime() + 5
            while webTranslation.model.text != text, CACurrentMediaTime() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(webTranslation.model.text == text)
        }
        for translation in [nativeTranslation, webTranslation] {
            translation.model.target = .language(target)
        }
        try await setText("Strength through adversity")
        for translation in [nativeTranslation, webTranslation] {
            translation.translate(.builtIn(.apple))
            if let job = translation.model.run(for: .builtIn(.apple))?.job {
                translation.model.complete(job, output: TranslationOutput(text: "逆境造就力量"))
            }
            translation.model.translate(.builtIn(.youdao), service: nil)
            if let job = translation.model.run(for: .builtIn(.youdao))?.job {
                translation.model.fail(job, error: URLError(.timedOut))
            }
        }
        try #require(await waitForBool(webView, script: """
        window.ZaFeViews.state.translationEngines.some(e => e.id === 'builtin:apple' && e.state === 'success') &&
        window.ZaFeViews.state.translationEngines.some(e => e.id === 'builtin:youdao' && e.state === 'failure')
        """))
        for theme in WorkspaceTheme.allCases {
            try await capture(theme: theme, label: "results")
        }

        // Dictionary output.
        for translation in [nativeTranslation, webTranslation] {
            translation.model.target = .language(target)
        }
        let word = full ? "apple" : "pneumonoultramicroscopicsilicovolcanoconiosis"
        try await setText(word)
        for translation in [nativeTranslation, webTranslation] {
            translation.model.translate(.builtIn(.youdao), service: nil)
            if let job = translation.model.run(for: .builtIn(.youdao))?.job {
                translation.model.complete(job, output: TranslationOutput(dictionary: TranslationDictionaryEntry(
                    word: word,
                    language: "en-US",
                    definitions: full ? ["n. 苹果；苹果树", "n. 苹果公司"] : ["n. 硅肺病"],
                    pronunciation: full ? [
                        .init(label: "美", phonetic: "ˈæpəl", language: "en-US"),
                        .init(label: "英", phonetic: "ˈæp(ə)l", language: "en-GB"),
                    ] : [
                        .init(label: "美", phonetic: "ˌnuːmənoʊˌʌltrəˌmaɪkrəˈskɑːpɪkˌsɪlɪkoʊvɑːlˌkeɪnoʊkoʊniˈoʊsɪs", language: "en-US"),
                        .init(label: "英", phonetic: "ˌnjuːmənəʊˌʌltrəˌmaɪkrəˈskɒpɪkˌsɪlɪkəʊvɒlˌkeɪnəʊkəʊniˈəʊsɪs", language: "en-GB"),
                    ],
                    forms: full ? [.init(label: "复数", text: "apples")] : [],
                    phrases: full ? [.init(label: "apple pie", text: "苹果派")] : []
                )))
            }
        }
        try #require(await waitForBool(webView, script: """
        window.ZaFeViews.state.translationEngines.some(e => e.id === 'builtin:youdao' && e.state === 'success' && !!e.output?.dictionary)
        """))
        for theme in WorkspaceTheme.allCases {
            try await capture(theme: theme, label: "dictionary")
        }

        // Clipboard hint and empty engine state.
        for env in [nativeEnv, webEnv] {
            env.pasteboard.clearContents()
            env.controller.translation.open(.clipboard, from: nil, menuAnchor: nil)
        }
        try #require(await waitForBool(webView, script: """
        window.ZaFeViews.state.translationIssue === 'clipboardEmpty' && window.ZaFeViews.state.translationText === ''
        """))
        try await capture(theme: .native, label: "clipboard-empty")

        for env in [nativeEnv, webEnv] {
            for entry in env.controller.settings.translationEnginePreferences {
                env.controller.settings.setTranslationEntry(entry.id, enabled: false)
            }
        }
        try #require(await waitForBool(webView, script: "window.ZaFeViews.state.translationEngines.length === 0"))
        for theme in [WorkspaceTheme.native, .paper] {
            try await capture(theme: theme, label: "no-engines")
        }
        nativeWindow.orderOut(nil)
        webWindow.orderOut(nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M4_BENCH"] != nil))
    func measureTranslation() async throws {
        let name = try #require(ProcessInfo.processInfo.environment["ZAFE_M4_BENCH"])
        let native = name == "native"
        let env = try WebTestEnvironment(nativeQuick: native, nativeLibrary: native,
                                         nativeSettings: native, nativeTranslation: native)
        defer { env.cleanUp() }
        let c = env.controller
        func sample(_ label: String, _ value: Double) {
            print("M4BENCH", name, label, value)
        }
        sample("before_mb", residentMB())
        let start = CACurrentMediaTime()
        c.translation.open(.input, from: nil, menuAnchor: nil)
        c.translation.isPinned = true
        let window = try #require(NSApp.windows.first { $0.title == "ZaFe 翻译" })
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let root = try #require(window.contentView)
        let web = findWebView(in: root)
        let host = c.translation.nativeHost
        try #require((host != nil) == native && (web == nil) == native)
        func ready(mode: String = "input", text: String = "", focused: Bool = true) async throws {
            let deadline = CACurrentMediaTime() + 10
            while CACurrentMediaTime() < deadline {
                if let web {
                    let matches = try await web.evaluateJavaScript("""
                    (() => {
                        const source = document.querySelector('[data-field="translationText"]');
                        return !!source && window.ZaFeViews?.state?.translationMode === '\(mode)' &&
                            source.value === '\(text)' && document.querySelectorAll('.engine-card').length > 0 &&
                            (!\(focused) || document.activeElement === source);
                    })()
                    """) as? Bool
                    if matches == true { return }
                } else {
                    root.layoutSubtreeIfNeeded()
                    root.displayIfNeeded()
                    if let editor = host?.editor, editor.string == text,
                       (!focused || window.firstResponder === editor),
                       c.translation.model.origin == (mode == "input" ? .input : .clipboard) { return }
                }
                try await Task.sleep(for: .milliseconds(1))
            }
            throw LibraryError.invalidRequest
        }
        try await ready(focused: false)
        sample("layout_ms", (CACurrentMediaTime() - start) * 1000)
        try await ready()
        sample("first_ms", (CACurrentMediaTime() - start) * 1000)
        sample("open_mb", residentMB())
        if ProcessInfo.processInfo.environment["ZAFE_M4_COLD"] == "1" { return }
        for _ in 0..<30 {
            _ = try await web?.evaluateJavaScript("document.activeElement?.blur(); true")
            c.translation.dismiss(returnFocus: false)
            let t = CACurrentMediaTime()
            c.translation.open(.input, from: nil, menuAnchor: nil)
            try await ready()
            sample("warm_ms", (CACurrentMediaTime() - t) * 1000)
            try await Task.sleep(for: .milliseconds(40))
        }
        sample("repeat30_mb", residentMB())
        for i in 0..<5 {
            let text = "sample-\(i)"
            env.pasteboard.clearContents()
            try #require(env.pasteboard.setString(text, forType: .string))
            _ = try await web?.evaluateJavaScript("document.activeElement?.blur(); true")
            let t = CACurrentMediaTime()
            c.translation.open(.clipboard, from: nil, menuAnchor: nil)
            try await ready(mode: "clipboard", text: text, focused: false)
            sample("clipboard_ms", (CACurrentMediaTime() - t) * 1000)
            let inputStart = CACurrentMediaTime()
            c.translation.open(.input, from: nil, menuAnchor: nil)
            try await ready(text: text)
            sample("input_ms", (CACurrentMediaTime() - inputStart) * 1000)
            try await Task.sleep(for: .milliseconds(80))
        }
        c.translation.stop()
        try await Task.sleep(for: .milliseconds(300))
        sample("closed_mb", residentMB())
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

    private func captureNative(_ root: NSView, name: String, output: URL) throws -> PixelImage {
        let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        root.cacheDisplay(in: root.bounds, to: rep)
        let image = NSImage(cgImage: try #require(rep.cgImage), size: root.bounds.size)
        let pixels = try PixelImage(image: image)
        try pixels.pngData().write(to: output.appendingPathComponent("\(name).png"))
        return pixels
    }

    private func captureWeb(_ webView: WKWebView, name: String, output: URL) async throws -> PixelImage {
        let image = try await WebWorkspaceHost.snapshot(in: webView, rect: webView.bounds)
        let pixels = try PixelImage(image: image)
        try pixels.pngData().write(to: output.appendingPathComponent("\(name).png"))
        return pixels
    }
}
