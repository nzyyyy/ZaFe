import AppKit
import Testing
import WebKit
@testable import ZaFeKit

@MainActor
struct NativeCaptureEvidence {
    private let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/m5-compare")

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M5_COMPARE"] == "1"))
    func compareCaptureControls() async throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let drop = StatusDropPanel(native: true)
        drop.applyWorkspaceTheme(.comic)
        drop.setTargeted(true)
        defer { drop.orderOut(nil) }
        try await compare(.drop, .comic, try #require(drop.contentView), ["targeted": true])

        let name = "M5-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let ball = DesktopFloatingBall(defaults: defaults, native: true)
        defer { ball.hide(); defaults.removePersistentDomain(forName: name) }
        ball.applyWorkspaceTheme(.graphite)
        ball.show()
        _ = ball.perform(NSSelectorFromString("toggleTools"))
        let glass = try #require(ball.contentView as? NSGlassEffectView)
        try await compare(.ball, .graphite, try #require(glass.contentView), ["expanded": true, "left": true])

        let ocr = CaptureOCRWindow(native: true, copyText: { _ in }, favoriteText: { _ in })
        defer { ocr.close() }
        ocr.applyWorkspaceTheme(.paper)
        let image = try #require(MarkupDocument.bitmap(width: 50, height: 50)?.makeImage())
        ocr.loadIndexed(image, result: CaptureOCRResult(words: [CaptureWord(text: "示例", box: .zero, line: 0)]),
                        selection: NSRange(location: 0, length: 1))
        ocr.contentView?.layoutSubtreeIfNeeded()
        let footer = try #require(ocr.contentView?.subviews.first { $0.frame.height == 40 })
        try await compare(.ocr, .paper, footer, ["lineCount": 1, "hasSelection": true])

        let recorder = NativeRecordingBar(frame: CGRect(x: 0, y: 0, width: 600, height: 82))
        recorder.update(theme: .native, phase: .ready, systemAudio: true, microphone: false,
                        showMouseClicks: false, clock: "00:00", message: "")
        try await compare(.recording, .native, recorder, ["phase": "ready", "systemAudio": true,
                           "microphone": false, "showMouseClicks": false, "clock": "00:00", "message": ""])
        let playback = NativePlaybackBar(frame: CGRect(x: 0, y: 0, width: 435, height: 169))
        playback.update(theme: .pixel, duration: 60, position: 18, playing: false, start: 2, end: 50,
                        format: .mp4, exporting: false, hasExport: true, message: "导出失败")
        try await compare(.playback, .pixel, playback, ["duration": 60, "durationPosition": 18,
                          "playing": false, "clipStart": 2, "clipEnd": 50, "format": "mp4",
                          "exporting": false, "hasExport": true, "message": "导出失败"])
        let pin = PinChromeView(frame: CGRect(x: 0, y: 0, width: 305, height: 210))
        pin.update(theme: .geometry, passesMouse: false, live: false, appName: "", sourceTitle: "", iconPNG: "")
        try await compare(.pin, .geometry, pin, ["passesMouse": false])
        let png = try samplePNG().base64EncodedString()
        pin.update(theme: .comic, passesMouse: true, live: true, appName: "Example", sourceTitle: "", iconPNG: png)
        try await compare(.pin, .comic, pin, ["passesMouse": true, "live": true, "appName": "Example",
                                            "sourceTitle": "", "iconPNG": png])
    }

    private func compare(_ surface: CaptureWebControls.Surface, _ theme: WorkspaceTheme,
                         _ root: NSView, _ state: [String: Any]) async throws {
        let origin = CGPoint(x: -20000, y: -20000)
        let host = NSWindow(contentRect: CGRect(origin: origin, size: root.bounds.size),
                            styleMask: .borderless, backing: .buffered, defer: false)
        let window = root.window ?? host
        if root.window == nil { host.contentView = root }
        theme.apply(to: window)
        window.setFrameOrigin(origin)
        window.orderFrontRegardless()
        let web = CaptureWebControls(surface, frame: root.bounds, fallback: NSView())
        let reference = NSWindow(contentRect: CGRect(origin: origin, size: root.bounds.size),
                                 styleMask: .borderless, backing: .buffered, defer: false)
        reference.contentView = web
        reference.orderFrontRegardless()
        defer { reference.orderOut(nil); window.orderOut(nil); host.contentView = nil }
        web.update(state.merging(["theme": theme.rawValue]) { _, new in new })
        let view = try #require(findWebView(in: web))
        try #require(await waitForBool(view, script: "document.documentElement.dataset.theme === '\(theme.rawValue)'"))
        try await Task.sleep(for: .milliseconds(500))
        window.contentView?.layoutSubtreeIfNeeded()
        root.displayIfNeeded()
        let label = "\(surface.rawValue)-\(theme.rawValue)"
        let candidate = try captureNative(root, name: label + "-native", output: output)
        let baseline = try await captureWeb(view, name: label + "-web", output: output)
        try #require(candidate.width == baseline.width && candidate.height == baseline.height)
        let diff = PixelComparison.compare(reference: baseline, candidate: candidate)
        try diff.differenceImage(reference: baseline, candidate: candidate).pngData()
            .write(to: output.appendingPathComponent(label + "-diff.png"))
        print("M5DIFF", label, candidate.width, candidate.height, diff.differenceCount)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M5_BENCH"] != nil))
    func measureCaptureDrop() async throws {
        _ = NSApplication.shared
        let env = ProcessInfo.processInfo.environment
        let native = env["ZAFE_M5_BENCH"] == "native"
        let area = CGRect(x: -20000, y: -20000, width: 900, height: 700)
        let anchor = CGRect(x: area.midX, y: area.midY, width: 24, height: 24)
        let before = residentMB()
        let start = CACurrentMediaTime()
        let panel = StatusDropPanel(native: native)
        defer { panel.orderOut(nil) }
        panel.show(below: anchor, in: area)
        while panel.alphaValue == 0 && CACurrentMediaTime() - start < 5 {
            try await Task.sleep(for: .milliseconds(1))
        }
        panel.displayIfNeeded()
        let first = (CACurrentMediaTime() - start) * 1000
        try #require(panel.alphaValue == 1)
        if !native { try #require(findWebView(in: panel.contentView)?.isHidden == false) }
        let opened = residentMB()
        var warm = [Double]()
        if env["ZAFE_M5_COLD"] != "1" {
            for _ in 0..<30 {
                panel.orderOut(nil)
                try await Task.sleep(for: .milliseconds(30))
                let t = CACurrentMediaTime()
                panel.show(below: anchor, in: area)
                panel.displayIfNeeded()
                warm.append((CACurrentMediaTime() - t) * 1000)
            }
        }
        panel.orderOut(nil)
        try await Task.sleep(for: .milliseconds(300))
        print("M5BENCH", first, before, opened, residentMB(), warm)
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
