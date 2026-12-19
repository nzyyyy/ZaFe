import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import ZaFeKit


/// 统一的 sRGB 8-bit RGBA 位图，用于逐像素比较。
struct PixelImage {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let data: Data

    init(image: NSImage) throws {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw SnapshotError.invalidImage
        }
        let width = source.width
        let height = source.height
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw SnapshotError.contextCreationFailed
        }
        context.interpolationQuality = .none
        context.draw(source, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        guard let output = context.makeImage(),
              let provider = output.dataProvider,
              let cfData = provider.data else {
            throw SnapshotError.contextCreationFailed
        }
        self.width = width
        self.height = height
        self.bytesPerRow = output.bytesPerRow
        self.data = cfData as Data
    }

    init(width: Int, height: Int, bytesPerRow: Int, data: Data) {
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.data = data
    }

    /// 负对照：把整张图向右移动 1 个设备像素，用于确认比较器能发现 1 像素回归。
    func shiftedByOnePixel() -> PixelImage {
        var bytes = Data(count: bytesPerRow * height)
        bytes.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { source in
                for y in 0..<height {
                    let row = y * bytesPerRow
                    for x in 0..<width {
                        let sourceIndex = row + max(0, x - 1) * 4
                        let destinationIndex = row + x * 4
                        output[destinationIndex] = source[sourceIndex]
                        output[destinationIndex + 1] = source[sourceIndex + 1]
                        output[destinationIndex + 2] = source[sourceIndex + 2]
                        output[destinationIndex + 3] = source[sourceIndex + 3]
                    }
                }
            }
        }
        return PixelImage(width: width, height: height, bytesPerRow: bytesPerRow, data: bytes)
    }

    func pngData() throws -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: bytesPerRow, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else {
            throw SnapshotError.invalidImage
        }
        let representation = NSBitmapImageRep(cgImage: image)
        guard let png = representation.representation(using: .png, properties: [:]) else {
            throw SnapshotError.pngEncodingFailed
        }
        return png
    }
}

enum SnapshotError: Error {
    case invalidImage
    case contextCreationFailed
    case pngEncodingFailed
}

struct PixelComparison {
    let differenceCount: Int
    let totalPixels: Int
    let firstDifference: (x: Int, y: Int)?
    let differenceBounds: (minX: Int, minY: Int, maxX: Int, maxY: Int)?
    let message: String

    var passed: Bool { differenceCount == 0 }

    static func compare(reference: PixelImage, candidate: PixelImage) -> PixelComparison {
        guard reference.width == candidate.width, reference.height == candidate.height else {
            return PixelComparison(
                differenceCount: .max, totalPixels: 0, firstDifference: nil, differenceBounds: nil,
                message: "尺寸不一致：\(reference.width)x\(reference.height) vs \(candidate.width)x\(candidate.height)"
            )
        }
        guard reference.bytesPerRow == candidate.bytesPerRow else {
            return PixelComparison(
                differenceCount: .max, totalPixels: reference.width * reference.height, firstDifference: nil, differenceBounds: nil,
                message: "行宽不一致：\(reference.bytesPerRow) vs \(candidate.bytesPerRow)"
            )
        }

        var count = 0
        var first: (x: Int, y: Int)?
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        reference.data.withUnsafeBytes { referenceBytes in
            candidate.data.withUnsafeBytes { candidateBytes in
                for y in 0..<reference.height {
                    let row = y * reference.bytesPerRow
                    for x in 0..<reference.width {
                        let index = row + x * 4
                        let differs = referenceBytes[index] != candidateBytes[index]
                            || referenceBytes[index + 1] != candidateBytes[index + 1]
                            || referenceBytes[index + 2] != candidateBytes[index + 2]
                            || referenceBytes[index + 3] != candidateBytes[index + 3]
                        if differs {
                            count += 1
                            if first == nil { first = (x, y) }
                            minX = min(minX, x); minY = min(minY, y)
                            maxX = max(maxX, x); maxY = max(maxY, y)
                        }
                    }
                }
            }
        }

        let total = reference.width * reference.height
        let bounds = maxX >= 0 ? (minX, minY, maxX, maxY) : nil
        let message = count == 0
            ? "0 差异像素（\(reference.width)x\(reference.height)）"
            : "\(count)/\(total) 差异像素，首个差异 \(first.map { "x=\($0.x) y=\($0.y)" } ?? "未知")，区域 \(bounds.map { "x=\($0.0)...\($0.2) y=\($0.1)...\($0.3)" } ?? "无")"
        return PixelComparison(differenceCount: count, totalPixels: total, firstDifference: first, differenceBounds: bounds, message: message)
    }

