import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import ImageIO
import Testing
@testable import ZaFeKit

@Suite
struct CaptureTests {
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

    @Test func ocrSelectionKeepsPunctuationAndLineBreaks() {
        let words = [
            CaptureWord(text: "你好，", box: .zero, line: 0),
            CaptureWord(text: "ZaFe! ", box: .zero, line: 0),
            CaptureWord(text: "Second ", box: .zero, line: 1),
            CaptureWord(text: "line.", box: .zero, line: 1)
        ]
        #expect(CaptureOCR.text(words[...]) == "你好，ZaFe! \nSecond line.")
        #expect(CaptureOCR.text(words[2...3]) == "Second line.")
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
        let words = try await CaptureOCR.recognize(image)
        #expect(CaptureOCR.text(words[...]).contains("SCREEN CAPTURE"))
        #expect(!words.isEmpty)
        #expect(words.allSatisfy { $0.box.width > 0 && $0.box.minX >= 0 && $0.box.maxX <= 1 })
    }

    @Test func pinArchiveRoundTripsAndRetainsOpenPinsAndMostRecentTwenty() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = PinArchive(directory: directory)
        let frame = CGRect(x: -320, y: 100, width: 310, height: 170)
        let openPin = PinRecord(id: UUID(), content: .text("保留文字"), frame: frame, opacity: 0.6, locked: true, passesMouse: true)
        var closed = (0..<25).map { index in
            PinRecord(id: UUID(), content: .image, frame: frame, closedAt: Date(timeIntervalSince1970: Double(index)))
        }
        let dropped = Set(closed.prefix(5).map(\.id))
        closed.append(openPin)
        #expect(Set(PinArchive.prune(&closed)) == dropped)
        try archive.write(closed)
        let restored = try archive.load()
        #expect(restored.count == 21)
        let item = try #require(restored.first { $0.id == openPin.id })
        #expect(item.closedAt == nil)
        #expect(item.frame == frame)
        #expect(item.opacity == 0.6 && item.locked && item.passesMouse)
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
