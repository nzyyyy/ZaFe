import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import ImageIO
import Testing
import Vision
import WebKit
@testable import ZaFeKit

@Suite
struct CaptureTests {
    @Test @MainActor func desktopFloatingBallCollapsesToASliverOnlyAtAnExposedEdge() {
        let display = CGRect(x: -1200, y: -100, width: 1200, height: 800)
        let visible = CGRect(x: -1200, y: -60, width: 1200, height: 740)
        let point = CGPoint(x: -1168, y: 200)
        #expect(DesktopFloatingBall.fittedCenter(point, in: visible) == point)
        #expect(DesktopFloatingBall.fittedCenter(point, in: visible, snapping: true) == CGPoint(x: -1179, y: 200))
        #expect(DesktopFloatingBall.fittedCenter(CGPoint(x: 20, y: 900), in: visible) == CGPoint(x: -21, y: 659))
        let ball = CGRect(x: -1200, y: 179, width: 42, height: 42)
        let left = DesktopFloatingBall.edgeFrame(ball, on: display, avoiding: [], visible: 8)
        #expect(left.maxX == display.minX + 8)
        #expect(left.intersection(display).width == 8)
        let neighbor = CGRect(x: -2120, y: -100, width: 920, height: 800)
        #expect(DesktopFloatingBall.edgeFrame(ball, on: display, avoiding: [neighbor], visible: 8) == ball)
        let right = DesktopFloatingBall.edgeFrame(CGRect(x: display.maxX - 42, y: 179, width: 42, height: 42),
                                                  on: display, avoiding: [], visible: 8)
        #expect(right.minX == display.maxX - 8)
        #expect(right.intersection(display).width == 8)
        let top = DesktopFloatingBall.edgeFrame(CGRect(x: -400, y: display.maxY - 42, width: 42, height: 42),
                                                on: display, avoiding: [], visible: 8)
        #expect(top.minY == display.maxY - 8)
        #expect(top.intersection(display).height == 8)
        let bottom = DesktopFloatingBall.edgeFrame(CGRect(x: -400, y: display.minY, width: 42, height: 42),
                                                   on: display, avoiding: [], visible: 8)
        #expect(bottom.maxY == display.minY + 8)
        #expect(bottom.intersection(display).height == 8)
        let aboveDock = CGRect(x: -400, y: visible.minY, width: 42, height: 42)
        #expect(DesktopFloatingBall.edgeFrame(aboveDock, on: display, avoiding: [], visible: 8) == aboveDock)
    }

    @Test @MainActor func legacyDisplayCaptureValidatesImageGeometry() throws {
        let image = try Self.image(width: 200, height: 100)
        #expect(LegacyDisplayCapture.matches(image, frame: CGRect(x: 0, y: 0, width: 100, height: 50)))
        #expect(!LegacyDisplayCapture.matches(image, frame: CGRect(x: 0, y: 0, width: 50, height: 100)))
        #expect(!LegacyDisplayCapture.matches(image, frame: .zero))
        #expect(LegacyDisplayCapture.capture([]) == nil)
    }

    @Test @MainActor func desktopFloatingBallValidatesDroppedImageFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = directory.appendingPathComponent("image.png")
        let data = try MarkupDocument.png(Self.image(width: 8, height: 6))
        try data.write(to: image)
        #expect(try CaptureTools.droppedImage(at: image) == data)
        let file = directory.appendingPathComponent("note.txt")
        try Data("文字".utf8).write(to: file)
        #expect(try CaptureTools.droppedImage(at: file) == nil)
        let folder = directory.appendingPathComponent("folder.png", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(try CaptureTools.droppedImage(at: folder) == nil)
        try Data("invalid".utf8).write(to: image)
        #expect(throws: LibraryError.invalidImage) { try CaptureTools.droppedImage(at: image) }
        let handle = try FileHandle(forWritingTo: image)
        try handle.truncate(atOffset: UInt64(HistoryLimits.maximumItemBytes + 1))
        try handle.close()
        #expect(throws: LibraryError.tooLarge) { try CaptureTools.droppedImage(at: image) }
    }

