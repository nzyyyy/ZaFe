import AppKit
import CoreGraphics
import Foundation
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

enum SnapshotArtifacts {
    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("zafe-web-baseline", isDirectory: true)
    }

    static func write(_ image: PixelImage, name: String, in folder: String) throws -> URL {
        let directory = directory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try image.pngData().write(to: url)
        return url
    }
}

/// 仅快照测试使用：加载设计稿原稿，并把它固定到可控背景与整数布局。
@MainActor
extension WebWorkspaceHost {
    func loadReferenceDocument() async throws {
        let reference = WebResources.referenceDocument
        try await load(reference, allowingReadAccessTo: reference.deletingLastPathComponent())
    }

    func applyReferenceState(theme: WorkspaceTheme, layout: WorkspaceLayout) async throws {
        try await evaluateAsync("""
        if (typeof render !== 'function') throw new Error('renderer is not ready');
        state.page = 'library';
        state.theme = '\(theme.rawValue)';
        state.layout = '\(layout.rawValue)';
        state.filter = 'all';
        state.query = '';
        state.selection = 1;
        state.multi = [];
        state.clipboard = 'ready';
        document.activeElement?.blur?.();
        render();
        document.querySelectorAll('.rows,.detail-content,.form-area,.translate-main').forEach(element => {
          element.scrollTop = 0;
          element.scrollLeft = 0;
        });
        let desktop = document.querySelector('.desktop');
        if (desktop) desktop.style.background = '#495478';
        let fixtureStyle = document.getElementById('zafe-reference-fixture');
        if (!fixtureStyle) {
          fixtureStyle = document.createElement('style');
          fixtureStyle.id = 'zafe-reference-fixture';
          fixtureStyle.textContent = `
            .studio-head, .studio-side, .stage-caption, .stage-note, .menubar { display: none !important; }
            .shell { display: block !important; }
            .stage-wrap { padding: 0 !important; }
            .desktop { min-height: 100vh !important; height: 100vh !important; border: 0 !important; border-radius: 0 !important; box-shadow: none !important; }
          `;
          document.head.appendChild(fixtureStyle);
        }
        let backdropStyle = document.getElementById('zafe-snapshot-backdrop');
        if (!backdropStyle) {
          backdropStyle = document.createElement('style');
          backdropStyle.id = 'zafe-snapshot-backdrop';
          backdropStyle.textContent = '.desktop::before,.desktop::after{content:none!important}';
          document.head.appendChild(backdropStyle);
        }
        await Promise.race([
          document.fonts.ready,
          new Promise(resolve => setTimeout(resolve, 200))
        ]);
        return true;
        """)
    }

    func applySnapshotBackdrop(_ color: String) async throws {
        try await evaluateAsync("document.body.style.background = '\(color)';")
    }

    func applyReferenceQuick(theme: WorkspaceTheme, detail: Bool = false) async throws {
        try await applyReferenceState(theme: theme, layout: .columns)
        try await evaluateAsync("""
        state.page = 'quick';
        state.quickFilter = 'all';
        state.quickQuery = '';
        state.quickSelection = 1;
        state.quickDetail = \(detail ? "true" : "false");
        state.quickAppearance = false;
        state.pinned = false;
        state.transparency = 65;
        state.reduceTransparency = false;
        state.clipboard = 'ready';
        state.preferences.hotkey = '⌃⌥Space';
        document.activeElement?.blur?.();
        render();
        document.querySelectorAll('.rows,.detail-content,.form-area,.translate-main').forEach(element => {
          element.scrollTop = 0;
          element.scrollLeft = 0;
        });
        await Promise.race([
          document.fonts.ready,
          new Promise(resolve => setTimeout(resolve, 200))
        ]);
        return true;
        """)
    }

