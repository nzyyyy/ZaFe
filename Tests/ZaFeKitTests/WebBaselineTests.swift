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
            ("trash", "trash", "", 8, []),
            ("trash-checked", "trash", "", 8, [8])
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
        for enabled in [false, true] {
            let comparison = harness.compare(try await harness.capture(modelEnabled: enabled), label: "engines-native-\(enabled)")
            #expect(comparison.passed, "\(comparison.message)")
        }
    }

    @Test @MainActor func settingsTabsMatchReference() async throws {
        let harness = try await WebSnapshotHarness(page: .settings)
        defer { harness.close() }
        // “剪贴板历史”的首行在产品中显示真实授权状态，其余规则逐行比较。
        let tabs = [
            ("general", [".window"]),
            ("history", (2...5).map { ".setting-group .form-row:nth-child(\($0))" }),
            ("capture", [".window"]),
            ("translate", [".window"]),
            ("appearance", [".window"])
        ]
        for (tab, regions) in tabs {
            for (index, region) in regions.enumerated() {
                let label = "settings-\(tab)-\(index)"
                let comparison = harness.compare(try await harness.capture(settingsTab: tab, region: region), label: label)
                #expect(comparison.passed, "\(label): \(comparison.message)")
            }
        }
    }

    @Test @MainActor func previewsTheSameImageAsTheReference() async throws {
        let harness = try await WebSnapshotHarness(page: .preview)
        defer { harness.close() }
        var unscaled: PixelImage?
        for zoom in [100, 120] {
            let images = try await harness.capture(region: ".preview-body", previewZoom: zoom)
            let comparison = harness.compare(images, label: "preview-image-\(zoom)")
            #expect(comparison.passed, "\(comparison.message)")
            if let unscaled {
                #expect(!PixelComparison.compare(reference: unscaled, candidate: images.product).passed)
            } else { unscaled = images.product }
        }
    }

    @Test @MainActor func translationRendersFixedSingleMultiPendingFailureAndPermissionStates() async throws {
        let harness = try await WebSnapshotHarness(page: .translation)
        defer { harness.close() }
        let apple: [String: Any] = ["id": "apple", "title": "Apple 翻译", "tag": "A", "available": true]
        let youdao: [String: Any] = ["id": "youdao", "title": "有道词典", "tag": "有", "available": true]
        try await harness.translationState("single", engines: [apple])
        try await harness.translationState("multiple", engines: [apple, youdao])
        try await harness.translationState("pending", engines: [
            apple.merging(["state": "running", "run": "pending", "expanded": true]) { _, new in new }
        ])
        try await harness.translationState("failure", engines: [
            apple.merging(["state": "failure", "run": "error", "expanded": true, "failure": "暂时无法连接到翻译引擎。"]) { _, new in new }
        ])
        try await harness.translationState("permission", engines: [], issue: "accessibility")
    }

    @Test @MainActor func libraryAndQuickUpdatesRetainRowsScrollAndEditing() async throws {
        for page in [WebSnapshotHarness.Page.library, .quick] {
            let harness = try await WebSnapshotHarness(page: page)
            defer { harness.close() }
            try await harness.verifyIncrementalListUpdates()
            try await harness.verifySelectionPixelParity()
        }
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
