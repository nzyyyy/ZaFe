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

    @Test @MainActor func libraryMatchesReferenceForEveryThemeAndLayout() async throws {
        let harness = try await WebSnapshotHarness(page: .library)
        defer { harness.close() }
        for theme in WorkspaceTheme.allCases {
            for layout in WorkspaceLayout.allCases {
                let images = try await harness.capture(theme: theme, layout: layout)
                let label = "library-" + theme.rawValue + "-" + layout.rawValue
                let comparison = harness.compare(images, label: label)
                #expect(comparison.passed, "\(label): \(comparison.message)")
            }
        }
    }

    @Test @MainActor func quickPanelMatchesReferenceForEveryThemeAndState() async throws {
        let harness = try await WebSnapshotHarness(page: .quick)
        defer { harness.close() }
        for theme in WorkspaceTheme.allCases {
            for detail in [false, true] {
                let images = try await harness.capture(theme: theme, detail: detail)
                let label = "quick-" + theme.rawValue + (detail ? "-detail" : "-list")
                let comparison = harness.compare(images, label: label)
                #expect(comparison.passed, "\(label): \(comparison.message)")
            }
        }
    }

    @Test @MainActor func libraryStatesMatchReference() async throws {
        let harness = try await WebSnapshotHarness(page: .library)
        defer { harness.close() }
        let states = [
            ("search", "all", "release", 3, []),
            ("empty", "all", "zzzzz", 999, []),
            ("multi", "all", "", 5, [5, 3]),
            ("trash", "trash", "", 8, [])
        ]
        for (name, filter, query, selection, multi) in states {
            let images = try await harness.capture(filter: filter, query: query, selection: selection, multi: multi)
            let comparison = harness.compare(images, label: "library-" + name)
            #expect(comparison.passed, "\(name): \(comparison.message)")
        }
    }

    @Test @MainActor func engineWindowMatchesReference() async throws {
        let harness = try await WebSnapshotHarness(page: .engines)
        defer { harness.close() }
        let comparison = harness.compare(try await harness.capture(), label: "engines-native")
        #expect(comparison.passed, "\(comparison.message)")
    }

    @Test @MainActor func settingsGeneralMatchesReference() async throws {
        let harness = try await WebSnapshotHarness(page: .settings)
        defer { harness.close() }
        let comparison = harness.compare(try await harness.capture(), label: "settings-general")
        #expect(comparison.passed, "\(comparison.message)")
    }

    @Test @MainActor func onePixelShiftFailsTheComparison() async throws {
        let harness = try await WebSnapshotHarness(page: .library)
        defer { harness.close() }
        let images = try await harness.capture()
        let positive = harness.compare(images, label: "negative-control-unshifted")
        try #require(positive.passed, "\(positive.message)")
        let comparison = PixelComparison.compare(reference: images.reference, candidate: images.product.shiftedByOnePixel())
        #expect(!comparison.passed, "候选图移动 1 像素后必须产生差异")
    }
}