    func applyReferenceLibraryState(theme: WorkspaceTheme, script: String) async throws {
        try await applyReferenceState(theme: theme, layout: .columns)
        try await evaluateAsync("""
        \(script)
        document.activeElement?.blur?.();
        render();
        document.querySelectorAll('.rows,.detail-content').forEach(element => {
          element.scrollTop = 0;
          element.scrollLeft = 0;
        });
        await Promise.race([
          document.fonts.ready,
          new Promise(resolve => setTimeout(resolve, 200))
        ]);
        return true;
        """)
    }

    func applyProductLibraryState(theme: WorkspaceTheme, script: String) async throws {
        try await applyAppearance(theme: theme, layout: .columns)
        try await evaluateAsync("""
        const view = window.ZaFeViews;
        \(script)
        document.documentElement.dataset.theme = view.state.theme;
        view.render();
        document.body.style.background = '\(WebSnapshotHarness.backdrop)';
        await Promise.race([
          document.fonts.ready,
          new Promise(resolve => setTimeout(resolve, 200))
        ]);
        return true;
        """)
    }

    func applyProductQuick(theme: WorkspaceTheme, detail: Bool = false) async throws {
        try await evaluateAsync("""
        const view = window.ZaFeViews;
        view.setDataSource('fixture');
        view.setState({
          theme: '\(theme.rawValue)', layout: 'columns', quickFilter: 'all', quickQuery: '',
          quickSelection: 1, quickDetail: \(detail ? "true" : "false"), quickAppearance: false, pinned: false,
          transparency: 65, reduceTransparency: false, clipboard: 'ready', hotkey: '⌃⌥Space'
        });
        document.documentElement.dataset.theme = view.state.theme;
        document.getElementById('app').innerHTML = view.renderQuick();
        // The production quick panel web view is 466×590; give the fixture a definite
        // height so the percentage-based quick window resolves like it does in the panel.
        document.getElementById('app').style.height = '590px';
        document.body.style.background = '\(WebSnapshotHarness.backdrop)';
        await Promise.race([
          document.fonts.ready,
          new Promise(resolve => setTimeout(resolve, 200))
        ]);
        return true;
        """)
    }
}

@MainActor
final class WebSnapshotHarness {
    /// 固定背景样例：两边的半透明窗口都合成在同一颜色上。
    static let backdrop = "#495478"

    let reference: WebWorkspaceHost
    let product: WebWorkspaceHost

    init() async throws {
        _ = NSApplication.shared
        reference = WebWorkspaceHost(frame: NSRect(x: 0, y: 0, width: 1500, height: 1000), attachesWindow: true)
        product = WebWorkspaceHost(frame: NSRect(x: 0, y: 0, width: 1200, height: 800), attachesWindow: true)
        try await reference.loadReferenceDocument()
        try await product.loadProduct()
    }

    func close() {
        reference.close()
        product.close()
    }

    func prepare(theme: WorkspaceTheme, layout: WorkspaceLayout) async throws {
        try await reference.applyReferenceState(theme: theme, layout: layout)
        try await product.applySnapshotBackdrop(Self.backdrop)
        try await product.applyAppearance(theme: theme, layout: layout)
        try await Task.sleep(for: .milliseconds(60))
    }

    func compare(theme: WorkspaceTheme, layout: WorkspaceLayout) async throws -> PixelComparison {
        try await prepare(theme: theme, layout: layout)

        let referenceSnapshot = try await reference.windowSnapshot()
        let productSnapshot = try await product.windowSnapshot()
        let referenceImage = try PixelImage(image: referenceSnapshot.image)
        let productImage = try PixelImage(image: productSnapshot.image)
        let comparison = PixelComparison.compare(reference: referenceImage, candidate: productImage)

        if !comparison.passed {
            let folder = "\(theme.rawValue)-\(layout.rawValue)"
            _ = try? SnapshotArtifacts.write(referenceImage, name: "reference.png", in: folder)
            _ = try? SnapshotArtifacts.write(productImage, name: "candidate.png", in: folder)
            _ = try? SnapshotArtifacts.write(
                comparison.differenceImage(reference: referenceImage, candidate: productImage),
                name: "difference.png", in: folder
            )
        }
        return comparison
    }
}
