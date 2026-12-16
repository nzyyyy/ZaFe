import AppKit
import Observation
import Quartz
import SwiftUI
import UniformTypeIdentifiers

enum OperationOrigin: Equatable {
    case quickPanel, manager, background
}

struct DeleteRequest: Identifiable {
    let id = UUID()
    let origin: OperationOrigin
    let ids: Set<UUID>
    let protectedCount: Int
    let permanentCount: Int
    let includesFiles: Bool
}

@MainActor @Observable
final class AppController: NSResponder, NSWindowDelegate, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    fileprivate static let statusIcon: NSImage? = {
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
            return NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "ZaFe")
        }
        image.isTemplate = true
        image.accessibilityDescription = "ZaFe"
        return image
    }()

    let store: LibraryStore
    let clipboard: ClipboardMonitor
    let settings: AppSettings
    let loginItems = LoginItemSettings()
    let hotKey = GlobalHotKey()
    let captureTools: CaptureTools
    let translation: TranslationController
    let temporaryContent: TemporaryContentStore
    var mainFilter: LibraryFilter? = .all
    private var mainPrimarySelection: UUID?
    var mainSelectedIDs = Set<UUID>() {
        didSet {
            if let mainPrimarySelection, mainSelectedIDs.contains(mainPrimarySelection) { return }
            if mainSelectedIDs.count < 2 {
                mainPrimarySelection = mainSelectedIDs.first
            } else {
                mainPrimarySelection = mainRecords.first { mainSelectedIDs.contains($0.id) }?.id ?? mainSelectedIDs.first
            }
        }
    }
    var mainSelection: UUID? {
        get { mainPrimarySelection }
        set {
            mainPrimarySelection = newValue
            mainSelectedIDs = newValue.map { [$0] } ?? []
        }
    }
    var mainOptions = LibraryOptions()
    var mainQuery = ""
    var quickFilter: LibraryFilter = .all
    var quickQuery = ""
    var quickSelection: UUID?
    private var quickDetailID: UUID?
    var isPinned = false
    var isAdjustingPanelAppearance = false
    var pendingDeletion: DeleteRequest?
    /// 刚刚复制成功的记录，让面板在原地（行内/详情页）给出反馈，而不是只闪菜单栏图标。
    var copiedRecordID: UUID?
    @ObservationIgnored private var copyFeedbackTask: Task<Void, Never>?
    @ObservationIgnored private var copyHighlightTask: Task<Void, Never>?
    @ObservationIgnored private var panel: QuickPanel?
    @ObservationIgnored private var quickWeb: WebQuickPanelController?
    @ObservationIgnored lazy var desktopNotes = DesktopNoteManager(controller: self)
    @ObservationIgnored private var noteEditorID: UUID?
    @ObservationIgnored private var noteEditorWindow: NSWindow?
    @ObservationIgnored private var floatingBall: DesktopFloatingBall?
    @ObservationIgnored private var mainWindow: NSWindow?
    @ObservationIgnored private var webManager: WebLibraryController?
    @ObservationIgnored private var settingsWindow: NSWindow?
    @ObservationIgnored private var settingsWeb: WebSettingsController?
    @ObservationIgnored private var enginesWeb: WebEnginesController?
    @ObservationIgnored private var translationModelWindow: NSWindow?
    @ObservationIgnored private var translationCredentialWindow: NSWindow?
    @ObservationIgnored private var notePreviewWindow: NSWindow?
    @ObservationIgnored private var previewWeb: WebPreviewController?
    @ObservationIgnored private weak var notePreviewReturnWindow: NSWindow?
    @ObservationIgnored private weak var notePreviewReturnResponder: NSResponder?
    @ObservationIgnored private var previousApplication: NSRunningApplication?
    @ObservationIgnored private var localKeyMonitor: Any?
    @ObservationIgnored private var cleanupTimer: Timer?
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored private var previewURLs: [URL] = []
    @ObservationIgnored var statusItem: NSStatusItem?
    @ObservationIgnored var onSelectionStart: (() -> Void)?

    init(store: LibraryStore, settings: AppSettings, pasteboard: NSPasteboard = .general,
         temporaryContent: TemporaryContentStore = TemporaryContentStore()) {
        self.store = store
        self.settings = settings
        self.temporaryContent = temporaryContent
        clipboard = ClipboardMonitor(store: store, pasteboard: pasteboard)
        captureTools = CaptureTools(store: store, clipboard: clipboard, pasteboard: pasteboard)
        translation = TranslationController(settings: settings, clipboard: clipboard)
        super.init()
        store.onNotesDeleted = { [weak self] ids in
            guard let self else { return }
            for id in ids {
                desktopNotes.panels[id]?.close()
                if noteEditorID == id { noteEditorWindow?.close() }
            }
        }
        nextResponder = NSApp
        translation.onManageEngines = { [weak self] in self?.openTranslationSettings() }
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

    func flushNoteEditors() async -> Bool {
        guard await quickWeb?.flushWebNote() != false,
              await webManager?.flushWebNote() != false else { return false }
        return store.flush()
    }

    func stop() {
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
        notePreviewWindow?.close()
        noteEditorWindow?.close()
        noteEditorWindow = nil
        enginesWeb?.close()
        enginesWeb = nil
        translationModelWindow?.close()
        translationModelWindow = nil
        translationCredentialWindow?.close()
        translationCredentialWindow = nil
        settingsWeb?.close()
        settingsWeb = nil
        quickWeb?.close()
        quickWeb = nil
        webManager?.close()
        webManager = nil
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    func handleKey(_ event: NSEvent) -> NSEvent? {
        let responder = NSApp.keyWindow?.firstResponder
        if (responder as? NSTextView)?.hasMarkedText() == true { return event }
        if translation.isKey {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if translation.isComposing, [36, 76, 53].contains(event.keyCode) { return event }
            if event.keyCode == 53, modifiers.isEmpty { translation.dismiss(); return nil }
            if [36, 76].contains(event.keyCode), modifiers == .command { translation.submit(); return nil }
            return event
        }
        let isEditingText = responder is NSTextView || responder is NSTextField
        if NSApp.keyWindow === mainWindow, webManager?.isEditingText == true { return event }
        if NSApp.keyWindow === panel, quickWeb?.isEditingText == true { return event }
        if NSApp.keyWindow === panel {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "c",
               !isEditingText, !isAdjustingPanelAppearance, quickDetail == nil, let quickWeb {
                if !event.isARepeat { quickWeb.withHoveredRecord { $0.copyQuickRecord($1) } }
                return nil
            }
            guard modifiers.subtracting(.shift).isEmpty else { return event }
            if isAdjustingPanelAppearance {
                if event.keyCode == 53 { toggleQuickPanelAppearance(); return nil }
                return event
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
            switch event.keyCode {
            case 53: closeQuickPanel(); return nil
            case 49:
                if !isEditingText, let quickWeb {
                    if !event.isARepeat { quickWeb.withHoveredRecord { $0.preview($1, origin: .quickPanel) } }
                    return nil
                }
                return event
            default: return event
            }
        }
        if NSApp.keyWindow === mainWindow, mainFilter != .trash, event.keyCode == 49, !isEditingText,
           let record = store.records.first(where: { $0.id == mainSelection }), canPreview(record) {
            preview(record, origin: .manager)
            return nil
        }
        return event
    }

    func toggleQuickPanel() {
        if panel?.isVisible == true { closeQuickPanel(); return }
        quickFilter = .all
        quickQuery = ""
        quickDetailID = nil
        showQuickPanel()
    }

    func toggleQuickPanelAppearance() {
        panel?.makeFirstResponder(nil)
        isAdjustingPanelAppearance.toggle()
    }

    func changeWorkspaceLayout(_ layout: WorkspaceLayout) {
        guard layout != settings.workspaceLayout else { return }
        if webManager != nil {
            guard store.flush() else { return }
            settings.workspaceLayout = layout
            return
        }
        if let mainWindow, !mainWindow.makeFirstResponder(nil) { return }
        guard store.flush() else { return }
        settings.workspaceLayout = layout
    }

    func changeWorkspaceTheme(_ theme: WorkspaceTheme) {
        guard theme != settings.workspaceTheme else { return }
        settings.workspaceTheme = theme
        theme.apply(to: mainWindow, opaque: true)
        theme.apply(to: settingsWindow, opaque: true)
        theme.apply(to: notePreviewWindow)
        previewWeb?.applyTheme()
        theme.apply(to: noteEditorWindow, opaque: true)
        for panel in desktopNotes.panels.values { theme.apply(to: panel) }
        theme.apply(to: settingsWindow, opaque: true)
        enginesWeb?.applyTheme()
        theme.apply(to: translationModelWindow, opaque: true)
        theme.apply(to: translationCredentialWindow, opaque: true)
        panel?.applyWorkspaceTheme(theme)
        translation.applyWorkspaceTheme()
        captureTools.applyWorkspaceTheme()
        floatingBall?.applyWorkspaceTheme(theme)
        webManager?.applyTheme(theme)
        settingsWeb?.applyTheme(theme)
    }

    private func showQuickPanel() {
        if panel?.isVisible == true {
            if panel?.ignoresMouseEvents == false { panel?.makeKeyAndOrderFront(nil) }
            return
        }
        let savedFrame = QuickPanel.savedFrame(in: settings.defaults)
        if let application = NSWorkspace.shared.frontmostApplication, application.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApplication = application
        }
        if panel == nil {
            let window = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 466, height: 590),
                                    styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
            window.title = "ZaFe"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isFloatingPanel = true
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isMovableByWindowBackground = true
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.minSize = QuickPanel.minimumSize
            window.delegate = self
            window.nextResponder = self
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(button)?.isHidden = true
            }
            let web = WebQuickPanelController(controller: self, panel: window)
            quickWeb = web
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
        quickWeb?.show()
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

    func closeQuickPanel(returnFocus: Bool = true) {
        panel?.makeFirstResponder(nil)
        quickWeb?.flushPendingNote()
        guard store.flush() else { return }
        savePanelFrame()
        isAdjustingPanelAppearance = false
        quickWeb?.hide()
        if returnFocus, let previousApplication, previousApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApplication.activate()
        }
    }

    func activateFromQuick(_ record: LibraryRecord) {
        if record.kind == .note { showQuickDetail(record) }
        else if copy(record), !isPinned {
            closeQuickPanel()
            // 面板随即关闭，只能在菜单栏补一次确认。
            flashCopyConfirmation()
        }
    }

    @discardableResult
    func copy(_ record: LibraryRecord, pathsOnly: Bool = false) -> Bool {
        store.clearNotice()
        guard clipboard.copy(record, pathsOnly: pathsOnly) else { return false }
        if store.notice?.level != .warning {
            store.notify(pathsOnly ? "已复制路径" : "已复制", level: .success)
        }
        markCopied(record)
        if panel?.isVisible != true { flashCopyConfirmation() }
        return true
    }

    func copyQuickRecord(_ record: LibraryRecord) {
        guard record.deletedAt == nil else { return }
        guard record.kind == .note else {
            _ = copy(record)
            return
        }
        guard !record.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            store.notify("便签没有可复制的正文", level: .warning)
            return
        }
        do {
            try clipboard.copyTextWithoutHistory(record.body)
            markCopied(record)
            store.notify("已复制正文", level: .success)
        } catch { store.report(error, record: record) }
    }

    private func markCopied(_ record: LibraryRecord) {
        copiedRecordID = record.id
        copyHighlightTask?.cancel()
        copyHighlightTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1_200)) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.copiedRecordID = nil
        }
    }

    private func flashCopyConfirmation() {
        copyFeedbackTask?.cancel()
        guard let button = statusItem?.button else { return }
        button.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "已复制")
        copyFeedbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(900)) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            statusItem?.button?.image = Self.statusIcon
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === panel {
            if captureTools.isSelecting || notePreviewWindow?.isVisible == true { return }
            quickWeb?.flushPendingNote()
            window.makeFirstResponder(nil)
            if !isPinned, store.flush() {
                savePanelFrame()
                isAdjustingPanelAppearance = false
                quickWeb?.hide()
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
        if sender === notePreviewWindow { return true }
        sender.makeFirstResponder(nil)
        return store.flush()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === noteEditorWindow {
            noteEditorID = nil
            noteEditorWindow = nil
            return
        }
        if window === enginesWeb?.window {
            enginesWeb = nil
            return
        }
        if window === translationModelWindow {
            translationModelWindow = nil
            return
        }
        if window === translationCredentialWindow {
            translationCredentialWindow = nil
            return
        }
        guard window === notePreviewWindow else { return }
        notePreviewWindow = nil
        previewWeb = nil
        if let returnWindow = notePreviewReturnWindow, returnWindow.isVisible {
            returnWindow.makeKeyAndOrderFront(nil)
            if let responder = notePreviewReturnResponder { returnWindow.makeFirstResponder(responder) }
        }
        notePreviewReturnWindow = nil
        notePreviewReturnResponder = nil
    }

    func showManager() {
        closeQuickPanel(returnFocus: false)
        if webManager == nil {
            let manager = WebLibraryController(controller: self)
            webManager = manager
            mainWindow = manager.window
        }
        NSApp.activate()
        webManager?.show()
    }

    func showSettings(imageOCR: Bool = false) {
        closeQuickPanel(returnFocus: false)
        loginItems.refresh()
        if settingsWeb == nil {
            let web = WebSettingsController(controller: self)
            settingsWeb = web
            settingsWindow = web.window
        }
        NSApp.activate()
        settingsWeb?.show(imageOCR: imageOCR)
    }

    /// 翻译引擎管理使用网页列表；模型和凭据编辑仍打开原生安全表单。
    func openTranslationSettings() {
        if enginesWeb == nil {
            let web = WebEnginesController(controller: self)
            web.window.delegate = self
            enginesWeb = web
        }
        enginesWeb?.show()
    }

    func openTranslationModelEditor(_ configuration: ModelTranslationConfiguration?) {
        translationModelWindow?.close()
        translationModelWindow = nil
        let isNew = configuration == nil
        let config = configuration ?? ModelTranslationConfiguration()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 460),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = isNew ? "添加翻译模型" : "编辑翻译模型"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 460, height: 360)
        window.delegate = self
        let content = PanelHostingView(rootView: TranslationModelEditor(configuration: config, isNew: isNew) { [weak self] draft, key in
            guard let self else { return }
            try self.translation.saveModel(draft, key: key)
            self.translationModelWindow?.close()
            self.translationModelWindow = nil
        } delete: { [weak self] in
            guard let self else { return }
            try self.translation.deleteModel(config.id)
            self.translationModelWindow?.close()
            self.translationModelWindow = nil
        } cancelNew: { [weak self] in
            self?.translationModelWindow?.close()
            self?.translationModelWindow = nil
        })
        content.themeProvider = { [settings] in settings.workspaceTheme }
        window.contentView = content
        settings.workspaceTheme.apply(to: window, opaque: true)
        window.center()
        translationModelWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
    }

    func openTranslationCredentialEditor(_ engine: TranslationEngine) {
        translationCredentialWindow?.close()
        translationCredentialWindow = nil
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "\(engine.title) 凭据"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 320)
        window.delegate = self
        let content = PanelHostingView(rootView: TranslationEngineDetail(engine: engine, settings: settings))
        content.themeProvider = { [settings] in settings.workspaceTheme }
        window.contentView = content
        settings.workspaceTheme.apply(to: window, opaque: true)
        window.center()
        translationCredentialWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
    }

    func newNote(origin: OperationOrigin = .quickPanel) {
        guard let record = store.newNote() else { return }
        revealNote(record, origin: origin)
    }

    func convertToNote(_ source: LibraryRecord, origin: OperationOrigin) {
        guard let record = store.makeNote(from: source) else { return }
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
            _ = store.flush()
            mainSelection = record.id
        }
    }

    func showDesktopNote(_ record: LibraryRecord) {
        guard record.kind == .note, record.deletedAt == nil else { return }
        if noteEditorID == record.id {
            guard noteEditorWindow?.makeFirstResponder(nil) != false, store.flush() else { return }
            noteEditorWindow?.close()
        }
        guard store.flush() else { return }
        desktopNotes.show(record)
    }

    /// 富文本便签专用原生编辑器；网页中的“编辑便签”落到这里。
    func openNoteEditor(_ record: LibraryRecord) {
        guard record.kind == .note, record.deletedAt == nil else { return }
        if desktopNotes.panels[record.id] != nil {
            showDesktopNote(record)
            return
        }
        guard noteEditorWindow?.makeFirstResponder(nil) != false, store.flush() else { return }
        if let noteEditorWindow {
            noteEditorWindow.close()
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 620),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = record.displayTitle
        window.isReleasedWhenClosed = false
        window.delegate = self
        let content = PanelHostingView(rootView: RecordDetailView(record: record, controller: self, origin: .manager))
        content.themeProvider = { [settings] in settings.workspaceTheme }
        window.contentView = content
        settings.workspaceTheme.apply(to: window, opaque: true)
        window.center()
        noteEditorID = record.id
        noteEditorWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
    }

    func reconcileMainSelection() {
        let visible = mainRecords
        mainSelectedIDs.formIntersection(visible.map(\.id))
        if mainSelectedIDs.isEmpty, let first = visible.first { mainSelection = first.id }
    }

    /// 网页内容库的单击/⌘/Shift 多选入口。
    func selectRecord(_ id: UUID, extending: Bool = false, toggling: Bool = false) {
        if !extending && !toggling {
            let filter = mainFilter ?? .all
            guard store.records.contains(where: { $0.id == id && $0.matches(mainQuery, filter: filter, options: mainOptions) }) else { return }
            mainSelection = id
            return
        }
        let records = mainRecords
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        if extending, let anchor = mainSelection,
           let anchorIndex = records.firstIndex(where: { $0.id == anchor }) {
            let range = anchorIndex <= index ? anchorIndex...index : index...anchorIndex
            mainSelectedIDs = Set(records[range].map(\.id))
            mainPrimarySelection = id
        } else if toggling {
            if mainSelectedIDs.contains(id) {
                mainSelectedIDs.remove(id)
                if mainPrimarySelection == id { mainPrimarySelection = mainSelectedIDs.first }
            } else {
                mainSelectedIDs.insert(id)
                mainPrimarySelection = id
            }
        } else {
            mainSelection = id
        }
    }

    var isManagerKey: Bool { mainWindow?.isKeyWindow == true }

    func newNoteFromMenu() {
        newNote(origin: isManagerKey ? .manager : .quickPanel)
    }

    func addFilesFromMenu() {
        chooseFiles(origin: isManagerKey ? .manager : .background)
    }

    func showQuickDetail(_ record: LibraryRecord) {
        guard record.deletedAt == nil, record.kind == .note || record.kind == .files || record.isClipboard else { return }
        panel?.makeFirstResponder(nil)
        guard store.flush() else { return }
        if record.kind == .note, settings.autoPinNotes { isPinned = true }
        quickSelection = record.id
        quickDetailID = record.id
        showQuickPanel()
    }

    func closeQuickDetail() {
        guard quickDetailID != nil else { return }
        if quickDetail != nil {
            panel?.makeFirstResponder(nil)
            guard store.flush() else { return }
        }
        quickDetailID = nil
        quickSelection = nil
        panel?.makeFirstResponder(nil)
    }

    func chooseFiles(origin: OperationOrigin = .background) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = true
        picker.prompt = "添加"
        if origin == .quickPanel { closeQuickPanel(returnFocus: false) }
        NSApp.activate()
        picker.begin { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                if result == .OK { _ = self.addFiles(picker.urls, origin: origin) }
                else if origin == .quickPanel { self.showQuickPanel() }
            }
        }
    }

    @discardableResult
    func addFiles(_ urls: [URL], origin: OperationOrigin = .background) -> Bool {
        guard let record = store.addFiles(urls) else {
            if origin == .quickPanel { showQuickPanel() }
            return false
        }
        switch origin {
        case .quickPanel:
            quickFilter = .files
            quickQuery = ""
            quickDetailID = nil
            quickSelection = nil
            showQuickPanel()
        case .manager:
            showManager()
            mainFilter = .files
            mainOptions = .init()
            mainQuery = ""
            mainSelection = record.id
        case .background:
            mainFilter = .files
            mainOptions = .init()
            mainQuery = ""
            mainSelection = record.id
        }
        return true
    }

    @discardableResult
    func addDroppedFiles(_ urls: [URL], isLocal: Bool, origin: OperationOrigin = .background) -> Bool {
        guard !isLocal else { return false }
        return addFiles(urls.filter(\.isFileURL), origin: origin)
    }

    func pasteFiles(origin: OperationOrigin = .background) {
        guard let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else {
            store.notify("剪贴板中没有文件。", level: .warning)
            return
        }
        addFiles(urls, origin: origin)
    }

    func relocate(_ record: LibraryRecord, reference: FileReference) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = true
        picker.prompt = "重新关联"
        picker.message = reference.name
        picker.begin { [weak self] result in
            guard result == .OK, let url = picker.url else { return }
            MainActor.assumeIsolated { self?.store.relocate(record, referenceID: reference.id, to: url) }
        }
    }

    func openFile(_ record: LibraryRecord) {
        do {
            for url in try store.resolvedFiles(for: record) {
                if !NSWorkspace.shared.open(url) { store.notify("无法打开 \(url.lastPathComponent)") }
            }
        } catch { store.report(error, record: record) }
    }

    func revealFile(_ record: LibraryRecord) {
        do { NSWorkspace.shared.activateFileViewerSelecting(try store.resolvedFiles(for: record)) }
        catch { store.report(error, record: record) }
    }

    func canPreview(_ record: LibraryRecord) -> Bool {
        record.deletedAt == nil && record.kind != .note
    }

    func previewItemURLs(for record: LibraryRecord) throws -> [URL] {
        switch record.kind {
        case .files: try store.resolvedFiles(for: record)
        case .text, .image: [try temporaryContent.url(for: record, store: store)]
        case .note: []
        }
    }

    func preview(_ record: LibraryRecord, origin: OperationOrigin = .manager) {
        guard canPreview(record) else { return }
        do { presentPreview(try previewItemURLs(for: record), origin: origin) }
        catch { store.report(error, record: record) }
    }

    func previewNoteAttachment(_ record: LibraryRecord, attachmentID: UUID, origin: OperationOrigin) {
        guard record.kind == .note, record.deletedAt == nil, let data = record.noteDocumentData,
              let document = try? NoteDocument.decode(data), let image = document.image(id: attachmentID) else { return }
        do {
            let url = try store.noteAttachmentURL(for: record, image: image)
            guard FileManager.default.fileExists(atPath: url.path) else { throw LibraryError.missingImage }
            presentNotePreview(record, image: image)
        } catch { store.report(error, record: record) }
    }

    private func presentNotePreview(_ record: LibraryRecord, image: NoteImageMetadata) {
        let returnWindow = NSApp.keyWindow
        if returnWindow !== notePreviewWindow {
            notePreviewReturnWindow = returnWindow
            notePreviewReturnResponder = returnWindow?.firstResponder
        }
        if previewWeb == nil || notePreviewWindow == nil {
            let web = WebPreviewController(store: store, settings: settings)
            web.window.delegate = self
            previewWeb = web
            notePreviewWindow = web.window
        }
        previewWeb?.show(record: record, image: image)
    }

    private func presentPreview(_ urls: [URL], origin: OperationOrigin) {
        previewURLs = urls
        NSApp.activate()
        guard let previewPanel = QLPreviewPanel.shared() else { return }
        // Keep the originating window in the responder chain until Quick Look takes control.
        previewPanel.updateController()
        previewPanel.dataSource = self
        previewPanel.delegate = self
        previewPanel.reloadData()
        previewPanel.makeKeyAndOrderFront(nil)
        if origin == .quickPanel, !isPinned { closeQuickPanel(returnFocus: false) }
    }

    func saveImage(_ record: LibraryRecord, origin: OperationOrigin) {
        guard record.kind == .image, record.deletedAt == nil else { return }
        do {
            guard let imageURL = store.imageURL(for: record) else { throw LibraryError.missingImage }
            let metadata = try ImageContent.metadata(at: imageURL)
            let picker = NSSavePanel()
            picker.nameFieldStringValue = "图片." + metadata.fileExtension
            if let type = UTType(metadata.typeIdentifier) { picker.allowedContentTypes = [type] }
            picker.prompt = "导出"
            if origin == .quickPanel { closeQuickPanel(returnFocus: false) }
            NSApp.activate()
            picker.begin { [weak self] result in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if result == .OK, let url = picker.url {
                        do {
                            _ = try self.temporaryContent.exportImage(record, to: url, store: self.store)
                            self.store.notify("图片已导出", level: .success)
                        } catch { self.store.notify("图片导出失败：\(error.localizedDescription)") }
                    }
                    if origin == .quickPanel { self.showQuickPanel() }
                }
            }
        } catch { store.notify(error.localizedDescription) }
    }

    /// 网页列表拖出图片前由桥接调用，准备带正确扩展名的临时文件。
    func prepareDragURL(for record: LibraryRecord) -> URL? {
        guard record.deletedAt == nil, record.kind == .image else { return nil }
        return try? temporaryContent.url(for: record, store: store)
    }

    func draggingWriters(for record: LibraryRecord) throws -> [NSPasteboardWriting] {        guard record.deletedAt == nil else { return [] }
        switch record.kind {
        case .text:
            return [record.body as NSString]
        case .image:
            let data = try store.imageData(for: record)
            let metadata = try ImageContent.metadata(for: data)
            let url = try temporaryContent.url(for: record, store: store)
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            item.setData(data, forType: NSPasteboard.PasteboardType(metadata.typeIdentifier))
            return [item]
        case .files:
            return try store.readableFiles(for: record).map { $0 as NSURL }
        case .note:
            return []
        }
    }

    func requestDeletion(of records: [LibraryRecord], origin: OperationOrigin) {
        let active = records.filter { $0.deletedAt == nil }
        guard !active.isEmpty else { return }
        let permanentCount = active.filter { !$0.isProtected }.count
        if permanentCount == 0, active.count == 1 {
            store.clearNotice()
            if store.delete([active[0].id]), store.notice == nil {
                store.notify("已移到最近删除", level: .success)
            }
            return
        }
        pendingDeletion = DeleteRequest(origin: origin, ids: Set(active.map(\.id)), protectedCount: active.count - permanentCount,
                                        permanentCount: permanentCount, includesFiles: active.contains { $0.kind == .files })
    }

    func confirmPendingDeletion() {
        guard let request = pendingDeletion else { return }
        pendingDeletion = nil
        store.clearNotice()
        if store.delete(request.ids), store.notice == nil {
            store.notify(request.permanentCount > 0 ? "所选记录已删除" : "所选记录已移到最近删除", level: .success)
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { previewURLs[index] as NSURL }

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { !previewURLs.isEmpty }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = self; panel.delegate = self }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = nil; panel.delegate = nil; previewURLs = [] }
    }

    func changeHotKey(_ combination: HotKeyCombination, for action: HotKeyAction = .quickPanel) -> Bool {
        do {
            try hotKey.register(action, shortcut: combination)
            if action == .peekPins { captureTools.endPinPeek() }
            settings.setShortcut(combination, for: action)
            NSApp?.mainMenu?.items.first?.submenu?.update()
            return true
        } catch { store.notify(error.localizedDescription); return false }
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
            if panel?.isVisible == true { closeQuickPanel(returnFocus: false) }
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
                ball.applyWorkspaceTheme(settings.workspaceTheme)
                ball.onAction = { [weak self] in self?.performShortcut($0) }
                ball.canDelayCapture = { [weak self] in self?.captureTools.isCapturing == false }
                ball.onDrop = { [weak self] in self?.captureTools.pinDrop($0) == true }
                floatingBall = ball
            }
            floatingBall?.show()
        }
    }
}