    @Test @MainActor func screenshotReservesPlainEscapeAndPassesSystemEscapeShortcutThrough() throws {
        let selection = CaptureSelection(displayID: CGMainDisplayID(), frame: CGRect(x: 0, y: 0, width: 100, height: 60),
                                         snapshot: try Self.image(width: 100, height: 60), windowRects: [])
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
        let image = try Self.image(width: 400, height: 200)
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

        let selection = CaptureSelection(displayID: CGMainDisplayID(), frame: frame, windowRects: [])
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
                                         snapshot: try Self.image(width: 1000, height: 700), windowRects: [])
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
                                         snapshot: try Self.image(width: 800, height: 600), windowRects: [])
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
             kCGWindowAlpha as String: alpha,
             kCGWindowBounds as String: CGRect(x: 5, y: 5, width: 200 + CGFloat(level.rawValue), height: 90).dictionaryRepresentation]
        }
        let targets = CaptureTools.selectionWindows(from: [
            window(.popUpMenu), window(.floating), window(.normal), window(.normal, alpha: 0), window(.statusBar)
        ])
        #expect(targets.map { $0.frame.width } == [NSWindow.Level.popUpMenu, .floating, .normal].map { 200 + CGFloat($0.rawValue) })
        #expect(targets.allSatisfy { $0.processID == pid })
    }

    @Test @MainActor func screenshotPreselectsWindowsMenuBarAndDesktopWithSmartSelectionOff() throws {
        let displayID = CGMainDisplayID()
        let origin = CGDisplayBounds(displayID).origin
        let display = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let menu = CGRect(x: 0, y: 0, width: 1000, height: 33)
        let window = CGRect(x: 140, y: 50, width: 720, height: 550)
        let targets = [
            CaptureWindow(processID: 1, frame: menu.offsetBy(dx: origin.x, dy: origin.y), isMenuBar: true),
            CaptureWindow(processID: 2, frame: window.offsetBy(dx: origin.x, dy: origin.y)),
        ]
        let image = try Self.image(width: 1000, height: 700)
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
            let quickRegion = try #require(selection.canvas?.quickRegion)
            #expect(quickRegion(.zero) == nil)
        }
    }

    @Test @MainActor func screenshotTextEditsInPlaceAndCommitsOnce() throws {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let document = MarkupDocument(image: try Self.image(width: 400, height: 300))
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
                                         snapshot: try Self.image(width: 1000, height: 700), windowRects: [])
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
        #expect(rect(brush).width == 38)
        #expect(rect(brushOptions).width == 18)
        #expect(rect(brushOptions).minX == rect(brush).maxX)
        #expect(rect(arrow).minX - rect(brushOptions).maxX == 3)
        let arrowOptions = try button("箭头选项")
        #expect(rect(text).minX - rect(arrowOptions).maxX == 3)
        let save = try button("保存到本地 (⌘S)")
        let cancel = try button("退出截图 (Esc)")
        let copy = try button("复制 (⌘C)")
        #expect(rect(save).midX < rect(cancel).midX && rect(cancel).midX < rect(copy).midX)
        func paintedBounds(_ button: NSButton) throws -> CGRect {
            let bitmap = try #require(CGContext(data: nil, width: Int(button.bounds.width), height: Int(button.bounds.height),
                                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                    CGBitmapInfo.byteOrder32Big.rawValue))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: button.isFlipped)
            button.draw(button.bounds)
            NSGraphicsContext.restoreGraphicsState()
            let pixels = try #require(bitmap.data).assumingMemoryBound(to: UInt8.self)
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
        for control in [brush, arrow, text, save, cancel] {
            control.mouseEntered(with: enter)
            let paint = try paintedBounds(control)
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
            snapshot: try Self.image(width: 850, height: 620), windowRects: [])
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
        let canvas = CaptureCanvas(document: MarkupDocument(image: try Self.image(width: 100, height: 60)), directEditing: true)
        toolbar.canvas = canvas
        toolbar.workspaceTheme = .paper
        toolbar.position(over: toolbar.bounds.insetBy(dx: 70, dy: 100), pixels: frame.size)
        func buttons(_ view: NSView) -> [NSButton] {
            view.subviews.compactMap { $0 as? NSButton } + view.subviews.flatMap(buttons)
        }
        let dropdown = try #require(buttons(toolbar).first { $0.accessibilityLabel() == "画笔选项" })
        dropdown.performClick(nil)
        let panel = try #require(host.childWindows?.first as? CapturePanel)
        #expect(panel.frame.width > 200 && panel.frame.height > 60)
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53))
        panel.sendEvent(escape)
        #expect(panel.parent == nil && !panel.isVisible)
        dropdown.performClick(nil)
        let menu = try #require(host.childWindows?.first?.contentView)
        try #require(buttons(menu).first { $0.accessibilityLabel() == "荧光笔" }).performClick(nil)
        #expect(canvas.tool == .highlight)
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
        options.workspaceTheme = .paper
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

    @Test @MainActor func matchingToolsSelectAndTransformAnnotationsInPlace() throws {
        let image = try Self.image(width: 400, height: 300)
        let document = MarkupDocument(image: image)
        let canvas = CaptureCanvas(document: document, directEditing: true)
        canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)

        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                                           timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                           clickCount: 1, pressure: 1))
        }
        func click(_ point: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, point))
            canvas.mouseUp(with: try mouse(.leftMouseUp, point))
        }
        func drag(_ from: CGPoint, _ to: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, from))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, to))
            canvas.mouseUp(with: try mouse(.leftMouseUp, to))
        }

        canvas.tool = .rectangle
        try drag(CGPoint(x: 50, y: 60), CGPoint(x: 170, y: 120))
        #expect(canvas.selectedAnnotation?.tool == .rectangle)
        canvas.tool = .ellipse
        #expect(canvas.selectedAnnotation?.tool == .ellipse)
        #expect(canvas.deselectAnnotation())
        let inside = CGPoint(x: 110, y: 90)
        canvas.mouseMoved(with: try mouse(.mouseMoved, inside))
        #expect(canvas.hoveredMark == 0)
        #expect(canvas.selectedAnnotation == nil)
        canvas.mouseMoved(with: try mouse(.mouseMoved, CGPoint(x: 20, y: 20)))
        #expect(canvas.hoveredMark == nil)
        try drag(CGPoint(x: 110, y: 90), CGPoint(x: 130, y: 105))
        #expect(document.marks.count == 1)
        let moved = try #require(canvas.selectedAnnotation)
        let layout = CaptureMarkLayout(moved, in: canvas.bounds)
        #expect(layout.frame == CGRect(x: 70, y: 75, width: 120, height: 60))
        let gripPoints = layout.handles.compactMap { handle, point in
            if case .resize = handle { return point }
            return nil
        }
        #expect(gripPoints.count == 8)
        #expect(gripPoints.contains(CGPoint(x: 130, y: 75)))
        #expect(gripPoints.contains(CGPoint(x: 190, y: 105)))
        let (_, knob) = try #require(layout.handles.first { if case .rotate = $0.0 { return true }; return false })
        try drag(knob, CGPoint(x: layout.center.x + layout.center.y - knob.y, y: layout.center.y))
        let rotated = try #require(canvas.selectedAnnotation)
        #expect(abs((rotated.rotation ?? 0) - .pi / 2) < 0.001)
        #expect(CaptureMarkLayout(rotated, in: canvas.bounds).contains(CGPoint(x: 130, y: 155)))
        #expect(!CaptureMarkLayout(rotated, in: canvas.bounds).contains(CGPoint(x: 182, y: 105)))
        #expect(try JSONDecoder().decode(CaptureMark.self, from: JSONEncoder().encode(rotated)) == rotated)
        canvas.editHistory(redo: false)
        #expect(document.marks == [moved])
        canvas.editHistory(redo: true)
        #expect(document.marks == [rotated])

        canvas.tool = .arrow
        try drag(CGPoint(x: 210, y: 70), CGPoint(x: 350, y: 70))
        try drag(CGPoint(x: 280, y: 70), CGPoint(x: 280, y: 30))
        let curved = try #require(canvas.selectedAnnotation)
        #expect(curved.points.count == 3)
        #expect(CaptureMarkLayout(curved, in: canvas.bounds).contains(CGPoint(x: 280, y: 30)))
        canvas.rightMouseDown(with: try mouse(.rightMouseDown, CGPoint(x: 280, y: 30)))
        #expect(canvas.selectedAnnotation?.points.count == 2)

        canvas.tool = .highlight
        try drag(CGPoint(x: 205, y: 155), CGPoint(x: 350, y: 155))
        #expect(canvas.selectedAnnotation == nil)
        let firstHighlight = try #require(document.marks.last)
        #expect(firstHighlight.highlightShape == .line)
        canvas.updateInk(3, custom: nil)
        canvas.updateAppearance { $0.alpha = 1 }
        #expect(document.marks.last == firstHighlight)
        canvas.highlightShape = .rectangle
        try drag(CGPoint(x: 210, y: 195), CGPoint(x: 350, y: 240))
        #expect(canvas.selectedAnnotation == nil)
        #expect(document.marks.last?.highlightShape == .rectangle)
        #expect(document.marks.last?.color == 3 && document.marks.last?.appearance.alpha == 1)
        try click(CGPoint(x: 275, y: 155))
        #expect(canvas.selectedAnnotation == nil)
        canvas.highlightShape = .line
        try click(CGPoint(x: 275, y: 155))
        #expect(canvas.selectedAnnotation?.highlightShape == .line)
        canvas.updateInk(2, custom: nil)
        canvas.updateAppearance { $0.alpha = 0.2 }
        #expect(canvas.selectedAnnotation?.color == 2 && canvas.selectedAnnotation?.appearance.alpha == 0.2)
        canvas.tool = .pencil
        canvas.tool = .highlight
        try drag(CGPoint(x: 205, y: 270), CGPoint(x: 350, y: 270))
        #expect(document.marks.last?.color == 3 && document.marks.last?.appearance.alpha == 1)
        #expect(canvas.selectedAnnotation == nil)

        canvas.tool = .pencil
        try drag(CGPoint(x: 35, y: 170), CGPoint(x: 120, y: 190))
        canvas.mouseMoved(with: try mouse(.mouseMoved, inside))
        #expect(canvas.hoveredMark == nil)
        try click(CGPoint(x: 70, y: 178))
        #expect(document.marks.last?.tool == .pencil)
        #expect(canvas.selectedAnnotation == nil)
    }

    @Test @MainActor func textResizeKeepsTheRotatedAnchorAndPNGUsesTheRotation() throws {
        let image = try Self.image(width: 400, height: 300)
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let mark = CaptureMark(tool: .text, points: [CGPoint(x: 0.3, y: 0.3)], text: "ZaFe",
                               color: 3, relativeSize: 18.0 / 300, rotation: .pi / 4)
        let original = CaptureMarkLayout(mark, in: bounds)
        let anchor = original.frame.origin.applying(original.transform)
        let end = CGPoint(x: original.frame.maxX, y: original.frame.maxY).applying(original.transform)
        let doubled = CGPoint(x: 2 * end.x - anchor.x, y: 2 * end.y - anchor.y)
        let resized = original.changed(by: .resize(x: 2, y: 2), from: end, to: doubled, constrained: false)
        let layout = CaptureMarkLayout(resized, in: bounds)
        let resizedAnchor = layout.frame.origin.applying(layout.transform)
        #expect(abs((resized.configuredSize(in: bounds) ?? 0) - 36) < 0.01)
        #expect(hypot(anchor.x - resizedAnchor.x, anchor.y - resizedAnchor.y) < 0.01)
        let document = MarkupDocument(image: image, marks: [resized])
        let rotated = try document.png()
        var upright = resized
        upright.rotation = nil
        document.replaceMarks([upright])
        #expect(try document.png() != rotated)
    }

    @Test @MainActor func highlightBlendsOnBlackAndPreservesExplicitSettings() throws {
        var preferences = CaptureAnnotationPreferences()
        var style = preferences.highlightStyle
        #expect(style.highlightAlpha == 0.55 && style.multiply != true)
        style.color = CaptureColor(.yellow)
        let bitmap = try #require(MarkupDocument.bitmap(width: 64, height: 64))
        bitmap.setFillColor(NSColor.black.cgColor)
        bitmap.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let document = MarkupDocument(image: try #require(bitmap.makeImage()))
        func sample(_ shape: HighlightShape) throws -> [UInt8] {
            let y: CGFloat = shape == .line ? 0.5 : 0.1
            let mark = CaptureMark(tool: .highlight, points: [CGPoint(x: 0.1, y: y), CGPoint(x: 0.9, y: 1 - y)],
                                   relativeSize: 0.3, highlightShape: shape, style: style)
            document.replaceMarks([mark])
            let output = try MarkupDocument.decode(document.png())
            return try Self.averageRGB(#require(output.cropping(to: CGRect(x: 30, y: 30, width: 4, height: 4))))
        }
        let translucent = try sample(.line)
        #expect((100...200).contains(translucent[0]) && translucent[2] < 10)
        style.alpha = 1
        for shape in [HighlightShape.line, .rectangle] {
            let rgb = try sample(shape)
            #expect(rgb[0] > 240 && rgb[1] > 240 && rgb[2] < 10)
        }
        style.multiply = true
        #expect(try sample(.rectangle)[0] < 10)
        preferences.styles[.highlight] = style
        preferences.highlightBlendVersion = nil
        var restored = try JSONDecoder().decode(CaptureAnnotationPreferences.self, from: JSONEncoder().encode(preferences))
        restored.migrateHighlightBlend()
        #expect(restored.highlightStyle.multiply == false && restored.highlightStyle.alpha == 1)
        #expect(restored.highlightStyle.color == style.color)
        restored.styles[.highlight]?.multiply = true
        restored = try JSONDecoder().decode(CaptureAnnotationPreferences.self, from: JSONEncoder().encode(restored))
        restored.migrateHighlightBlend()
        #expect(restored.highlightStyle.multiply == true)
        #expect(CaptureStyle().highlightAlpha == 0.35)
    }

    @Test @MainActor func annotationRendersInTheSelectedImageAndCanUndoRedo() throws {
        let image = try Self.image(width: 100, height: 60)
        let document = MarkupDocument(image: image)
        let mark = CaptureMark(tool: .rectangle, points: [CGPoint(x: 0.10, y: 0.10), CGPoint(x: 0.30, y: 0.35)], color: 3)
        document.replaceMarks([mark])
        let withMarkup = try document.png()
        let decoded = try MarkupDocument.decode(withMarkup)
        #expect(decoded.width == 100)
        #expect(decoded.height == 60)
        let upper = try Self.averageRGB(try #require(decoded.cropping(to: CGRect(x: 15, y: 5, width: 10, height: 3))))
        let lower = try Self.averageRGB(try #require(decoded.cropping(to: CGRect(x: 15, y: 52, width: 10, height: 3))))
        #expect(upper[2] > upper[0])
        #expect(lower[0] == lower[2])
        document.undo()
        #expect(document.marks.isEmpty)
        #expect(try document.png() == MarkupDocument.png(image))
        document.redo()
        #expect(document.marks == [mark])
        #expect(try document.png() == withMarkup)
    }

    @Test @MainActor func configuredMarkSizeScalesInPNGAndDecodesLegacyMarks() throws {
        let document = MarkupDocument(image: try Self.image(width: 100, height: 60))
        let legacy = try JSONDecoder().decode(CaptureMark.self, from: Data(
            #"{"tool":"rectangle","points":[[0.1,0.1],[0.3,0.35]],"text":"","color":3}"#.utf8))
        #expect(legacy.relativeSize == nil)
        var thick = legacy
        thick.relativeSize = 8.0 / 60
        let stored = try JSONEncoder().encode(thick)
        #expect(try JSONDecoder().decode(CaptureMark.self, from: stored) == thick)
        #expect(thick.configuredSize(in: CGRect(x: 0, y: 0, width: 50, height: 30)) == 4)

        let sample = CGRect(x: 13, y: 12, width: 1, height: 1)
        document.replaceMarks([legacy])
        let thinPixels = try Self.averageRGB(try #require(try MarkupDocument.decode(document.png()).cropping(to: sample)))
        document.replaceMarks([thick])
        let thickPixels = try Self.averageRGB(try #require(try MarkupDocument.decode(document.png()).cropping(to: sample)))
        #expect(thinPixels[0] == thinPixels[2])
        #expect(thickPixels[2] > thickPixels[0])
    }

    @Test @MainActor func annotationStylesRenderAndSurvivePinArchive() throws {
        let image = try Self.image(width: 260, height: 160)
        let document = MarkupDocument(image: image)
        var arrow = CaptureMark(tool: .arrow, points: [CGPoint(x: 0.20, y: 0.60), CGPoint(x: 0.80, y: 0.52),
                                                      CGPoint(x: 0.45, y: 0.30)], relativeSize: 0.04)
        let arrows = try CaptureArrowStyle.allCases.map { style in
            arrow.appearance.arrow = style
            document.replaceMarks([arrow])
            return try document.png()
        }
        #expect(Set(arrows).count == CaptureArrowStyle.allCases.count)

        var rectangle = CaptureMark(tool: .rectangle, points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.8)],
                                    relativeSize: 0.025)
        let lines = try CaptureLineStyle.allCases.map { style in
            rectangle.appearance.line = style
            document.replaceMarks([rectangle])
            return try document.png()
        }
        #expect(Set(lines).count == CaptureLineStyle.allCases.count)
        rectangle.appearance.fill = true
        rectangle.appearance.radius = 18
        rectangle.appearance.color = CaptureColor(NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        document.replaceMarks([rectangle])
        let solid = try MarkupDocument.decode(document.png())
        let corner = try Self.averageRGB(try #require(solid.cropping(to: CGRect(x: 53, y: 33, width: 1, height: 1))))
        let center = try Self.averageRGB(try #require(solid.cropping(to: CGRect(x: 130, y: 80, width: 1, height: 1))))
        #expect(center[1] > center[0])
        #expect(corner[1] == corner[0])

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let effect = CaptureImageEffect(kind: .shadow, strength: 25)
        let archive = PinArchive(directory: directory)
        let record = PinRecord(id: UUID(), content: .image, frame: CGRect(x: 0, y: 0, width: 260, height: 160),
                               marks: [rectangle, arrow], imageEffect: effect)
        try archive.write([record])
        let restored = try #require(try archive.load().first)
        #expect(restored.marks == record.marks)
        #expect(restored.imageEffect == effect)
        let shadow = try MarkupDocument.decode(MarkupDocument(image: image, marks: restored.marks, imageEffect: effect).png())
        #expect(shadow.width > image.width && shadow.height > image.height)
        let border = CaptureImageEffect(kind: .border, strength: 20, color: CaptureColor(.red))
        let framed = try MarkupDocument.decode(MarkupDocument(image: image, marks: [], imageEffect: border).png())
        #expect(framed.width == image.width && framed.height == image.height)
        let edge = try Self.averageRGB(try #require(framed.cropping(to: CGRect(x: 130, y: 1, width: 1, height: 1))))
        #expect(edge[0] > edge[1])
    }

    @Test @MainActor func polylineStyleStepsUndoOnceAndKeepScreenCoordinatesOnRecrop() throws {
        let document = MarkupDocument(image: try Self.image(width: 300, height: 200))
        let canvas = CaptureCanvas(document: document, directEditing: true)
        canvas.frame = CGRect(x: 20, y: 30, width: 300, height: 200)
        canvas.tool = .line
        canvas.updateAppearance { $0.lineMode = .curve; $0.lastEndpoint = .diamond }
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }
        for point in [CGPoint(x: 20, y: 30), CGPoint(x: 150, y: 90), CGPoint(x: 205, y: 120)] {
            canvas.mouseDown(with: try mouse(.leftMouseDown, point))
            canvas.mouseUp(with: try mouse(.leftMouseUp, point))
        }
        #expect(document.marks.isEmpty)
        canvas.rightMouseDown(with: try mouse(.rightMouseDown, CGPoint(x: 205, y: 120)))
        let line = try #require(canvas.selectedAnnotation)
        #expect(line.points.count == 3)
        #expect(line.appearance.lineMode == .curve && line.appearance.lastEndpoint == .diamond)
        document.beginChange()
        canvas.updateAppearance { $0.alpha = 0.8 }
        canvas.updateAppearance { $0.alpha = 0.3 }
        document.endChange()
        #expect(document.marks.first?.appearance.alpha == 0.3)
        canvas.editHistory(redo: false)
        #expect(document.marks == [line])
        canvas.editHistory(redo: true)
        let old = canvas.frame
        canvas.updateCrop(try Self.image(width: 250, height: 170), from: old,
                          to: CGRect(x: 10, y: 20, width: 250, height: 170))
        let updated = try #require(document.marks.first)
        let position = CaptureMarkLayout(updated, in: canvas.bounds).points[0]
        #expect(abs(position.x - 30) < 0.01 && abs(position.y - 40) < 0.01)
        canvas.editHistory(redo: false)
        #expect(document.marks.first?.appearance.alpha == nil)
    }

    @Test @MainActor func redactionMasksRemainAppliedToMagnifiedPixelsAndEraserRestoresTheBase() throws {
        let context = try #require(MarkupDocument.bitmap(width: 160, height: 100))
        context.setFillColor(gray: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
        context.setFillColor(gray: 0.1, alpha: 1)
        for x in stride(from: 12, to: 44, by: 4) {
            context.fill(CGRect(x: x, y: 57, width: 2, height: 26))
        }
        let image = try #require(context.makeImage())
        var magnifier = CaptureMark(tool: .magnifier, points: [CGPoint(x: 0.07, y: 0.16), CGPoint(x: 0.29, y: 0.46),
                                                             CGPoint(x: 0.70, y: 0.50)])
        magnifier.appearance.link = CaptureMagnifierLink.none
        let solid = CaptureMark(tool: .rectangle, points: [CGPoint(x: 0.60, y: 0.16), CGPoint(x: 0.82, y: 0.40)],
                                color: 3, style: CaptureStyle(fill: true))
        let erase = CaptureMark(tool: .eraser, points: [CGPoint(x: 0.61, y: 0.18), CGPoint(x: 0.80, y: 0.38)])
        let document = MarkupDocument(image: image, marks: [solid, erase])
        let restored = try MarkupDocument.decode(document.png())
        let sample = CGRect(x: 108, y: 24, width: 12, height: 8)
        #expect(try Self.averageRGB(#require(restored.cropping(to: sample))) == Self.averageRGB(#require(image.cropping(to: sample))))
        document.replaceMarks([magnifier])
        let before = try MarkupDocument.decode(document.png())
        let mask = CaptureMark(tool: .autoMosaic, points: [CGPoint(x: 0.07, y: 0.16), CGPoint(x: 0.29, y: 0.46)],
                               style: CaptureStyle(redaction: .blur, blurStrength: 18))
        document.replaceMarks([magnifier, mask])
        let after = try MarkupDocument.decode(document.png())
        let exposed = CGRect(x: 99, y: 32, width: 1, height: 1)
        let unmasked = try Self.averageRGB(#require(before.cropping(to: exposed)))
        let protected = try Self.averageRGB(#require(after.cropping(to: exposed)))
        #expect(unmasked != protected)
        let snapshot = try document.renderedImage()
        #expect(try Self.averageRGB(#require(snapshot.cropping(to: exposed))) == protected)

        var repair = mask
        repair.tool = .mosaic
        repair.appearance.redaction = .repair
        document.replaceMarks([repair])
        let patched = try MarkupDocument.decode(document.png())
        let patchPixel = try Self.averageRGB(#require(patched.cropping(to: CGRect(x: 20, y: 30, width: 1, height: 1))))
        #expect(patchPixel[0] > 155)
    }

    @Test @MainActor func privacyRecognitionIdentifiesRepeatedPrivateTextWithoutSelectingOrdinaryLabels() async throws {
        let context = try #require(MarkupDocument.bitmap(width: 700, height: 230))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 700, height: 230))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let properties: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 33, weight: .medium), .foregroundColor: NSColor.black]
        ("contact@example.com" as NSString).draw(at: CGPoint(x: 28, y: 167), withAttributes: properties)
        ("contact@example.com" as NSString).draw(at: CGPoint(x: 28, y: 105), withAttributes: properties)
        ("Ordinary label" as NSString).draw(at: CGPoint(x: 28, y: 43), withAttributes: properties)
        NSGraphicsContext.restoreGraphicsState()
        let targets = try await CapturePrivacy.recognize(#require(context.makeImage()))
        let privateTargets = targets.filter { $0.group == "text:contact@example.com" }
        #expect(privateTargets.count == 2)
        #expect(privateTargets.allSatisfy { $0.automatic })
        #expect(targets.contains { $0.group == "text:ordinary" && !$0.automatic })
        #expect(!targets.contains { $0.group == "text:ordinary" && $0.automatic })
    }

    @Test func ocrSelectionKeepsPunctuationAndLineBreaks() {
        let words = [
            CaptureWord(text: "你好，🙂", box: .zero, line: 0),
            CaptureWord(text: "ZaFe! ", box: .zero, line: 0),
            CaptureWord(text: "Second ", box: .zero, line: 1),
            CaptureWord(text: "line.", box: .zero, line: 1)
        ]
        let result = CaptureOCRResult(words: words)
        #expect(result.text == "你好，🙂ZaFe! \nSecond line.")
        #expect(result.ranges[1].location == 5)
        #expect(result.text(in: NSRange(location: 3, length: 2)) == "🙂")
        #expect(result.text(in: result.range(from: 2, through: 3)) == "Second line.")
        let forward = result.range(from: 1, through: 2)
        #expect(forward == result.range(from: 2, through: 1))
        #expect(result.text(in: forward) == "ZaFe! \nSecond ")
        #expect(result.text(in: NSRange(location: 0, length: 0)) == nil)
    }

    @Test func ocrMissingWordBoxUsesOneImageRegionForTheWholeLine() throws {
        let lineBox = CGRect(x: 0.125, y: 0.5, width: 0.75, height: 0.25)
        let words = CaptureOCR.words(in: "第一行 test!", line: 0, lineBox: lineBox) { _ in nil }
        let result = CaptureOCRResult(words: words)
        let word = try #require(words.first)
        #expect(words.count == 1)
        #expect(word.box == CGRect(x: 0.125, y: 0.25, width: 0.75, height: 0.25))
        #expect(result.wordIndex(at: CGPoint(x: 0.5, y: 0.375), nearest: false) == 0)
        #expect(result.wordIndex(at: CGPoint(x: 0.5, y: 0.625), nearest: false) == nil)
        #expect(result.text(in: result.fullRange) == "第一行 test!")
    }

    @Test @MainActor func ocrWindowDiscardsSupersededResultAndCopiesExactTextSelection() async throws {
        _ = NSApplication.shared
        let image = try Self.image(width: 140, height: 80)
        let pasteboard = NSPasteboard(name: .init("ZaFeOCRTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let (started, signal) = AsyncStream<Void>.makeStream()
        var firstResult: CheckedContinuation<Void, Never>?
        var requestCount = 0
        let window = CaptureOCRWindow(recognize: { _ in
            requestCount += 1
            var text = "新结果🙂ZaFe"
            if requestCount == 1 {
                await withCheckedContinuation { continuation in
                    firstResult = continuation
                    signal.yield()
                    signal.finish()
                }
                text = "旧结果"
            }
            return CaptureOCRResult(words: [CaptureWord(text: text, box: CGRect(x: 0.2, y: 0.3, width: 0.6, height: 0.4), line: 0)])
        }, copyText: {
            pasteboard.clearContents()
            pasteboard.setString($0, forType: .string)
        }, favoriteText: { _ in })
        let oldRequest = window.load(image)
        var events = started.makeAsyncIterator()
        _ = await events.next()
        let newRequest = window.load(image)
        firstResult?.resume()
        await oldRequest.value
        await newRequest.value

        window.present(on: nil)
        #expect(window.firstResponder === window)
        #expect(window.textView.string == "新结果🙂ZaFe")
        let split = try #require(window.contentViewController?.children.compactMap { $0 as? NSSplitViewController }.first)
        split.view.layoutSubtreeIfNeeded()
        let imageView = try #require(split.splitViewItems.first?.viewController.view)
        let center = imageView.convert(CGPoint(x: imageView.bounds.midX, y: imageView.bounds.midY), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: [],
                                                   timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                   eventNumber: 0, clickCount: 1, pressure: 1))
        imageView.mouseDown(with: click)
        #expect(window.textView.selectedRange().length == window.textView.string.utf16.count)
        window.textView.setSelectedRange(NSRange(location: 3, length: 3))
        window.textView.copy(nil)
        #expect(pasteboard.string(forType: .string) == "🙂Z")
        window.textView.setSelectedRange(NSRange(location: 0, length: 0))
        window.textView.copy(nil)
        #expect(pasteboard.string(forType: .string) == "新结果🙂ZaFe")
        window.copyAll()
        #expect(pasteboard.string(forType: .string) == "新结果🙂ZaFe")
        window.close()
    }

    @Test func screenshotOCRUsesAResponsiveVisionRevisionOnAppleSilicon() throws {
        let request = CaptureOCR.makeTextRequest(usesLanguageCorrection: true)
        #expect(request.recognitionLevel == .accurate)
        #expect(request.recognitionLanguages == ["zh-Hans", "en-US"])
        #expect(request.usesLanguageCorrection)
        #if arch(arm64)
        if #available(macOS 27.0, *), VNRecognizeTextRequest.supportedRevisions.contains(2) {
            #expect(request.revision == 2)
        }
        #endif
        guard request.revision == 2 else { return }
        #expect(try request.supportedRecognitionLanguages().contains("zh-Hans"))
        let stages = try request.supportedComputeStageDevices
        CaptureOCR.configureComputeDevice(for: request)

        for (stage, devices) in stages {
            let hasGPU = devices.contains { if case .gpu = $0 { true } else { false } }
            let hasCPU = devices.contains { if case .cpu = $0 { true } else { false } }
            switch (hasGPU, hasCPU, request.computeDevice(for: stage)) {
            case (true, _, .gpu?), (false, true, .cpu?), (false, false, _): break
            default: Issue.record("Unexpected OCR compute device for \(stage)")
            }
        }
    }

    @Test @MainActor func visionReturnsTextWithImageCoordinates() async throws {
        let context = try #require(CGContext(data: nil, width: 800, height: 160, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 160))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSAttributedString(string: "SCREEN CAPTURE", attributes: [
            .font: NSFont.systemFont(ofSize: 68, weight: .bold), .foregroundColor: NSColor.black
        ]).draw(at: CGPoint(x: 35, y: 38))
        NSGraphicsContext.restoreGraphicsState()
        let image = try #require(context.makeImage())
        let result = try await CaptureOCR.recognize(image)
        #expect(result.text.contains("SCREEN CAPTURE"))
        #expect(!result.words.isEmpty)
        #expect(result.words.allSatisfy { $0.box.width > 0 && $0.box.minX >= 0 && $0.box.maxX <= 1 })
    }

    @Test func pinArchiveRoundTripsAndRetainsOpenPinsAndMostRecentTwenty() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = PinArchive(directory: directory)
        let frame = CGRect(x: -320, y: 100, width: 310, height: 170)
        let openPin = PinRecord(id: UUID(), content: .text("保留文字"), frame: frame, locked: true, passesMouse: true)
        var closed = (0..<25).map { index in
            PinRecord(id: UUID(), content: .image, frame: frame, closedAt: Date(timeIntervalSince1970: Double(index)))
        }
        let dropped = Set(closed.prefix(5).map(\.id))
        closed.append(openPin)
        #expect(Set(PinArchive.prune(&closed)) == dropped)
        try archive.write(closed)
        let manifest = directory.appendingPathComponent("pins.json")
        var legacy = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [[String: Any]])
        #expect(legacy.last?["opacity"] == nil)
        legacy[legacy.count - 1]["opacity"] = 0.6
        try JSONSerialization.data(withJSONObject: legacy).write(to: manifest)
        let restored = try archive.load()
        #expect(restored.count == 21)
        let item = try #require(restored.first { $0.id == openPin.id })
        #expect(item.closedAt == nil)
        #expect(item.frame == frame)
        #expect(item.locked && item.passesMouse)
        if case .text(let text) = item.content { #expect(text == "保留文字") }
        else { Issue.record("Expected text pin") }
    }

    @Test func recordingClockDropsPausedSamplesAndKeepsAllTracksOnOneTimeline() throws {
        var clock = RecordingClock()
        let frame = CMTime(value: 1, timescale: 30)
        func time(_ value: Int64) -> CMTime { CMTime(value: value, timescale: 30) }
        #expect(clock.offset(for: time(99), video: false, duration: frame) == nil)
        #expect(clock.offset(for: time(100), video: true, duration: frame) == time(100))
        #expect(clock.offset(for: time(101), video: true, duration: frame) == time(100))
        clock.pause(at: time(102))
        #expect(clock.offset(for: time(150), video: true, duration: frame) == nil)
        clock.resume(at: time(160))
        let candidate = clock.offset(for: time(160), video: true, duration: frame)
        let resumeOffset = try #require(candidate)
        #expect(time(160) - resumeOffset == time(2))
        #expect(clock.offset(for: time(161), video: false, duration: frame) == resumeOffset)
    }

    @Test func clipRejectsInvalidRanges() throws {
        #expect(throws: CaptureFailure.self) { try RecordingClip(start: 1, end: 0.1, duration: 3) }
        #expect(throws: CaptureFailure.self) { try RecordingClip(start: 0, end: .infinity, duration: 3) }
        #expect(throws: CaptureFailure.self) { try RecordingClip(start: 0, end: 3.1, duration: 3) }
        let clip = try RecordingClip(start: 0.2, end: 0.8, duration: 1)
        #expect(clip.range.start.seconds == 0.2)
        #expect(clip.range.duration.seconds == 0.6)
    }

    @Test func recordingExportsPlayableMP4AndAnimatedGIFAndWebP() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mov")
        try await Self.makeVideo(at: source)
        #expect(try await AVURLAsset(url: source).loadTracks(withMediaType: .audio).count == 2)
        let clip = try RecordingClip(start: 0.10, end: 0.70, duration: 1)
        for format in RecordingFormat.allCases {
            let output = folder.appendingPathComponent("output.\(format.rawValue)")
            try Data("prior result".utf8).write(to: output)
            try await RecordingExport.write(source: source, destination: output, clip: clip, format: format)
            if format == .mp4 {
                let asset = AVURLAsset(url: output)
                let duration = try await asset.load(.duration).seconds
                #expect(abs(duration - 0.60) < 0.12)
                #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
                #expect(!(try await asset.loadTracks(withMediaType: .audio)).isEmpty)
            } else {
                let imageSource = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
                #expect(CGImageSourceGetType(imageSource) as String? == format.fileType.identifier)
                #expect(CGImageSourceGetCount(imageSource) > 1)
            }
        }
        let invalid = folder.appendingPathComponent("missing.mov")
        let existing = folder.appendingPathComponent("preserve.gif")
        let contents = Data("preserve on failure".utf8)
        try contents.write(to: existing)
        await #expect(throws: (any Error).self) {
            try await RecordingExport.write(source: invalid, destination: existing, clip: clip, format: .gif)
        }
        #expect(try Data(contentsOf: existing) == contents)
    }

    @Test @MainActor func recordingPlaybackWebTrimUpdatesTheNativeClip() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("fixed-source.mov")
        try await Self.makeVideo(at: source)
        let playback = RecordingPlayback(source: source)
        defer { playback.stop() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        playback.show()
        let window = try #require(NSApp.windows.first {
            $0.title == "录屏回放" && !existing.contains(ObjectIdentifier($0))
        })
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))

        func webView(in view: NSView?) -> WKWebView? {
            if let webView = view as? WKWebView { return webView }
            return view?.subviews.lazy.compactMap { webView(in: $0) }.first
        }
        var controls: WKWebView?
        for _ in 0..<200 {
            if let view = webView(in: window.contentView),
               (try? await view.evaluateJavaScript("document.querySelector('[data-playback-field=\"clipStart\"]')?.disabled === false")) as? Bool == true {
                controls = view
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let view = try #require(controls)
        _ = try await view.evaluateJavaScript("""
        const start = document.querySelector('[data-playback-field="clipStart"]');
        start.value = '0.23';
        start.dispatchEvent(new Event('input', {bubbles: true}));
        """)
        for _ in 0..<50 where abs(playback.start - 0.23) > 0.001 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(abs(playback.start - 0.23) < 0.001)
    }

    private static func image(width: Int, height: Int) throws -> CGImage {
        let graphics = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        graphics.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        graphics.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(graphics.makeImage())
    }

    private static func averageRGB(_ image: CGImage) throws -> [UInt8] {
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let data = try #require(context.data)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 3))
    }

    private static func makeVideo(at url: URL) async throws {
        let writer = try ScreenRecordingWriter(url: url, width: 64, height: 48, systemAudio: true, microphone: true) {
            Issue.record("Recording writer failed: \($0)")
        }
        for frame in 0..<30 {
            var buffer: CVPixelBuffer?
            try #require(CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
            let image = try #require(buffer)
            CVPixelBufferLockBaseAddress(image, [])
            let count = CVPixelBufferGetBytesPerRow(image) * CVPixelBufferGetHeight(image)
            if let base = CVPixelBufferGetBaseAddress(image) {
                memset(base, Int32(frame * 8), count)
            }
            CVPixelBufferUnlockBaseAddress(image, [])
            var format: CMVideoFormatDescription?
            try #require(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image,
                                                                       formatDescriptionOut: &format) == noErr)
            let description = try #require(format)
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                            presentationTimeStamp: CMTime(value: Int64(300 + frame), timescale: 30),
                                            decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            try #require(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image,
                         formatDescription: description, sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
            let frameSample = try #require(sample)
            let stereo = try audioSample(channels: 2, time: timing.presentationTimeStamp)
            let mono = try audioSample(channels: 1, time: timing.presentationTimeStamp)
            writer.queue.sync {
                writer.append(frameSample, of: .screen)
                writer.append(stereo, of: .audio)
                writer.append(mono, of: .microphone)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await writer.finish(minimumDuration: 1)
    }

    private static func audioSample(channels: UInt32, time: CMTime) throws -> CMSampleBuffer {
        let bytesPerFrame = channels * 2
        let sampleCount = 1600
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame, mFramesPerPacket: 1, mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels, mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        try #require(CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
                    magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format) == noErr)
        let formatDescription = try #require(format)
        let length = Int(bytesPerFrame) * sampleCount
        var block: CMBlockBuffer?
        try #require(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length,
                    blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: length,
                    flags: 0, blockBufferOut: &block) == noErr)
        let bytes = try #require(block)
        try #require(CMBlockBufferFillDataBytes(with: 0, blockBuffer: bytes, offsetIntoDestination: 0, dataLength: length) == noErr)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                        presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var size = Int(bytesPerFrame)
        var sample: CMSampleBuffer?
        try #require(CMSampleBufferCreateReady(allocator: nil, dataBuffer: bytes, formatDescription: formatDescription,
                    sampleCount: sampleCount, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                    sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }
}
