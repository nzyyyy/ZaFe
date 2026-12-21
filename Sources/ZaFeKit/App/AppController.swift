import AppKit
import Observation
import Quartz

enum OperationOrigin: Equatable {
    case quickPanel, manager, background
}

struct DeleteRequest: Identifiable {
    let id = UUID()
    let origin: OperationOrigin
    let ids: Set<UUID>
    let permanentIDs: Set<UUID>
    var protectedCount: Int { ids.count - permanentCount }
    var permanentCount: Int { permanentIDs.count }
    let includesFiles: Bool
    var changed = false
    var unfavoriteIDs: Set<UUID>?

    var title: String {
        if unfavoriteIDs != nil { return "取消收藏并永久清理？" }
        if permanentCount == 0 { return "将 \(ids.count) 条记录移到最近删除？" }
        return protectedCount == 0 ? "永久删除 \(ids.count) 条记录？" : "删除所选的 \(ids.count) 条记录？"
    }
    var confirmTitle: String {
        if unfavoriteIDs != nil { return "取消收藏并清理" }
        if permanentCount == 0 { return "移到最近删除" }
        return protectedCount == 0 ? "永久删除" : "删除 \(ids.count) 条记录"
    }
    var message: String {
        if let unfavoriteIDs {
            let selected = permanentIDs.intersection(unfavoriteIDs).count
            return "按当前保留规则，将永久删除所选记录中的 \(selected) 条和其他历史中的 \(permanentCount - selected) 条，包括对应的本地附件。原始引用文件不受影响。此操作无法撤销。"
        }
        var lines: [String] = changed ? ["记录或保护状态已变化，请重新确认。"] : []
        if permanentCount > 0 { lines.append("\(permanentCount) 条普通历史将被永久删除，无法恢复。") }
        if protectedCount > 0 { lines.append("\(protectedCount) 条记录将移到最近删除，保留 \(HistoryLimits.trashDays) 天。") }
        if includesFiles { lines.append("文件记录只删除 ZaFe 引用，不会删除原文件。") }
        return lines.joined(separator: "\n")
    }
}

