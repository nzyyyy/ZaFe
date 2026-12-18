import AppKit
import Testing
import WebKit
@testable import ZaFeKit

@MainActor
struct NativeSettingsEvidence {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private struct Scenario {
        let label: String
        let page: SettingsPage
        let themes: [WorkspaceTheme]
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M3_COMPARE"] == "1"))
    func compareSettings() async throws {
        let output = repo.appendingPathComponent(".build/m3-compare")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let nativeEnv = try WebTestEnvironment(nativeQuick: true, nativeLibrary: true, nativeSettings: true)
        let webEnv = try WebTestEnvironment()
        defer {
            nativeEnv.cleanUp()
            webEnv.cleanUp()
        }

        nativeEnv.controller.showSettings()
        let nativeWindow = try #require(nativeEnv.controller.windows.settingsWindow)
        nativeWindow.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let native = try #require(nativeEnv.controller.windows.settingsHost as? NativeSettingsController)
        let nativeRoot = try #require(nativeWindow.contentView)

        webEnv.controller.showSettings()
        let webWindow = try #require(webEnv.controller.windows.settingsWindow)
        webWindow.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let webSettings = try #require(webEnv.controller.windows.settingsWeb)
        let webView = try #require(findWebView(in: webWindow.contentView))
        try #require(await waitForBool(webView, script: "window.ZaFeViews?.state.settingsInitialized === true"))

        let scenarios: [Scenario] = [
            Scenario(label: "general", page: .general, themes: WorkspaceTheme.allCases),
            Scenario(label: "history", page: .history, themes: [.native, .graphite]),
            Scenario(label: "capture", page: .capture, themes: [.native, .comic]),
            Scenario(label: "translate", page: .translate, themes: [.native, .paper]),
            Scenario(label: "appearance", page: .appearance, themes: [.native, .deco]),
            Scenario(label: "annotation", page: .annotation, themes: [.native]),
            Scenario(label: "annotation-general", page: .annotationGeneral, themes: [.native, .blueprint]),
            Scenario(label: "annotation-tools", page: .tools, themes: [.native]),
            Scenario(label: "annotation-style", page: .style, themes: [.native]),
            Scenario(label: "annotation-behavior", page: .behavior, themes: [.native]),
            Scenario(label: "annotation-palette", page: .palette, themes: [.native]),
            Scenario(label: "annotation-shortcuts", page: .shortcuts, themes: [.native]),
            Scenario(label: "engines", page: .engines, themes: [.native, .pixel]),
            Scenario(label: "engine-detail", page: .engineDetail, themes: [.native, .graphite]),
        ]

        for scenario in scenarios {
            for theme in scenario.themes {
                nativeEnv.controller.changeWorkspaceTheme(theme)
                webEnv.controller.changeWorkspaceTheme(theme)
                try await navigate(scenario.page, native: native, web: webSettings, webView: webView)
                try #require(await waitForBool(webView, script: "document.documentElement.dataset.theme === '\(theme.rawValue)'"))
                try await Task.sleep(for: .milliseconds(260))
                nativeRoot.layoutSubtreeIfNeeded()
                nativeRoot.displayIfNeeded()
                let name = "\(scenario.label)-\(theme.rawValue)"
                let candidate = try captureNative(nativeRoot, name: "\(name)-native", output: output)
                let reference = try await captureWeb(webView, name: "\(name)-web", output: output)
                #expect(reference.width == candidate.width && reference.height == candidate.height)
                if reference.width == candidate.width, reference.height == candidate.height {
                    let diff = PixelComparison.compare(reference: reference, candidate: candidate)
                    print("M3DIFF", name, candidate.width, candidate.height, diff.differenceCount)
                    try diff.differenceImage(reference: reference, candidate: candidate).pngData()
                        .write(to: output.appendingPathComponent("\(name)-diff.png"))
                }
            }
        }

        // Native-only editor route.
        nativeEnv.controller.changeWorkspaceTheme(.native)
        native.navigate(.engines)
        native.beginAddModel()
        try await Task.sleep(for: .milliseconds(260))
        _ = try captureNative(nativeRoot, name: "add-model-native", output: output)
        native.finishEditing()
        let minimum = NSSize(width: 620, height: 460)
        #expect(nativeWindow.contentMinSize == minimum)
        nativeWindow.setContentSize(minimum)
        func captureState(_ label: String) async throws {
            try await Task.sleep(for: .milliseconds(200))
            nativeRoot.layoutSubtreeIfNeeded()
            nativeRoot.displayIfNeeded()
            let pixels = try captureNative(nativeRoot, name: "min-" + label, output: output)
            #expect(pixels.width == Int(nativeWindow.backingScaleFactor * 620))
            #expect(pixels.height == Int(nativeWindow.backingScaleFactor * 460))
        }
        for theme in [WorkspaceTheme.native, .graphite, .comic] {
            native.setTheme(theme)
            native.navigate(.capture)
            native.beginRecording(.screenshot)
            try await captureState("recording-" + theme.rawValue)
            native.navigate(.history)
            native.historyCountDraft = "-1"
            await native.applyHistoryDrafts()
            try await captureState("error-" + theme.rawValue)
            native.navigate(.engines)
            native.openEngine(.builtIn(.deepL))
            try native.setOfficialAPI(.builtIn(.deepL), enabled: true)
            try await captureState("credentials-" + theme.rawValue)
            native.finishEditing()
            native.navigate(.engines)
            native.beginAddModel()
            try await captureState("model-" + theme.rawValue)
            native.finishEditing()
        }
        for page in [SettingsPage.general, .history, .translate, .appearance, .annotation, .annotationGeneral,
                     .tools, .style, .behavior, .palette, .shortcuts, .engines] {
            native.setTheme(.native)
            native.navigate(page)
            try await captureState(page.rawValue)
        }
        let draft = ModelTranslationConfiguration(name: "示例模型", address: "https://example.test/v1", model: "example")
        defer { try? native.controller.settings.deleteTranslationModel(draft.id) }
        try native.controller.translation.saveModel(draft, key: "dummy-test-value")
        native.openEngine(.model(draft.id))
        try await captureState("model-detail")
        native.requestDeleteModel(.model(draft.id))
        try await Task.sleep(for: .milliseconds(350))
        let sheet = try #require(nativeWindow.attachedSheet)
        let content = try #require(sheet.contentView)
        _ = try captureNative(content, name: "delete-confirmation", output: output)
        nativeWindow.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        nativeWindow.orderOut(nil)
        webWindow.orderOut(nil)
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M3_BENCH"] != nil))
    func measureSettings() async throws {
        let name = try #require(ProcessInfo.processInfo.environment["ZAFE_M3_BENCH"])
        let native = name == "native"
        let env = try WebTestEnvironment(nativeQuick: native, nativeLibrary: native, nativeSettings: native)
        defer { env.cleanUp() }
        let c = env.controller
        func sample(_ label: String, _ value: Double) {
            print("M3BENCH", name, label, value)
        }
        sample("before_mb", residentMB())
        let start = CACurrentMediaTime()
        c.showSettings()
        let window = try #require(c.windows.settingsWindow)
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        let root = try #require(window.contentView)
        let web = findWebView(in: root)
        let host = c.windows.settingsHost as? NativeSettingsController
        try #require((host != nil) == native && (web == nil) == native)
        func ready(_ page: SettingsPage) async throws {
            if let web {
                let deadline = CACurrentMediaTime() + 10
                while CACurrentMediaTime() < deadline {
                    if window.alphaValue > 0,
                       try await web.evaluateJavaScript("window.ZaFeViews?.state.settingsInitialized && window.ZaFeViews.state.settingsTab === '\(page.rawValue)'") as? Bool == true {
                        return
                    }
                    try await Task.sleep(for: .milliseconds(1))
                }
                throw LibraryError.invalidRequest
            }
            try #require(host?.page == page)
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()
        }
        try await ready(.general)
        sample("first_ms", (CACurrentMediaTime() - start) * 1000)
        sample("open_mb", residentMB())
        if ProcessInfo.processInfo.environment["ZAFE_M3_COLD"] == "1" { return }
        for _ in 0..<30 {
            window.close()
            let t = CACurrentMediaTime()
            c.showSettings()
            try await ready(.general)
            sample("warm_ms", (CACurrentMediaTime() - t) * 1000)
            try await Task.sleep(for: .milliseconds(60))
        }
        sample("repeat30_mb", residentMB())
        for _ in 0..<5 {
            for page in [SettingsPage.style, .engines] {
                let t = CACurrentMediaTime()
                if let host { host.navigate(page) }
                else if let settings = c.windows.settingsWeb {
                    let result = await settings.handle(["action":"setSettingsTab", "payload":["tab":page.rawValue]])
                    try #require(result["ok"] as? Bool == true)
                }
                try await ready(page)
                sample(page.rawValue + "_ms", (CACurrentMediaTime() - t) * 1000)
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        window.close()
        try await Task.sleep(for: .milliseconds(300))
        sample("closed_mb", residentMB())
    }

    private func navigate(_ page: SettingsPage, native: NativeSettingsController,
                          web: WebSettingsController, webView: WKWebView) async throws {
        if page == .engineDetail {
            let engines = await web.handle(["action": "setSettingsTab", "payload": ["tab": "engines"]])
            #expect(engines["ok"] as? Bool == true)
            try #require(await waitForBool(webView, script: "window.ZaFeViews.state.settingsTab === 'engines'"))
            let detail = await web.handle(["action": "openEngine", "payload": ["id": TranslationEngineID.builtIn(.deepL).webID]])
            #expect(detail["ok"] as? Bool == true)
            native.openEngine(.builtIn(.deepL))
            try #require(await waitForBool(webView, script: "window.ZaFeViews.state.settingsTab === 'engineDetail'"))
        } else {
            let result = await web.handle(["action": "setSettingsTab", "payload": ["tab": page.rawValue]])
            #expect(result["ok"] as? Bool == true)
            native.navigate(page)
            try #require(await waitForBool(webView, script: "window.ZaFeViews.state.settingsTab === '\(page.rawValue)'"))
        }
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
