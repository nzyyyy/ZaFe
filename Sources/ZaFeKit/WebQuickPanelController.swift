import AppKit
import WebKit

/// 快捷面板的 Web 宿主：透明 NSPanel 内承载原型 quick 页面，接真实资料库。
@MainActor
final class WebQuickPanelController: NSObject {
    private let controller: AppController
    private var imageCursor: (id: UUID, query: String, index: Int)?
    private let recordMenu = WebRecordMenu()
    private let bridge = WebQuickMessageBridge()
    private let schemeHandler: ZaFeResourceSchemeHandler
    private let host: WebWorkspaceHost
    let panel: QuickPanel

    private let snapshotDelivery = WebListSnapshotDelivery()
    private var snapshotTask: Task<Void, Never>?
    private var accessibilityObserver: NSObjectProtocol?
    private var presentationTask: Task<Void, Never>?
    private var isLoaded = false
    private var refreshAfterLoad = false
    private var pendingFocus: String?
    private(set) var isEditingText = false

    init(controller: AppController, panel: QuickPanel) {
        self.controller = controller
        self.panel = panel
        schemeHandler = ZaFeResourceSchemeHandler(store: controller.store)

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: ZaFeResourceSchemeHandler.scheme)
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "zafe")
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.ZAFE_BOOT={mode:'quick',window:'panel'};",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        let bounds = panel.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 466, height: 590)
        host = WebWorkspaceHost(frame: NSRect(origin: .zero, size: bounds.size), configuration: configuration)
        super.init()

        bridge.owner = self
        host.onFilesDropped = { [weak self] urls, isLocal in
            guard let self else { return false }
            return self.controller.addDroppedFiles(urls, isLocal: isLocal, origin: .quickPanel)
        }

        let container = NSView(frame: bounds)
        container.wantsLayer = true
        container.layer?.cornerRadius = QuickPanel.cornerRadius
        container.layer?.masksToBounds = true
        host.webView.frame = container.bounds
        host.webView.autoresizingMask = [.width, .height]
        host.webView.underPageBackgroundColor = .clear
        container.addSubview(host.webView)
        panel.contentView = container
        panel.backgroundColor = .clear

        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleSnapshot() }
        }
        startObserving()
    }

    func show() {
        guard presentationTask == nil else { return }
        let firstPresentation = !isLoaded
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        // WebKit needs an ordered window to load and lay out while the panel is transparent.
        panel.orderFrontRegardless()
        presentationTask = Task { @MainActor in
            defer { if !Task.isCancelled { presentationTask = nil } }
            do {
                try Task.checkCancellation()
                if firstPresentation {
                    try await host.loadProduct()
                    try Task.checkCancellation()
                }
                refreshAfterLoad = false
                try await pushSnapshot()
                try Task.checkCancellation()
                isLoaded = true
                if !controller.captureTools.isSelecting {
                    panel.makeKeyAndOrderFront(nil)
                    panel.makeFirstResponder(host.webView)
                }
                try await host.evaluateAsync("await window.ZaFeApp.prepareQuickPresentation(waitForPaint)",
                                             arguments: ["waitForPaint": firstPresentation])
                try Task.checkCancellation()
                guard panel.isVisible else { return }
                reveal()
                if refreshAfterLoad {
                    refreshAfterLoad = false
                    scheduleSnapshot()
                }
            } catch {
                guard !Task.isCancelled else { return }
                panel.orderOut(nil)
                controller.store.notify("快捷面板网页加载失败：\(error.localizedDescription)")
            }
        }
    }

    private func reveal() {
        let content = panel.contentView
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        content?.alphaValue = animate ? 0 : 1
        panel.alphaValue = 1
        panel.ignoresMouseEvents = false
        guard animate, let content else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            content.animator().alphaValue = 1
        }
    }

    func hide() {
        presentationTask?.cancel()
        presentationTask = nil
        panel.orderOut(nil)
    }

    func close() {
        hide()
        snapshotTask?.cancel()
        snapshotTask = nil
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
            self.accessibilityObserver = nil
        }
        host.webView.configuration.userContentController.removeScriptMessageHandler(forName: "zafe")
        host.close()
        panel.contentView = nil
    }

    func flushPendingNote() {
        guard isLoaded else { return }
        Task { @MainActor in
            try? await host.evaluateAsync("if (window.ZaFeApp) window.ZaFeApp.flushPendingNote(); return true;")
            try? await Task.sleep(for: .milliseconds(40))
            _ = controller.store.flush()
        }
    }

    // MARK: - Observation

    private func startObserving() {
        withObservationTracking {
            _ = controller.store.records
            _ = controller.store.revision
            _ = controller.store.imageOCR.pending
            _ = controller.quickFilter
            _ = controller.quickQuery
            _ = controller.quickSelection
            _ = controller.quickDetail
            _ = controller.copiedRecordID
            _ = controller.store.notice
            _ = controller.settings.workspaceTheme
            _ = controller.clipboard.state
            _ = controller.isPinned
            _ = controller.isAdjustingPanelAppearance
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.scheduleSnapshot()
                self.startObserving()
            }
        }
    }

    private func scheduleSnapshot() {
        guard isLoaded else {
            refreshAfterLoad = true
            return
        }
        snapshotTask?.cancel()
        snapshotTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled, let self else { return }
            try? await self.pushSnapshot()
        }
    }

    private func pushSnapshot() async throws {
        if imageCursor?.id != controller.quickSelection || imageCursor?.query != controller.quickQuery {
            imageCursor = nil
        }
        let focus = pendingFocus
        pendingFocus = nil
        do {
            try await snapshotDelivery.send(
                store: controller.store, filter: controller.quickFilter, query: controller.quickQuery,
                selection: controller.quickSelection, showsDetail: controller.quickDetail != nil,
                canSendSelectionOnly: isLoaded && focus == nil
            ) { selectionOnly in
                let snapshot = WebQuickSnapshotBuilder.make(controller: controller, focus: focus,
                                                            selectionOnly: selectionOnly, hitIndex: imageCursor?.index ?? 0)
                try await host.applySnapshot(snapshot, method: "applyQuickSnapshot", force: focus != nil)
            }
        } catch {
            pendingFocus = pendingFocus ?? focus
            throw error
        }
    }

    // MARK: - Messages

    func handle(_ body: Any) async -> [String: Any] {
        guard let message = body as? [String: Any],
              let action = message["action"] as? String else {
            return ["ok": false, "error": "无效的请求"]
        }
        let payload = message["payload"] as? [String: Any] ?? [:]
        do {
            switch action {
            case "panelDragRegion":
                panel.updateTitlebarDragRegion(payload)
                return ["ok": true]
            case "quickOpen": try quickOpen(payload)
            case "quickCopy": controller.copyQuickRecord(try record(payload))
            case "quickBack": controller.closeQuickDetail()
            case "quickFilter": try quickFilter(payload)
            case "quickQuery": try quickQuery(payload)
            case "copy": try copy(payload)
            case "recordMenu":
                return recordMenu.show(for: try record(payload))
            case "toggleFavorite": try toggleFavorite(payload)
            case "delete": try delete(payload)
            case "newNote": newNote()
            case "chooseFiles": controller.chooseFiles(origin: .quickPanel)
            case "preview": try preview(payload)
            case "indexImage", "viewImageText", "copyImageLine", "moveImageHit":
                let image = try record(payload)
                if let index = try await controller.imageOCRAction(action, record: image, payload: payload,
                                                                  quick: true, selection: controller.quickSelection) {
                    imageCursor = (image.id, controller.quickQuery, index)
                }
            case "saveImage": try saveImage(payload)
            case "convertToNote": try convertToNote(payload)
            case "openNativeNoteEditor", "attach": try openNativeNoteEditor(payload)
            case "openFile": try openFile(payload)
            case "revealFile": try revealFile(payload)
            case "openManager": controller.showManager()
            case "openOCRSettings": controller.showSettings(imageOCR: true)
            case "openSettings": controller.showSettings()
            case "closeQuickPanel": controller.closeQuickPanel()
            case "togglePin": controller.isPinned.toggle()
            case "toggleAppearance": controller.toggleQuickPanelAppearance()
            case "showThemeMenu": try showThemeMenu(payload)
            case "prepareDrag":
                let url = try prepareDrag(payload)
                return ["ok": true, "url": url ?? ""]
            case "updateNoteTitle": try updateNoteTitle(payload)
            case "updateNoteBody": try updateNoteBody(payload)
            case "resumeClipboard": controller.clipboard.resumeByUser()
            case "openClipboardSettings": openClipboardSettings()
            case "performNoticeAction":
                if controller.store.notice?.id.uuidString == payload["id"] as? String {
                    performNoticeAction()
                }
            case "dismissNotice":
                if controller.store.notice?.id.uuidString == payload["id"] as? String {
                    controller.store.clearNotice()
                }
            case "editorFocus":
                isEditingText = payload["focused"] as? Bool == true
                return ["ok": true]
            default: return ["ok": false, "error": "未知操作：\(action)"]
            }
            scheduleSnapshot()
            return ["ok": true]
        } catch {
            controller.store.notify(error.localizedDescription)
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    // MARK: - Actions

    private func performNoticeAction() {
        switch controller.store.notice?.action {
        case .retrySave:
            if controller.store.flush() { controller.store.clearNotice() }
        case let .relocate(recordID, referenceID):
            guard let record = controller.store.records.first(where: { $0.id == recordID && $0.deletedAt == nil }),
                  let reference = record.references.first(where: { $0.id == referenceID }) else { return }
            controller.relocate(record, reference: reference)
        case nil: break
        }
    }

    private func quickOpen(_ payload: [String: Any]) throws {
        let record = try record(payload)
        controller.showQuickDetail(record)
    }

    private func quickFilter(_ payload: [String: Any]) throws {
        guard let value = payload["filter"] as? String,
              let filter = LibraryFilter(webID: value), LibraryFilter.quickFilters.contains(filter) else {
            throw WebLibraryActionError.invalidRequest
        }
        if controller.quickDetail != nil { controller.closeQuickDetail() }
        controller.quickFilter = filter
        controller.quickSelection = nil
    }

    private func quickQuery(_ payload: [String: Any]) throws {
        controller.quickQuery = try string(payload, key: "query", maxBytes: 2_000)
        if controller.quickDetail == nil { controller.quickSelection = nil }
    }

    private func copy(_ payload: [String: Any]) throws {
        _ = controller.copy(try record(payload), pathsOnly: payload["pathsOnly"] as? Bool == true)
    }

    private func toggleFavorite(_ payload: [String: Any]) throws {
        let record = try record(payload)
        controller.store.setFavorite(record, !record.isFavorite)
    }

    private func delete(_ payload: [String: Any]) throws {
        let record = try record(payload)
        if record.isProtected {
            controller.store.delete(record)
            if controller.store.notice == nil {
                controller.store.notify("已移到最近删除", level: .success)
            }
            return
        }
        let alert = NSAlert()
        alert.messageText = "彻底删除？此操作无法恢复。"
        alert.informativeText = "普通剪贴板历史删除后无法恢复。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "彻底删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        controller.store.clearNotice()
        if controller.store.delete(record), controller.store.notice == nil {
            controller.store.notify("已删除", level: .success)
        }
    }

    private func newNote() {
        pendingFocus = "note-title"
        controller.newNote(origin: .quickPanel)
    }

    func withHoveredRecord(_ action: @escaping @MainActor (AppController, LibraryRecord) -> Void) {
        let view = host.webView
        let point = view.convert(panel.mouseLocationOutsideOfEventStream, from: nil)
        guard view.bounds.contains(point) else { return }
        let y = view.isFlipped ? point.y - view.bounds.minY : view.bounds.maxY - point.y
        view.callAsyncJavaScript("""
            return document.elementFromPoint(x, y)?.closest('.record-row, .quick-copy')?.dataset.value ?? null;
            """, arguments: ["x": point.x - view.bounds.minX, "y": y], in: nil, in: .page) { [weak self] result in
            guard let self, panel.isKeyWindow, !isEditingText, !controller.isAdjustingPanelAppearance, controller.quickDetail == nil,
                  case let .success(value) = result, let id = value as? String,
                  let record = controller.quickRecords.first(where: { $0.id.uuidString == id }) else { return }
            action(controller, record)
        }
    }

    private func preview(_ payload: [String: Any]) throws {
        controller.preview(try record(payload), origin: .quickPanel)
    }

    private func saveImage(_ payload: [String: Any]) throws {
        controller.saveImage(try record(payload), origin: .quickPanel)
    }

    private func convertToNote(_ payload: [String: Any]) throws {
        controller.convertToNote(try record(payload), origin: .quickPanel)
    }

    private func openNativeNoteEditor(_ payload: [String: Any]) throws {
        let record = try record(payload)
        guard record.kind == .note, record.deletedAt == nil else {
            throw WebLibraryActionError.invalidRequest
        }
        controller.openNoteEditor(record)
    }

    private func openFile(_ payload: [String: Any]) throws {
        controller.openFile(try record(payload))
    }

    private func revealFile(_ payload: [String: Any]) throws {
        controller.revealFile(try record(payload))
    }

    private func showThemeMenu(_ payload: [String: Any]) throws {
        let view = host.webView
        let bounds = view.bounds
        guard let x = payload["x"] as? Double, let y = payload["y"] as? Double,
              let width = payload["width"] as? Double, let height = payload["height"] as? Double,
              [x, y, width, height].allSatisfy(\.isFinite),
              x >= 0, y >= 0, width > 0, height > 0,
              x + width <= bounds.width, y + height <= bounds.height
        else {
            throw WebLibraryActionError.invalidRequest
        }
        let anchor = CGRect(x: bounds.minX + x, y: view.isFlipped ? bounds.minY + y : bounds.maxY - y - height,
                            width: width, height: height)
        let screenAnchor = panel.convertToScreen(view.convert(anchor, to: nil))
        let center = CGPoint(x: screenAnchor.midX, y: screenAnchor.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? panel.screen else { return }

        let menu = NSMenu()
        for theme in WorkspaceTheme.allCases {
            let item = NSMenuItem(title: theme.title, action: #selector(selectTheme(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = theme.rawValue
            item.state = controller.settings.workspaceTheme == theme ? .on : .off
            menu.addItem(item)
        }
        let origin = Self.themeMenuOrigin(anchor: screenAnchor, menuSize: menu.size, visibleFrame: screen.visibleFrame)
        menu.popUp(positioning: nil, at: origin, in: nil)
    }

    static func themeMenuOrigin(anchor: CGRect, menuSize: CGSize, visibleFrame: CGRect) -> CGPoint {
        let below = anchor.minY - 4
        let above = anchor.maxY + 4
        let spaceBelow = below - visibleFrame.minY
        let spaceAbove = visibleFrame.maxY - above
        let top = spaceBelow >= menuSize.height || spaceBelow >= spaceAbove ? below : above + menuSize.height
        return CGPoint(
            x: max(visibleFrame.minX, min(anchor.maxX - menuSize.width, visibleFrame.maxX - menuSize.width)),
            y: min(visibleFrame.maxY, max(top, visibleFrame.minY + menuSize.height))
        )
    }

    @objc private func selectTheme(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let theme = WorkspaceTheme(rawValue: value) else { return }
        controller.changeWorkspaceTheme(theme)
    }

    private func updateNoteTitle(_ payload: [String: Any]) throws {
        let record = try record(payload)
        guard record.kind == .note else { throw WebLibraryActionError.invalidRequest }
        controller.store.updateNote(record, title: try string(payload, key: "title", maxBytes: 10_000))
    }

    private func updateNoteBody(_ payload: [String: Any]) throws {
        let record = try record(payload)
        guard record.kind == .note, record.deletedAt == nil else {
            throw WebLibraryActionError.invalidRequest
        }
        if let data = record.noteDocumentData {
            guard let document = try? NoteDocument.decode(data), document.images.isEmpty else {
                throw WebLibraryActionError.readOnlyNote
            }
        }
        controller.store.updateNote(record, body: try string(payload, key: "body", maxBytes: HistoryLimits.maximumItemBytes))
    }

    private func openClipboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Helpers

    private func recordIDs(_ payload: [String: Any]) throws -> [UUID] {
        if let values = payload["ids"] as? [String] {
            let ids = values.compactMap(UUID.init(uuidString:))
            guard !ids.isEmpty, ids.count <= 5_000 else { throw WebLibraryActionError.invalidRequest }
            return ids
        }
        guard let value = payload["id"] as? String,
              let id = UUID(uuidString: value) else {
            throw WebLibraryActionError.invalidRequest
        }
        return [id]
    }

    private func record(_ payload: [String: Any]) throws -> LibraryRecord {
        let id = try recordIDs(payload)[0]
        guard let record = controller.store.records.first(where: { $0.id == id }) else {
            throw WebLibraryActionError.missingRecord
        }
        return record
    }

    private func prepareDrag(_ payload: [String: Any]) throws -> String? {
        controller.prepareDragURL(for: try record(payload))?.absoluteString
    }

    private func string(_ payload: [String: Any], key: String, maxBytes: Int) throws -> String {
        let value = payload[key] as? String ?? ""
        guard value.utf8.count <= maxBytes else { throw WebLibraryActionError.invalidRequest }
        return value
    }
}

@MainActor
final class WebQuickMessageBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: WebQuickPanelController?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame else {
            return (["ok": false, "error": "subframe"], nil)
        }
        guard let owner else {
            return (["ok": false, "error": "closed"], nil)
        }
        return (await owner.handle(message.body), nil)
    }
}