@MainActor @Observable
final class AppController: NSResponder, NSWindowDelegate, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let statusIcon: NSImage? = {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size)
        for name in ["ZaFe-MenuBar", "ZaFe-MenuBar@2x"] {
            guard let url = Bundle.module.url(forResource: name, withExtension: "png"),
                  let data = try? Data(contentsOf: url),
                  let representation = NSBitmapImageRep(data: data) else { continue }
            representation.size = size
            image.addRepresentation(representation)
        }
        guard !image.representations.isEmpty else {
            return FoldIcon.image("square.stack.3d.up", size: 16)
        }
        image.isTemplate = true
        image.accessibilityDescription = "ZaFe"
        return image
    }()

    let store: LibraryStore
    let clipboard: ClipboardMonitor
    let settings: AppSettings
    let loginItems: LoginItemSettings
    let hotKey = GlobalHotKey()
    var showingWelcome = false
    let captureTools: CaptureTools
    let translation: TranslationController
    let temporaryContent: TemporaryContentStore
    let actions: RecordActionService
    @ObservationIgnored let selection = LibrarySelectionModel()
    var mainFilter: LibraryFilter? {
        get { selection.mainFilter }
        set { selection.mainFilter = newValue }
    }
    var mainSelectedIDs: Set<UUID> {
        get { selection.mainSelectedIDs }
        set { selection.setSelectedIDs(newValue, visible: mainRecords) }
    }
    var mainSelection: UUID? {
        get { selection.mainSelection }
        set { selection.mainSelection = newValue }
    }
    var mainOptions: LibraryOptions {
        get { selection.mainOptions }
        set { selection.mainOptions = newValue }
    }
    var mainQuery: String {
        get { selection.mainQuery }
        set { selection.mainQuery = newValue }
    }
    var quickFilter: LibraryFilter {
        get { selection.quickFilter }
        set { selection.quickFilter = newValue }
    }
    var quickQuery: String {
        get { selection.quickQuery }
        set { selection.quickQuery = newValue }
    }
    var quickSelection: UUID? {
        get { selection.quickSelection }
        set { selection.quickSelection = newValue }
    }
    var quickDetailID: UUID? {
        get { selection.quickDetailID }
        set { selection.quickDetailID = newValue }
    }
    var isPinned = false
    var pendingDeletion: DeleteRequest?
    /// 刚刚复制成功的记录，让面板在原地（行内/详情页）给出反馈，而不是只闪菜单栏图标。
    var copiedRecordID: UUID?
    private(set) var copyOrigin = OperationOrigin.manager
    @ObservationIgnored private var copyFeedbackTask: Task<Void, Never>?
    @ObservationIgnored private var copyHighlightTask: Task<Void, Never>?
    @ObservationIgnored private var panel: QuickPanel?
    @ObservationIgnored private(set) var quickHost: (any QuickPanelHost)?
    @ObservationIgnored lazy var desktopNotes = DesktopNoteManager(controller: self)
    @ObservationIgnored private var floatingBall: DesktopFloatingBall?
    @ObservationIgnored lazy var windows = WindowCoordinator(controller: self)
    @ObservationIgnored private var previousApplication: NSRunningApplication?
    @ObservationIgnored private let previousChecks = NSMapTable<NSTextView, NSNumber>.weakToStrongObjects()
    @ObservationIgnored private var localKeyMonitor: Any?
    @ObservationIgnored private var cleanupTimer: Timer?
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored var statusItem: NSStatusItem?
    @ObservationIgnored var onDockChange: (() -> Void)?
    @ObservationIgnored var onSelectionStart: (() -> Void)?

    init(store: LibraryStore, settings: AppSettings, pasteboard: NSPasteboard = .general,
         clipboardAccess: (() -> ClipboardMonitor.AccessPolicy)? = nil,
         temporaryContent: TemporaryContentStore = TemporaryContentStore(),
         loginItems: LoginItemSettings = LoginItemSettings()) {
        self.loginItems = loginItems
        self.store = store
        self.settings = settings
        self.temporaryContent = temporaryContent
        let clipboard = ClipboardMonitor(store: store, pasteboard: pasteboard, accessPolicy: clipboardAccess)
        self.clipboard = clipboard
        actions = RecordActionService(store: store, clipboard: clipboard, temporaryContent: temporaryContent)
        captureTools = CaptureTools(store: store, clipboard: clipboard, pasteboard: pasteboard)
        translation = TranslationController(settings: settings, clipboard: clipboard)
        super.init()
        store.onPermanentDeletion = { [weak temporaryContent] ids in temporaryContent?.purge(ids) }
        store.currentSurface = { [weak self] in
            guard let self, let window = NSApp?.keyWindow else { return .library }
            if window === panel { return .quick }
            if let desktop = window as? DesktopNotePanel { return .desktop(desktop.state.id) }
            if window === windows.noteEditorWindow, let id = windows.noteEditorID { return .editor(id) }
            return .library
        }
        store.beforeNotesDeleted = { [weak self] ids in
            guard let self else { return true }
            if let id = quickDetailID, ids.contains(id), !finishQuickEditing() { return false }
            if let id = mainSelection, ids.contains(id), !finishLibraryDraft() { return false }
            if let id = windows.noteEditorID, ids.contains(id), !windows.finishNoteEditorEditing() { return false }
            return desktopNotes.panels.values.allSatisfy { !ids.contains($0.state.id) || $0.inputHost.finishEditing() }
        }
        store.onNotesDeleted = { [weak self] ids in
            guard let self else { return }
            for id in ids {
                desktopNotes.panels[id]?.close()
                if windows.noteEditorID == id { windows.noteEditorWindow?.close() }
            }
        }
        nextResponder = NSApp
        NotificationCenter.default.addObserver(self, selector: #selector(configureFieldEditor(_:)),
            name: NSTextView.didChangeSelectionNotification, object: nil)
        translation.onManageEngines = { [weak self] engine in self?.openTranslationSettings(engine: engine) }
        captureTools.onCaptureActivityChanged = { [weak self] in
            guard let self else { return }
            if self.captureTools.isSelecting { self.onSelectionStart?() }
            self.translation.isSelectingScreen = self.captureTools.isSelecting
            self.updateDesktopFloatingBall()
        }
        hotKey.onRelease = { [weak self] action in
            if action == .peekPins { self?.captureTools.endPinPeek() }
        }
        hotKey.onPress = { [weak self] in self?.performShortcut($0) }
        for action in HotKeyAction.allCases {
            do { try hotKey.register(action, shortcut: settings.shortcut(for: action)) }
            catch { store.notify("\(action.title)：\(error.localizedDescription)") }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                return self.handleKey(event) == nil
            }
            return consumed ? nil : event
        }
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.cleanup() }
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            guard let processIdentifier = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier,
                  processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated {
                self?.previousApplication = NSRunningApplication(processIdentifier: processIdentifier)
                self?.captureTools.otherApplicationActivated(processIdentifier)
            }
        }
        clipboard.start()
    }

    var quickRecords: [LibraryRecord] { store.visibleRecords(query: quickQuery, filter: quickFilter) }
    var mainRecords: [LibraryRecord] { store.visibleRecords(query: mainQuery, filter: mainFilter ?? .all, options: mainOptions) }
    var quickDetail: LibraryRecord? {
        guard let quickDetailID else { return nil }
        return store.records.first { $0.id == quickDetailID && $0.deletedAt == nil }
    }

    required init?(coder: NSCoder) { return nil }

    func finishLibraryDraft() -> Bool {
        guard let host = windows.libraryHost as? NativeLibraryController, host.hasDraft else { return true }
        return host.finishEditing()
    }

    func flushNoteEditors() async -> Bool {
        guard await quickHost?.flushForTermination() != false,
              await windows.libraryHost?.flushForTermination() != false,
              windows.finishNoteEditorEditing(),
              desktopNotes.panels.values.allSatisfy({ $0.inputHost.finishEditing() }) else { return false }
        return store.flush()
    }

    @objc private func configureFieldEditor(_ notification: Notification) {
        guard let editor = notification.object as? NSTextView, editor.isFieldEditor else { return }
        switch editor.contentType {
        case .zafeSearch, .zafeSetting, .zafeAnnotation:
            if previousChecks.object(forKey: editor) == nil {
                previousChecks.setObject(NSNumber(value: editor.enabledTextCheckingTypes), forKey: editor)
            }
            editor.disableAutomaticEditing()
        default:
            // AppKit reuses the same field editor for search and note titles.
            if let checks = previousChecks.object(forKey: editor) {
                previousChecks.removeObject(forKey: editor)
                editor.enabledTextCheckingTypes = checks.uint64Value
            }
        }
    }

    func stop() {
        NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: nil)
        desktopNotes.stop()
        store.imageOCR.cancelAll()
        savePanelFrame()
        translation.stop()
        hotKey.stop()
        captureTools.onCaptureActivityChanged = nil
        floatingBall?.hide()
        floatingBall = nil
        captureTools.stop()
        clipboard.stop()
        cleanupTimer?.invalidate()
        copyFeedbackTask?.cancel()
        copyHighlightTask?.cancel()
        temporaryContent.cleanup()
        windows.closeAll()
        quickHost?.close()
        quickHost = nil
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    func handleKey(_ event: NSEvent) -> NSEvent? {
        let responder = NSApp.keyWindow?.firstResponder
        if (responder as? NSTextView)?.hasMarkedText() == true { return event }
        if translation.isKey {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if let host = translation.nativeHost, host.languagePicker != nil {
                if event.keyCode == 53 && modifiers.isEmpty { host.languagePicker = nil; return nil }
                return event
            }
            if translation.isComposing, [36, 76, 53].contains(event.keyCode) { return event }
            if event.keyCode == 53, modifiers.isEmpty { translation.dismiss(); return nil }
            if [36, 76].contains(event.keyCode), modifiers == .command { translation.submit(); return nil }
            return event
        }
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "f", let key = NSApp.keyWindow {
            let host: (any QuickSearchHost)? = key === windows.mainWindow ? windows.libraryHost as? QuickSearchHost
                : key === panel && quickDetail == nil ? quickHost as? QuickSearchHost : nil
            if let field = host?.searchField, field.window === key {
                field.selectText(nil)
                return nil
            }
        }
        if [36, 49, 76].contains(event.keyCode), store.hasFocusedNotice { return event }
        let isEditingText = responder is NSTextView || responder is NSTextField
        if NSApp.keyWindow === windows.mainWindow, windows.libraryHost?.isEditingText == true { return event }
        if NSApp.keyWindow === panel, quickHost?.isEditingText == true { return event }
        if NSApp.keyWindow === panel {
            if showingWelcome {
                if event.keyCode == 53 { closeQuickPanel(); return nil }
                return event
            }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "c",
               !isEditingText, quickDetail == nil, let quickHost {
                if !event.isARepeat { quickHost.withHoveredRecord { $0.copyQuickRecord($1) } }
                return nil
            }
            guard modifiers.subtracting(.shift).isEmpty else { return event }
            if isEditingText, event.keyCode == 53 {
                if let text = responder as? NoteTextView, text.isResizingImage || text.hasSelectedImage { return event }
                panel?.makeFirstResponder(nil)
                return nil
            }
            if let detail = quickDetail {
                if event.keyCode == 53 {
                    if let textView = responder as? NoteTextView, textView.isResizingImage || textView.hasSelectedImage { return event }
                    closeQuickDetail()
                    return nil
                }
                if event.keyCode == 49, !isEditingText, canPreview(detail) {
                    preview(detail, origin: .quickPanel)
                    return nil
                }
                return event
            }
            if !isEditingText, modifiers.isEmpty, let native = quickHost as? NativeQuickPanelController,
               native.navigate(event.keyCode) { return nil }
            switch event.keyCode {
            case 53: closeQuickPanel(); return nil
            case 49:
                if !isEditingText, let quickHost {
                    if !event.isARepeat { quickHost.withHoveredRecord { $0.preview($1, origin: .quickPanel) } }
                    return nil
                }
                return event
            default: return event
            }
        }
        if NSApp.keyWindow === windows.mainWindow, !isEditingText,
           let native = windows.libraryHost as? NativeLibraryController, native.handleKey(event) {
            return nil
        }
        if NSApp.keyWindow === windows.mainWindow, mainFilter != .trash, mainSelectedIDs.count == 1, event.keyCode == 49, !isEditingText,
           let record = store.records.first(where: { $0.id == mainSelection }), canPreview(record) {
            preview(record, origin: .manager)
            return nil
        }
        return event
    }

    func toggleQuickPanel() {
        if showingWelcome {
            showingWelcome = false
            showQuickPanel()
            return
        }
        if panel?.isVisible == true { closeQuickPanel(); return }
        quickFilter = .all
        quickQuery = ""
        quickDetailID = nil
        showQuickPanel()
    }

    var shouldShowDockIcon: Bool {
        settings.dockMode.showsIcon(hasWindow: windows.hasDockWindow,
                                    hasMinimizedPreview: captureTools.hasMinimizedPreview)
    }

    func setDockMode(_ mode: DockMode) {
        settings.dockMode = mode
        onDockChange?()
    }

    func setSidebarVisible(_ visible: Bool) {
        guard visible != settings.sidebarVisible, store.flush() else { return }
        settings.sidebarVisible = visible
    }

    func setLiquidGlass(_ enabled: Bool) {
        settings.liquidGlassEnabled = enabled
        captureTools.applyWorkspaceTheme()
        windows.libraryHost?.applyTheme(settings.workspaceTheme)
        windows.settingsHost?.applyTheme(settings.workspaceTheme)
        floatingBall?.applyWorkspaceTheme(settings.workspaceTheme, glass: enabled)
    }

    func changeWorkspaceTheme(_ theme: WorkspaceTheme) {
        guard theme != settings.workspaceTheme else { return }
        settings.workspaceTheme = theme
        windows.applyTheme(theme)
        for panel in desktopNotes.panels.values { theme.apply(to: panel) }
        panel?.applyWorkspaceTheme(theme)
        translation.applyWorkspaceTheme()
        captureTools.applyWorkspaceTheme()
        floatingBall?.applyWorkspaceTheme(theme, glass: settings.liquidGlassEnabled)
    }

    func showQuickPanel() {
        if panel?.isVisible == true {
            if panel?.ignoresMouseEvents == false { panel?.makeKeyAndOrderFront(nil) }
            return
        }
        let savedFrame = QuickPanel.savedFrame(in: settings.defaults)
        if let application = NSWorkspace.shared.frontmostApplication, application.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApplication = application
        }
        if panel == nil {
            let window = QuickPanel.makeWindow()
            window.delegate = self
            window.nextResponder = self
            let native = NativeQuickPanelController(controller: self, panel: window)
            quickHost = native
            native.install()
            window.applyWorkspaceTheme(settings.workspaceTheme)
            panel = window
            if savedFrame == nil { positionPanel() }
        }
        if quickDetail == nil { quickSelection = nil }
        if let panel {
            let fallback = statusItem?.button?.window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            panel.setFrame(QuickPanel.constrainedFrame(savedFrame ?? panel.frame, visibleFrames: NSScreen.screens.map(\.visibleFrame), fallback: fallback), display: false)
        }
        quickHost?.show()
        savePanelFrame()
    }

    private func positionPanel() {
        guard let panel else { return }
        if let button = statusItem?.button, let window = button.window {
            let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
            let screen = window.screen ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let x = min(visible.maxX - panel.frame.width - 10, max(visible.minX + 10, anchor.midX - panel.frame.width / 2))
            panel.setFrameOrigin(NSPoint(x: x, y: visible.maxY - panel.frame.height - 8))
        } else { panel.center() }
    }

    func finishQuickEditing() -> Bool {
        (quickHost as? NativeQuickPanelController)?.finishEditing() ?? true
    }

    @discardableResult
    func closeQuickPanel(returnFocus: Bool = true) -> Bool {
        guard finishQuickEditing() else { return false }
        panel?.makeFirstResponder(nil)
        quickHost?.flushPendingNote()
        guard store.flush() else { return false }
        savePanelFrame()
        quickHost?.hide()
        if returnFocus, let previousApplication, previousApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApplication.activate()
        }
        return true
    }

    func activateFromQuick(_ record: LibraryRecord) {
        if record.kind == .note { showQuickDetail(record) }
        else if copy(record, origin: .quickPanel), !isPinned {
            closeQuickPanel()
            // 面板随即关闭，只能在菜单栏补一次确认。
            flashCopyConfirmation()
        }
    }

    @discardableResult
    func copy(_ record: LibraryRecord, pathsOnly: Bool = false, origin: OperationOrigin = .manager) -> Bool {
        guard actions.copy(record, pathsOnly: pathsOnly) else { return false }
        if pathsOnly {
            store.notify("已复制路径", level: .success, surface: origin == .quickPanel ? .quick : .library)
        } else { markCopied(record, origin: origin) }
        if panel?.isVisible != true && windows.mainWindow?.isVisible != true { flashCopyConfirmation() }
        return true
    }

    func copyQuickRecord(_ record: LibraryRecord) {
        copyRecordContents(record, origin: .quickPanel)
    }

    func copyRecordContents(_ record: LibraryRecord, origin: OperationOrigin) {
        guard record.deletedAt == nil else { return }
        guard record.kind == .note else {
            _ = copy(record, origin: origin)
            return
        }
        guard !record.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            store.notify("便签没有可复制的正文", level: .warning, surface: origin == .quickPanel ? .quick : .library)
            return
        }
        do {
            try actions.copyTextWithoutHistory(record.body)
            markCopied(record, origin: origin)
        } catch { store.report(error, record: record) }
    }

    private func markCopied(_ record: LibraryRecord, origin: OperationOrigin) {
        copyOrigin = origin
        copiedRecordID = record.id
        copyHighlightTask?.cancel()
        copyHighlightTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1_200)) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.copiedRecordID = nil
        }
    }

    func flashCopyConfirmation() {
        copyFeedbackTask?.cancel()
        guard let button = statusItem?.button else { return }
        button.image = FoldIcon.image("checkmark", size: 16)
        copyFeedbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(900)) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            statusItem?.button?.image = Self.statusIcon
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === panel {
            if captureTools.isSelecting || windows.notePreviewWindow?.isVisible == true { return }
            guard window.attachedSheet == nil, finishQuickEditing() else { return }
            quickHost?.flushPendingNote()
            window.makeFirstResponder(nil)
            if !isPinned, store.flush() {
                savePanelFrame()
                quickHost?.hide()
            }
        }
    }

    private func savePanelFrame() {
        guard let panel else { return }
        settings.defaults.set(NSStringFromRect(panel.frame), forKey: QuickPanel.frameKey)
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel, window.isVisible else { return }
        savePanelFrame()
    }

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel, window.isVisible, !window.inLiveResize else { return }
        savePanelFrame()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        savePanelFrame()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === panel, !finishQuickEditing() { return false }
        if sender === windows.noteEditorWindow, !windows.finishNoteEditorEditing() { return false }
        if sender === windows.notePreviewWindow { return true }
        sender.makeFirstResponder(nil)
        return store.flush()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows.windowWillClose(window)
    }

    func showManager() {
        guard closeQuickPanel(returnFocus: false) else { return }
        windows.showManager()
    }

    func showSettings(imageOCR: Bool = false) {
        guard closeQuickPanel(returnFocus: false) else { return }
        windows.showSettings(page: imageOCR ? .imageOCR : nil)
    }

    /// 翻译引擎管理页面；模型和凭据编辑仍打开原生安全表单。
    func openTranslationSettings(engine: TranslationEngineID? = nil) {
        guard closeQuickPanel(returnFocus: false) else { return }
        windows.showSettings(page: .engines, engine: engine)
    }

    func newNote(origin: OperationOrigin = .quickPanel) {
        guard (origin == .manager ? finishLibraryDraft() : finishQuickEditing()), let record = store.newNote() else { return }
        revealNote(record, origin: origin)
    }

    func convertToNote(_ source: LibraryRecord, origin: OperationOrigin) {
        guard origin != .manager || finishLibraryDraft(), let record = store.makeNote(from: source) else { return }
        store.notify("已转为便签，原记录已保留", level: .success)
        revealNote(record, origin: origin)
    }

    private func revealNote(_ record: LibraryRecord, origin: OperationOrigin) {
        switch origin {
        case .quickPanel, .background:
            quickFilter = .notes
            quickQuery = ""
            showQuickDetail(record)
        case .manager:
            _ = store.flush()
            showManager()
            mainFilter = .notes
            mainOptions = .init()
            mainQuery = ""
            mainSelection = record.id
        }
    }

    func editNote(_ record: LibraryRecord, origin: OperationOrigin) {
        switch origin {
        case .quickPanel, .background:
            showQuickDetail(record)
        case .manager:
            guard finishLibraryDraft(), store.flush() else { return }
            mainSelection = record.id
        }
    }

    func showDesktopNote(_ record: LibraryRecord) {
        guard record.kind == .note, record.deletedAt == nil else { return }
        if windows.noteEditorID == record.id {
            guard windows.finishNoteEditorEditing(), store.flush() else { return }
            windows.noteEditorWindow?.close()
        }
        guard store.flush() else { return }
        desktopNotes.show(record)
    }

    /// 富文本便签专用原生编辑器。
    func openNoteEditor(_ record: LibraryRecord) {
        guard record.kind == .note, record.deletedAt == nil else { return }
        if desktopNotes.panels[record.id] != nil {
            showDesktopNote(record)
            return
        }
        windows.openNoteEditor(record)
    }

    func reconcileMainSelection() {
        selection.reconcile(visible: mainRecords)
    }

    /// 内容库的单击/⌘/Shift 多选入口。
    func selectRecord(_ id: UUID, extending: Bool = false, toggling: Bool = false) {
        let filter = mainFilter ?? .all
        selection.select(id, extending: extending, toggling: toggling, visible: mainRecords) { id in
            store.records.contains { $0.id == id && $0.matches(mainQuery, filter: filter, options: mainOptions) }
        }
    }

    var isManagerKey: Bool { windows.mainWindow?.isKeyWindow == true }
    var isQuickPanelPresented: Bool {
        panel?.isVisible == true && panel?.ignoresMouseEvents == false && quickHost?.isPresented == true
    }

    func newNoteFromMenu() {
        newNote(origin: isManagerKey ? .manager : .quickPanel)
    }

    func addFilesFromMenu() {
        chooseFiles(origin: isManagerKey ? .manager : .background)
    }

    func showQuickDetail(_ record: LibraryRecord) {
        guard finishQuickEditing(), record.deletedAt == nil, record.kind == .note || record.kind == .files || record.isClipboard else { return }
        panel?.makeFirstResponder(nil)
        guard store.flush() else { return }
        if record.kind == .note, settings.autoPinNotes { isPinned = true }
        (quickHost as? NativeQuickPanelController)?.rememberPosition()
        quickSelection = record.id
        quickDetailID = record.id
        showQuickPanel()
    }

    func closeQuickDetail() {
        guard quickDetailID != nil else { return }
        if quickDetail != nil {
            guard finishQuickEditing() else { return }
            panel?.makeFirstResponder(nil)
            guard store.flush() else { return }
        }
        quickDetailID = nil
        quickSelection = nil
        panel?.makeFirstResponder(nil)
    }

    func changeHotKey(_ combination: HotKeyCombination, for action: HotKeyAction = .quickPanel) -> Bool {
        do {
            try hotKey.register(action, shortcut: combination)
            if action == .peekPins { captureTools.endPinPeek() }
            settings.setShortcut(combination, for: action)
            if action == .quickPanel { statusItem?.button?.toolTip = "打开快捷面板 · " + combination.label }
            NSApp?.mainMenu?.items.first?.submenu?.update()
            return true
        } catch { return false }
    }

    func performShortcut(_ action: HotKeyAction, sourceApplication: NSRunningApplication? = nil) {
        guard action == .screenshot || !captureTools.isSelecting else { return }
        switch action {
        case .quickPanel: toggleQuickPanel()
        case .screenshot: captureTools.begin()
        case .pinClipboard: captureTools.pinClipboard()
        case .restorePin: captureTools.restoreLastPin()
        case .peekPins: captureTools.beginPinPeek()
        case .translateInput, .translateClipboard, .translateSelection:
            let frontmost = sourceApplication ?? NSWorkspace.shared.frontmostApplication
            let source = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
            let origin: TranslationOrigin = action == .translateInput ? .input : (action == .translateClipboard ? .clipboard : .selection)
            if panel?.isVisible == true, !closeQuickPanel(returnFocus: false) { return }
            let anchor = statusItem?.button.flatMap { button in button.window?.convertToScreen(button.convert(button.bounds, to: nil)) }
            translation.open(origin, from: source, menuAnchor: anchor)
        }
    }

    func setDesktopFloatingBallEnabled(_ enabled: Bool) {
        settings.desktopFloatingBallEnabled = enabled
        updateDesktopFloatingBall()
    }

    func updateDesktopFloatingBall() {
        guard settings.desktopFloatingBallEnabled else {
            floatingBall?.hide()
            floatingBall = nil
            return
        }
        if captureTools.isCapturing {
            floatingBall?.hide()
        } else {
            if floatingBall == nil {
                let ball = DesktopFloatingBall(defaults: settings.defaults)
                ball.applyWorkspaceTheme(settings.workspaceTheme, glass: settings.liquidGlassEnabled)
                ball.onAction = { [weak self] in self?.performShortcut($0) }
                ball.canDelayCapture = { [weak self] in self?.captureTools.isCapturing == false }
                ball.onDrop = { [weak self] in self?.captureTools.pinDrop($0) == true }
                floatingBall = ball
            }
            floatingBall?.show()
        }
    }
}
