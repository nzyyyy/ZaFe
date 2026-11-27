import AppKit
import CoreImage
import Vision

@MainActor
final class CaptureImageFilters {
    private lazy var context = CIContext(options: [.cacheIntermediates: false])
    private var cache: [Int: NSImage] = [:]
    private var repairKey = CGRect.null
    private var repairImage: NSImage?

    func filtered(_ image: CGImage, mode: CaptureRedaction, strength: CGFloat) -> NSImage? {
        let amount = Int(max(1, min(100, strength)).rounded())
        let isBlur = mode == .blur
        let key = isBlur ? -amount : amount
        if let cached = cache[key] { return cached }
        let input = CIImage(cgImage: image)
        let scale = CGFloat(amount) * max(1, CGFloat(min(image.width, image.height)) / 1200)
        let filtered = isBlur ? input.clampedToExtent().applyingGaussianBlur(sigma: Double(scale))
            : input.applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: scale])
        guard let output = context.createCGImage(filtered.cropped(to: input.extent), from: input.extent) else { return nil }
        let maximumEntries = image.width * image.height > 12_000_000 ? 1 : 3
        if cache.count >= maximumEntries { cache.removeAll() }
        let result = NSImage(cgImage: output, size: input.extent.size)
        cache[key] = result
        return result
    }

    func repair(_ image: CGImage, region: CGRect, in bounds: CGRect) -> NSImage? {
        let sx = CGFloat(image.width) / bounds.width, sy = CGFloat(image.height) / bounds.height
        let rect = CGRect(x: (region.minX - bounds.minX) * sx, y: (region.minY - bounds.minY) * sy,
                          width: region.width * sx, height: region.height * sy).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        if rect == repairKey { return repairImage }
        let limit = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let reach = min(360, max(18, max(rect.width, rect.height)))
        let surrounding = rect.insetBy(dx: -reach, dy: -reach).intersection(limit)
        guard let crop = image.cropping(to: surrounding) else { return nil }
        let scale = min(1, 760 / max(surrounding.width, surrounding.height))
        let sourceWidth = max(1, Int((surrounding.width * scale).rounded()))
        let sourceHeight = max(1, Int((surrounding.height * scale).rounded()))
        let left = Int(((rect.minX - surrounding.minX) * scale).rounded())
        let top = Int(((rect.minY - surrounding.minY) * scale).rounded())
        let width = min(sourceWidth - left, max(1, Int((rect.width * scale).rounded())))
        let height = min(sourceHeight - top, max(1, Int((rect.height * scale).rounded())))
        guard let source = MarkupDocument.bitmap(width: sourceWidth, height: sourceHeight),
              let target = MarkupDocument.bitmap(width: width, height: height),
              let sourceData = source.data?.assumingMemoryBound(to: UInt8.self),
              let targetData = target.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        source.interpolationQuality = .medium
        source.draw(crop, in: CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight))
        let right = left + width, bottom = top + height
        guard left > 0 || top > 0 || right < sourceWidth || bottom < sourceHeight else { return nil }
        let strideBytes = source.bytesPerRow
        func offset(_ x: Int, _ y: Int) -> Int { y * strideBytes + x * 4 }

        var border: [(x: Int, y: Int, offset: Int)] = []
        for x in stride(from: left, to: right, by: max(1, width / 20)) {
            if top > 0 { border.append((x, top - 1, offset(x, top - 1))) }
            if bottom < sourceHeight { border.append((x, bottom, offset(x, bottom))) }
        }
        for y in stride(from: top, to: bottom, by: max(1, height / 20)) {
            if left > 0 { border.append((left - 1, y, offset(left - 1, y))) }
            if right < sourceWidth { border.append((right, y, offset(right, y))) }
        }
        var bestError = Double.infinity
        var exemplar: (dx: Int, dy: Int)?
        let stepX = max(2, min(15, width / 7)), stepY = max(2, min(15, height / 7))
        for y in stride(from: 1, to: sourceHeight - height, by: stepY) {
            for x in stride(from: 1, to: sourceWidth - width, by: stepX) {
                guard x + width <= left || x >= right || y + height <= top || y >= bottom else { continue }
                let dx = x - left, dy = y - top
                var error = 0
                for pixel in border {
                    let index = offset(pixel.x + dx, pixel.y + dy)
                    for c in 0..<3 {
                        let difference = Int(sourceData[pixel.offset + c]) - Int(sourceData[index + c])
                        error += difference * difference
                    }
                }
                let score = Double(error) / Double(max(1, border.count * 3)) + hypot(Double(dx), Double(dy)) * 0.08
                if score < bestError {
                    bestError = score
                    exemplar = (dx, dy)
                }
            }
        }
        let confidence = max(0, 1 - sqrt(bestError) / 33)
        for y in 0..<height {
            let topWeight = top > 0 ? 1 / Double((y + 1) * (y + 1)) : 0
            let bottomWeight = bottom < sourceHeight ? 1 / Double((height - y) * (height - y)) : 0
            let leftOffset = offset(max(0, left - 1), top + y)
            let rightOffset = offset(min(sourceWidth - 1, right), top + y)
            for x in 0..<width {
                let leftWeight = left > 0 ? 1 / Double((x + 1) * (x + 1)) : 0
                let rightWeight = right < sourceWidth ? 1 / Double((width - x) * (width - x)) : 0
                let total = leftWeight + rightWeight + topWeight + bottomWeight
                let topOffset = offset(left + x, max(0, top - 1))
                let bottomOffset = offset(left + x, min(sourceHeight - 1, bottom))
                let interior = min(x + 1, width - x, y + 1, height - y)
                let blend = confidence * min(1, Double(interior) / 6)
                let textureOffset = exemplar.map { offset(left + x + $0.dx, top + y + $0.dy) }
                let output = y * target.bytesPerRow + x * 4
                for channel in 0..<4 {
                    let sum = Double(sourceData[leftOffset + channel]) * leftWeight
                        + Double(sourceData[rightOffset + channel]) * rightWeight
                        + Double(sourceData[topOffset + channel]) * topWeight
                        + Double(sourceData[bottomOffset + channel]) * bottomWeight
                    let value = sum / total
                    let texture = textureOffset.map { Double(sourceData[$0 + channel]) } ?? value
                    targetData[output + channel] = UInt8(clamping: Int((value + (texture - value) * blend).rounded()))
                }
            }
        }
        guard let filled = target.makeImage() else { return nil }
        let result = NSImage(cgImage: filled, size: rect.size)
        repairKey = rect
        repairImage = result
        return result
    }
}

