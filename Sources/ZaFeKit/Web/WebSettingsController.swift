import AppKit
import WebKit

enum SettingsPage: String {
    case general, history, capture, translate, appearance
    case annotation, annotationGeneral, tools, style, behavior, palette, shortcuts
    case engines, engineDetail, addModel, editModel, credentials

    var parent: Self? {
        switch self {
        case .annotation: .capture
        case .annotationGeneral, .tools, .style, .behavior, .palette, .shortcuts: .annotation
        case .engines: .translate
        case .addModel, .engineDetail: .engines
        case .editModel, .credentials: .engineDetail
        default: nil
        }
    }
}

private final class SettingsWindow: NSWindow {
    var goBack: (() -> Bool)?
    var handleScreenshot: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleScreenshot?(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            if event.charactersIgnoringModifiers == "[", goBack?() == true { return true }
            if event.charactersIgnoringModifiers == "w" { performClose(nil); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 设置页的 Web 宿主：系统标题栏 + 网页设置表单。
@MainActor
final class WebSettingsController: NSObject, WebMessageHandling, NSWindowDelegate {
    let controller: AppController
    private let bridge = WebMessageBridge()
    private let host: WebWorkspaceHost
    let window: NSWindow

    private var observation: WebObservation?
    private let snapshots = WebSnapshotScheduler()
    private var isLoading = false
    private var isLoaded = false
    private var page: SettingsPage = .general
    private var selectedEngine: String?
    private var hasSelectedEngine: Bool {
        controller.settings.translationEnginePreferences.contains { $0.id.webID == selectedEngine }
    }
    private let annotation = CaptureAnnotationSettings()
    private var editor: NSView?
    private var dirty = false
    private var returnRequest: UUID?
    private var recordingShortcut = false
    private weak var settingsMenu: NSMenu?
    private var menuTimer: Timer?
    private var pendingFront: Task<Void, Never>?

    init(controller: AppController) {
        self.controller = controller
        let configuration = WebPanelSupport.configuration(mode: "settings", window: "native", bridge: bridge)
        host = WebWorkspaceHost(
            frame: NSRect(x: 0, y: 0, width: 760, height: 548),
            configuration: configuration
        )
        let settingsWindow = SettingsWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 548),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window = settingsWindow
        super.init()
        window.delegate = self
        settingsWindow.handleScreenshot = { [weak self] event in
            guard let self, !recordingShortcut, window.attachedSheet == nil,
                  !controller.captureTools.isSelecting,
                  let shortcut = controller.hotKey.registeredShortcut(for: .screenshot),
                  shortcut.code == UInt32(event.keyCode),
                  shortcut.flags == event.modifierFlags.intersection([.control, .option, .command, .shift])
            else { return false }
            if !event.isARepeat { controller.hotKey.onPress?(.screenshot) }
            return true
        }
        NotificationCenter.default.addObserver(self, selector: #selector(applicationActivated),
                                               name: NSApplication.didBecomeActiveNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(menuBegan), name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuEnded), name: NSMenu.didEndTrackingNotification, object: nil)
        settingsWindow.goBack = { [weak self] in
            guard let self, let parent = page.parent else { return false }
            navigate(parent)
            return true
        }

        bridge.owner = self
        window.title = "设置"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.contentMinSize = NSSize(width: 620, height: 460)
        let container = NSView(frame: host.webView.frame)
        host.webView.autoresizingMask = [.width, .height]
        container.addSubview(host.webView)
        window.contentView = container
        window.backgroundColor = chromeColor(for: controller.settings.workspaceTheme)
        window.center()
        startObserving()
    }

    @objc private func menuBegan(_ notification: Notification) {
        // A popup can temporarily leave the app without a key window during menu tracking.
        guard window.isVisible, !window.ignoresMouseEvents,
              NSApp.keyWindow == nil || NSApp.keyWindow === window,
              controller.captureTools.trackingMenu == nil,
              let menu = notification.object as? NSMenu, let timer = controller.hotKey.trackScreenshotDuringMenu()
        else { return }
        settingsMenu = menu
        controller.captureTools.trackingMenu = menu
        menuTimer = timer
    }

    @objc private func menuEnded(_ notification: Notification) {
        if let menu = notification.object as? NSMenu, menu === settingsMenu { stopTrackingMenu() }
    }

    private func stopTrackingMenu() {
        menuTimer?.invalidate()
        menuTimer = nil
        if controller.captureTools.trackingMenu === settingsMenu { controller.captureTools.trackingMenu = nil }
        settingsMenu = nil
    }

    private func present() {
        pendingFront?.cancel()
        // AppKit can restore another window after dismissing a menu or activating ZaFe.
        pendingFront = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            pendingFront = nil
            guard canRestoreFront, !NSApp.isActive || !window.isKeyWindow || !window.occlusionState.contains(.visible) else { return }
            WindowCoordinator.bringForward(window, focus: editor ?? host.webView)
        }
        WindowCoordinator.bringForward(window, focus: editor ?? host.webView)
    }

