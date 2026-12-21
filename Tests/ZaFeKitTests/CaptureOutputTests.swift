import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import ImageIO
import Testing
import Vision
@testable import ZaFeKit

@Suite(.serialized)
struct CaptureOutputTests {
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
        let image = try CaptureTestSupport.image(width: 200, height: 100)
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
        let data = try MarkupDocument.png(CaptureTestSupport.image(width: 8, height: 6))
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
        try await CaptureTestSupport.makeVideo(at: source)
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

    @Test @MainActor func recoveryOnlyTargetsGeneratedRegularFiles() throws {
        let library = try TestLibrary(); defer { library.clean() }
        let movie = try library.file(UUID().uuidString + ".mov")
        let other = try library.file("other.mov")
        let link = library.root.appendingPathComponent(UUID().uuidString + ".mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        let found = try CaptureTools.abandonedRecordings(in: library.root)
        #expect(found.map(\.lastPathComponent) == [movie.lastPathComponent])
        let temp = library.root.appendingPathComponent("ZaFeContent-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let generated = temp.appendingPathComponent(UUID().uuidString + ".txt")
        let unknown = temp.appendingPathComponent("notes.txt")
        try Data().write(to: generated)
        try Data().write(to: unknown)
        TemporaryContentStore.cleanAbandoned(in: library.root)
        #expect(!FileManager.default.fileExists(atPath: generated.path))
        #expect(FileManager.default.fileExists(atPath: unknown.path))
        #expect(try RecordingClip(start: 0, end: 3, duration: 3).coversFullDuration)
        #expect(try !RecordingClip(start: 0, end: 2, duration: 3).coversFullDuration)
    }

    @Test @MainActor func onlyAnExistingFullMovieAllowsDiscardingTheSource() async throws {
        let library = try TestLibrary(); defer { library.clean() }
        let source = library.root.appendingPathComponent("video.mov")
        try await CaptureTestSupport.makeVideo(at: source)
        let duration = try await AVURLAsset(url: source).load(.duration).seconds
        let playback = RecordingPlayback(source: source)
        defer { playback.stop() }
        let output = library.root.appendingPathComponent("export.mp4")
        func export(start: Double) async throws {
            let clip = try RecordingClip(start: start, end: duration, duration: duration)
            playback.write(output, clip: clip, format: .mp4)
            let deadline = ContinuousClock.now + .seconds(10)
            while playback.exporting && .now < deadline { try await Task.sleep(for: .milliseconds(30)) }
            try #require(playback.exportSucceeded)
        }
        try await export(start: 0.1)
        #expect(playback.needsOriginal)
        try await export(start: 0)
        #expect(!playback.needsOriginal)
        try await export(start: 0.1)
        #expect(playback.needsOriginal)
    }

    @Test @MainActor func recordingPlaybackTrimUpdatesTheNativeClip() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("fixed-source.mov")
        try await CaptureTestSupport.makeVideo(at: source)
        let playback = RecordingPlayback(source: source)
        defer { playback.stop() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        playback.show()
        let window = try #require(NSApp.windows.first {
            $0.title == "录屏回放" && !existing.contains(ObjectIdentifier($0))
        })
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        try await Task.sleep(for: .milliseconds(300))
        playback.setClipStart(0.23)
        #expect(abs(playback.start - 0.23) < 0.001)
        playback.setClipEnd(0.5)
        #expect(abs(playback.end - 0.5) < 0.001)
    }
}
