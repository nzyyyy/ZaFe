import AppKit
import Testing
@testable import ZaFeKit

@MainActor
struct NativeCaptureEvidence {
    private let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/m6/m5-compare")

    private enum Surface: String {
        case drop, recording, ball, ocr, playback, pin
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M5_COMPARE"] == "1"))
    func compareCaptureControls() async throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for theme in WorkspaceTheme.allCases {
            let drop = StatusDropPanel()
            drop.applyWorkspaceTheme(theme)
            drop.setTargeted(true)
            defer { drop.orderOut(nil) }
            try await capture(.drop, theme, try #require(drop.contentView))

            let name = "M5-" + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: name))
            let ball = DesktopFloatingBall(defaults: defaults)
            defer { ball.hide(); defaults.removePersistentDomain(forName: name) }
            ball.applyWorkspaceTheme(theme)
            ball.show()
            try await capture(.ball, theme, try #require(ball.contentView), suffix: "-collapsed")
            _ = ball.perform(NSSelectorFromString("toggleTools"))
            try await capture(.ball, theme, try #require(ball.contentView))

            let ocr = CaptureOCRWindow(copyText: { _ in }, favoriteText: { _ in })
            defer { ocr.close() }
            ocr.applyWorkspaceTheme(theme)
            let image = try #require(MarkupDocument.bitmap(width: 50, height: 50)?.makeImage())
            ocr.loadIndexed(image, result: CaptureOCRResult(words: [CaptureWord(text: "示例", box: .zero, line: 0)]),
                            selection: NSRange(location: 0, length: 1))
            ocr.contentView?.layoutSubtreeIfNeeded()
            let footer = try #require(ocr.contentView?.subviews.first { $0.frame.height == 40 })
            try await capture(.ocr, theme, footer)

            let recorder = NativeRecordingBar(frame: .zero)
            recorder.update(theme: theme, phase: .ready, systemAudio: true, microphone: false,
                            showMouseClicks: false, clock: "00:00", message: "")
            recorder.setFrameSize(recorder.intrinsicContentSize)
            try await capture(.recording, theme, recorder)
            if theme == .light {
                for phase in [CaptureRecording.Phase.ready, .recording, .paused] {
                    recorder.update(theme: theme, phase: phase, systemAudio: true, microphone: false,
                                    showMouseClicks: false, clock: "00:06",
                                    message: phase == .ready ? "请先关闭录屏准备窗口再截图" : "")
                    recorder.setFrameSize(recorder.intrinsicContentSize)
                    try await capture(.recording, theme, recorder, suffix: "-" + phase.rawValue)
                }
            }
            let playback = NativePlaybackBar(frame: CGRect(x: 0, y: 0, width: 435, height: 178))
            playback.update(theme: theme, duration: 60, position: 18, playing: false, start: 2, end: 50,
                            format: .mp4, exporting: false, hasExport: true, message: "导出失败", trimming: true)
            try await capture(.playback, theme, playback)
            let pin = PinChromeView(frame: CGRect(x: 0, y: 0, width: 305, height: 210))
            pin.update(theme: theme, passesMouse: false, live: false, appName: "", sourceTitle: "", iconPNG: "")
            try await capture(.pin, theme, pin, suffix: theme == .light ? "-image" : "")
        }
        let pin = PinChromeView(frame: CGRect(x: 0, y: 0, width: 305, height: 210))
        let png = try samplePNG().base64EncodedString()
        pin.update(theme: .light, passesMouse: true, live: true, appName: "Example", sourceTitle: "", iconPNG: png)
        try await capture(.pin, .light, pin)
    }

    private func capture(_ surface: Surface, _ theme: WorkspaceTheme,
                         _ root: NSView, suffix: String = "") async throws {
        let origin = CGPoint(x: -20000, y: -20000)
        let host = NSWindow(contentRect: CGRect(origin: origin, size: root.bounds.size),
                            styleMask: .borderless, backing: .buffered, defer: false)
        let window = root.window ?? host
        if root.window == nil { host.contentView = root }
        theme.apply(to: window)
        window.setFrameOrigin(origin)
        window.orderFrontRegardless()
        defer { window.orderOut(nil); host.contentView = nil }
        try await Task.sleep(for: .milliseconds(260))
        window.contentView?.layoutSubtreeIfNeeded()
        root.displayIfNeeded()
        let label = "\(surface.rawValue)-\(theme.rawValue)" + suffix
        _ = try captureNative(root, name: label + "-native", output: output)
        print("M5SNAPSHOT", label, root.bounds.width, root.bounds.height)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_M5_BENCH"] == "native"))
    func measureCaptureDrop() async throws {
        _ = NSApplication.shared
        let env = ProcessInfo.processInfo.environment
        let area = CGRect(x: -20000, y: -20000, width: 900, height: 700)
        let anchor = CGRect(x: area.midX, y: area.midY, width: 24, height: 24)
        let before = residentMB()
        let start = CACurrentMediaTime()
        let panel = StatusDropPanel()
        defer { panel.orderOut(nil) }
        panel.show(below: anchor, in: area)
        panel.displayIfNeeded()
        let first = (CACurrentMediaTime() - start) * 1000
        try #require(panel.alphaValue == 1)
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
}
