import AppKit
import Testing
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
        let output = repo.appendingPathComponent(".build/m6/m3-compare")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let nativeEnv = try TestEnvironment()
        defer { nativeEnv.cleanUp() }

        nativeEnv.controller.showSettings()
        let nativeWindow = try #require(nativeEnv.controller.windows.settingsWindow)
        nativeWindow.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let native = try #require(nativeEnv.controller.windows.settingsHost as? NativeSettingsController)
        let nativeRoot = try #require(nativeWindow.contentView)

        let scenarios: [Scenario] = [
            Scenario(label: "general", page: .general, themes: WorkspaceTheme.allCases),
            Scenario(label: "history", page: .history, themes: [.native, .dark]),
            Scenario(label: "image-ocr", page: .imageOCR, themes: [.native, .dark]),
            Scenario(label: "capture", page: .capture, themes: [.native, .light]),
            Scenario(label: "translate", page: .translate, themes: [.native, .light]),
            Scenario(label: "appearance", page: .appearance, themes: [.native, .dark]),
            Scenario(label: "annotation", page: .annotation, themes: [.native]),
            Scenario(label: "annotation-general", page: .annotationGeneral, themes: [.native, .dark]),
            Scenario(label: "annotation-tools", page: .tools, themes: [.native]),
            Scenario(label: "annotation-style", page: .style, themes: [.native]),
            Scenario(label: "annotation-behavior", page: .behavior, themes: [.native]),
            Scenario(label: "annotation-palette", page: .palette, themes: [.native]),
            Scenario(label: "annotation-shortcuts", page: .shortcuts, themes: [.native]),
            Scenario(label: "engines", page: .engines, themes: WorkspaceTheme.allCases),
            Scenario(label: "engine-detail", page: .engineDetail, themes: [.native, .dark]),
        ]

        for scenario in scenarios {
            for theme in scenario.themes {
                nativeEnv.controller.changeWorkspaceTheme(theme)
                navigate(scenario.page, native: native)
                try await Task.sleep(for: .milliseconds(260))
                nativeRoot.layoutSubtreeIfNeeded()
                nativeRoot.displayIfNeeded()
                let name = "\(scenario.label)-\(theme.rawValue)"
                _ = try captureNative(nativeRoot, name: "\(name)-native", output: output)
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
        for theme in [WorkspaceTheme.native, .dark, .light] {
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
        for page in [SettingsPage.general, .history, .imageOCR, .translate, .appearance, .annotation, .annotationGeneral,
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M3_BENCH"] == "native"))
    func measureSettings() async throws {
        let name = "native"
        let env = try TestEnvironment()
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
        let host = try #require(c.windows.settingsHost as? NativeSettingsController)
        func ready(_ page: SettingsPage) async throws {
            try #require(host.page == page)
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
                host.navigate(page)
                try await ready(page)
                sample(page.rawValue + "_ms", (CACurrentMediaTime() - t) * 1000)
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        window.close()
        try await Task.sleep(for: .milliseconds(300))
        sample("closed_mb", residentMB())
    }

    private func navigate(_ page: SettingsPage, native: NativeSettingsController) {
        if page == .engineDetail {
            native.openEngine(.builtIn(.deepL))
        } else {
            native.navigate(page)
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
}