    private var canRestoreFront: Bool {
        window.isVisible && !window.isMiniaturized && window.attachedSheet == nil &&
        !NSApp.isHidden && !controller.captureTools.isSelecting && returnRequest == nil
    }

    @objc private func applicationActivated() {
        guard pendingFront != nil, canRestoreFront, !window.isKeyWindow else { return }
        window.makeKeyAndOrderFront(nil)
    }

    func cancelFrontRequest() {
        pendingFront?.cancel()
        pendingFront = nil
    }

    func show(page target: SettingsPage? = nil) {
        if let target, target != page { navigate(target) }
        controller.loginItems.refresh()
        guard !isLoading else { return }
        if isLoaded {
            present()
            scheduleSnapshot()
            return
        }
        isLoading = true
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        Task { @MainActor in
            do {
                try await host.loadProduct()
                isLoaded = true
                try await applySnapshot()
                isLoading = false
                window.alphaValue = 1
                window.ignoresMouseEvents = false
                if !controller.captureTools.isSelecting {
                    present()
                }
            } catch {
                isLoaded = false
                isLoading = false
                window.orderOut(nil)
                window.alphaValue = 1
                window.ignoresMouseEvents = false
                controller.store.notify("设置网页加载失败：\(error.localizedDescription)")
            }
        }
    }

    func close() {
        cancelFrontRequest()
        stopTrackingMenu()
        NotificationCenter.default.removeObserver(self)
        snapshots.cancel()
        host.closeAndRemoveMessageHandler()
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
        observation = WebObservation(read: { [weak self] in
            guard let self else { return }
            _ = controller.settings.workspaceTheme
            _ = controller.settings.workspaceLayout
            _ = controller.settings.historyDays
            _ = controller.settings.historyCount
            _ = controller.settings.historyMegabytes
            _ = controller.settings.smartSelectionEnabled
            _ = controller.settings.automaticImageOCR
            _ = controller.store.imageOCR.pending
            _ = controller.store.imageOCR.paused
            _ = controller.store.revision
            _ = controller.settings.autoPinNotes
            _ = controller.settings.desktopFloatingBallEnabled
            _ = controller.settings.translationEnginePreferences
            _ = controller.settings.youdaoUsesOfficialAPI
            _ = controller.settings.youdaoTranslationConfigured
            _ = controller.settings.deepLUsesOfficialAPI
            _ = controller.settings.deepLTranslationConfigured
            _ = controller.settings.hotKeyLabel
            _ = controller.settings.shortcut(for: .screenshot)
            _ = controller.settings.shortcut(for: .pinClipboard)
            _ = controller.settings.shortcut(for: .restorePin)
            _ = controller.settings.shortcut(for: .peekPins)
            _ = controller.settings.shortcut(for: .translateInput)
            _ = controller.settings.shortcut(for: .translateClipboard)
            _ = controller.settings.shortcut(for: .translateSelection)
            _ = controller.loginItems.enabled
            _ = controller.loginItems.needsApproval
            _ = controller.loginItems.error
            _ = controller.clipboard.state
            _ = controller.store.notice
        }, onChange: { [weak self] in
            self?.scheduleSnapshot()
        })
        observation?.start()
    }

    private func scheduleSnapshot() {
        snapshots.schedule { [weak self] in
            try? await self?.applySnapshot()
        }
    }

    private func applySnapshot() async throws {
        guard isLoaded else { return }
        var snapshot = WebSettingsSnapshotBuilder.make(controller: controller, tab: page.rawValue)
        if page == .engines || selectedEngine != nil {
            snapshot.selectedEngine = selectedEngine
            snapshot.engines = WebEnginesSnapshotBuilder.make(settings: controller.settings).engines
        }
        if page.parent == .annotation { snapshot.annotation = annotation.build(page) }
        try await host.applySnapshot(snapshot, method: "applySettingsSnapshot")
    }

