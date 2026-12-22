import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import ImageIO
import Testing
import Vision
@testable import ZaFeKit

@Suite(.serialized)
struct CaptureSelectionTests {
    @Test @MainActor func fullScreenOutlineOnlyAppearsInPreview() throws {
        let frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let selection = CaptureSelection(displayID: CGMainDisplayID(), frame: frame,
                                         snapshot: try CaptureTestSupport.image(width: 200, height: 100), windowRects: [])
        selection.select(frame)
        let canvas = try #require(selection.canvas)
        #expect(canvas.fullScreenOutline != nil)
        let preview = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: preview)
        canvas.draw(frame)
        let output = try canvas.document.renderedImage()
        for (x, y) in [(1, 50), (198, 50), (100, 1), (100, 98)] {
            let color = try #require(preview.colorAt(x: x, y: y))
            #expect(min(color.redComponent, color.greenComponent, color.blueComponent) < 0.99)
            let pixel = try #require(output.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
            #expect(try CaptureTestSupport.averageRGB(pixel) == [255, 255, 255])
        }
        selection.select(frame.insetBy(dx: 10, dy: 10))
        #expect(canvas.fullScreenOutline == nil)
    }

    @Test @MainActor func screenshotReservesPlainEscapeAndPassesSystemEscapeShortcutThrough() throws {
        let selection = CaptureSelection(displayID: CGMainDisplayID(), frame: CGRect(x: 0, y: 0, width: 100, height: 60),
                                         snapshot: try CaptureTestSupport.image(width: 100, height: 60), windowRects: [])
        var cancellations = 0
        selection.onCancel = { cancellations += 1 }
        func escape(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                         windowNumber: 0, context: nil, characters: "\u{1b}",
                                         charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        }
        #expect(!selection.key(try escape([.command, .option])))
        #expect(cancellations == 0)
        #expect(selection.key(try escape([])))
        #expect(cancellations == 1)
    }

    @Test func cropsAndNudgesAtDisplayPixelScale() {
        let retina = CaptureGeometry(size: CGSize(width: 1440, height: 900), pixelWidth: 2880, pixelHeight: 1800)
        let rect = CGRect(x: 10.5, y: 20.5, width: 35, height: 40)
        #expect(retina.pixels(for: rect) == CGRect(x: 21, y: 41, width: 70, height: 80))
        #expect(retina.pixels(for: retina.nudged(rect, dx: 1, dy: -1, resize: false)) ==
                CGRect(x: 22, y: 40, width: 70, height: 80))
        #expect(retina.pixels(for: retina.nudged(rect, dx: -1, dy: 1, resize: true)) ==
                CGRect(x: 21, y: 41, width: 69, height: 81))
        #expect(retina.pixels(for: CGRect(x: 1439, y: 899, width: 5, height: 5)) ==
                CGRect(x: 2878, y: 1798, width: 2, height: 2))
        let external = CaptureGeometry(size: CGSize(width: 1920, height: 1080), pixelWidth: 1920, pixelHeight: 1080)
        #expect(external.pixels(for: CGRect(x: 140, y: 22, width: 15, height: 9)) ==
                CGRect(x: 140, y: 22, width: 15, height: 9))
    }

    @Test @MainActor func screenshotAcceptsAnEarlyDragBeforeTheSnapshotArrives() throws {
        let frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let image = try CaptureTestSupport.image(width: 400, height: 200)
        let from = CGPoint(x: 20, y: 15), to = CGPoint(x: 70, y: 40)
        func drag(_ selection: CaptureSelection) throws {
            func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(with: type, location: selection.convert(point, to: nil), modifierFlags: [],
                                               timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                               clickCount: 1, pressure: 1))
            }
            selection.mouseDown(with: try mouse(.leftMouseDown, from))
            selection.mouseDragged(with: try mouse(.leftMouseDragged, to))
            #expect(!selection.showsEntryHint)
            selection.mouseUp(with: try mouse(.leftMouseUp, to))
        }

        let origin = CGDisplayBounds(CGMainDisplayID()).origin
        let window = CaptureWindow(processID: 2, frame: CGRect(x: origin.x + 20, y: origin.y + 15, width: 50, height: 25),
                                   recordingWindow: RecordingWindow(id: 42, processID: 2, name: "测试"))
        let selection = CaptureSelection(displayID: CGMainDisplayID(), frame: frame, windowRects: [window],
                                         smartSelectionEnabled: false)
        #expect(!selection.showsEntryHint)
        selection.isCurrentDisplay = true
        #expect(selection.showsEntryHint)
        selection.entryHintEnabled = false
        #expect(!selection.showsEntryHint)
        #expect(selection.accessibilityHelp()?.contains("拖动框选") == true)
        selection.entryHintEnabled = true
        var copies = 0
        selection.onCommand = { if case .copy = $0 { copies += 1 } }
        try drag(selection)
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: 0, context: nil, characters: "\r",
                                                  charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(selection.key(enter))
        #expect(!selection.isSelected && copies == 0)
        #expect(!selection.showsEntryHint)
        selection.installSnapshot(image)
        #expect(!selection.showsEntryHint)
        #expect(selection.sourceRect == CGRect(x: 20, y: 15, width: 50, height: 25))
        #expect(selection.pixelSize == CGSize(width: 100, height: 50))
        #expect(selection.recordingWindow == nil)
        #expect(copies == 1)

        let cancelled = CaptureSelection(displayID: CGMainDisplayID(), frame: frame, windowRects: [])
        cancelled.isCurrentDisplay = true
        try drag(cancelled)
        cancelled.cancelPendingWork()
        cancelled.installSnapshot(image)
        #expect(!cancelled.isSelected && !cancelled.showsEntryHint)
    }

    @Test @MainActor func fullScreenSelectionCoversTheDisplayAndKeepsControlsWithinTheVisibleArea() throws {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let selection = CaptureSelection(displayID: CGMainDisplayID(), frame: display,
                                         snapshot: try CaptureTestSupport.image(width: 1000, height: 700), windowRects: [])
        let selectAll = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                                                      timestamp: 0, windowNumber: 0, context: nil, characters: "a",
                                                      charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        #expect(selection.key(selectAll))
        #expect(selection.sourceRect == display)
        #expect(selection.pixelSize == display.size)

        let visible = CGRect(x: 0, y: 37, width: 940, height: 580)
        let dockArea = CGRect(x: 950, y: 680, width: 40, height: 10)
        for region in [display, dockArea] {
            let (bar, settings) = CaptureToolbar.frames(in: visible, selection: region, bar: CGSize(width: 570, height: 44),
                                                        settings: CGSize(width: 360, height: 40), fullScreen: region == display)
            #expect(visible.contains(bar))
            #expect(visible.contains(settings))
            if region == display {
                #expect(bar.midX == visible.midX && bar.maxY == visible.maxY - 6)
                #expect(settings.maxY < bar.minY)
            }
        }
    }

    @Test @MainActor func screenshotMovesAndResizesAnExistingSelection() throws {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let selection = CaptureSelection(displayID: CGMainDisplayID(), frame: frame,
                                         snapshot: try CaptureTestSupport.image(width: 800, height: 600), windowRects: [])
        selection.select(CGRect(x: 150, y: 100, width: 150, height: 120))
        let canvas = try #require(selection.canvas)
        canvas.tool = nil
        func hit(at point: CGPoint) -> NSView? {
            selection.hitTest(selection.convert(point, to: selection.superview))
        }
        func drag(from start: CGPoint, to end: CGPoint) throws {
            let target = try #require(hit(at: start))
            #expect(target === selection)
            func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(with: type, location: selection.convert(point, to: nil), modifierFlags: [],
                                               timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                               clickCount: 1, pressure: 1))
            }
            target.mouseDown(with: try mouse(.leftMouseDown, at: start))
            target.mouseDragged(with: try mouse(.leftMouseDragged, at: end))
            target.mouseUp(with: try mouse(.leftMouseUp, at: end))
        }

        try drag(from: CGPoint(x: 220, y: 160), to: CGPoint(x: 280, y: 190))
        #expect(selection.sourceRect == CGRect(x: 210, y: 130, width: 150, height: 120))
        #expect(selection.canvas === canvas)
        canvas.tool = .rectangle
        #expect(hit(at: CGPoint(x: 280, y: 190)) === canvas)
        try drag(from: CGPoint(x: 210, y: 150), to: CGPoint(x: -30, y: 160))
        #expect(selection.sourceRect == CGRect(x: 0, y: 130, width: 360, height: 120))
        try drag(from: CGPoint(x: 360, y: 250), to: CGPoint(x: 380, y: 300))
        #expect(selection.sourceRect == CGRect(x: 0, y: 130, width: 380, height: 170))
        #expect(selection.pixelSize == CGSize(width: 380, height: 170))
    }

    @Test @MainActor func screenshotIncludesOwnWindowsAndMenusInFrontToBackOrder() {
        let pid = ProcessInfo.processInfo.processIdentifier
        func window(_ level: NSWindow.Level, alpha: Double = 1) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: level.rawValue,
             kCGWindowAlpha as String: alpha, kCGWindowNumber as String: 42,
             kCGWindowName as String: "标题", kCGWindowOwnerName as String: "应用",
             kCGWindowBounds as String: CGRect(x: 5, y: 5, width: 200 + CGFloat(level.rawValue), height: 90).dictionaryRepresentation]
        }
        let targets = CaptureTools.selectionWindows(from: [
            window(.popUpMenu), window(.floating), window(.normal), window(.normal, alpha: 0), window(.statusBar)
        ])
        #expect(targets.map { $0.frame.width } == [NSWindow.Level.popUpMenu, .floating, .normal].map { 200 + CGFloat($0.rawValue) })
        #expect(targets.allSatisfy { $0.processID == pid })
        #expect(targets.first?.recordingWindow == nil)
        #expect(targets.last?.recordingWindow?.id == 42)
        #expect(targets.last?.recordingWindow?.name == "应用 · 标题")
    }

    @Test @MainActor func screenshotPreselectsWindowsMenuBarAndDesktopWithSmartSelectionOff() throws {
        let displayID = CGMainDisplayID()
        let origin = CGDisplayBounds(displayID).origin
        let display = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let menu = CGRect(x: 0, y: 0, width: 1000, height: 33)
        let window = CGRect(x: 140, y: 50, width: 720, height: 550)
        let targets = [
            CaptureWindow(processID: 1, frame: menu.offsetBy(dx: origin.x, dy: origin.y), isMenuBar: true),
            CaptureWindow(processID: 2, frame: window.offsetBy(dx: origin.x, dy: origin.y),
                          recordingWindow: RecordingWindow(id: 42, processID: 2, name: "测试窗口")),
        ]
        let image = try CaptureTestSupport.image(width: 1000, height: 700)
        let tab = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                timestamp: 0, windowNumber: 0, context: nil, characters: "\t",
                                                charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        for (point, expected) in [(CGPoint(x: 40, y: 670), display), (CGPoint(x: 20, y: 15), menu),
                                  (CGPoint(x: 300, y: 220), window)] {
            let selection = CaptureSelection(displayID: displayID, frame: display, snapshot: image, windowRects: targets,
                                             smartSelectionEnabled: false)
            #expect(!selection.key(tab))
            selection.updateHover(at: point)
            let location = selection.convert(point, to: nil)
            let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
                                                       timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                       clickCount: 1, pressure: 1))
            let up = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [],
                                                     timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 0))
            selection.mouseDown(with: down)
            selection.mouseUp(with: up)
            #expect(selection.sourceRect == expected)
            #expect(selection.recordingWindow?.id == (expected == window ? 42 : nil))
            selection.select(expected.insetBy(dx: 5, dy: 5))
            #expect(selection.recordingWindow == nil)
            let quickRegion = try #require(selection.canvas?.quickRegion)
            #expect(quickRegion(.zero) == nil)
        }
    }

    @Test @MainActor func screenshotTextEditsInPlaceAndCommitsOnce() throws {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let document = MarkupDocument(image: try CaptureTestSupport.image(width: 400, height: 300))
        let canvas = CaptureCanvas(document: document, directEditing: true)
        let panel = CapturePanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.contentView = canvas
        canvas.tool = .text
        let toolbar = CaptureToolbar(frame: frame)
        toolbar.canvas = canvas
        canvas.toolChanged = { [weak toolbar] in toolbar?.refreshTool() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let sizeSlider = try #require(descendants(toolbar).compactMap { $0 as? NSSlider }.first { $0.accessibilityLabel() == "字号滑条" })
        func edit(at point: CGPoint, clicks: Int) throws -> NSTextView {
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: canvas.convert(point, to: nil),
                                                         modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                         eventNumber: 0, clickCount: clicks, pressure: 1))
            canvas.mouseDown(with: event)
            return try #require(panel.firstResponder as? NSTextView)
        }
        func expectTextOrigin(_ editor: NSTextView, at point: CGPoint) {
            let inset = editor.textContainerInset
            let origin = editor.convert(CGPoint(x: inset.width, y: inset.height), to: canvas)
            #expect(hypot(origin.x - point.x, origin.y - point.y) < 0.01)
        }

        let location = CGPoint(x: 110, y: 80)
        let editor = try edit(at: location, clicks: 1)
        #expect(editor.superview === canvas)
        #expect(panel.attachedSheet == nil)
        #expect(editor.font?.pointSize == 24)
        expectTextOrigin(editor, at: location)
        let initialWidth = editor.frame.width
        editor.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())
        #expect(editor.frame.width > initialWidth)
        #expect(!canvas.textView(editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        editor.insertText("原位标注", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(document.marks.isEmpty)
        #expect(!canvas.textView(editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        editor.insertNewline(nil)
        editor.insertText("第二行", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(canvas.textView(editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(panel.firstResponder === canvas)
        #expect(document.marks.map(\.text) == ["原位标注\n第二行"])

        #expect(canvas.updateSelectedAnnotation { $0.rotation = .pi / 6 })
        let original = try #require(document.marks.first)
        let layout = CaptureMarkLayout(original, in: canvas.bounds)
        let updated = try edit(at: layout.center, clicks: 2)
        expectTextOrigin(updated, at: layout.frame.origin.applying(layout.transform))
        updated.string = "更改文字"
        sizeSlider.doubleValue = 36
        #expect(sizeSlider.sendAction(sizeSlider.action, to: sizeSlider.target))
        #expect(updated.font?.pointSize == 36)
        canvas.updateAppearance { $0.textStyle.bold = true; $0.textStyle.background = CaptureColor(.black) }
        #expect(panel.firstResponder === updated)
        #expect(document.marks == [original])
        #expect(panel.makeFirstResponder(canvas))
        #expect(document.marks.map(\.text) == ["更改文字"])
        #expect(document.marks.first?.appearance.textStyle.bold == true)
        let resized = try #require(document.marks.first)
        #expect(resized.configuredSize(in: canvas.bounds) == 36)
        document.beginChange()
        for size in [42, 48, 54] {
            sizeSlider.integerValue = size
            #expect(sizeSlider.sendAction(sizeSlider.action, to: sizeSlider.target))
        }
        document.endChange()
        #expect(document.marks.first?.configuredSize(in: canvas.bounds) == 54)
        document.undo()
        #expect(document.marks == [resized])
        document.undo()
        #expect(document.marks == [original])
    }

    @Test @MainActor func screenshotToolbarSplitsToolsAndMovesSettingsAtTheScreenEdge() throws {
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let initial = CGRect(x: 100, y: 100, width: 720, height: 200)
        let selection = CaptureSelection(displayID: CGMainDisplayID(), frame: frame,
                                         snapshot: try CaptureTestSupport.image(width: 1000, height: 700), windowRects: [])
        selection.select(initial)
        let toolbar = try #require(selection.subviews.compactMap { $0 as? CaptureToolbar }.first)
        toolbar.layoutSubtreeIfNeeded()

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func button(_ title: String) throws -> NSButton {
            try #require(descendants(toolbar).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == title })
        }
        func rect(_ button: NSButton) -> CGRect { toolbar.convert(button.bounds, from: button) }

        #expect(!descendants(toolbar).contains { $0.accessibilityLabel() == "选择标注" })
        let brush = try button("画笔")
        let brushOptions = try button("画笔选项")
        let arrow = try button("箭头")
        let text = try button("文字")
        #expect(rect(brush).width == 32)
        #expect(rect(brushOptions).width == 18)
        #expect(rect(brushOptions).minX == rect(brush).maxX)
        #expect(rect(arrow).minX - rect(brushOptions).maxX == 9)
        let arrowOptions = try button("箭头选项")
        #expect(rect(text).minX - rect(arrowOptions).maxX == 9)
        let save = try button("保存到本地 (⌘S)")
        let cancel = try button("退出截图 (Esc)")
        let copy = try button("复制 (⌘C)")
        #expect(rect(save).midX < rect(cancel).midX && rect(cancel).midX < rect(copy).midX)
        func paintedBounds(_ button: NSView, hoverSamples: [Int] = []) throws -> CGRect {
            let bitmap = try #require(CGContext(data: nil, width: Int(button.bounds.width), height: Int(button.bounds.height),
                                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                    CGBitmapInfo.byteOrder32Big.rawValue))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: button.isFlipped)
            button.draw(button.bounds)
            NSGraphicsContext.restoreGraphicsState()
            let pixels = try #require(bitmap.data).assumingMemoryBound(to: UInt8.self)
            for x in hoverSamples {
                let alpha = pixels[(bitmap.height / 2) * bitmap.bytesPerRow + x * 4 + 3]
                #expect((14...16).contains(Int(alpha)), "Expected 6% hover opacity at x=\(x), got \(alpha)/255")
            }
            var painted = CGRect.null
            for y in 0..<bitmap.height {
                for x in 0..<bitmap.width where pixels[y * bitmap.bytesPerRow + x * 4 + 3] > 0 {
                    painted = painted.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            return painted
        }
        let square = CGRect(x: 4, y: 4, width: 30, height: 30)
        let copyPaint = try paintedBounds(copy)
        #expect(copyPaint == square, "Copy bounds: \(copy.bounds)")
        let enter = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                                                        timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                        trackingNumber: 0, userData: nil))
        let brushGlyph = try paintedBounds(brush)
        let dropdownGlyph = try paintedBounds(brushOptions)
        let distance = rect(brushOptions).minX + dropdownGlyph.midX - rect(brush).minX - brushGlyph.midX
        #expect(abs(distance - 21) <= 1)
        for control in [brush, brushOptions, arrow, text] {
            let group = try #require(control.superview as? CaptureToolGroup)
            control.mouseEntered(with: enter)
            let paint = try paintedBounds(group, hoverSamples: [16, 41])
            #expect(paint == CGRect(x: 0, y: 4, width: 50, height: 30))
            #expect(rect(control).midY == rect(copy).midY)
            control.mouseExited(with: enter)
            #expect(try paintedBounds(group).isNull)
        }
        for control in [save, cancel] {
            control.mouseEntered(with: enter)
            let paint = try paintedBounds(control, hoverSamples: [6])
            #expect(paint == square, "\(control.toolTip ?? "") bounds: \(control.bounds)")
            #expect(rect(control).midY == rect(copy).midY)
            control.mouseExited(with: enter)
        }

        let field = try #require(descendants(toolbar).compactMap { $0 as? NSTextField }.first { $0.isEditable })
        let settings = try #require(toolbar.subviews.first { descendants($0).contains(where: { $0 === field }) })
        #expect(settings.isHidden)
        brush.performClick(nil)
        #expect(selection.canvas?.tool == .pencil)
        #expect(selection.canvas?.toolSize == 5)
        #expect(settings.frame.minY > rect(arrow).maxY)
        field.stringValue = "9"
        #expect(field.sendAction(field.action, to: field.target))
        #expect(selection.canvas?.toolSize == 9)

        selection.select(initial.offsetBy(dx: 0, dy: 335))
        #expect(selection.canvas?.toolSize == 9)
        #expect(settings.frame.maxY < rect(arrow).minY)
        selection.canvas?.tool = nil
        #expect(settings.isHidden)

        let canvas = try #require(selection.canvas)
        let shape = CaptureMark(tool: .rectangle, points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.5, y: 0.5)])
        canvas.commit([shape])
        try button("矩形").performClick(nil)
        let point = canvas.convert(CGPoint(x: 240, y: 70), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try event(.leftMouseDown))
        canvas.mouseUp(with: try event(.leftMouseUp))
        #expect(canvas.selectedAnnotation == shape)
        try button("蓝").performClick(nil)
        field.stringValue = "11"
        #expect(field.sendAction(field.action, to: field.target))
        #expect(canvas.selectedAnnotation?.color == 3)
        #expect(canvas.selectedAnnotation?.configuredSize(in: canvas.bounds) == 11)
        #expect(canvas.toolSize == 3 && canvas.color == 0)
    }

    @Test @MainActor func stylePickerShowsDistinctSamplesAndTracksTheCurrentStyle() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: 0, y: 0, width: 850, height: 620)
        let selection = CaptureSelection(displayID: CGMainDisplayID(), frame: frame,
            snapshot: try CaptureTestSupport.image(width: 850, height: 620), windowRects: [])
        selection.select(CGRect(x: 24, y: 70, width: 760, height: 420))
        let canvas = try #require(selection.canvas)
        let toolbar = try #require(selection.subviews.compactMap { $0 as? CaptureToolbar }.first)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func preview(_ label: String) -> NSButton? {
            descendants(toolbar).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label }
        }
        canvas.tool = .rectangle
        let line = try #require(preview("线型，实线"))
        let fill = try #require(preview("填充"))
        #expect(fill.title == "填充")
        let outlineIcon = try #require(fill.image)
        fill.performClick(nil)
        #expect(canvas.toolStyle.fill == true)
        #expect(fill.accessibilityValue() as? String == "已启用")
        #expect(fill.image != nil && fill.image !== outlineIcon)
        #expect(line.isHidden)
        fill.performClick(nil)
        #expect(canvas.toolStyle.fill == false)
        #expect(fill.accessibilityValue() as? String == "未启用")
        #expect(!line.isHidden)
        canvas.updateAppearance { $0.line = .dot }
        #expect(preview("线型，点线") === line)

        let shape = CaptureMark(tool: .rectangle, points: [CGPoint(x: 0.15, y: 0.15), CGPoint(x: 0.65, y: 0.55)],
                                style: CaptureStyle(line: .dashDot))
        canvas.commit([shape])
        let target = canvas.convert(CGPoint(x: 250, y: 145), to: nil)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: target, modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
        }
        #expect(preview("线型，点划线") === line)
        #expect(canvas.deselectAnnotation())
        #expect(preview("线型，点线") === line)
        canvas.tool = .arrow
        #expect(preview("箭头外形，直箭头") === line)
        canvas.updateAppearance { $0.arrow = .solidDouble }
        #expect(preview("箭头外形，实心双向箭头") === line)

        let thumbnails = try CaptureLineStyle.allCases.map {
            try #require(CaptureStylePreview(.native).choice($0).preview?.tiffRepresentation)
        }
        #expect(Set(thumbnails).count == CaptureLineStyle.allCases.count)
        var chosen: Int?
        let options = CaptureOptions(inspector: true) {
            $0.gallery("线型", choices: CaptureLineStyle.allCases.map(CaptureStylePreview(.native).choice), selected: 2) { chosen = $0 }
        }
        let rows = descendants(options.view).compactMap { $0 as? CaptureStyleMenuRow }
        #expect(rows.count == CaptureLineStyle.allCases.count)
        #expect(rows.allSatisfy { $0.focusRingType == .none })
        #expect(rows[2].accessibilityValue() as? String == "已选择")
        rows[3].performClick(nil)
        #expect(chosen == 3)

        let window = NSWindow(contentRect: options.view.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentViewController = options
        let editor = NSTextView(frame: rows[3].bounds)
        rows[3].addSubview(editor)
        #expect(window.makeFirstResponder(editor))
        try #require(window.firstResponder === editor)
        options.rebuild()
        #expect(window.firstResponder === window)
    }

    @Test @MainActor func annotationPanelClosesWithEscapeAndOnToolSelection() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: -20000, y: -20000, width: 900, height: 600)
        let host = CapturePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let toolbar = CaptureToolbar(frame: CGRect(origin: .zero, size: frame.size))
        defer { toolbar.closeOptions(); host.orderOut(nil) }
        host.contentView?.addSubview(toolbar)
        let canvas = CaptureCanvas(document: MarkupDocument(image: try CaptureTestSupport.image(width: 100, height: 60)), directEditing: true)
        toolbar.canvas = canvas
        toolbar.workspaceTheme = .light
        toolbar.position(over: toolbar.bounds.insetBy(dx: 70, dy: 100), pixels: frame.size)
        func buttons(_ view: NSView) -> [NSButton] {
            view.subviews.compactMap { $0 as? NSButton } + view.subviews.flatMap(buttons)
        }
        let dropdown = try #require(buttons(toolbar).first { $0.accessibilityLabel() == "画笔选项" })
        let group = try #require(dropdown.superview as? CaptureToolGroup)
        #expect(!group.isExpanded)
        dropdown.performClick(nil)
        #expect(group.isExpanded)
        let panel = try #require(host.childWindows?.first as? CapturePanel)
        #expect(panel.frame.width > 200 && panel.frame.height > 60)
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53))
        panel.sendEvent(escape)
        #expect(!group.isExpanded)
        #expect(panel.parent == nil && !panel.isVisible)
        dropdown.performClick(nil)
        let menu = try #require(host.childWindows?.first?.contentView)
        try #require(buttons(menu).first { $0.accessibilityLabel() == "荧光笔" }).performClick(nil)
        #expect(canvas.tool == .highlight)
        #expect(!group.isExpanded)
        #expect(host.childWindows?.isEmpty != false)
    }

    @Test @MainActor func annotationMenusUseOpaqueThemeColors() throws {
        for theme in WorkspaceTheme.allCases {
            let options = CaptureOptions(inspector: true) { options in
                options.gallery("标注工具", choices: [CaptureStyleChoice(title: "橡皮擦")], selected: 0) { _ in }
            }
            options.workspaceTheme = theme
            let scroll = try #require(options.view as? NSScrollView)
            let stack = try #require(scroll.documentView as? NSStackView)
            let row = try #require(stack.arrangedSubviews.last as? CaptureStyleMenuRow)
            #expect(row.workspaceTheme == theme)
            #expect(scroll.drawsBackground && scroll.backgroundColor.alphaComponent == 1)
            if let palette = theme.palette {
                #expect(scroll.backgroundColor == palette.canvas)
                #expect(CaptureStylePreview(theme).ink == palette.ink)
                #expect(CaptureStylePreview(theme).accent == palette.accent)
            }
        }
    }

    @Test @MainActor func screenshotEffectPickerResizesThePanelAndShowsAllOptions() throws {
        let visible = CGRect(x: 0, y: 28, width: 800, height: 540)
        let top = CaptureToolbar.optionPlacement(anchor: CGRect(x: 80, y: 36, width: 25, height: 26), within: visible)
        let bottom = CaptureToolbar.optionPlacement(anchor: CGRect(x: 80, y: 536, width: 25, height: 26), within: visible)
        #expect(top.edge == .maxY && top.height > 420)
        #expect(bottom.edge == .minY && bottom.height > 420)

        var effect = CaptureOutputEffect.none
        let options = CaptureOptions(inspector: true, maximumHeight: top.height) {
            $0.choices("截图效果", effect) { effect = $0 }
            if effect != .none { $0.slider("强度", 12, 1...100) { _ in } }
            $0.toggle("每次截图都使用", false) { _ in }
        }
        let anchor = CGRect(x: 780, y: 36, width: 18, height: 26)
        var frame = CGRect.zero
        options.workspaceTheme = .light
        options.onSizeChange = { [weak options] in
            guard let options else { return }
            frame = CaptureToolbar.optionsFrame(size: options.preferredContentSize, anchor: anchor, within: visible)
        }
        let scroll = try #require(options.view as? NSScrollView)
        #expect(scroll.drawsBackground && scroll.backgroundColor.alphaComponent == 1)
        #expect(visible.contains(frame) && frame.minY > anchor.maxY)
        let initialSize = frame.size
        #expect(initialSize == options.preferredContentSize)
        let rows = try #require(scroll.documentView as? NSStackView)
        let row = try #require(rows.arrangedSubviews.first as? NSStackView)
        let picker = try #require(row.arrangedSubviews.last as? CaptureStyleMenuRow)
        picker.performClick(nil)
        rows.layoutSubtreeIfNeeded()
        let list = try #require(rows.arrangedSubviews.last as? NSStackView)
        let effectRows = list.arrangedSubviews.compactMap { $0 as? CaptureStyleMenuRow }
        #expect(effectRows.compactMap { $0.accessibilityLabel() } == ["无", "阴影", "边框"])
        #expect(frame.size.height > initialSize.height)
        #expect(frame.size == options.preferredContentSize)
        #expect(effectRows.allSatisfy { scroll.documentVisibleRect.contains(rows.convert($0.frame, from: list)) })
        let lastOption = try #require(effectRows.last)
        lastOption.performClick(nil)
        #expect(effect == .border)
        #expect(frame.size == options.preferredContentSize)
    }
}
