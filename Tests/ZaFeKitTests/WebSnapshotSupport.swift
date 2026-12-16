import AppKit
import CoreGraphics
import Foundation
import Testing
import WebKit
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

/// 原稿的页面以固定数据渲染。候选使用实际产品窗口和 Swift 快照入口。
@MainActor
final class WebSnapshotHarness {
    enum Page: String {
        case library, quick, settings, engines, preview, translation

        var selector: String {
            switch self {
            case .library: ".library-window"
            case .quick: ".quick-window"
            case .settings: ".set-window"
            case .engines: ".engine-window"
            case .preview: ".preview-window"
            case .translation: ".translate-window"
            }
        }

        var snapshotMethod: String {
            switch self {
            case .library: "applySnapshot"
            case .quick: "applyQuickSnapshot"
            case .settings: "applySettingsSnapshot"
            case .engines: "applyEnginesSnapshot"
            case .preview: "applyPreviewSnapshot"
            case .translation: "applyTranslationSnapshot"
            }
        }

        var snapshotReady: String {
            switch self {
            case .library, .quick: "window.ZaFeViews?.live.initialized"
            case .settings: "window.ZaFeViews?.state.settingsInitialized"
            case .engines: "!!document.querySelector('.engine-grid')"
            case .preview: "document.querySelector('.preview-image')?.naturalWidth > 0"
            case .translation: "window.ZaFeViews?.state.translationInitialized"
            }
        }
    }

    private let page: Page
    private let reference: WebWorkspaceHost
    private let product: WKWebView
    private let closeProduct: () -> Void
    private var previewData: Data?

