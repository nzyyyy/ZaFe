import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import ImageIO
import Testing
import Vision
import WebKit
@testable import ZaFeKit

@Suite(.serialized)
struct CaptureOCRTests {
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
        let image = try CaptureTestSupport.image(width: 140, height: 80)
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
}
