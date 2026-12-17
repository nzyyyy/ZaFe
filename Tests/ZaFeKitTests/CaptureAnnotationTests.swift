import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import ImageIO
import Testing
import Vision
import WebKit
@testable import ZaFeKit

@Suite(.serialized)
struct CaptureAnnotationTests {
    @Test @MainActor func inkIsLocalToEachToolAndCanvas() throws {
        let image = try CaptureTestSupport.image(width: 100, height: 100)
        let canvas = CaptureCanvas(document: MarkupDocument(image: image), directEditing: true)
        canvas.tool = .rectangle
        let custom = CaptureColor(.purple)
        canvas.updateInk(3, custom: custom)
        canvas.updateAppearance { $0.line = .dash }
        #expect(canvas.toolStyle.preferenceStyle.color == nil)
        #expect(canvas.toolStyle.preferenceStyle.line == .dash)
        canvas.tool = .arrow
        #expect(canvas.color == 0 && canvas.toolStyle.color == nil)
        canvas.updateInk(2, custom: nil)
        canvas.tool = .rectangle
        #expect(canvas.color == 3 && canvas.toolStyle.color == custom)
        canvas.tool = .arrow
        #expect(canvas.color == 2 && canvas.toolStyle.color == nil)
        canvas.tool = .highlight
        #expect(canvas.color == 1)
        canvas.updateInk(4, custom: nil)

        let next = CaptureCanvas(document: MarkupDocument(image: image), directEditing: true)
        next.tool = .rectangle
        #expect(next.color == 0 && next.toolStyle.color == nil)
        next.tool = .highlight
        #expect(next.color == 1 && next.toolStyle.color == nil)
    }

    @Test @MainActor func matchingToolsSelectAndTransformAnnotationsInPlace() throws {
        let image = try CaptureTestSupport.image(width: 400, height: 300)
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
        let image = try CaptureTestSupport.image(width: 400, height: 300)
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
            return try CaptureTestSupport.averageRGB(#require(output.cropping(to: CGRect(x: 30, y: 30, width: 4, height: 4))))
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
        let image = try CaptureTestSupport.image(width: 100, height: 60)
        let document = MarkupDocument(image: image)
        let mark = CaptureMark(tool: .rectangle, points: [CGPoint(x: 0.10, y: 0.10), CGPoint(x: 0.30, y: 0.35)], color: 3)
        document.replaceMarks([mark])
        let withMarkup = try document.png()
        let decoded = try MarkupDocument.decode(withMarkup)
        #expect(decoded.width == 100)
        #expect(decoded.height == 60)
        let upper = try CaptureTestSupport.averageRGB(try #require(decoded.cropping(to: CGRect(x: 15, y: 5, width: 10, height: 3))))
        let lower = try CaptureTestSupport.averageRGB(try #require(decoded.cropping(to: CGRect(x: 15, y: 52, width: 10, height: 3))))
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
        let document = MarkupDocument(image: try CaptureTestSupport.image(width: 100, height: 60))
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
        let thinPixels = try CaptureTestSupport.averageRGB(try #require(try MarkupDocument.decode(document.png()).cropping(to: sample)))
        document.replaceMarks([thick])
        let thickPixels = try CaptureTestSupport.averageRGB(try #require(try MarkupDocument.decode(document.png()).cropping(to: sample)))
        #expect(thinPixels[0] == thinPixels[2])
        #expect(thickPixels[2] > thickPixels[0])
    }

    @Test @MainActor func annotationStylesRenderAndSurvivePinArchive() throws {
        let image = try CaptureTestSupport.image(width: 260, height: 160)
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
        let corner = try CaptureTestSupport.averageRGB(try #require(solid.cropping(to: CGRect(x: 53, y: 33, width: 1, height: 1))))
        let center = try CaptureTestSupport.averageRGB(try #require(solid.cropping(to: CGRect(x: 130, y: 80, width: 1, height: 1))))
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
        let edge = try CaptureTestSupport.averageRGB(try #require(framed.cropping(to: CGRect(x: 130, y: 1, width: 1, height: 1))))
        #expect(edge[0] > edge[1])
    }

    @Test @MainActor func polylineStyleStepsUndoOnceAndKeepScreenCoordinatesOnRecrop() throws {
        let document = MarkupDocument(image: try CaptureTestSupport.image(width: 300, height: 200))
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
        canvas.updateCrop(try CaptureTestSupport.image(width: 250, height: 170), from: old,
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
        #expect(try CaptureTestSupport.averageRGB(#require(restored.cropping(to: sample))) == CaptureTestSupport.averageRGB(#require(image.cropping(to: sample))))
        document.replaceMarks([magnifier])
        let before = try MarkupDocument.decode(document.png())
        let mask = CaptureMark(tool: .autoMosaic, points: [CGPoint(x: 0.07, y: 0.16), CGPoint(x: 0.29, y: 0.46)],
                               style: CaptureStyle(redaction: .blur, blurStrength: 18))
        document.replaceMarks([magnifier, mask])
        let after = try MarkupDocument.decode(document.png())
        let exposed = CGRect(x: 99, y: 32, width: 1, height: 1)
        let unmasked = try CaptureTestSupport.averageRGB(#require(before.cropping(to: exposed)))
        let protected = try CaptureTestSupport.averageRGB(#require(after.cropping(to: exposed)))
        #expect(unmasked != protected)
        let snapshot = try document.renderedImage()
        #expect(try CaptureTestSupport.averageRGB(#require(snapshot.cropping(to: exposed))) == protected)

        var repair = mask
        repair.tool = .mosaic
        repair.appearance.redaction = .repair
        document.replaceMarks([repair])
        let patched = try MarkupDocument.decode(document.png())
        let patchPixel = try CaptureTestSupport.averageRGB(#require(patched.cropping(to: CGRect(x: 20, y: 30, width: 1, height: 1))))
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
}
