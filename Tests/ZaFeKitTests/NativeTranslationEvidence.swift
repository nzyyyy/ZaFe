import AppKit
import Testing
@testable import ZaFeKit

@MainActor
struct NativeTranslationEvidence {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M4_COMPARE"] == "1"))
    func compareTranslation() async throws {
        let full = ProcessInfo.processInfo.environment["ZAFE_M4_ALL_THEMES"] == "1"
        let output = repo.appendingPathComponent(full ? ".build/m6/m4-compare" : ".build/m6/m4-smoke")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        env.pasteboard.clearContents()

        let word = full ? "apple" : "pneumonoultramicroscopicsilicovolcanoconiosis"
        let model = TranslationModel { job, _ in
            guard job.text == word else { throw URLError(.timedOut) }
            return TranslationOutput(dictionary: TranslationDictionaryEntry(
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
            ))
        }
        let translation = TranslationController(settings: env.controller.settings, clipboard: env.controller.clipboard, model: model)
        defer { translation.stop() }
        translation.open(.input, from: nil, menuAnchor: nil)
        translation.isPinned = true
        let window = try #require(translation.nativeHost?.panel)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let root = try #require(window.contentView)
        _ = try #require(translation.nativeHost)

        func capture(theme: WorkspaceTheme, label: String) async throws {
            guard full || (theme == .native && label == "input") ||
                  (theme == .dark && label == "dictionary") else { return }
            env.controller.changeWorkspaceTheme(theme)
            translation.applyWorkspaceTheme()
            try await Task.sleep(for: .milliseconds(260))
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()
            let name = "\(label)-\(theme.rawValue)"
            _ = try captureNative(root, name: "\(name)-native", output: output)
            print("M4SNAPSHOT", name, root.bounds.width, root.bounds.height)
        }

        for theme in WorkspaceTheme.allCases {
            try await capture(theme: theme, label: "input")
        }

        // Show a translation and a retryable error together.
        let target = Locale.Language(identifier: "zh-Hans")
        func setText(_ text: String) async throws {
            translation.model.text = text
            try await Task.sleep(for: .milliseconds(40))
        }
        translation.model.target = .language(target)
        try await setText("Strength through adversity")
        translation.translate(.builtIn(.apple))
        if let job = translation.model.run(for: .builtIn(.apple))?.job {
            translation.model.complete(job, output: TranslationOutput(text: "逆境造就力量"))
        }
        translation.translate(.builtIn(.youdao))
        for _ in 0..<50 where model.isRunning(.builtIn(.youdao)) { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.run(for: .builtIn(.youdao))?.failure == "在线翻译超时，请重试。")
        for theme in WorkspaceTheme.allCases {
            try await capture(theme: theme, label: "results")
        }

        try await setText("Strength through adversity.")
        try #require(model.needsUpdate(.builtIn(.apple)))
        try await capture(theme: .native, label: "edited")

        // Dictionary output.
        translation.model.target = .language(target)
        model.invalidate(.builtIn(.apple))
        try await setText(word)
        translation.translate(.builtIn(.youdao))
        for _ in 0..<50 where model.isRunning(.builtIn(.youdao)) { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.output(for: .builtIn(.youdao))?.dictionary != nil)
        for theme in WorkspaceTheme.allCases {
            try await capture(theme: theme, label: "dictionary")
        }
        if full {
            translation.translate(.builtIn(.apple))
            let job = try #require(model.run(for: .builtIn(.apple))?.job)
            model.complete(job, output: TranslationOutput(text: "苹果"))
            for theme in WorkspaceTheme.allCases {
                try await capture(theme: theme, label: "comparison")
            }
        }

        // Clipboard hint and empty engine state.
        env.pasteboard.clearContents()
        translation.open(.clipboard, from: nil, menuAnchor: nil)
        try await Task.sleep(for: .milliseconds(80))
        try await capture(theme: .native, label: "clipboard-empty")

        for entry in env.controller.settings.translationEnginePreferences {
            env.controller.settings.setTranslationEntry(entry.id, enabled: false)
        }
        try await Task.sleep(for: .milliseconds(80))
        for theme in [WorkspaceTheme.native, .light] {
            try await capture(theme: theme, label: "no-engines")
        }
        window.orderOut(nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M4_BENCH"] == "native"))
    func measureTranslation() async throws {
        let name = "native"
        let env = try TestEnvironment()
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
        let host = try #require(c.translation.nativeHost)
        func ready(text: String = "", focused: Bool = true) async throws {
            let deadline = CACurrentMediaTime() + 10
            while CACurrentMediaTime() < deadline {
                root.layoutSubtreeIfNeeded()
                root.displayIfNeeded()
                if let editor = host.editor, editor.string == text,
                   (!focused || window.firstResponder === editor) { return }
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
            window.makeFirstResponder(nil)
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
            window.makeFirstResponder(nil)
            let t = CACurrentMediaTime()
            c.translation.open(.clipboard, from: nil, menuAnchor: nil)
            try await ready(text: text)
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
}
