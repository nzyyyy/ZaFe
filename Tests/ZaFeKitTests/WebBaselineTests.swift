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

    @Test @MainActor func libraryStatesMatchReference() async throws {
        let harness = try await WebSnapshotHarness()
        defer { harness.close() }
        let states = [
            ("search", "state.query='release'; state.selection=3; state.multi=[];",
             "view.setState({ query: 'release', selection: 3, multi: [] });"),
            ("empty", "state.query='zzzzz'; state.selection=999; state.multi=[];",
             "view.setState({ query: 'zzzzz', selection: 999, multi: [] });"),
            ("multi", "state.multi=[1,3]; state.selection=1;", "view.setState({ multi: [1,3], selection: 1 });"),
            ("trash", "state.filter='trash'; state.selection=8; state.multi=[8];",
             "view.setState({ filter: 'trash', selection: 8, multi: [8] });")
        ]
        var failures: [String] = []
        for (name, referenceScript, productScript) in states {
            try await harness.reference.applyReferenceLibraryState(theme: .native, script: referenceScript)
            try await harness.product.applyProductLibraryState(theme: .native, script: productScript)
            try await Task.sleep(for: .milliseconds(60))
            let reference = try PixelImage(image: try await harness.reference.windowSnapshot().image)
            let candidate = try PixelImage(image: try await harness.product.windowSnapshot().image)
            let comparison = PixelComparison.compare(reference: reference, candidate: candidate)
            guard !comparison.passed else { continue }
            failures.append("\(name): \(comparison.message)")
            _ = try? SnapshotArtifacts.write(reference, name: "reference.png", in: "library-\(name)")
            _ = try? SnapshotArtifacts.write(candidate, name: "candidate.png", in: "library-\(name)")
            _ = try? SnapshotArtifacts.write(
                comparison.differenceImage(reference: reference, candidate: candidate),
                name: "difference.png", in: "library-\(name)"
            )
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    @Test @MainActor func engineWindowMatchesReference() async throws {
        let reference = WebWorkspaceHost(frame: NSRect(x: 0, y: 0, width: 1500, height: 1000), attachesWindow: true)
        let product = WebWorkspaceHost(frame: NSRect(x: 0, y: 0, width: 760, height: 520), attachesWindow: true)
        defer { reference.close(); product.close() }
        try await reference.loadReferenceDocument()
        try await product.loadProduct()
        try await reference.applyReferenceState(theme: .native, layout: .columns)
        try await reference.evaluateAsync("""
        state.page = 'engines';
        state.theme = 'native';
        state.chosenEngine = 'model';
        const modelEntry = state.engines.find(engine => engine.id === 'model');
        if (modelEntry) modelEntry.enabled = false;
        document.activeElement?.blur?.();
        const noAnimation = document.createElement('style');
        noAnimation.textContent = '.window,.pin{animation:none!important}.titlebar .traffic{display:flex!important}';
        document.head.appendChild(noAnimation);
        render();
        await Promise.race([
          document.fonts.ready,
          new Promise(resolve => setTimeout(resolve, 200))
        ]);
        return true;
        """)
        try await product.evaluateAsync("""
        const view = window.ZaFeViews;
        const noAnimation = document.createElement('style');
        noAnimation.textContent = '.window,.pin{animation:none!important}.titlebar .traffic{display:flex!important}';
        document.head.appendChild(noAnimation);
        view.setDataSource('fixture');
        view.setState({
          theme: 'native', enginesSelected: 'model',
          engines: [
            { id: 'apple', title: 'Apple 翻译', tag: 'A', engine: 'apple', enabled: true, isModel: false, official: false, configured: true, canMoveUp: false, canMoveDown: true, status: '设备端' },
            { id: 'youdao', title: '有道词典', tag: '有', engine: 'youdao', enabled: true, isModel: false, official: false, configured: false, canMoveUp: true, canMoveDown: true, status: '免密钥' },
            { id: 'deepl', title: 'DeepL', tag: 'D', engine: 'deepL', enabled: true, isModel: false, official: false, configured: false, canMoveUp: true, canMoveDown: true, status: '免密钥' },
            { id: 'model', title: '本地演示模型', tag: 'AI', engine: 'online', enabled: false, isModel: true, protocolName: 'OpenAI Chat Completions', address: 'https://example.invalid/v1', model: 'sample-model', official: false, configured: true, canMoveUp: true, canMoveDown: false, status: 'OpenAI Chat Completions' }
          ]
        });
        document.documentElement.classList.add('engines-mode');
        document.documentElement.dataset.theme = 'native';
        document.documentElement.style.overflow = 'hidden';
        document.body.style.overflow = 'hidden';
        document.body.style.background = '#495478';
        document.getElementById('app').innerHTML = view.renderEngines();
        const engineWindow = document.querySelector('.engine-window');
        if (engineWindow) engineWindow.style.height = '520px';
        await Promise.race([
          document.fonts.ready,
          new Promise(resolve => setTimeout(resolve, 200))
        ]);
        return true;
        """)
        // Let the prototype's 0.17s window appearance animation settle on both sides.
        try await Task.sleep(for: .milliseconds(300))
        let referenceImage = try PixelImage(image: try await reference.windowSnapshot().image)
        let productImage = try PixelImage(image: try await product.windowSnapshot().image)
        let comparison = PixelComparison.compare(reference: referenceImage, candidate: productImage)
        if !comparison.passed {
            _ = try? SnapshotArtifacts.write(referenceImage, name: "reference.png", in: "engines-native")
            _ = try? SnapshotArtifacts.write(productImage, name: "candidate.png", in: "engines-native")
            _ = try? SnapshotArtifacts.write(
                comparison.differenceImage(reference: referenceImage, candidate: productImage),
                name: "difference.png", in: "engines-native"
            )
        }
        #expect(comparison.passed, "\(comparison.message)")
    }

    @Test @MainActor func settingsGeneralMatchesReference() async throws {
        let reference = WebWorkspaceHost(frame: NSRect(x: 0, y: 0, width: 1500, height: 1000), attachesWindow: true)
        let product = WebWorkspaceHost(frame: NSRect(x: 0, y: 0, width: 760, height: 548), attachesWindow: true)
        defer { reference.close(); product.close() }
        try await reference.loadReferenceDocument()
        try await product.loadProduct()
        try await reference.applyReferenceState(theme: .native, layout: .columns)
        try await reference.evaluateAsync("""
        state.page = 'settings';
        state.settingsTab = 'general';
        state.preferences.login = false;
        state.preferences.hotkey = '⌃⌥Space';
        state.clipboard = 'ready';
        document.activeElement?.blur?.();
        const noAnimation = document.createElement('style');
        noAnimation.textContent = '.window,.pin{animation:none!important}.titlebar .traffic{display:flex!important}';
        document.head.appendChild(noAnimation);
        render();
        await Promise.race([
          document.fonts.ready,
          new Promise(resolve => setTimeout(resolve, 200))
        ]);
        return true;
        """)
        try await product.evaluateAsync("""
        const view = window.ZaFeViews;
        const noAnimation = document.createElement('style');
        noAnimation.textContent = '.window,.pin{animation:none!important}.titlebar .traffic{display:flex!important}';
        document.head.appendChild(noAnimation);
        view.setDataSource('fixture');
        view.setState({
          theme: 'native', settingsTab: 'general', loginEnabled: false,
          hotkeys: [{ action: 1, label: '⌃⌥Space' }],
          clipboard: 'ready', historyDays: 30, historyCount: 1000, historyMegabytes: 1000,
          loginNeedsApproval: false, loginError: null, notice: null, recordingHotKey: null,
          layout: 'columns', transparency: 65, reduceTransparency: false
        });
        document.documentElement.classList.add('settings-mode');
        document.documentElement.dataset.theme = 'native';
        document.documentElement.style.overflow = 'hidden';
        document.body.style.overflow = 'hidden';
        document.body.style.background = '#495478';
        document.getElementById('app').innerHTML = view.renderSettings();
        const settingsWindow = document.querySelector('.set-window');
        if (settingsWindow) settingsWindow.style.height = '548px';
        await Promise.race([
          document.fonts.ready,
          new Promise(resolve => setTimeout(resolve, 200))
        ]);
        return true;
        """)
        try await Task.sleep(for: .milliseconds(300))
        let referenceImage = try PixelImage(image: try await reference.windowSnapshot().image)
        let productImage = try PixelImage(image: try await product.windowSnapshot().image)
        let comparison = PixelComparison.compare(reference: referenceImage, candidate: productImage)
        if !comparison.passed {
            _ = try? SnapshotArtifacts.write(referenceImage, name: "reference.png", in: "settings-general")
            _ = try? SnapshotArtifacts.write(productImage, name: "candidate.png", in: "settings-general")
            _ = try? SnapshotArtifacts.write(
                comparison.differenceImage(reference: referenceImage, candidate: productImage),
                name: "difference.png", in: "settings-general"
            )
        }
        #expect(comparison.passed, "\(comparison.message)")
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