struct CapturePrivacyTarget: Sendable {
    let id: String
    let group: String
    let box: CGRect
    let automatic: Bool
}

enum CapturePrivacy {
    static func recognize(_ image: CGImage) async throws -> [CapturePrivacyTarget] {
        let task = Task.detached(priority: .userInitiated) { () throws -> [CapturePrivacyTarget] in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = false
            let faces = VNDetectFaceRectanglesRequest()
            let codes = VNDetectBarcodesRequest()
            codes.symbologies = [.qr]
            let squares = VNDetectRectanglesRequest()
            squares.minimumAspectRatio = 0.82
            squares.maximumAspectRatio = 1
            squares.minimumSize = 0.018
            squares.maximumObservations = 45
            let handler = VNImageRequestHandler(cgImage: image)
            try handler.perform([request])
            try Task.checkCancellation()
            for detector in [faces, codes, squares] as [VNRequest] {
                try? handler.perform([detector])
                try Task.checkCancellation()
            }
            let pattern = #"(?i)\b(?:https?://|www\.)[^\s，。]+|[\w.%+\-]+@[\w.\-]+\.[a-z]{2,}|\b(?:\d{1,3}\.){3}\d{1,3}\b|(?<!\d)(?:\+?86[ -]?)?1[3-9]\d{9}(?!\d)|(?<!\d)\+[0-9][0-9 ()\-]{7,}[0-9](?!\d)|(?<!\d)(?:\([0-9]{3,4}\)|[0-9]{3,4}[- ])[0-9]{3,4}[- ][0-9]{4}(?!\d)|@[\p{L}\p{N}_\-.]{2,}"#
            let expression = try? NSRegularExpression(pattern: pattern)
            let name = try? NSRegularExpression(pattern: #"(?i)(?:昵称|用户名|备注名|nickname|username)\s*[:：]\s*(.+)"#)
            var results: [CapturePrivacyTarget] = []
            var avatarBoxes: [CGRect] = []
            let textBoxes = (request.results ?? []).map(\.boundingBox)
            func pairedName(_ text: CGRect, beside avatar: CGRect) -> Bool {
                let leftGap = text.minX - avatar.maxX
                let rightGap = avatar.minX - text.maxX
                return (0...0.06).contains(leftGap) || (0...0.06).contains(rightGap)
                    ? abs(text.midY - avatar.maxY) < max(text.height * 1.3, avatar.height * 0.42) : false
            }
            func add(_ rawBox: CGRect, group: String, automatic: Bool) {
                let padding = max(0.001, min(rawBox.width, rawBox.height) * 0.1)
                let box = CGRect(x: rawBox.minX, y: 1 - rawBox.maxY, width: rawBox.width, height: rawBox.height)
                    .insetBy(dx: -padding, dy: -padding).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                guard !box.isNull, box.width > 0, box.height > 0 else { return }
                let id = [box.minX, box.minY, box.width, box.height].map { String(Int(($0 * 10_000).rounded())) }.joined(separator: "-")
                guard !results.contains(where: { $0.id == id }) else { return }
                results.append(CapturePrivacyTarget(id: id, group: group, box: box, automatic: automatic))
            }
            for face in faces.results ?? [] {
                let box = face.boundingBox
                let margin = min(box.width, box.height) * 0.27
                let avatar = box.insetBy(dx: -margin, dy: -margin).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                if avatar.width < 0.16, avatar.height < 0.22 { avatarBoxes.append(avatar) }
                add(avatar, group: avatarGroup(image, avatar), automatic: true)
            }
            for square in squares.results ?? [] {
                let box = square.boundingBox
                guard box.width < 0.14, box.height < 0.20, !avatarBoxes.contains(where: { $0.intersects(box) }) else { continue }
                // shortcut: unlabelled avatars and names use chat-row geometry, expand with a labelled model when fixture coverage warrants it.
                let looksLikeAvatar = textBoxes.contains { pairedName($0, beside: box) } && !textBoxes.contains { $0.intersects(box) }
                if looksLikeAvatar { avatarBoxes.append(box) }
                add(box, group: avatarGroup(image, box), automatic: looksLikeAvatar)
            }
            for code in codes.results ?? [] {
                add(code.boundingBox, group: "qr:" + (code.payloadStringValue ?? code.uuid.uuidString), automatic: true)
            }
            for observation in request.results ?? [] {
                guard let candidate = observation.topCandidates(1).first else { continue }
                let string = candidate.string
                let range = NSRange(string.startIndex..., in: string)
                var matches = expression?.matches(in: string, range: range).map { $0.range } ?? []
                if let match = name?.firstMatch(in: string, range: range) { matches.append(match.range(at: 1)) }
                if matches.isEmpty, string.count <= 26, avatarBoxes.contains(where: { pairedName(observation.boundingBox, beside: $0) }) {
                    matches.append(range)
                }
                for match in matches {
                    guard let substring = Range(match, in: string),
                          let region = try? candidate.boundingBox(for: substring) else { continue }
                    add(region.boundingBox, group: "text:" + String(string[substring]).lowercased(), automatic: true)
                }
                for word in string.split(whereSeparator: { $0.isWhitespace }) {
                    let wordRange = word.startIndex..<word.endIndex
                    let range = NSRange(wordRange, in: string)
                    guard !matches.contains(where: { NSIntersectionRange(range, $0).length > 0 }),
                          let region = try? candidate.boundingBox(for: wordRange) else { continue }
                    add(region.boundingBox, group: "text:" + word.lowercased(), automatic: false)
                }
            }
            return results.sorted { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
        }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    private static func avatarGroup(_ image: CGImage, _ box: CGRect) -> String {
        let rect = CGRect(x: box.minX * CGFloat(image.width), y: (1 - box.maxY) * CGFloat(image.height),
                          width: box.width * CGFloat(image.width), height: box.height * CGFloat(image.height)).integral
        guard let image = image.cropping(to: rect),
              let sample = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = sample.data?.assumingMemoryBound(to: UInt8.self) else { return "image:" + NSStringFromRect(box) }
        sample.interpolationQuality = .medium
        sample.draw(image, in: CGRect(x: 0, y: 0, width: 4, height: 4))
        var values = ""
        for i in 0..<16 {
            let p = i * 4
            let key = (data[p] >> 6) << 4 | (data[p + 1] >> 6) << 2 | data[p + 2] >> 6
            values += String(key, radix: 16) + "."
        }
        return "image:" + values
    }
}
