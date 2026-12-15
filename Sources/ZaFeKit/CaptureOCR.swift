import CoreGraphics
import Foundation
import Vision

struct CaptureWord: Sendable {
    let text: String
    let box: CGRect
    let line: Int
}

struct CaptureOCRResult: Sendable {
    let text: String
    let words: [CaptureWord]
    let ranges: [NSRange]

    init(words: [CaptureWord]) {
        var text = ""
        var offset = 0
        var previousLine: Int?
        var ranges: [NSRange] = []
        for word in words {
            if let previousLine, previousLine != word.line {
                text += "\n"
                offset += 1
            }
            let length = word.text.utf16.count
            ranges.append(NSRange(location: offset, length: length))
            offset += length
            text += word.text
            previousLine = word.line
        }
        self.text = text
        self.words = words
        self.ranges = ranges
    }

    var fullRange: NSRange {
        NSRange(location: 0, length: ranges.last.map { NSMaxRange($0) } ?? 0)
    }

    func text(in range: NSRange) -> String? {
        guard range.length > 0, let range = Range(range, in: text) else { return nil }
        return String(text[range])
    }

    func range(from first: Int, through last: Int) -> NSRange {
        NSUnionRange(ranges[first], ranges[last])
    }

    func wordIndex(at point: CGPoint, nearest: Bool) -> Int? {
        if let hit = words.firstIndex(where: { $0.box.insetBy(dx: -0.003, dy: -0.003).contains(point) }) {
            return hit
        }
        guard nearest else { return nil }
        func distance(to box: CGRect) -> (CGFloat, CGFloat) {
            let vertical = max(box.minY - point.y, point.y - box.maxY, 0)
            return (vertical, abs(box.midX - point.x))
        }
        return words.indices.lazy.filter { !words[$0].box.isEmpty }
            .min { distance(to: words[$0].box) < distance(to: words[$1].box) }
    }
}

enum CaptureOCR {
    // shortcut: use Vision revision 2 for the macOS 27 cold compile, revisit when revision 3 starts promptly.
    private static let lowLatencyRevision = 2

    static func makeTextRequest(usesLanguageCorrection: Bool) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = usesLanguageCorrection
        #if arch(arm64)
        if #available(macOS 27.0, *), VNRecognizeTextRequest.supportedRevisions.contains(lowLatencyRevision) {
            request.revision = lowLatencyRevision
        }
        #endif
        return request
    }

    static func recognize(_ image: CGImage) async throws -> CaptureOCRResult {
        try await recognize(image, priority: .userInitiated)
    }

    static func recognize(_ image: CGImage, priority: TaskPriority) async throws -> CaptureOCRResult {
        let request = Request()
        let work = Task.detached(priority: priority) {
            try Task.checkCancellation()
            return try request.perform(on: image)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
            request.cancel()
        }
    }

    static func configureComputeDevice(for request: VNRecognizeTextRequest) {
        guard request.revision == lowLatencyRevision,
              let stages = try? request.supportedComputeStageDevices else { return }
        for (stage, devices) in stages {
            let gpu = devices.first { if case .gpu = $0 { true } else { false } }
            let cpu = devices.first { if case .cpu = $0 { true } else { false } }
            if let device = gpu ?? cpu { request.setComputeDevice(device, for: stage) }
        }
    }

    // Only the worker reads the results. Vision's cancel API interrupts an in-flight request.
    private struct Request: @unchecked Sendable {
        private let request = CaptureOCR.makeTextRequest(usesLanguageCorrection: true)

        func perform(on image: CGImage) throws -> CaptureOCRResult {
            CaptureOCR.configureComputeDevice(for: request)
            try Task.checkCancellation()
            try VNImageRequestHandler(cgImage: image).perform([request])
            try Task.checkCancellation()
            let words = (request.results ?? []).enumerated().flatMap { line, observation -> [CaptureWord] in
                guard let text = observation.topCandidates(1).first else { return [] }
                return CaptureOCR.words(in: text.string, line: line, lineBox: observation.boundingBox) {
                    (try? text.boundingBox(for: $0))?.boundingBox
                }
            }
            return CaptureOCRResult(words: words)
        }

        func cancel() { request.cancel() }
    }

    static func words(in string: String, line: Int, lineBox: CGRect,
                      wordBox: (Range<String.Index>) -> CGRect?) -> [CaptureWord] {
        guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        func flipped(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let fallback = [CaptureWord(text: string, box: flipped(lineBox), line: line)]
        var ranges: [Range<String.Index>] = []
        string.enumerateSubstrings(in: string.startIndex..<string.endIndex, options: .byWords) { _, range, _, _ in
            ranges.append(range)
        }
        guard !ranges.isEmpty else { return fallback }
        var words: [CaptureWord] = []
        for index in ranges.indices {
            let range = ranges[index]
            guard let box = wordBox(range).map(flipped), !box.isEmpty, box != words.last?.box else { return fallback }
            let lower = index == 0 ? string.startIndex : range.lowerBound
            let upper = index + 1 < ranges.count ? ranges[index + 1].lowerBound : string.endIndex
            words.append(CaptureWord(text: String(string[lower..<upper]), box: box, line: line))
        }
        return words
    }
}
