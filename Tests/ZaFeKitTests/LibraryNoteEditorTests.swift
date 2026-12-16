import AppKit
import Carbon
import ImageIO
import SwiftData
import SwiftUI
import Testing
import UniformTypeIdentifiers
import WebKit
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct LibraryNoteEditorTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func noteDocumentKeepsInlineImagesTextAndSizeAcrossReopening() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let directory = library.root.appendingPathComponent("Library")
        var noteID: UUID!
        var attachmentURL: URL!
        let png = try samplePNG()
        try autoreleasepool {
            let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
            let note = try #require(store.newNote())
            noteID = note.id
            var image = try store.addNoteAttachment(to: note, data: png, originalName: "inline.png")
            image.displayWidthRatio = 0.4
            attachmentURL = try store.noteAttachmentURL(for: note, image: image)
            let document = NoteDocument(blocks: [.text("前文"), .image(image), .text("后文")])
            #expect(store.updateNote(note, document: document))
            store.updateNote(note, title: "图文便签")
            #expect(store.flush())
            #expect(note.body == "前文后文")
            #expect(!note.body.contains("\u{FFFC}"))
            #expect(store.visibleRecords(query: "后文", filter: .notes).count == 1)
            #expect(try Data(contentsOf: attachmentURL) == png)
        }
        try autoreleasepool {
            let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
            let note = try #require(store.records.first { $0.id == noteID })
            let data = try #require(note.noteDocumentData)
            let document = try NoteDocument.decode(data)
            #expect(document.blocks.count == 3)
            #expect(document.images.first?.displayWidthRatio == 0.4)
            #expect(document.images.first?.originalName == "inline.png")
            #expect(try store.noteAttachmentData(for: note, image: document.images[0]) == png)
            store.updateNote(note, title: "只改标题")
            #expect(store.flush())
        }
        try autoreleasepool {
            let store = try LibraryStore(directory: directory, settings: library.settings, inMemory: false)
            let note = try #require(store.records.first { $0.id == noteID })
            #expect(note.title == "只改标题")
            #expect(note.noteDocumentData != nil)
            #expect(try NoteDocument.decode(note.noteDocumentData!).images.first?.displayWidthRatio == 0.4)
        }
    }

    @Test func noteDocumentAttributedStringRoundTripPreservesInlineOrder() throws {
        let image = NoteImageMetadata(id: UUID(), storedName: UUID().uuidString + ".png", originalName: "inline.png",
                                      typeIdentifier: UTType.png.identifier, pixelWidth: 200, pixelHeight: 100,
                                      byteCount: 10, displayWidthRatio: 0.4)
        let attributed = NSMutableAttributedString(string: "前文")
        attributed.append(NSAttributedString(attachment: NoteImageAttachment(metadata: image, image: nil)))
        attributed.append(NSAttributedString(string: "后文"))
        let document = try NoteDocument(attributedString: attributed)
        #expect(document.plainText == "前文后文")
        #expect(document.images == [image])
        let rendered = NoteDocument.attributedString(for: document, availableWidth: 400) { _ in nil }
        let roundTrip = try NoteDocument(attributedString: rendered)
        #expect(roundTrip == document)
        var resized = image
        resized.displayWidthRatio = 0.8
        #expect(document.hasSameStructure(as: NoteDocument(blocks: [.text("前文"), .image(resized), .text("后文")])))

        let invalid = NSMutableAttributedString()
        invalid.append(NSAttributedString(attachment: NSTextAttachment()))
        #expect(throws: (any Error).self) { try NoteDocument(attributedString: invalid) }
    }

    @Test func noteTextViewInsertsAtCaretAndRelayoutDoesNotRewriteDocument() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        let textView = NoteTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        textView.store = store
        textView.record = note
        textView.isEditable = true
        textView.textContainer?.containerSize = NSSize(width: 400, height: 300)
        textView.string = "前后"
        textView.selectedRange = NSRange(location: 1, length: 0)
        _ = try textView.insertImageData(samplePNG(), originalName: "inline.png")
        textView.commitDocument()
        #expect(textView.content.length == 3)
        #expect(note.body == "前后")
        let data = try #require(note.noteDocumentData)
        let document = try NoteDocument.decode(data)
        #expect(document.blocks.count == 3)
        if case .text(let prefix) = document.blocks.first { #expect(prefix == "前") }
        else { Issue.record("Expected text before image") }
        if case .text(let suffix) = document.blocks.last { #expect(suffix == "后") }
        else { Issue.record("Expected text after image") }

        var resizedImage = try #require(document.images.first)
        resizedImage.displayWidthRatio = 0.5
        var resizedDocument = document
        resizedDocument.blocks[1] = .image(resizedImage)
        textView.applyExternalRatios(resizedDocument)
        textView.commitDocument()
        let beforeLayout = note.noteDocumentData
        textView.textContainer?.containerSize = NSSize(width: 200, height: 300)
        textView.layout()
        #expect(note.noteDocumentData == beforeLayout)
        let attachment = try #require(textView.content.attribute(.attachment, at: 1, effectiveRange: nil) as? NoteImageAttachment)
        let availableWidth = 200 - 2 * (textView.textContainer?.lineFragmentPadding ?? 0)
        #expect(attachment.bounds.width == resizedImage.displaySize(availableWidth: availableWidth).width)
    }

    @Test func noteTextViewRichPasteKeepsTextAndImagesOnly() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        let textView = NoteTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        textView.store = store
        textView.record = note
        textView.isEditable = true
        textView.string = "old"
        let richText = NSMutableAttributedString(string: "富")
        let attachment = NSTextAttachment()
        attachment.image = NSImage(data: try samplePNG())
        richText.append(NSAttributedString(attachment: attachment))
        richText.append(NSAttributedString(string: "文本"))
        try textView.insertRichText(richText, replacing: NSRange(location: 0, length: 3))
        textView.commitDocument()
        #expect(note.body == "富文本")
        let data = try #require(note.noteDocumentData)
        #expect(try NoteDocument.decode(data).images.count == 1)

        let invalidRichText = NSMutableAttributedString()
        invalidRichText.append(NSAttributedString(attachment: NSTextAttachment()))
        #expect(throws: (any Error).self) {
            try textView.insertRichText(invalidRichText, replacing: NSRange(location: 0, length: 0))
        }
        #expect(note.noteDocumentData == data)
    }

    @Test func noteTextViewCornerDragCommitsAndEscapeCancellation() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        let textView = NoteTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        textView.store = store
        textView.record = note
        textView.isEditable = true
        textView.textContainer?.containerSize = NSSize(width: 400, height: 300)
        _ = try textView.insertImageData(samplePNG(), originalName: "inline.png")
        textView.commitDocument()
        textView.layout()
        func savedRatio() throws -> Double {
            let data = try #require(note.noteDocumentData)
            return try #require(NoteDocument.decode(data).images.first?.displayWidthRatio)
        }
        let initialRatio = try savedRatio()

        func attachmentPoint() throws -> NSPoint {
            let layout = try #require(textView.layoutManager)
            let container = try #require(textView.textContainer)
            layout.ensureLayout(for: container)
            let frame = layout.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: container)
                .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
            return NSPoint(x: frame.maxX, y: frame.minY)
        }
        let start = try attachmentPoint()
        let end = NSPoint(x: start.x + 40, y: start.y)
        _ = try #require(textView.attachmentHit(at: start))
        #expect(textView.beginImageResize(at: start))
        #expect(textView.isResizingImage)
        textView.updateImageResize(to: end)
        #expect(note.noteDocumentData != nil)
        textView.finishImageResize()
        #expect(!textView.isResizingImage)
        let resizedRatio = try savedRatio()
        #expect(resizedRatio > initialRatio)

        let beforeCancellation = note.noteDocumentData

        let secondStart = try attachmentPoint()
        #expect(textView.beginImageResize(at: secondStart))
        textView.updateImageResize(to: NSPoint(x: secondStart.x + 20, y: secondStart.y))
        textView.cancelImageResize()
        #expect(!textView.isResizingImage)
        #expect(note.noteDocumentData == beforeCancellation)
    }

    @Test func noteTextViewSingleSelectsAndDoubleOpensAttachmentViewer() throws {
        let application = NSApplication.shared
        let library = try TestLibrary(); defer { library.clean() }
        let store = try library.store()
        let note = try #require(store.newNote())
        let pasteboard = NSPasteboard(name: .init("ZaFeTests-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let controller = AppController(store: store, settings: library.settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        defer {
            controller.stop()
            for window in application.windows where !existingWindows.contains(ObjectIdentifier(window)) { window.close() }
        }
        let textView = NoteTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        textView.store = store
        textView.record = note
        textView.appController = controller
        textView.isEditable = true
        textView.textContainer?.containerSize = NSSize(width: 400, height: 300)
        let metadata = try textView.insertImageData(samplePNG(), originalName: "inline.png")
        textView.commitDocument()
        textView.layout()
        let layout = try #require(textView.layoutManager)
        let container = try #require(textView.textContainer)
        layout.ensureLayout(for: container)
        let frame = layout.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: container)
            .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        let center = NSPoint(x: frame.midX, y: frame.midY)

        #expect(textView.handleImageClick(at: center, clickCount: 1))
        #expect(textView.selectedAttachmentID == metadata.id)
        #expect(!application.windows.contains { $0.title == "inline.png" })
        textView.clearImageSelection()
        #expect(textView.selectedAttachmentID == nil)
        #expect(textView.handleImageClick(at: center, clickCount: 1))
        textView.reloadFromRecord()
        #expect(textView.selectedAttachmentID == nil)
        #expect(textView.handleImageClick(at: center, clickCount: 1))
        #expect(!textView.handleImageClick(at: NSPoint(x: 390, y: 290), clickCount: 1))
        #expect(textView.selectedAttachmentID == nil)

        #expect(textView.handleImageClick(at: center, clickCount: 1))
        #expect(textView.handleImageClick(at: center, clickCount: 2))
        let previewWindow = try #require(application.windows.first { $0.title == "inline.png" && !existingWindows.contains(ObjectIdentifier($0)) })
        #expect(previewWindow.title == "inline.png")
        #expect(findWebView(in: previewWindow.contentView) != nil)
        #expect(previewWindow.level == .statusBar)
        #expect(controller.windowShouldClose(previewWindow))
        previewWindow.close()
    }

    @Test func noteImageSizingNormalizesRatioForEachAvailableWidth() throws {
        var image = NoteImageMetadata(id: UUID(), storedName: "image.png", originalName: "image.png",
                                      typeIdentifier: UTType.png.identifier, pixelWidth: 200, pixelHeight: 100,
                                      byteCount: 10, displayWidthRatio: .nan)
        #expect(image.displaySize(availableWidth: 400) == CGSize(width: 400, height: 200))
        image.displayWidthRatio = -1
        #expect(image.displaySize(availableWidth: 400) == CGSize(width: 40, height: 20))
        image.displayWidthRatio = 2
        #expect(image.displaySize(availableWidth: 400) == CGSize(width: 400, height: 200))
        image.displayWidthRatio = 0.25
        #expect(image.displaySize(availableWidth: 400) == CGSize(width: 100, height: 50))
        #expect(image.displaySize(availableWidth: 200) == CGSize(width: 50, height: 25))
        #expect(NoteImageMetadata.initialRatio(pixelWidth: 800, availableWidth: 400) == 1)
        #expect(NoteImageMetadata.initialRatio(pixelWidth: 100, availableWidth: 400) == 0.25)
        let document = NoteDocument(blocks: [.image(image)])
        let decoded = try NoteDocument.decode(document.encoded())
        #expect(decoded.images.first?.displayWidthRatio == 0.25)
    }
}