    func differenceImage(reference: PixelImage, candidate: PixelImage) -> PixelImage {
        guard reference.width == candidate.width,
              reference.height == candidate.height,
              reference.bytesPerRow == candidate.bytesPerRow else {
            return reference
        }
        var bytes = Data(count: reference.bytesPerRow * reference.height)
        bytes.withUnsafeMutableBytes { output in
            reference.data.withUnsafeBytes { referenceBytes in
                candidate.data.withUnsafeBytes { candidateBytes in
                    for y in 0..<reference.height {
                        let row = y * reference.bytesPerRow
                        for x in 0..<reference.width {
                            let index = row + x * 4
                            let differs = referenceBytes[index] != candidateBytes[index]
                                || referenceBytes[index + 1] != candidateBytes[index + 1]
                                || referenceBytes[index + 2] != candidateBytes[index + 2]
                                || referenceBytes[index + 3] != candidateBytes[index + 3]
                            if differs {
                                output[index] = 255
                                output[index + 1] = 0
                                output[index + 2] = 0
                                output[index + 3] = 255
                            } else {
                                let gray = referenceBytes[index]
                                output[index] = gray
                                output[index + 1] = gray
                                output[index + 2] = gray
                                output[index + 3] = 255
                            }
                        }
                    }
                }
            }
        }
        return PixelImage(width: reference.width, height: reference.height,
                          bytesPerRow: reference.bytesPerRow, data: bytes)
    }
}

@MainActor
struct SnapshotTests {
    @Test func onePixelShiftFailsTheComparison() throws {
        let image = PixelImage(width: 2, height: 1, bytesPerRow: 8, data: Data([0, 0, 0, 255, 255, 255, 255, 255]))
        #expect(PixelComparison.compare(reference: image, candidate: image).passed)
        let shifted = image.shiftedByOnePixel()
        let diff = PixelComparison.compare(reference: image, candidate: shifted)
        #expect(diff.differenceCount == image.height)
        #expect(diff.differenceBounds?.maxX == 1)
        #expect(try !diff.differenceImage(reference: image, candidate: shifted).pngData().isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZAFE_REFERENCE"] != nil))
    func compareHistoricalSnapshots() throws {
        let reference = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["ZAFE_REFERENCE"]))
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/m6")
        for (index, expected) in [14, 24, 29, 30, 7].enumerated() {
            let folder = "m\(index + 1)-compare"
            let files = try FileManager.default.contentsOfDirectory(at: reference.appendingPathComponent(folder),
                                                                     includingPropertiesForKeys: nil)
            let web = files.filter { $0.lastPathComponent.hasSuffix("-web.png") }
            try #require(web.count == expected)
            for file in web {
                let prefix = output.appendingPathComponent(folder)
                    .appendingPathComponent(String(file.lastPathComponent.dropLast(8)))
                let old = try PixelImage(image: #require(NSImage(contentsOf: file)))
                let new = try PixelImage(image: #require(NSImage(contentsOfFile: prefix.path + "-native.png")))
                let diff = PixelComparison.compare(reference: old, candidate: new)
                try #require(diff.totalPixels > 0, "\(prefix.path) \(diff.message)")
                try diff.differenceImage(reference: old, candidate: new).pngData()
                    .write(to: URL(fileURLWithPath: prefix.path + "-diff.png"))
                print("M6DIFF", folder, prefix.lastPathComponent, diff.message)
            }
        }
    }
}
