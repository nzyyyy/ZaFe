import AppKit
import WebKit

/// 内容库的 Web 宿主：管理窗口、Swift ↔ JS 消息、真实资料库快照和原生动作。
@MainActor
final class WebLibraryController: NSObject, NSWindowDelegate {
    private let controller: AppController
    private var imageCursor: (id: UUID, query: String, index: Int)?
    private let recordMenu = WebRecordMenu()
    private let bridge = WebLibraryMessageBridge()
    private let schemeHandler: ZaFeResourceSchemeHandler
    private let host: WebWorkspaceHost
    let window: NSWindow

    private let snapshotDelivery = WebListSnapshotDelivery()
    private var snapshotTask: Task<Void, Never>?
    private var isLoading = false
    private var isLoaded = false
    private var isClosingAfterFlush = false
    private var trashSelection: UUID?
    private var selectedID: UUID? {
        controller.mainFilter == .trash ? trashSelection ?? controller.mainRecords.first?.id : controller.mainSelection
    }
    private var checkedTrashIDs = Set<UUID>()
    private var pendingFocus: String?
    private(set) var isEditingText = false

    init(controller: AppController) {
        self.controller = controller
        schemeHandler = ZaFeResourceSchemeHandler(store: controller.store)

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: ZaFeResourceSchemeHandler.scheme)
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "zafe")
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.ZAFE_BOOT={mode:'live',window:'native'};",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        host = WebWorkspaceHost(
            frame: NSRect(x: 0, y: 0, width: 1110, height: 594),
            configuration: configuration
        )
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1110, height: 594),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()

        bridge.owner = self
        host.onFilesDropped = { [weak self] urls, isLocal in
            guard let self else { return false }
            return self.controller.addDroppedFiles(urls, isLocal: isLocal, origin: .manager)
        }

        window.title = "ZaFe"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 900, height: 520)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.nextResponder = controller
        window.contentView = host.webView
        window.backgroundColor = chromeColor(for: controller.settings.workspaceTheme)
        window.center()
        startObserving()
    }

    func show() {
        isClosingAfterFlush = false
        NSApp.activate()
        guard !isLoading else { return }
        if isLoaded {
            window.alphaValue = 1
            window.ignoresMouseEvents = false
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(host.webView)
            scheduleSnapshot()
            return
        }
        controller.reconcileMainSelection()
        isLoading = true
        // 先让窗口进入窗口服务器再加载，避免 WebKit 在不可见窗口里暂停页面脚本。
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        Task { @MainActor in
            do {
                try await host.loadProduct()
                isLoaded = true
                isLoading = false
                await pushSnapshot()
                window.alphaValue = 1
                window.ignoresMouseEvents = false
                if !controller.captureTools.isSelecting {
                    window.makeKeyAndOrderFront(nil)
                    window.makeFirstResponder(host.webView)
                }
            } catch {
                isLoading = false
                window.orderOut(nil)
                window.alphaValue = 1
                window.ignoresMouseEvents = false
                controller.store.notify("内容库网页加载失败：\(error.localizedDescription)")
            }
        }
    }

    func close() {
        snapshotTask?.cancel()
        snapshotTask = nil
        host.webView.configuration.userContentController.removeScriptMessageHandler(forName: "zafe")
        host.close()
        window.orderOut(nil)
        window.contentView = nil
    }

    func applyTheme(_ theme: WorkspaceTheme) {
        window.backgroundColor = chromeColor(for: theme)
    }

    private func chromeColor(for theme: WorkspaceTheme) -> NSColor {
        if theme == .native {
            return NSColor(srgbRed: 244 / 255, green: 245 / 255, blue: 249 / 255, alpha: 1)
        }
        return theme.palette?.surface ?? .windowBackgroundColor
    }

    // MARK: - Observation

    private func startObserving() {
        withObservationTracking {
            _ = controller.store.records
            _ = controller.store.revision
            _ = controller.store.imageOCR.pending
            _ = controller.mainFilter
            _ = controller.mainOptions
            _ = controller.mainQuery
            _ = controller.mainSelection
            _ = controller.mainSelectedIDs
            _ = controller.copiedRecordID
            _ = controller.store.notice
            _ = controller.settings.workspaceTheme
            _ = controller.settings.workspaceLayout
            _ = controller.clipboard.state
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.scheduleSnapshot()
                self.startObserving()
            }
        }
    }

    private func scheduleSnapshot() {
        snapshotTask?.cancel()
        snapshotTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled, let self else { return }
            await self.pushSnapshot()
        }
    }

    private func pushSnapshot() async {
        guard isLoaded else { return }
        if imageCursor?.id != selectedID || imageCursor?.query != controller.mainQuery {
            imageCursor = nil
        }
        let focus = pendingFocus
        pendingFocus = nil
        let filter = controller.mainFilter ?? .all
        do {
            try await snapshotDelivery.send(
                store: controller.store, filter: filter, query: controller.mainQuery,
                selection: controller.mainSelection, options: controller.mainOptions,
                canSendSelectionOnly: filter != .trash && controller.mainSelectedIDs.count <= 1 && focus == nil
            ) { selectionOnly in
                let snapshot = WebLibrarySnapshotBuilder.make(
                    controller: controller, trashSelection: trashSelection,
                    checkedTrashIDs: checkedTrashIDs, focus: focus, selectionOnly: selectionOnly, hitIndex: imageCursor?.index ?? 0
                )
                try await host.applySnapshot(snapshot, method: "applySnapshot", force: focus != nil)
            }
        } catch {
            pendingFocus = pendingFocus ?? focus
        }
    }

    // MARK: - Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isClosingAfterFlush { return true }
        isClosingAfterFlush = true
        Task { @MainActor in
            await flushWebNote()
            sender.close()
        }
        return false
    }

    func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor in
            await flushWebNote()
        }
    }

    private func flushWebNote() async {
        guard isLoaded else { return }
        try? await host.evaluateAsync("if (window.ZaFeApp) window.ZaFeApp.flushPendingNote(); return true;")
        try? await Task.sleep(for: .milliseconds(50))
        _ = controller.store.flush()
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
            case "selectRecord": try selectRecord(payload)
            case "setFilter": try setFilter(payload)
            case "setQuery": try setQuery(payload)
            case "recordMenu":
                return recordMenu.show(for: try record(payload))
            case "toggleFavorite": try toggleFavorite(payload)
            case "copy": try copy(payload)
            case "delete": try await delete(payload)
            case "restore": try restore(payload)
            case "toggleTrashCheck": try toggleTrashCheck(payload)
            case "setTrashSelection": setTrashSelection(payload)
            case "newNote": newNote()
            case "chooseFiles": controller.chooseFiles(origin: .manager)
            case "preview": try preview(payload)
            case "indexImage", "viewImageText", "copyImageLine", "moveImageHit":
                let image = try record(payload)
                if let index = try await controller.imageOCRAction(action, record: image, payload: payload,
                                                                  quick: false, selection: selectedID) {
                    imageCursor = (image.id, controller.mainQuery, index)
                }
            case "saveImage": try saveImage(payload)
            case "convertToNote": try convertToNote(payload)
            case "openNativeNoteEditor": try openNativeNoteEditor(payload)
            case "openFile": try openFile(payload)
            case "revealFile": try revealFile(payload)
            case "openOCRSettings": controller.showSettings(imageOCR: true)
            case "openSettings": controller.showSettings()
            case "openQuickPanel": controller.toggleQuickPanel()
            case "showAppearance": showAppearanceMenu()
            case "resumeClipboard": controller.clipboard.resumeByUser()
            case "openClipboardSettings": openClipboardSettings()
            case "prepareDrag":
                let url = try prepareDrag(payload)
                return ["ok": true, "url": url ?? ""]
            case "updateNoteTitle": try updateNoteTitle(payload)
            case "updateNoteBody": try updateNoteBody(payload)
            case "editorFocus":
                isEditingText = payload["focused"] as? Bool == true
                return ["ok": true]
            default: return ["ok": false, "error": "未知操作：\(action)"]
            }
            scheduleSnapshot()
            return ["ok": true]
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    // MARK: - Actions

    private func selectRecord(_ payload: [String: Any]) throws {
        let id = try recordIDs(payload)[0]
        if controller.mainFilter == .trash {
            trashSelection = id
        } else {
            controller.selectRecord(
                id,
                extending: payload["shift"] as? Bool == true,
                toggling: payload["command"] as? Bool == true
            )
        }
    }

    private func setFilter(_ payload: [String: Any]) throws {
        guard let value = payload["filter"] as? String,
              let filter = LibraryFilter(webID: value) else {
            throw WebLibraryActionError.invalidRequest
        }
        var options = controller.mainOptions
        if payload["source"] != nil || payload["favoritesOnly"] != nil {
            guard let raw = payload["source"] as? String, let source = LibraryOptions.Source(rawValue: raw),
                  let favorites = payload["favoritesOnly"] as? Bool else { throw WebLibraryActionError.invalidRequest }
            options = LibraryOptions(source: source, favoritesOnly: favorites)
        }
        guard controller.store.flush() else { return }
        controller.mainOptions = filter == .trash ? .init() : options
        controller.mainFilter = filter
        if filter == .trash {
            trashSelection = controller.mainRecords.first?.id
            checkedTrashIDs.removeAll()
        } else {
            trashSelection = nil
            checkedTrashIDs.removeAll()
            controller.reconcileMainSelection()
        }
    }

    private func setQuery(_ payload: [String: Any]) throws {
        controller.mainQuery = try string(payload, key: "query", maxBytes: 2_000)
        if controller.mainFilter == .trash {
            let visible = Set(controller.mainRecords.map(\.id))
            checkedTrashIDs.formIntersection(visible)
            if let trashSelection, !visible.contains(trashSelection) {
                self.trashSelection = controller.mainRecords.first?.id
            }
        } else {
            controller.reconcileMainSelection()
        }
    }

    private func toggleFavorite(_ payload: [String: Any]) throws {
        let ids = try recordIDs(payload)
        defer {
            if controller.mainFilter == .favorites || controller.mainOptions.favoritesOnly {
                controller.reconcileMainSelection()
            }
        }
        if ids.count == 1, let record = record(id: ids[0]), record.deletedAt == nil {
            controller.store.setFavorite(record, !record.isFavorite)
            return
        }
        let targets = controller.store.records.filter { ids.contains($0.id) && $0.deletedAt == nil }
        guard !targets.isEmpty else { return }
        controller.store.setFavorite(Set(ids), !targets.allSatisfy(\.isFavorite))
    }

    private func copy(_ payload: [String: Any]) throws {
        let record = try record(payload)
        _ = controller.copy(record, pathsOnly: payload["pathsOnly"] as? Bool == true)
    }

    private func delete(_ payload: [String: Any]) async throws {
        let ids = Set(try recordIDs(payload))
        let targets = controller.store.records.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        if controller.mainFilter == .trash || targets.allSatisfy({ $0.deletedAt != nil }) {
            try confirmPermanentDelete(ids)
        } else {
            try confirmDelete(ids)
        }
    }

    private func confirmDelete(_ ids: Set<UUID>) throws {
        let active = controller.store.records.filter { ids.contains($0.id) && $0.deletedAt == nil }
        guard !active.isEmpty else { return }
        let permanentCount = active.filter { !$0.isProtected }.count
        let protectedCount = active.count - permanentCount
        controller.store.clearNotice()
        if permanentCount == 0, active.count == 1 {
            if controller.store.delete(active[0]), controller.store.notice == nil {
                controller.store.notify("已移到最近删除", level: .success)
            }
            controller.reconcileMainSelection()
            return
        }

        let alert = NSAlert()
        alert.messageText = "确认删除所选记录？"
        var lines: [String] = []
        if permanentCount > 0 { lines.append("\(permanentCount) 条普通历史将被永久删除，无法恢复。") }
        if protectedCount > 0 { lines.append("\(protectedCount) 条记录将移到最近删除。") }
        if active.contains(where: { $0.kind == .files }) {
            lines.append("文件记录只删除 ZaFe 引用，不会删除原文件。")
        }
        alert.informativeText = lines.joined(separator: "\n")
        alert.alertStyle = .warning
        alert.addButton(withTitle: permanentCount > 0 ? "确认删除" : "移到最近删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        controller.store.clearNotice()
        if controller.store.delete(ids), controller.store.notice == nil {
            controller.store.notify(permanentCount > 0 ? "所选记录已删除" : "所选记录已移到最近删除", level: .success)
        }
        if controller.mainFilter == .trash {
            trashSelection = controller.mainRecords.first?.id
        } else {
            controller.reconcileMainSelection()
        }
    }

    private func confirmPermanentDelete(_ ids: Set<UUID>) throws {
        let targets = controller.store.records.filter { ids.contains($0.id) && $0.deletedAt != nil }
        guard !targets.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "彻底删除？此操作无法恢复。"
        alert.informativeText = targets.contains { $0.kind == .files }
            ? "文件记录只删除 ZaFe 引用，不会删除原文件。"
            : "所选记录将从本机移除。"
        alert.alertStyle = .critical
        alert.addButton(withTitle: "彻底删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        controller.store.permanentlyDeleteTrashed(ids)
        checkedTrashIDs.subtract(ids)
        if let trashSelection, ids.contains(trashSelection) {
            self.trashSelection = controller.mainRecords.first?.id
        }
        controller.reconcileMainSelection()
    }

    private func restore(_ payload: [String: Any]) throws {
        let ids = Set(try recordIDs(payload))
        controller.store.restore(ids)
        checkedTrashIDs.subtract(ids)
        if let trashSelection, ids.contains(trashSelection) {
            self.trashSelection = controller.mainRecords.first?.id
        }
        controller.reconcileMainSelection()
    }

    private func toggleTrashCheck(_ payload: [String: Any]) throws {
        let id = try recordIDs(payload)[0]
        if payload["checked"] as? Bool == true {
            checkedTrashIDs.insert(id)
        } else {
            checkedTrashIDs.remove(id)
        }
    }

    private func setTrashSelection(_ payload: [String: Any]) {
        checkedTrashIDs = payload["all"] as? Bool == true ? Set(controller.mainRecords.map(\.id)) : []
    }

    private func newNote() {
        pendingFocus = "note-title"
        controller.newNote(origin: .manager)
    }

    private func preview(_ payload: [String: Any]) throws {
        controller.preview(try record(payload), origin: .manager)
    }

    private func saveImage(_ payload: [String: Any]) throws {
        controller.saveImage(try record(payload), origin: .manager)
    }

    private func convertToNote(_ payload: [String: Any]) throws {
        controller.convertToNote(try record(payload), origin: .manager)
    }

    private func openNativeNoteEditor(_ payload: [String: Any]) throws {
        let record = try record(payload)
        guard record.kind == .note, record.deletedAt == nil else {
            throw WebLibraryActionError.invalidRequest
        }
        _ = controller.store.flush()
        controller.openNoteEditor(record)
    }

    private func openFile(_ payload: [String: Any]) throws {
        controller.openFile(try record(payload))
    }

    private func revealFile(_ payload: [String: Any]) throws {
        controller.revealFile(try record(payload))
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

    private func showAppearanceMenu() {
        let menu = NSMenu()
        let themeItem = NSMenuItem(title: "窗口主题", action: nil, keyEquivalent: "")
        let themeMenu = NSMenu()
        for theme in WorkspaceTheme.allCases {
            let item = NSMenuItem(title: theme.title, action: #selector(selectTheme(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = theme.rawValue
            item.state = controller.settings.workspaceTheme == theme ? .on : .off
            themeMenu.addItem(item)
        }
        themeItem.submenu = themeMenu
        menu.addItem(themeItem)

        let layoutItem = NSMenuItem(title: "内容库布局", action: nil, keyEquivalent: "")
        let layoutMenu = NSMenu()
        for layout in WorkspaceLayout.allCases {
            let item = NSMenuItem(title: layout.title, action: #selector(selectLayout(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = layout.rawValue
            item.state = controller.settings.workspaceLayout == layout ? .on : .off
            layoutMenu.addItem(item)
        }
        layoutItem.submenu = layoutMenu
        menu.addItem(layoutItem)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func selectTheme(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let theme = WorkspaceTheme(rawValue: raw) else { return }
        controller.changeWorkspaceTheme(theme)
        scheduleSnapshot()
    }

    @objc private func selectLayout(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let layout = WorkspaceLayout(rawValue: raw) else { return }
        controller.changeWorkspaceLayout(layout)
        scheduleSnapshot()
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

    private func string(_ payload: [String: Any], key: String, maxBytes: Int) throws -> String {
        let value = payload[key] as? String ?? ""
        guard value.utf8.count <= maxBytes else { throw WebLibraryActionError.invalidRequest }
        return value
    }

    private func record(_ payload: [String: Any]) throws -> LibraryRecord {
        let id = try recordIDs(payload)[0]
        guard let record = record(id: id) else {
            throw WebLibraryActionError.missingRecord
        }
        return record
    }

    private func record(id: UUID) -> LibraryRecord? {
        controller.store.records.first { $0.id == id }
    }

    private func prepareDrag(_ payload: [String: Any]) throws -> String? {
        controller.prepareDragURL(for: try record(payload))?.absoluteString
    }
}

@MainActor
final class WebLibraryMessageBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: WebLibraryController?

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

enum WebLibraryActionError: LocalizedError {
    case invalidRequest
    case missingRecord
    case readOnlyNote

    var errorDescription: String? {
        switch self {
        case .invalidRequest: "操作参数无效。"
        case .missingRecord: "找不到对应的记录。"
        case .readOnlyNote: "这条便签包含图片或附件，请点“编辑便签”修改。"
        }
    }
}