    init(page: Page) async throws {
        self.page = page
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ZaFePixels-" + UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        let pasteboard = NSPasteboard(name: .init(root.lastPathComponent))
        let settings = AppSettings(defaults: defaults)
        // 不让系统登录项等外部状态决定视觉基准的输入。
        let store = try LibraryStore(directory: root, settings: settings, inMemory: true)
        let controller = AppController(store: store, settings: settings, pasteboard: pasteboard)
        controller.clipboard.stop()
        let window: NSWindow
        let closeWindow: () -> Void
        switch page {
        case .library:
            let product = WebLibraryController(controller: controller)
            product.show()
            window = product.window
            closeWindow = { product.close() }
        case .quick:
            let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
            controller.toggleQuickPanel()
            window = try #require(NSApp.windows.first {
                $0 is QuickPanel && !existing.contains(ObjectIdentifier($0))
            })
            closeWindow = {}
        case .settings:
            let product = WebSettingsController(controller: controller)
            product.show()
            window = product.window
            closeWindow = { product.close() }
        case .engines:
            let product = WebEnginesController(controller: controller)
            product.show()
            window = product.window
            closeWindow = { product.close() }
        case .preview:
            let graphics = try #require(MarkupDocument.bitmap(width: 96, height: 64))
            graphics.setFillColor(red: 0.2, green: 0.7, blue: 0.6, alpha: 1)
            graphics.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
            graphics.setFillColor(red: 0.3, green: 0.4, blue: 0.8, alpha: 1)
            graphics.fill(CGRect(x: 48, y: 0, width: 48, height: 64))
            let bitmap = NSBitmapImageRep(cgImage: try #require(graphics.makeImage()))
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            previewData = png
            let note = try #require(store.newNote())
            let image = try store.addNoteAttachment(to: note, data: png, originalName: "预览样片.png")
            try #require(store.updateNote(note, document: NoteDocument(blocks: [.image(image)])))
            let product = WebPreviewController(store: store, settings: settings)
            product.show(record: note, image: image)
            window = product.window
            closeWindow = { product.close() }
        case .translation:
            let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
            controller.translation.open(.input, from: nil, menuAnchor: nil)
            window = try #require(NSApp.windows.first {
                $0.title == "ZaFe 翻译" && !existing.contains(ObjectIdentifier($0))
            })
            closeWindow = {}
        }
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        let cleanup = {
            closeWindow()
            controller.stop()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let reference = WebWorkspaceHost(frame: NSRect(x: 0, y: 0, width: 1500, height: 1000), attachesWindow: true)
        do {
            product = try #require(Self.webView(in: window.contentView))
            self.reference = reference
            closeProduct = cleanup
            let url = WebResources.referenceDocument
            try await reference.load(url, allowingReadAccessTo: url.deletingLastPathComponent())
            let deadline = ContinuousClock.now + .seconds(15)
            let readiness = "window.ZAFE_READY === true && !!document.querySelector('\(page.selector)') && \(page.snapshotReady)"
            while ContinuousClock.now < deadline {
                if (try? await product.evaluateJavaScript(readiness)) as? Bool == true {
                    break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            let ready = try await product.evaluateJavaScript(readiness)
            try #require(ready as? Bool == true)
            // 两边冻结相同的动画。原稿移除预览舞台，系统标题栏用真实窗口边界裁掉，
            // 因此其模拟红绿灯与外框也从原稿的内容区去除。
            try await reference.evaluateAsync("""
            const style = document.createElement('style');
            style.textContent = `
              .studio-head,.studio-side,.stage-caption,.stage-note,.menubar {display:none!important}
              .shell {display:block!important}
              .stage-wrap {padding:0!important}
              .desktop {min-height:100vh!important;height:100vh!important;border:0!important;border-radius:0!important;box-shadow:none!important;background:#495478!important}
              .desktop::before,.desktop::after {content:none!important}
              .quick-window > .titlebar > .traffic {display:none!important}
            ` + (page === 'quick' || page === 'translation' ? '' : `
              .window {border:0!important;border-radius:0!important;box-shadow:none!important}
              .window.snapshot-origin {position:absolute;inset:0 auto auto 0}
              .titlebar .traffic {display:none!important}
            `);
            document.head.appendChild(style);
            """, arguments: ["page": page.rawValue])
            for webView in [reference.webView, product] {
                _ = try await webView.callAsyncJavaScript("""
                const style = document.createElement('style');
                style.textContent = '*,*::before,*::after {animation:none!important;transition:none!important;caret-color:transparent!important}';
                document.head.appendChild(style);
                """, contentWorld: .page)
            }
            if page == .quick || page == .translation {
                _ = try await product.evaluateJavaScript("document.body.style.setProperty('background', '#495478', 'important')")
            }
        } catch {
            reference.close()
            cleanup()
            throw error
        }
    }

    func close() {
        reference.close()
        closeProduct()
    }

    func capture(theme: WorkspaceTheme = .native, layout: WorkspaceLayout = .columns,
                 filter: String = "all", query: String = "", selection: Int = 5, multi: [Int] = [],
                 detail: Bool = false, settingsTab: String = "general", modelEnabled: Bool = false,
                 region: String = ".window", previewZoom: Int = 100) async throws -> (reference: PixelImage, product: PixelImage) {
        let input: [String: Any] = [
            "page": page.rawValue, "theme": theme.rawValue, "layout": layout.rawValue,
            "filter": filter, "query": query, "selection": selection, "multi": multi, "detail": detail,
            "settingsTab": settingsTab, "modelEnabled": modelEnabled, "previewZoom": previewZoom,
            "previewAsset": previewData.map { "data:image/png;base64," + $0.base64EncodedString() } ?? ""
        ]
        let payload = try await reference.webView.callAsyncJavaScript("""
        const quick = input.page === 'quick';
        Object.assign(state, input, {
          quickFilter: input.filter, quickQuery: input.query, quickSelection: input.detail ? input.selection : null,
          quickDetail: input.detail, quickAppearance: false, pinned: false, transparency: 65,
          reduceTransparency: false, clipboard: 'ready', chosenEngine: 'model',
          previewType: 'attachment', previewName: '预览样片.png'
        });
        state.preferences.login = false;
        state.preferences.hotkey = '⌃⌥Space';
        const model = state.engines.find(engine => engine.id === 'model');
        model.enabled = input.modelEnabled;
        render();
        // The frozen design predates desktop notes. Compare the entire toolbar with the new action.
        const attach = document.querySelector('[data-act="attach"]');
        if (attach) {
          icons.desktop = '<rect x="3" y="4" width="18" height="13" rx="2"/><path d="M12 17v3m-4 0h8"/>';
          attach.insertAdjacentHTML('beforebegin', button('放到桌面', 'desktop', 'desktop-note', attach.dataset.value, 'icon-btn'));
        }
        if (input.page === 'settings' || input.page === 'engines' || input.filter === 'trash') {
          document.querySelector('.window').classList.add('snapshot-origin');
        }
        if (input.page === 'settings' && input.settingsTab === 'capture') {
          document.querySelector('.setting-group .form-row:nth-child(5)').insertAdjacentHTML(
            'afterend', shortcutRow('按住显示全部贴图', '⌥7', 'peekPins'));
        }
        if (input.page === 'settings' && input.settingsTab === 'appearance') {
          // The reference still has the transparency slider and a simulated macOS toggle.
          document.querySelector('.setting-group .form-row:last-child')?.remove();
          document.querySelector('[data-field="transparency"]')?.closest('.form-row')?.remove();
        }
        if (input.page === 'preview') {
          // Exchange the prototype placeholder for the same image read by the production
          // attachment scheme. Compare the viewing area, excluding its demo type selector.
          const placeholder = document.querySelector('.preview-body .sample');
          placeholder.parentElement.style.width = 'auto';
          const image = document.createElement('img');
          image.src = input.previewAsset;
          image.style.cssText = 'display:block;margin:auto;border-radius:6px;';
          placeholder.replaceWith(image);
          return {};
        }
        const libraryFields = {
          records: listRecords(input.filter,input.query).map(record => ({
            ...record, id: String(record.id), note: record.type === 'note' ? {editable: true, blocks: []} : null
          })), filter: input.filter, query: input.query, selection: quick && !input.detail ? null : String(input.selection),
          multi: input.multi.map(String), theme: input.theme, layout: input.layout, clipboard: 'ready'
        };
        if (quick) return {
          ...libraryFields, detail: input.detail, pinned: false, appearance: false,
          reduceTransparency: false
        };
        if (input.page === 'settings') return {
          ...libraryFields, tab: input.settingsTab, loginEnabled: false, loginNeedsApproval: false,
          hotkeys: [{action: 1, label: state.preferences.hotkey}, {action: 8, label: '⌥7'},
            ...[0,1,2].flatMap(n => [
              {action: n + 2, label: state.preferences['captureKey' + n] || '⌥' + (n + 1)},
              {action: n + 5, label: state.preferences['translateKey' + n] || '⌥' + (n + 4)}
            ])],
          autoPinNotes: state.preferences.autoPinNotes, floatingBall: state.preferences.float, smartSelection: state.preferences.smart,
          historyDays: state.preferences.historyDays, historyCount: state.preferences.historyCount,
          historyMegabytes: state.preferences.historyMegabytes, translationSummary: state.engines.filter(engine => engine.enabled).length + ' 个引擎已启用'
        };
        if (input.page === 'engines') return {
          theme: input.theme, engines: state.engines.map((engine, index) => ({
            ...engine, title: engine.name, engine: engine.id === 'deepl' ? 'deepL' : engine.id,
            isModel: engine.id === 'model', protocolName: engine.protocol,
            canMoveUp: index > 0, canMoveDown: index < state.engines.length - 1
          }))
        };
        return { ...libraryFields,
          counts: Object.fromEntries(filters.map(([id]) => [id, listRecords(id, input.query).length]))
        };
        """, arguments: ["input": input], contentWorld: .page)
        let snapshot = try #require(payload as? [String: Any])
        _ = try await product.callAsyncJavaScript("""
        if (method === 'applyPreviewSnapshot') {
          for (let zoom = 100; zoom < targetZoom; zoom += 10) {
            document.querySelector('[data-act="preview-zoom"][data-value="10"]').click();
          }
          return;
        }
        window.ZaFeApp[method](snapshot);
        if (method === 'applyEnginesSnapshot') document.querySelector('[data-act="engine-select"][data-value="model"]')?.click();
        """, arguments: ["method": page.snapshotMethod, "snapshot": snapshot, "targetZoom": previewZoom], contentWorld: .page)
        let images = try await [capture(reference.webView, region: region), capture(product, region: region)]
        return (images[0], images[1])
    }

    func verifyIncrementalListUpdates() async throws {
        let result = try await product.callAsyncJavaScript("""
        const apply = snapshot => window.ZaFeApp[method](snapshot);
        const records = Array.from({length: 80}, (_, index) => ({
          id: String(index), type: 'text', title: '记录 ' + index,
          summary: '固定摘要', body: '固定正文', when: '昨天', star: false
        }));
        const first = { theme: 'paper', records, selection: '5', counts: {all: 80} };
        apply(first);
        const list = document.querySelector('.rows');
        const rows = [...list.querySelectorAll('.record-row')];
        list.scrollTop = 200;
        const scrollTop = list.scrollTop;
        const search = document.querySelector('input[type=search]');
        search.focus();
        search.value = '尚未同步的搜索';
        search.setSelectionRange(1, 3);
        const observer = new MutationObserver(() => {});
        observer.observe(document.getElementById('app'), {
          attributes: true, childList: true, characterData: true, subtree: true
        });
        apply(first);
        const identicalIsIdle = observer.takeRecords().length === 0;
        const second = { ...first, selection: '6' };
        const changed = { ...records[6], body: '只发送选中详情' };
        apply({ ...second, records: [changed], selectionOnly: true });
        const selectionDetail = method === 'applyQuickSnapshot' ||
          document.getElementById('record-detail').textContent.includes(changed.body);
        const afterSelection = [...list.querySelectorAll('.record-row')];
        const sameRows = rows.every((row, index) => row === afterSelection[index]);
        const selectionUpdated = method === 'applyQuickSnapshot'
          ? rows.every(row => !row.hasAttribute('aria-pressed'))
          : rows[5].getAttribute('aria-pressed') === 'false' && rows[6].getAttribute('aria-pressed') === 'true';
        const sameScroll = list === document.querySelector('.rows') && scrollTop > 0 && list.scrollTop === scrollTop;
        const sameSearch = search === document.activeElement && search.value === '尚未同步的搜索' &&
          search.selectionStart === 1 && search.selectionEnd === 3;
        apply({ ...second, records: records.slice(1, 50) });
        const remainingRows = list.querySelectorAll('.record-row');
        const sameRowsAfterFilter = remainingRows.length === 49 &&
          [...remainingRows].every((row, index) => row === rows[index + 1]);
        observer.disconnect();

        const note = { id: 'note', type: 'note', title: '原始标题', body: '原始正文', when: '刚刚',
          note: {editable: true, blocks: []} };
        const noteSnapshot = { ...first, records: [note], selection: note.id, detail: true };
        apply(noteSnapshot);
        const editor = document.querySelector('[data-field=note-body]');
        editor.focus();
        const style = getComputedStyle(editor);
        const noteAppearance = style.outlineStyle === 'none' && style.borderTopWidth === '0px' &&
          style.lineHeight === '19px' &&
          style.lineHeight === getComputedStyle(editor.parentElement, '::after').lineHeight;
        editor.value = '正在编辑的正文';
        editor.setSelectionRange(2, 4);
        apply({ ...noteSnapshot, notice: {message: '后台通知', level: 'success'} });
        const sameEditor = document.activeElement === editor && editor.value === '正在编辑的正文' &&
          editor.selectionStart === 2 && editor.selectionEnd === 4;
        const noteMetadata = !document.querySelector('.detail-foot') &&
          document.querySelector('.detail-content small')?.textContent === '更新于 刚刚';
        const feedback = document.body.textContent.includes('后台通知');
        apply({ ...noteSnapshot, clipboard: 'denied' });
        const denied = !!document.querySelector('[data-act="clipboard-ready"]') && !document.querySelector('.status-light');
        apply(noteSnapshot);
        const restored = !document.querySelector('[data-act="clipboard-ready"]') &&
          (method === 'applyQuickSnapshot' ? !document.querySelector('#quick-status kbd') :
            !!document.querySelector('.titlebar .status-light') && !document.querySelector('#library-status .status'));
        apply({ records: [], filter: 'note' });
        const emptyCategory = !document.querySelector('.rows .empty p') &&
          !!document.querySelector('.rows [data-act="new-note"]');
        apply({ records: [], filter: 'all' });
        const emptyLibrary = !!document.querySelector('.rows .empty p') &&
          !document.querySelector('.rows [data-value="all"]');
        return { emptyCategory, emptyLibrary, noteMetadata, noteAppearance, feedback, denied, restored, identicalIsIdle, sameRows, selectionUpdated, selectionDetail, sameScroll, sameSearch, sameRowsAfterFilter, sameEditor };
        """, arguments: ["method": page.snapshotMethod], contentWorld: .page)
        let checks = try #require(result as? [String: Bool])
        for (check, passed) in checks.sorted(by: { $0.key < $1.key }) {
            #expect(passed, "\(page.rawValue): \(check)")
        }
    }

    func verifySelectionPixelParity() async throws {
        let text: [String: Any] = ["id": "text", "type": "text", "title": "一条记录", "body": "正文", "when": "昨天"]
        let note: [String: Any] = ["id": "note", "type": "note", "title": "便签标题", "body": "便签正文", "when": "今天",
                                   "note": ["editable": true, "blocks": []]]
        let list: [String: Any] = ["theme": "paper", "records": [text, note], "selection": "text",
                                   "counts": ["all": 2, "note": 1]]
        let detail = list.merging(["selection": "note", "detail": true]) { _, new in new }
        let patch = detail.merging(["records": [note], "selectionOnly": true]) { _, new in new }
        func apply(_ snapshot: [String: Any]) async throws {
            _ = try await product.callAsyncJavaScript("window.ZaFeApp[method](snapshot)",
                                                     arguments: ["method": page.snapshotMethod, "snapshot": snapshot],
                                                     contentWorld: .page)
        }
        try await apply(list)
        try await apply(patch)
        let incremental = try await capture(product, region: ".window")
        try await apply(detail)
        let full = try await capture(product, region: ".window")
        let comparison = PixelComparison.compare(reference: full, candidate: incremental)
        #expect(comparison.passed, "\(page.rawValue): \(comparison.message)")
    }

    private func capture(_ webView: WKWebView, region: String) async throws -> PixelImage {
        _ = try await webView.callAsyncJavaScript("""
        document.activeElement?.blur();
        document.querySelectorAll('.rows,.detail-content,.form-area').forEach(element => {
          element.scrollTop = 0;
          element.scrollLeft = 0;
        });
        await document.fonts.ready;
        await Promise.all([...document.images].map(image => image.decode().catch(() => {})));
        await Promise.race([
          new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))),
          new Promise(resolve => setTimeout(resolve, 100))
        ]);
        """, contentWorld: .page)
        let rect = try await WebWorkspaceHost.windowRect(in: webView, selector: region)
        return try await PixelImage(image: WebWorkspaceHost.snapshot(in: webView, rect: rect))
    }

    func compare(_ images: (reference: PixelImage, product: PixelImage), label: String) -> PixelComparison {
        let comparison = PixelComparison.compare(reference: images.reference, candidate: images.product)
        if !comparison.passed {
            _ = try? SnapshotArtifacts.write(images.reference, name: "reference.png", in: label)
            _ = try? SnapshotArtifacts.write(images.product, name: "candidate.png", in: label)
            _ = try? SnapshotArtifacts.write(
                comparison.differenceImage(reference: images.reference, candidate: images.product),
                name: "difference.png", in: label
            )
        }
        return comparison
    }

    func translationState(_ state: String, engines: [[String: Any]]) async throws {
        let snapshot: [String: Any] = [
            "theme": "native", "mode": "input",
            "text": "Release checklist", "sourceLabel": "自动检测", "targetLabel": "简体中文",
            "canTranslate": true, "engines": engines
        ]
        let result = try await product.callAsyncJavaScript("""
        document.activeElement?.blur();
        window.ZaFeApp.applyTranslationSnapshot({ ...snapshot, text: '', canTranslate: false });
        const emptySource = !document.querySelector('#translation-engines').textContent.includes('点击翻译');
        window.ZaFeApp.applyTranslationSnapshot(snapshot);
        return {
          emptySource,
          cards: document.querySelectorAll('.engine-card').length,
          expanded: document.querySelectorAll('.engine-result').length,
          concise: !document.querySelector('.engine-head[aria-expanded=true] small:not(:empty), #translation-status')
            && !!document.querySelector('.translate-lang kbd'),
          hasDemo: !!document.querySelector('[data-act="translate-permission"]')
        };
        """, arguments: ["snapshot": snapshot], contentWorld: .page)
        let dom = try #require(result as? [String: Any])
        #expect(dom["cards"] as? Int == engines.count)
        #expect(dom["expanded"] as? Int == engines.filter { $0["expanded"] as? Bool == true }.count)
        #expect(dom["emptySource"] as? Bool == true)
        #expect(dom["concise"] as? Bool == true)
        #expect(dom["hasDemo"] as? Bool == false)
        let candidate = try await capture(product, region: ".window")

        try await reference.evaluateAsync("""
        state.page = 'translate';
        state.translationText = snapshot.text;
        state.translationMode = snapshot.mode;
        state.translationPermission = true;
        state.openedEngines = snapshot.engines.filter(engine => engine.expanded).map(engine => engine.id);
        state.runs = Object.fromEntries(snapshot.engines.map(engine => [engine.id, engine.run]));
        state.engines.forEach(engine => { engine.enabled = snapshot.engines.some(entry => entry.id === engine.id); });
        render();
        """, arguments: ["snapshot": snapshot])
        let original = try await capture(reference.webView, region: ".window")
        let comparison = compare((original, candidate), label: "translation-" + state)
        #expect(candidate.width == original.width && candidate.height == original.height, "\(comparison.message)")
        let modes = ".translate-main > .actions:first-child"
        let modeImages = try await (capture(reference.webView, region: modes), capture(product, region: modes))
        let modeComparison = compare(modeImages, label: "translation-modes-" + state)
        #expect(modeComparison.passed, "\(modeComparison.message)")
    }

    private static func webView(in view: NSView?) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        return view?.subviews.lazy.compactMap { webView(in: $0) }.first
    }
}
