import AppKit
import Testing
import WebKit
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct CaptureWebControlsTests {
    @Test func dropFeedbackFollowsTheNativeDragTarget() async throws {
        let panel = StatusDropPanel()
        defer { panel.orderOut(nil) }
        panel.show(below: CGRect(x: -19_870, y: -19_600, width: 24, height: 24),
                   in: CGRect(x: -20_000, y: -20_000, width: 600, height: 450))
        #expect(panel.alphaValue == 0)
        let view = try #require(webView(in: panel.contentView))
        try await wait(view, for: "document.querySelector('.drop-pop')?.dataset.active === 'false'")
        for _ in 0..<100 where panel.alphaValue == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(panel.alphaValue == 1)
        let reference = try await loadReference()
        defer { reference.close() }
        for targeted in [false, true] {
            panel.setTargeted(targeted)
            try await wait(view, for: "document.querySelector('.drop-pop')?.dataset.active === '\(targeted)'")
            try await reference.evaluateAsync("""
            state.page = 'drop';
            state.dropActive = targeted;
            render();
            document.querySelectorAll('.drop-pop small,.drop-pop button').forEach(el => el.remove());
            Object.assign(document.querySelector('.drop-pop').style, {
              width:'256px', height:'94px', paddingBlock:'0', alignContent:'center',
              boxShadow:'none', outlineOffset:'-2px'
            });
            """, arguments: ["targeted": targeted])
            try await compare(reference.webView, view, region: ".drop-pop", label: "drop-\(targeted)")
        }
        for theme in WorkspaceTheme.allCases {
            panel.applyWorkspaceTheme(theme)
            try await wait(view, for: "document.documentElement.dataset.theme === '\(theme.rawValue)'")
            let fits = try await view.evaluateJavaScript("""
            (() => {
              const box = document.querySelector('.drop-pop');
              const rect = box.getBoundingClientRect();
              const style = getComputedStyle(box);
              return style.boxShadow === 'none' && parseFloat(style.outlineOffset) + parseFloat(style.outlineWidth) <= 0
                && rect.left === 0 && rect.top === 0 && rect.right === innerWidth && rect.bottom === innerHeight;
            })()
            """)
            #expect(fits as? Bool == true, "Drop border does not fit window in \(theme.rawValue)")
        }
        #expect(!panel.canBecomeKey)
    }

    @Test func recordingOptionsReachTheNativeRecorder() async throws {
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        let recorder = CaptureRecording(displayID: 0, rect: CGRect(x: 0, y: 0, width: 100, height: 100),
                                        pixelSize: CGSize(width: 100, height: 100), directory: FileManager.default.temporaryDirectory)
        defer { recorder.stop() }
        recorder.show(near: CGRect(x: -20_000, y: -19_800, width: 100, height: 100))
        let views = NSApp.windows.filter { !existing.contains(ObjectIdentifier($0)) }
        let window = try #require(views.first { $0.contentView is CaptureWebControls })
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let view = try #require(webView(in: window.contentView))
        try await wait(view, for: "!!document.querySelector('.record-control [data-field=\"systemAudio\"]')")
        _ = try await view.evaluateJavaScript("document.querySelector('[data-field=\"systemAudio\"]').click()")
        try await wait(view, for: "document.querySelector('[data-field=\"systemAudio\"]')?.checked === false")
        for _ in 0..<50 where recorder.systemAudio { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!recorder.systemAudio)
        #expect(recorder.phase == .ready)

        let reference = try await loadReference()
        defer { reference.close() }
        for phase in ["ready", "recording", "paused"] {
            try await reference.evaluateAsync("""
            state.page = 'record';
            state.recordPhase = phase;
            state.recordSeconds = 12;
            state.systemAudio = false;
            state.mic = false;
            state.showClicks = false;
            render();
            document.querySelector('.capture-scene')?.remove();
            """, arguments: ["phase": phase])
            _ = try await view.callAsyncJavaScript("""
            window.ZaFeCapture.update({
              theme: 'native', phase, systemAudio: false, microphone: false,
              showMouseClicks: false, clock: '00:12', message: ''
            });
            """, arguments: ["phase": phase], contentWorld: .page)
            try await compare(reference.webView, view, region: ".record-control", label: "recorder-" + phase)
        }
    }

    @Test func annotationPreferencesOpenTheRealSettingsTabs() async throws {
        let window = CaptureAnnotationPreferencesWindow {}
        defer { window.close() }
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.present(theme: .paper)
        let view = try #require(webView(in: window.contentView))
        try await wait(view, for: "!!document.querySelector('[data-field=\"tool:rectangle\"]')")
        _ = try await view.evaluateJavaScript("document.querySelector('[data-act=\"tab\"][data-value=\"style\"]').click()")
        try await wait(view, for: """
        document.documentElement.dataset.theme === 'paper' &&
          !!document.querySelector('[data-field="width"]')
        """)
    }

    @Test func ocrFooterCopiesTheNativeTextSelection() async throws {
        var copied: String?
        let result = CaptureOCRResult(words: [
            CaptureWord(text: "示例文字", box: CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.2), line: 0)
        ])
        let window = CaptureOCRWindow(recognize: { _ in result }, copyText: { copied = $0 }, favoriteText: { _ in })
        defer { window.close() }
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        let image = try #require(MarkupDocument.bitmap(width: 100, height: 80)?.makeImage())
        await window.load(image).value
        window.textView.setSelectedRange(NSRange(location: 0, length: 2))
        window.textViewDidChangeSelection(Notification(name: NSTextView.didChangeSelectionNotification))
        let web = try #require(webView(in: window.contentView))
        try await wait(web, for: """
        document.querySelector('[data-act="copySelection"]')?.disabled === false
        """)
        _ = try await web.evaluateJavaScript("document.querySelector('[data-act=\"copySelection\"]').click()")
        for _ in 0..<50 where copied == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(copied == "示例")
    }

    @Test(arguments: [WorkspaceTheme.native, .comic], [false, true])
    func floatingBallFitsItsNativeWindow(theme: WorkspaceTheme, opensLeft: Bool) async throws {
        let names = "ZaFeCapture-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: names))
        let screen = try #require(NSScreen.main)
        let visible = screen.visibleFrame
        let center = CGPoint(x: visible.midX + (opensLeft ? 150 : -150), y: visible.midY)
        defaults.set(NSStringFromPoint(center), forKey: "desktopFloatingBallPosition")
        let ball = DesktopFloatingBall(defaults: defaults)
        defer {
            ball.hide()
            defaults.removePersistentDomain(forName: names)
        }
        ball.canDelayCapture = { true }
        ball.applyWorkspaceTheme(theme)
        ball.show()
        ball.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let ballView = try #require(webView(in: ball.contentView))
        try await wait(ballView, for: "document.documentElement.dataset.theme === '\(theme.rawValue)' && !!document.querySelector('.ball')")
        #expect((ball.contentView as? NSGlassEffectView)?.cornerRadius == 21)
        try await checkBallLayout(ballView, width: 42, handleX: 2)

        _ = ball.perform(NSSelectorFromString("toggleTools"))
        ball.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        try await wait(ballView, for: "document.querySelectorAll('.icon-btn').length === 4")
        try await checkBallLayout(ballView, width: 186, handleX: opensLeft ? 146 : 2)
        let firstTool = try await WebWorkspaceHost.windowRect(in: ballView, selector: ".icon-btn")
        #expect(firstTool == CGRect(x: opensLeft ? 4 : 46, y: 4, width: 34, height: 34))

        _ = ball.perform(NSSelectorFromString("toggleCountdown"))
        ball.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        try await wait(ballView, for: "!!document.querySelector('[data-act=cancel]')")
        try await checkBallLayout(ballView, width: 186, handleX: opensLeft ? 146 : 2)
    }

    private func checkBallLayout(_ view: WKWebView, width: Int, handleX: Int) async throws {
        let handle = try await WebWorkspaceHost.windowRect(in: view, selector: ".ball")
        #expect(handle == CGRect(x: handleX, y: 2, width: 38, height: 38))
        let fits = try await view.evaluateJavaScript("""
        (() => {
          const root = document.documentElement;
          const app = document.getElementById('app');
          const shelf = document.querySelector('.ball').parentElement;
          return root.clientWidth === \(width) && root.clientHeight === 42 &&
            root.scrollWidth === root.clientWidth && root.scrollHeight === root.clientHeight &&
            app.scrollWidth === app.clientWidth && app.scrollHeight === app.clientHeight &&
            getComputedStyle(shelf).backgroundColor === 'rgba(0, 0, 0, 0)' &&
            getComputedStyle(shelf).borderTopWidth === '0px' &&
            [...shelf.querySelectorAll('button')].every(button => {
              const bounds = button.getBoundingClientRect();
              return bounds.left >= 0 && bounds.top >= 0 &&
                bounds.right <= root.clientWidth && bounds.bottom <= root.clientHeight;
            });
        })()
        """) as? Bool
        #expect(fits == true)
    }

    @Test func screenshotToolbarKeepsNativeBackgroundAcrossThemes() throws {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 460)
        let pixels = try #require(MarkupDocument.bitmap(width: 800, height: 460)?.makeImage())
        let selection = CaptureSelection(displayID: 0, frame: frame, snapshot: pixels, windowRects: [])
        let host = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        defer { host.orderOut(nil); host.contentView = nil }
        host.contentView = selection
        host.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        host.orderFrontRegardless()
        selection.select(CGRect(x: 45, y: 40, width: 640, height: 260))
        let toolbar = try #require(selection.subviews.compactMap { $0 as? CaptureToolbar }.first)
        let row = try #require(toolbar.subviews.flatMap { $0.subviews }.compactMap { $0 as? NSStackView }.first {
            $0.arrangedSubviews.last?.accessibilityLabel() == "复制 (⌘C)"
        })
        let surface = try #require(row.superview)
        let copy = try #require(row.arrangedSubviews.last as? NSButton)
        for theme in WorkspaceTheme.allCases {
            selection.workspaceTheme = theme
            #expect(webView(in: toolbar) == nil)
            #expect((surface.layer?.backgroundColor?.alpha ?? 0) > 0)
            #expect(surface.subviews.compactMap { $0 as? NSVisualEffectView }.first?.isHidden == true)
        }
        selection.workspaceTheme = .native
        #expect(copy.contentTintColor == .white)
        #expect(surface.layer?.cornerRadius == 19)
    }

    @Test func imagePinDragRegionsAndFrameAcrossTitleBarThreshold() throws {
        let pin = PinBody(frame: CGRect(x: 0, y: 0, width: 620, height: 158))
        let image = NSView()
        pin.addSubview(image)
        pin.body = image
        pin.imageSize = pin.bounds.size
        pin.theme = .comic
        pin.layoutSubtreeIfNeeded()
        #expect(!pin.showsChrome)
        #expect(image.frame == pin.bounds)
        #expect(pin.canDragWindow(at: CGPoint(x: 310, y: 79)))
        #expect(!pin.canDragWindow(at: CGPoint(x: 16, y: 142)))

        pin.setFrameSize(CGSize(width: 620, height: 242))
        pin.needsLayout = true
        pin.layoutSubtreeIfNeeded()
        #expect(pin.showsChrome)
        #expect(image.frame.minX == 2 && image.frame.maxX == 618)
        #expect(pin.canDragWindow(at: CGPoint(x: 310, y: 220)))
        #expect(pin.canDragWindow(at: CGPoint(x: 310, y: 100)))
        #expect(!pin.canDragWindow(at: CGPoint(x: 550, y: 220)))
        for point in [CGPoint(x: 310, y: 241), CGPoint(x: 310, y: 1),
                      CGPoint(x: 1, y: 120), CGPoint(x: 619, y: 120)] {
            #expect(!pin.canDragWindow(at: point))
        }
        let tools = CaptureToolbar(frame: .zero, embedded: true)
        pin.addSubview(tools)
        pin.tools = tools
        #expect(!pin.canDragWindow(at: CGPoint(x: 310, y: 100)))
    }

    @Test(arguments: ["image", "text", "file"])
    func pinKeepsContentFrameWhenControlsLoadAndMenuUpdates(kind: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shelf = PinShelf(directory: directory)
        shelf.workspaceTheme = .comic
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        defer { try? FileManager.default.removeItem(at: directory) }
        if kind == "file" {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("贴图.md")
            try Data().write(to: file)
            try #require(try shelf.open(.files([file])))
        } else if kind == "image" {
            try shelf.openImage(MarkupDocument.decode(samplePNG()), marks: [], near: CGRect(x: 0, y: 0, width: 380, height: 230))
        } else {
            try #require(try shelf.open(.text("真实贴图正文")))
        }
        let window = try #require(NSApp.windows.first {
            $0.title == "ZaFe 贴图" && !existing.contains(ObjectIdentifier($0))
        })
        defer { window.close() }
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let view = try #require(webView(in: window.contentView))
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        #expect(window.alphaValue == 0 && window.ignoresMouseEvents)
        let body = try #require(content.subviews.first { !($0 is CaptureWebControls) })
        let initial = body.frame
        #expect(initial.height > 0 && initial.maxY <= content.bounds.height - 49)
        for _ in 0..<200 where window.alphaValue == 0 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(window.alphaValue == 1 && !window.ignoresMouseEvents)
        #expect(try await view.evaluateJavaScript("""
            !!document.querySelector('[data-act=controls]') &&
            !!document.querySelector('[data-act=close]') &&
            document.querySelector('.pin .titlebar').getBoundingClientRect().bottom === 51 &&
            getComputedStyle(document.querySelector('.pin .titlebar')).backgroundColor === 'rgb(255, 218, 86)'
        """) as? Bool == true)
        try await wait(view, for: "getComputedStyle(document.querySelector('.pin')).animationName === 'none'")
        #expect(try await view.evaluateJavaScript("!document.querySelector('[data-field=opacity]')") as? Bool == true)
        content.layoutSubtreeIfNeeded()
        #expect(body.frame == initial)
        let menu = try #require(content.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(menu.item(withTitle: "锁定") != nil)
        content.layoutSubtreeIfNeeded()
        #expect(body.frame == initial)
        #expect(window.alphaValue == 1)
    }

    @Test func livePinHeaderFitsAndEscapesSourceMetadata() async throws {
        let frame = CGRect(x: -20_000, y: -20_000, width: 460, height: 260)
        let window = NSPanel(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let chrome = CaptureWebControls(.pin, frame: CGRect(origin: .zero, size: frame.size), fallback: NSView())
        window.contentView = chrome
        window.orderFrontRegardless()
        defer { window.close() }
        let view = try #require(webView(in: chrome))
        let png = try samplePNG().base64EncodedString()
        for width in [460, 385, 305] {
            window.setContentSize(CGSize(width: width, height: 260))
            chrome.update(["theme": "collage", "live": true, "iconPNG": png,
                           "appName": "Microsoft Edge <em>Test</em>", "sourceTitle": "A & B \"title\""])
            try await wait(view, for: """
                innerWidth === \(width) && document.querySelector('.pin-source img')?.naturalWidth > 0 &&
                document.querySelector('.pin-source b').textContent === 'Microsoft Edge <em>Test</em>' &&
                document.querySelector('.pin-source').title === 'A & B "title"' &&
                document.querySelector('.pin-source b').clientWidth > 20 &&
                getComputedStyle(document.querySelector('.pin-source b')).webkitUserSelect === 'none' &&
                !document.querySelector('[data-act=close]') &&
                !document.querySelector('.pin .titlebar').textContent.includes('画中画') &&
                document.querySelector('[data-act=controls]').getBoundingClientRect().right <= innerWidth &&
                !document.querySelector('.pin .titlebar h2')
                """)
        }
    }

    private func webView(in view: NSView?) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        return view?.subviews.lazy.compactMap { webView(in: $0) }.first
    }

    private func loadReference() async throws -> WebWorkspaceHost {
        let reference = WebWorkspaceHost(frame: CGRect(x: 0, y: 0, width: 1500, height: 1000), attachesWindow: true)
        let html = WebResources.referenceDocument
        try await reference.load(html, allowingReadAccessTo: html.deletingLastPathComponent())
        try await reference.evaluateAsync("""
        const style = document.createElement('style');
        style.textContent = `
          .studio-head,.studio-side,.stage-caption,.stage-note,.menubar {display:none!important}
          .shell {display:block!important}
          .stage-wrap {padding:0!important}
          .desktop {height:100vh!important;border:0!important;border-radius:0!important;box-shadow:none!important;background:#495478!important}
          .desktop::before,.desktop::after {content:none!important}
        `;
        document.head.appendChild(style);
        """)
        return reference
    }

    private func compare(_ reference: WKWebView, _ product: WKWebView, region: String, label: String) async throws {
        _ = try await product.evaluateJavaScript("document.getElementById('app').style.background = '#495478'")
        let origin = try await WebWorkspaceHost.windowRect(in: product, selector: region).origin
        _ = try await reference.callAsyncJavaScript("""
        const node = document.querySelector(region);
        Object.assign(node.style, {position:'absolute', top:top+'px', left:left+'px', right:'auto', bottom:'auto', transform:'none'});
        """, arguments: ["region": region, "left": origin.x, "top": origin.y], contentWorld: .page)
        var frames: [PixelImage] = []
        for web in [reference, product] {
            _ = try await web.callAsyncJavaScript("await document.fonts.ready;", contentWorld: .page)
            let rect = try await WebWorkspaceHost.windowRect(in: web, selector: region)
            frames.append(try await PixelImage(image: WebWorkspaceHost.snapshot(in: web, rect: rect)))
        }
        let comparison = PixelComparison.compare(reference: frames[0], candidate: frames[1])
        if !comparison.passed {
            _ = try? SnapshotArtifacts.write(frames[0], name: "reference.png", in: label)
            _ = try? SnapshotArtifacts.write(frames[1], name: "candidate.png", in: label)
            _ = try? SnapshotArtifacts.write(comparison.differenceImage(reference: frames[0], candidate: frames[1]),
                                             name: "difference.png", in: label)
        }
        let recorderRounding = label.hasPrefix("recorder-")
            && frames[0].width == frames[1].width && frames[0].height == frames[1].height
            && frames[0].bytesPerRow == frames[1].bytesPerRow
            && zip(frames[0].data, frames[1].data).allSatisfy { abs(Int($0) - Int($1)) <= 1 }
        if recorderRounding && !comparison.passed {
            withKnownIssue("WebKit 的半透明按钮在录屏浮层中有 1 色阶的合成差异") {
                #expect(comparison.passed, "\(label): \(comparison.message)")
            }
        } else {
            #expect(comparison.passed, "\(label): \(comparison.message)")
        }
    }

    private func wait(_ view: WKWebView, for script: String) async throws {
        for _ in 0..<200 {
            if (try? await view.evaluateJavaScript(script)) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("WebKit control did not render: \(script)")
        throw WebWorkspaceHost.HostError.loadTimedOut(script)
    }
}