final class NoteImagePreviewWindow: NSWindow {
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() } else { super.keyDown(with: event) }
    }
}

final class QuickPanel: NSPanel {
    static let minimumSize = NSSize(width: 380, height: 400)
    nonisolated static let cornerRadius: CGFloat = 12
    static let frameKey = "quickPanelFrame"
    var glassView: NSGlassEffectView?
    private var titlebarDragRegion: (rect: CGRect, viewportWidth: CGFloat)?

    func applyWorkspaceTheme(_ theme: WorkspaceTheme) {
        theme.apply(to: self)
        contentView?.layer?.cornerRadius = theme.panelRadius
        glassView?.cornerRadius = theme.panelRadius
    }

    static func savedFrame(in defaults: UserDefaults) -> NSRect? {
        guard let value = defaults.string(forKey: frameKey) else { return nil }
        let frame = NSRectFromString(value)
        guard [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height].allSatisfy(\.isFinite),
              frame.size.width > 0, frame.size.height > 0 else { return nil }
        return frame
    }

    static func constrainedFrame(_ frame: NSRect, visibleFrames: [NSRect], fallback: NSRect) -> NSRect {
        let screen = visibleFrames.max {
            let lhs = $0.intersection(frame), rhs = $1.intersection(frame)
            return (lhs.isNull ? 0 : lhs.width * lhs.height) < (rhs.isNull ? 0 : rhs.width * rhs.height)
        }
        let visible = (screen.flatMap { $0.intersects(frame) ? $0 : nil } ?? fallback).insetBy(dx: 8, dy: 8)
        let size = NSSize(width: min(visible.width, max(minimumSize.width, frame.width)),
                          height: min(visible.height, max(minimumSize.height, frame.height)))
        return NSRect(x: min(max(frame.minX, visible.minX), visible.maxX - size.width),
                      y: min(max(frame.minY, visible.minY), visible.maxY - size.height),
                      width: size.width, height: size.height)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func updateTitlebarDragRegion(_ payload: [String: Any]) {
        guard let x = payload["x"] as? Double, let y = payload["y"] as? Double,
              let width = payload["width"] as? Double, let height = payload["height"] as? Double,
              let viewportWidth = payload["viewportWidth"] as? Double,
              [x, y, width, height, viewportWidth].allSatisfy(\.isFinite),
              x >= 0, y >= 0, width > 0, height > 0, x + width <= viewportWidth else {
            titlebarDragRegion = nil
            return
        }
        titlebarDragRegion = (CGRect(x: x, y: y, width: width, height: height), viewportWidth)
    }

    func isInTitlebarDragRegion(_ locationInWindow: CGPoint) -> Bool {
        guard let contentView, let region = titlebarDragRegion,
              abs(contentView.bounds.width - region.viewportWidth) < 1 else { return false }
        let point = contentView.convert(locationInWindow, from: nil)
        let webPoint = CGPoint(x: point.x - contentView.bounds.minX, y: contentView.bounds.maxY - point.y)
        return region.rect.contains(webPoint)
    }

    override func sendEvent(_ event: NSEvent) {
        // Restore key status before AppKit can consume the click to focus the panel.
        if event.type == .leftMouseDown, !isKeyWindow, attachedSheet == nil { makeKey() }
        if event.type == .leftMouseDown, isMovable, attachedSheet == nil,
           isInTitlebarDragRegion(event.locationInWindow) {
            performDrag(with: event)
            return
        }
        super.sendEvent(event)
    }
}

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSDraggingDestination, NSMenuItemValidation {
    private var controller: AppController?
    private var statusItem: NSStatusItem?
    private var statusDropPanel: StatusDropPanel?
    private var dismissStatusDrop: Task<Void, Never>?
    private var statusDragMonitor: Any?
    private var statusDragTracking: Task<Void, Never>?
    private var statusMenuSource: NSRunningApplication?

    public override init() { super.init() }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let settings = AppSettings()
            let store = try LibraryStore(directory: LibraryStore.applicationDirectory(), settings: settings)
            let controller = AppController(store: store, settings: settings)
            self.controller = controller
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = AppController.statusIcon
            item.button?.target = self
            item.button?.action = #selector(statusClicked)
            item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            item.button?.toolTip = "ZaFe · \(settings.hotKeyLabel)"
            statusItem = item
            controller.statusItem = item
            controller.onSelectionStart = { [weak self] in
                self?.statusDragTracking?.cancel()
                self?.hideStatusDropPanel()
            }
            controller.desktopNotes.restore()
            controller.captureTools.restoreOpenPins()
            controller.updateDesktopFloatingBall()
            item.button?.window?.delegate = self
            item.button?.window?.registerForDraggedTypes([.fileURL])
            statusDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
                MainActor.assumeIsolated { self?.trackStatusDrag() }
            }
            installMenu()
            controller.captureTools.onPreviewDockChange = { [weak self] in self?.updateDockIcon() }
            updateDockIcon()
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法打开 ZaFe 资料库"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "退出")
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    private func trackStatusDrag() {
        statusDragTracking?.cancel()
        let pasteboard = NSPasteboard(name: .drag)
        let initialChangeCount = pasteboard.changeCount
        statusDragTracking = Task { [weak self] in
            var checkedCount = initialChangeCount
            var isFileDrag = false
            while !Task.isCancelled, NSEvent.pressedMouseButtons & 1 != 0 {
                if let self, let (anchor, visible) = self.statusDropAnchor() {
                    let trigger = StatusDropPanel.activationFrame(below: anchor, in: visible)
                    let pointer = NSEvent.mouseLocation
                    if !trigger.contains(pointer) && !anchor.contains(pointer) {
                        self.hideStatusDropPanel()
                    } else if self.statusDropPanel?.isVisible != true {
                        let count = pasteboard.changeCount
                        if count != checkedCount {
                            checkedCount = count
                            let metadata = try? await NSPasteboard(name: .drag).detectedMetadata(for: [\.contentType])
                            isFileDrag = count != initialChangeCount && metadata?.contentType != nil
                        }
                        if isFileDrag, !Task.isCancelled, NSEvent.pressedMouseButtons & 1 != 0,
                           pasteboard.changeCount == checkedCount, trigger.contains(NSEvent.mouseLocation),
                           self.statusDropPanel?.isVisible != true {
                            self.showStatusDropPanel(below: anchor, in: visible)
                        }
                    }
                }
                do { try await Task.sleep(for: .milliseconds(33)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.statusDragTracking = nil
            self?.scheduleStatusDropDismissal()
        }
    }

    private func statusDropAnchor() -> (NSRect, NSRect)? {
        guard let button = statusItem?.button, let window = button.window, let screen = window.screen else { return nil }
        return (window.convertToScreen(button.convert(button.bounds, to: nil)), screen.visibleFrame)
    }

    private func showStatusDropPanel(below anchor: NSRect, in visible: NSRect) {
        guard controller?.captureTools.isSelecting != true else { return }
        let panel = statusDropPanel ?? StatusDropPanel()
        panel.applyWorkspaceTheme(controller?.settings.workspaceTheme ?? .native)
        panel.delegate = self
        statusDropPanel = panel
        dismissStatusDrop?.cancel()
        panel.show(below: anchor, in: visible)
    }

    public func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSource == nil, sender.draggingSourceOperationMask.contains(.copy),
              sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else { return [] }
        dismissStatusDrop?.cancel()
        if let panel = statusDropPanel, sender.draggingDestinationWindow === panel {
            panel.setTargeted(true)
        } else if let (anchor, visible) = statusDropAnchor() {
            showStatusDropPanel(below: anchor, in: visible)
        }
        return .copy
    }

    public func draggingExited(_ sender: (any NSDraggingInfo)?) {
        statusDropPanel?.setTargeted(false)
        if statusDragTracking == nil { scheduleStatusDropDismissal() }
    }

    private func scheduleStatusDropDismissal() {
        guard statusDropPanel?.isVisible == true else { return }
        dismissStatusDrop?.cancel()
        // Keep the window available until AppKit delivers the drop or enters the other window.
        dismissStatusDrop = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) }
            catch { return }
            self?.hideStatusDropPanel()
        }
    }

    public func draggingEnded(_ sender: any NSDraggingInfo) {
        finishStatusDrag()
    }

    private func finishStatusDrag() {
        statusDragTracking?.cancel()
        statusDragTracking = nil
        hideStatusDropPanel()
    }

    public func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        finishStatusDrag()
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        return controller?.addDroppedFiles(urls, isLocal: sender.draggingSource != nil) == true
    }

    private func hideStatusDropPanel() {
        dismissStatusDrop?.cancel()
        dismissStatusDrop = nil
        guard let panel = statusDropPanel, panel.isVisible else { return }
        panel.orderOut(nil)
        panel.setTargeted(false)
    }

    private func installMenu() {
        let menu = NSMenu()
        let app = NSMenu()
        func add(_ title: String, _ selector: Selector, key: String = "") {
            let item = app.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.target = self
        }
        add("打开管理窗口", #selector(showManager), key: "0")
        add("新建便签", #selector(newNote), key: "n")
        add("新建桌面便签", #selector(newDesktopNote))
        add("添加文件…", #selector(addFiles), key: "o")
        app.addItem(.separator())
        for action in HotKeyAction.captureActions {
            let item = app.addItem(withTitle: action.title, action: #selector(captureCommand(_:)), keyEquivalent: "")
            item.tag = Int(action.rawValue)
            item.target = self
        }
        add("窗口画中画…", #selector(chooseWindowPin))
        add("桌面悬浮球", #selector(toggleDesktopFloatingBall))
        add("平铺贴图", #selector(tilePins))
        add("恢复上次排列", #selector(restorePinLayout))
        add("显示全部贴图", #selector(showPins))
        add("隐藏全部贴图", #selector(hidePins))
        add("解除所有贴图的鼠标穿透", #selector(disablePinPassThrough))
        app.addItem(.separator())
        app.addItem(.sectionHeader(title: "翻译"))
        for action in HotKeyAction.translationActions {
            let item = app.addItem(withTitle: action.title, action: #selector(translationCommand(_:)), keyEquivalent: "")
            item.tag = Int(action.rawValue)
            item.target = self
        }
        app.addItem(.separator())
        let appearance = NSMenu(title: "界面主题")
        for theme in WorkspaceTheme.allCases {
            let item = appearance.addItem(withTitle: theme.title, action: #selector(selectWorkspaceTheme(_:)), keyEquivalent: "")
            item.representedObject = theme.rawValue
            item.target = self
        }
        let appearanceItem = NSMenuItem(title: "界面主题", action: nil, keyEquivalent: "")
        appearanceItem.submenu = appearance
        app.addItem(appearanceItem)
        add("在 Dock 中显示", #selector(toggleDockIcon))
        add("设置…", #selector(showSettings), key: ",")
        app.addItem(.separator())
        add("退出 ZaFe", #selector(quit), key: "q")
        let root = NSMenuItem()
        root.submenu = app
        menu.addItem(root)
        let edit = NSMenu(title: "编辑")
        for (title, action, key) in [("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        let editRoot = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        editRoot.submenu = edit
        menu.addItem(editRoot)
        NSApp.mainMenu = menu
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if controller?.captureTools.isSelecting == true {
            return menuItem.action == #selector(quit) ||
                (menuItem.action == #selector(captureCommand(_:)) && menuItem.tag == Int(HotKeyAction.screenshot.rawValue))
        }
        if menuItem.action == #selector(restorePinLayout) { return controller?.captureTools.canRestorePinLayout == true }
        if menuItem.action == #selector(toggleDockIcon) {
            menuItem.state = controller?.settings.showInDock == true ? .on : .off
        }
        if menuItem.action == #selector(selectWorkspaceTheme(_:)) {
            guard let controller, let raw = menuItem.representedObject as? String else { return false }
            menuItem.state = controller.settings.workspaceTheme.rawValue == raw ? .on : .off
        }
        if menuItem.action == #selector(toggleDesktopFloatingBall) {
            guard let controller else { return false }
            menuItem.state = controller.settings.desktopFloatingBallEnabled ? .on : .off
        }
        if menuItem.action == #selector(captureCommand(_:)) || menuItem.action == #selector(translationCommand(_:)),
           let action = HotKeyAction(rawValue: UInt32(menuItem.tag)), let controller {
            controller.hotKey.registeredShortcut(for: action)?.apply(to: menuItem)
            if action == .screenshot { return !controller.captureTools.isCapturing }
        }
        return true
    }

    @objc private func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp, let button = statusItem?.button,
           let menu = NSApp.mainMenu?.items.first?.submenu {
            statusMenuSource = NSWorkspace.shared.frontmostApplication
            controller?.captureTools.trackingMenu = menu
            let timer = controller?.hotKey.trackScreenshotDuringMenu()
            defer {
                timer?.invalidate()
                controller?.captureTools.trackingMenu = nil
                statusMenuSource = nil
            }
            NSMenu.popUpContextMenu(menu, with: NSApp.currentEvent!, for: button)
        } else { controller?.toggleQuickPanel() }
    }
    @objc private func chooseWindowPin() {
        // Let the status menu finish restoring focus before ordering the picker.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.controller?.captureTools.chooseWindowPin() }
        }
    }
    @objc private func showManager() { controller?.showManager() }
    private func updateDockIcon() {
        guard let controller else { return }
        let show = controller.settings.showInDock || controller.captureTools.hasMinimizedPreview
        let policy: NSApplication.ActivationPolicy = show ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
        NSApp.dockTile.showPinThumbnail(controller.captureTools.dockThumbnail)
    }
    @objc private func toggleDockIcon() {
        controller?.settings.showInDock.toggle()
        updateDockIcon()
    }
    @objc private func selectWorkspaceTheme(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let theme = WorkspaceTheme(rawValue: raw) else { return }
        controller?.changeWorkspaceTheme(theme)
    }
    @objc private func showSettings() {
        // Wait for the status menu's event tracking to finish before activating ZaFe.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.controller?.showSettings() }
        }
    }
    @objc private func newDesktopNote() {
        if let controller, let note = controller.store.newNote() { controller.showDesktopNote(note) }
    }
    @objc private func newNote() { controller?.newNoteFromMenu() }
    @objc private func addFiles() { controller?.addFilesFromMenu() }
    @objc private func captureCommand(_ sender: NSMenuItem) {
        guard let action = HotKeyAction(rawValue: UInt32(sender.tag)) else { return }
        if action == .screenshot, NSApp.currentEvent?.type != .keyDown {
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated { self?.controller?.performShortcut(.screenshot) }
            }
        } else {
            controller?.performShortcut(action)
        }
    }
    @objc private func translationCommand(_ sender: NSMenuItem) {
        guard let action = HotKeyAction(rawValue: UInt32(sender.tag)) else { return }
        let source = statusMenuSource ?? NSWorkspace.shared.frontmostApplication
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.controller?.performShortcut(action, sourceApplication: source) }
        }
    }
    @objc private func toggleDesktopFloatingBall() {
        guard let controller else { return }
        controller.setDesktopFloatingBallEnabled(!controller.settings.desktopFloatingBallEnabled)
    }
    @objc private func tilePins() { controller?.captureTools.tilePins() }
    @objc private func restorePinLayout() { controller?.captureTools.restorePinLayout() }
    @objc private func showPins() { controller?.captureTools.setPinsVisible(true) }
    @objc private func hidePins() { controller?.captureTools.setPinsVisible(false) }
    @objc private func disablePinPassThrough() { controller?.captureTools.disablePinPassThrough() }
    @objc private func quit() { NSApp.terminate(nil) }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard controller?.captureTools.confirmQuit() != false else { return .terminateCancel }
        guard NSApp.keyWindow?.makeFirstResponder(nil) != false else { return .terminateCancel }
        Task { @MainActor in
            guard await controller?.flushNoteEditors() != false else {
                controller?.showManager()
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            controller?.stop()
            if let statusDragMonitor { NSEvent.removeMonitor(statusDragMonitor) }
            finishStatusDrag()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if controller?.captureTools.restoreMinimizedPreview() == true { return false }
        controller?.showManager()
        return true
    }
}