    private func confirmLeaving(_ proceed: @escaping @MainActor () -> Void) {
        guard window.attachedSheet == nil, returnRequest == nil else { return }
        guard dirty else { proceed(); return }
        let alert = NSAlert()
        alert.messageText = "放弃尚未保存的修改？"
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "放弃修改")
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { proceed() }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard dirty else { return true }
        confirmLeaving { sender.close() }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        cancelFrontRequest()
        stopTrackingMenu()
        returnRequest = nil
        window.ignoresMouseEvents = false
        if editor != nil { finishEditing() }
    }

    private func navigate(_ target: SettingsPage, engine: String? = nil) {
        confirmLeaving { [weak self] in
            guard let self else { return }
            finishEditing()
            selectedEngine = target == .engineDetail ? engine ?? selectedEngine : nil
            if page != target { recordingShortcut = false }
            page = target
            scheduleSnapshot()
        }
    }

    func finishEditing() {
        guard let editor else { return }
        window.makeFirstResponder(nil)
        editor.removeFromSuperview()
        self.editor = nil
        dirty = false
        if !hasSelectedEngine { selectedEngine = nil }
        page = selectedEngine == nil ? .engines : .engineDetail
        scheduleSnapshot()
    }

    func embed(_ view: NSView, page: SettingsPage) {
        guard let container = window.contentView, editor == nil, returnRequest == nil else { return }
        self.page = page
        editor = view
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        // Keep the Web sidebar, title bar and breadcrumb accessible around the native form.
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 164),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            view.topAnchor.constraint(equalTo: container.topAnchor, constant: 110),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20)
        ])
        window.makeFirstResponder(nil)
        scheduleSnapshot()
    }

    func editorChanged(_ changed: Bool) {
        if editor != nil { dirty = changed }
    }

    private func returnToLibrary() {
        confirmLeaving { [weak self] in
            guard let self else { return }
            let request = UUID()
            returnRequest = request
            window.ignoresMouseEvents = true
            window.makeFirstResponder(nil)
            controller.windows.showManager { [weak self] shown in
                guard let self, returnRequest == request else { return }
                returnRequest = nil
                window.ignoresMouseEvents = false
                if shown { window.close() }
            }
        }
    }

    func handle(_ body: Any) async -> [String: Any] {
        guard let message = body as? [String: Any],
              let action = message["action"] as? String else {
            return ["ok": false, "error": "无效的请求"]
        }
        guard returnRequest == nil else { return ["ok": false] }
        let payload = message["payload"] as? [String: Any] ?? [:]
        do {
            switch action {
            case "setSettingsTab": try setSettingsTab(payload)
            case "recordingShortcut": recordingShortcut = payload["active"] as? Bool == true
            case "setHotKey":
                recordingShortcut = false
                try setHotKey(payload)
            case "applyHistory": try applyHistory(payload)
            case "setLogin": controller.loginItems.setEnabled(payload["enabled"] as? Bool == true)
            case "setAutomaticImageOCR":
                guard let enabled = payload["enabled"] as? Bool else { throw WebActionError.invalidRequest }
                controller.settings.automaticImageOCR = enabled
                if !enabled { controller.store.imageOCR.disableAutomatic() }
            case "backfillImages", "retryImages":
                let failed = action == "retryImages"
                let stats = controller.store.imageOCR.stats
                let count = failed ? stats.failed : stats.missing
                guard count > 0 else { break }
                let alert = NSAlert()
                alert.messageText = "在本机识别这批图片？"
                alert.informativeText = "候选图片共 \(count) 张，已在队列中的图片会跳过。文字将随图片保存在本机。"
                alert.addButton(withTitle: "开始识别")
                alert.addButton(withTitle: "取消")
                if await alert.beginSheetModal(for: window) == .alertFirstButtonReturn { controller.store.imageOCR.backfill(failed: failed) }
            case "pauseImages":
                controller.store.imageOCR.setPaused(!controller.store.imageOCR.paused)
            case "clearImageIndex":
                let alert = NSAlert()
                alert.messageText = "关闭并清除图片文字索引？"
                alert.informativeText = "停止所有识别任务，清除包括最近删除在内的识别文字和位置。原图和其他记录将保留。"
                alert.addButton(withTitle: "取消")
                alert.addButton(withTitle: "关闭并清除")
                if await alert.beginSheetModal(for: window) == .alertSecondButtonReturn { controller.store.clearOCR() }
            case "setAutoPinNotes":
                guard let enabled = payload["enabled"] as? Bool else { throw WebActionError.invalidRequest }
                controller.settings.autoPinNotes = enabled
            case "setFloatingBall": controller.setDesktopFloatingBallEnabled(payload["enabled"] as? Bool == true)
            case "setSmartSelection": controller.settings.smartSelectionEnabled = payload["enabled"] as? Bool == true
            case "setLayout": try setLayout(payload)
            case "setTheme": try setTheme(payload)
            case "revealLibrary": NSWorkspace.shared.activateFileViewerSelecting([controller.store.directory])
            case "openLoginSettings": controller.loginItems.openSystemSettings()
            case "openAnnotationSettings": navigate(.annotation)
            case "annotationChange":
                guard page.parent == .annotation, payload["page"] as? String == page.rawValue,
                      let title = payload["title"] as? String, let value = payload["value"] as? String,
                      value.utf8.count <= 256 else { throw WebActionError.invalidRequest }
                _ = annotation.build(page)
                try annotation.apply(title: title, value: value)
            case "openAccessibilitySettings": controller.captureTools.openAccessibilitySettings()
            case "openEngine":
                guard page == .engines, let id = payload["id"] as? String,
                      controller.settings.translationEnginePreferences.contains(where: { $0.id.webID == id })
                else { throw WebActionError.invalidRequest }
                navigate(.engineDetail, engine: id)
            case "returnToLibrary": returnToLibrary()
            case "resumeClipboard": controller.clipboard.resumeByUser()
            case "openClipboardSettings": WebRecordActions.openClipboardSettings()
            default:
                guard (page == .engines && action == "addModel") ||
                      (page == .engineDetail && action != "addModel" && payload["id"] as? String == selectedEngine)
                else { throw WebActionError.invalidRequest }
                try await handleEngineAction(action, payload)
                if page == .engineDetail, !hasSelectedEngine { navigate(.engines) }
            }
            scheduleSnapshot()
            return ["ok": true]
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    private func setSettingsTab(_ payload: [String: Any]) throws {
        guard let tab = payload["tab"] as? String, let target = SettingsPage(rawValue: tab),
              target != .addModel, target.parent != .engineDetail,
              target != .engineDetail || hasSelectedEngine else { throw WebActionError.invalidRequest }
        navigate(target)
    }

    private func setHotKey(_ payload: [String: Any]) throws {
        guard let actionValue = payload["action"] as? Int,
              let action = HotKeyAction(rawValue: UInt32(clamping: actionValue)),
              let code = payload["code"] as? Int,
              let modifiers = payload["modifiers"] as? Int,
              let label = payload["label"] as? String,
              !label.isEmpty, label.utf8.count <= 64,
              code >= 0, modifiers > 0 else {
            throw WebActionError.invalidRequest
        }
        let combination = HotKeyCombination(
            code: UInt32(clamping: code),
            modifiers: UInt32(clamping: modifiers),
            label: label
        )
        _ = controller.changeHotKey(combination, for: action)
    }

    private func applyHistory(_ payload: [String: Any]) throws {
        let days = min(3_650, max(1, payload["days"] as? Int ?? controller.settings.historyDays))
        let count = min(100_000, max(1, payload["count"] as? Int ?? controller.settings.historyCount))
        let megabytes = min(100_000, max(1, payload["mb"] as? Int ?? controller.settings.historyMegabytes))
        controller.settings.historyDays = days
        controller.settings.historyCount = count
        controller.settings.historyMegabytes = megabytes
        controller.store.cleanup()
    }

    private func setLayout(_ payload: [String: Any]) throws {
        guard let value = payload["layout"] as? String,
              let layout = WorkspaceLayout(rawValue: value) else {
            throw WebActionError.invalidRequest
        }
        controller.changeWorkspaceLayout(layout)
    }

    private func setTheme(_ payload: [String: Any]) throws {
        guard let value = payload["theme"] as? String,
              let theme = WorkspaceTheme(rawValue: value) else {
            throw WebActionError.invalidRequest
        }
        controller.changeWorkspaceTheme(theme)
    }
}
