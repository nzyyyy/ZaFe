import CryptoKit
import Foundation
import Testing
@testable import ZaFeKit

@Suite(.serialized)
struct WebBaselineTests {
    @Test func designReferenceMatchesBaselineHash() throws {
        let data = try Data(contentsOf: WebResources.referenceDocument)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(digest == WebResources.referenceSHA256)
    }

    @Test @MainActor func libraryMatchesReferenceForNativeColumns() async throws {
        let harness = try await WebSnapshotHarness()
        defer { harness.close() }
        let comparison = try await harness.compare(theme: .native, layout: .columns)
        #expect(comparison.passed, "\(comparison.message)")
    }

    @Test @MainActor func libraryMatchesReferenceForEveryThemeAndLayout() async throws {
        let harness = try await WebSnapshotHarness()
        defer { harness.close() }
        var failures: [String] = []
        for theme in WorkspaceTheme.allCases {
            for layout in WorkspaceLayout.allCases {
                let comparison = try await harness.compare(theme: theme, layout: layout)
                if !comparison.passed {
                    failures.append("\(theme.rawValue)/\(layout.rawValue): \(comparison.message)")
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    @Test @MainActor func quickPanelMatchesReferenceForEveryThemeAndState() async throws {
        let harness = try await WebSnapshotHarness()
        defer { harness.close() }
        var failures: [String] = []
        for theme in WorkspaceTheme.allCases {
            for detail in [false, true] {
                try await harness.reference.applyReferenceQuick(theme: theme, detail: detail)
                try await harness.product.applyProductQuick(theme: theme, detail: detail)
                try await Task.sleep(for: .milliseconds(60))
                let reference = try PixelImage(image: try await harness.reference.windowSnapshot().image)
                let candidate = try PixelImage(image: try await harness.product.windowSnapshot().image)
                let comparison = PixelComparison.compare(reference: reference, candidate: candidate)
                let label = "\(theme.rawValue)-\(detail ? "detail" : "list")"
                guard !comparison.passed else { continue }
                failures.append("\(label): \(comparison.message)")
                _ = try? SnapshotArtifacts.write(reference, name: "reference.png", in: "quick-\(label)")
                _ = try? SnapshotArtifacts.write(candidate, name: "candidate.png", in: "quick-\(label)")
                _ = try? SnapshotArtifacts.write(
                    comparison.differenceImage(reference: reference, candidate: candidate),
                    name: "difference.png", in: "quick-\(label)"
                )
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    @Test @MainActor func onePixelShiftFailsTheComparison() async throws {
        let harness = try await WebSnapshotHarness()
        defer { harness.close() }
        try await harness.prepare(theme: .native, layout: .columns)
        let reference = try PixelImage(image: try await harness.reference.windowSnapshot().image)
        let candidate = try PixelImage(image: try await harness.product.windowSnapshot().image)
        let comparison = PixelComparison.compare(reference: reference, candidate: candidate.shiftedByOnePixel())
        #expect(!comparison.passed, "候选图移动 1 像素后必须产生差异")
    }
}
