import AppKit
import Carbon.HIToolbox
import SwiftUI

/// 设置与翻译引擎管理的原生宿主：保留设置窗口、快捷键录制、偏好读写和引擎编辑流程。
@MainActor @Observable
final class NativeSettingsController: NSObject, SettingsWindowHost, NSWindowDelegate {
    enum Editor: Equatable {
        case addModel(ModelTranslationConfiguration)
        case editModel(TranslationEngineID)
        case credentials(TranslationEngine)
    }

    let controller: AppController
    let window: NSWindow
    var page: SettingsPage = .general
    var selectedEngine: TranslationEngineID?
    var recordingAction: HotKeyAction?
    var editor: Editor?
    var editorDirty = false
    var annotationRows: [CaptureAnnotationSettings.Row] = []
    var errorMessage: String?
    var historyDaysDraft: String
    var historyCountDraft: String
    var historyMegabytesDraft: String

    @ObservationIgnored private let annotation = CaptureAnnotationSettings()
    @ObservationIgnored private var returnRequest: UUID?
    @ObservationIgnored weak var settingsMenu: NSMenu?
    @ObservationIgnored private var menuTimer: Timer?
    @ObservationIgnored private var pendingFront: Task<Void, Never>?

    private var hasSelectedEngine: Bool {
        let id = selectedEngine
        return id != nil && controller.settings.translationEnginePreferences.contains { $0.id == id }
    }

    var activeEntry: TranslationEnginePreference? {
        guard let id = selectedEngine else { return nil }
        return controller.settings.translationEnginePreferences.first { $0.id == id }
    }

    var isRecording: Bool { recordingAction != nil }

    init(controller: AppController) {
        self.controller = controller
        let settings = controller.settings
        historyDaysDraft = String(settings.historyDays)
        historyCountDraft = String(settings.historyCount)
        historyMegabytesDraft = String(settings.historyMegabytes)
        let settingsWindow = SettingsWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 548),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window = settingsWindow
        super.init()
        window.delegate = self
        window.title = "设置"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.backgroundColor = chromeColor(for: settings.workspaceTheme)
        window.center()

        settingsWindow.goBack = { [weak self] in self?.goBack() ?? false }
        settingsWindow.handleRecording = { [weak self] event in
            self?.handleRecordingEvent(event) ?? false
        }
        settingsWindow.handleScreenshot = { [weak self] event in
            self?.handleScreenshotEvent(event) ?? false
        }

        let host = PanelHostingView(rootView: NativeSettingsView(model: self))
        host.sizingOptions = []
        host.themeProvider = { [weak controller] in controller?.settings.workspaceTheme ?? .native }
        // Keep SwiftUI's changing fitting size out of the window's minimum-size calculation.
        let container = NSView(frame: settingsWindow.contentRect(forFrameRect: settingsWindow.frame))
        window.contentView = container
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentMinSize = NSSize(width: 620, height: 460)

        NotificationCenter.default.addObserver(self, selector: #selector(applicationActivated),
                                               name: NSApplication.didBecomeActiveNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(menuBegan),
                                               name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuEnded),
                                               name: NSMenu.didEndTrackingNotification, object: nil)
        applyTheme(settings.workspaceTheme)
    }

    private func chromeColor(for theme: WorkspaceTheme) -> NSColor {
        if theme == .native {
            return NSColor(srgbRed: 244 / 255, green: 245 / 255, blue: 249 / 255, alpha: 1)
        }
        return theme.palette?.surface ?? .windowBackgroundColor
    }

    // MARK: - SettingsWindowHost

    func show(page target: SettingsPage? = nil) {
        if let target, target != page { navigate(target) }
        controller.loginItems.refresh()
        if page == .history, !window.isVisible {
            syncHistoryDrafts()
            errorMessage = nil
        }
        if page.parent == .annotation { refreshAnnotation() }
        present()
    }

    func cancelFrontRequest() {
        pendingFront?.cancel()
        pendingFront = nil
    }

    func close() {
        cancelFrontRequest()
        stopTrackingMenu()
        NotificationCenter.default.removeObserver(self)
        window.orderOut(nil)
        window.contentView = nil
    }

    func applyTheme(_ theme: WorkspaceTheme) {
        theme.apply(to: window, opaque: true)
        window.backgroundColor = chromeColor(for: theme)
    }

    private func present() {
        pendingFront?.cancel()
        // AppKit can restore another window after dismissing a menu or activating ZaFe.
        pendingFront = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            pendingFront = nil
            guard canRestoreFront, !NSApp.isActive || !window.isKeyWindow || !window.occlusionState.contains(.visible) else { return }
            WindowCoordinator.bringForward(window)
            window.makeFirstResponder(nil)
        }
        WindowCoordinator.bringForward(window)
        window.makeFirstResponder(nil)
    }

    private var canRestoreFront: Bool {
        window.isVisible && !window.isMiniaturized && window.attachedSheet == nil &&
        !NSApp.isHidden && !controller.captureTools.isSelecting && returnRequest == nil
    }

    @objc private func applicationActivated() {
        if window.isVisible { controller.loginItems.refresh() }
        guard pendingFront != nil, canRestoreFront, !window.isKeyWindow else { return }
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Menu tracking

    @objc private func menuBegan(_ notification: Notification) {
        guard window.isVisible, !window.ignoresMouseEvents,
              NSApp.keyWindow == nil || NSApp.keyWindow === window,
              controller.captureTools.trackingMenu == nil,
              let menu = notification.object as? NSMenu,
              let timer = controller.hotKey.trackScreenshotDuringMenu()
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

    // MARK: - Window delegate

    func windowDidBecomeKey(_ notification: Notification) {
        if page.parent == .annotation { refreshAnnotation() }
        clearAutomaticFocus()
    }

    /// SwiftUI focuses its first control when the hosting view becomes first responder,
    /// leaving a persistent ring on the header button. Keep focus on the window until the user picks a control.
    private func clearAutomaticFocus() {
        clearFocusIfAutomatic()
        DispatchQueue.main.async { [weak self] in self?.clearFocusIfAutomatic() }
    }

    private func clearFocusIfAutomatic() {
        guard recordingAction == nil, window.attachedSheet == nil else { return }
        if let field = window.firstResponder as? NSTextView, field.isFieldEditor { return }
        if window.firstResponder is NSTextField { return }
        if window.firstResponder !== window { window.makeFirstResponder(nil) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard editor != nil, editorDirty else { return true }
        confirmLeaving { sender.close() }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        cancelFrontRequest()
        stopTrackingMenu()
        returnRequest = nil
        window.ignoresMouseEvents = false
        window.makeFirstResponder(nil)
        recordingAction = nil
        if editor != nil { finishEditing() }
    }

    private func confirmLeaving(_ proceed: @escaping @MainActor () -> Void) {
        guard window.attachedSheet == nil, returnRequest == nil else { return }
        guard editor != nil, editorDirty else { proceed(); return }
        let alert = NSAlert()
        alert.messageText = "放弃尚未保存的修改？"
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "放弃修改")
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { proceed() }
        }
    }

    // MARK: - Navigation

    func goBack() -> Bool {
        guard let parent = page.parent else { return false }
        navigate(parent)
        return true
    }

    func setSettingsTab(_ target: SettingsPage) throws {
        guard target != .addModel, target.parent != .engineDetail,
              target != .engineDetail || hasSelectedEngine else {
            throw AppActionError.invalidRequest
        }
        navigate(target)
    }

    func navigate(_ target: SettingsPage, engine: TranslationEngineID? = nil) {
        confirmLeaving { [weak self] in
            guard let self else { return }
            finishEditing()
            selectedEngine = target == .engineDetail ? engine ?? selectedEngine : nil
            if page != target { recordingAction = nil }
            if target == .history, page != target { syncHistoryDrafts() }
            page = target
            errorMessage = nil
            if target.parent == .annotation { refreshAnnotation() }
        }
    }

    func finishEditing() {
        guard editor != nil else {
            editorDirty = false
            return
        }
        window.makeFirstResponder(nil)
        editor = nil
        editorDirty = false
        errorMessage = nil
        if !hasSelectedEngine { selectedEngine = nil }
        page = selectedEngine == nil ? .engines : .engineDetail
    }

    func editorChanged(_ changed: Bool) {
        if editor != nil { editorDirty = changed }
    }

    func returnToLibrary() {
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

    // MARK: - General and history preferences

    func setLogin(_ enabled: Bool) {
        controller.loginItems.setEnabled(enabled)
    }

    func setAutoPinNotes(_ enabled: Bool) {
        controller.settings.autoPinNotes = enabled
        errorMessage = nil
    }

    func setDesktopFloatingBall(_ enabled: Bool) {
        controller.setDesktopFloatingBallEnabled(enabled)
        errorMessage = nil
    }

    func setSmartSelection(_ enabled: Bool) {
        controller.settings.smartSelectionEnabled = enabled
        errorMessage = nil
    }

    func revealLibrary() {
        NSWorkspace.shared.activateFileViewerSelecting([controller.store.directory])
    }

    func syncHistoryDrafts() {
        let settings = controller.settings
        historyDaysDraft = String(settings.historyDays)
        historyCountDraft = String(settings.historyCount)
        historyMegabytesDraft = String(settings.historyMegabytes)
    }

    func applyHistoryDrafts() async {
        func number(_ text: String) -> Int? {
            Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        do {
            if try await controller.applyHistory(days: number(historyDaysDraft), count: number(historyCountDraft),
                                                 megabytes: number(historyMegabytesDraft), in: window) {
                syncHistoryDrafts()
                errorMessage = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setAutomaticImageOCR(_ enabled: Bool) {
        controller.settings.automaticImageOCR = enabled
        if !enabled { controller.store.imageOCR.disableAutomatic() }
        errorMessage = nil
    }

    func togglePauseImages() {
        let index = controller.store.imageOCR
        index.setPaused(!index.paused)
    }

    func backfillImages(failed: Bool) {
        controller.store.imageOCR.backfill(failed: failed)
    }

    func requestBackfillImages(failed: Bool) {
        let stats = controller.store.imageOCR.stats
        let count = failed ? stats.failed : stats.missing
        guard count > 0 else { return }
        let alert = NSAlert()
        alert.messageText = "在本机识别这批图片？"
        alert.informativeText = "候选图片共 \(count) 张，已在队列中的图片会跳过。文字将随图片保存在本机。"
        alert.addButton(withTitle: "开始识别")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.backfillImages(failed: failed) }
        }
    }

    func clearImageIndex() {
        controller.store.clearOCR()
    }

    func requestClearImageIndex() {
        let alert = NSAlert()
        alert.messageText = "关闭并清除图片文字索引？"
        alert.informativeText = "停止所有识别任务，清除包括最近删除在内的识别文字和位置。原图和其他记录将保留。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "关闭并清除")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.clearImageIndex() }
        }
    }

    func openLoginSettings() { controller.loginItems.openSystemSettings() }
    func openClipboardSettings() { ClipboardMonitor.openClipboardSettings() }
    func openAccessibilitySettings() { controller.captureTools.openAccessibilitySettings() }
    func resumeClipboard() { controller.clipboard.resumeByUser() }

    // MARK: - Appearance

    func setLayout(_ layout: WorkspaceLayout) {
        controller.changeWorkspaceLayout(layout)
    }

    func setTheme(_ theme: WorkspaceTheme) {
        controller.changeWorkspaceTheme(theme)
    }

    // MARK: - Shortcuts

    func beginRecording(_ action: HotKeyAction) {
        errorMessage = nil
        window.makeFirstResponder(nil)
        recordingAction = action
    }

    func cancelRecording() {
        recordingAction = nil
    }

    func handleRecordingEvent(_ event: NSEvent) -> Bool {
        guard let action = recordingAction, event.type == .keyDown else { return false }
        if event.keyCode == 53 {
            recordingAction = nil
            return true
        }
        // Ignore modifier keys while waiting for the final key.
        if (54...63).contains(Int(event.keyCode)) { return true }
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        guard !flags.intersection([.control, .option, .command]).isEmpty else { return true }
        var modifiers: UInt32 = 0
        var label = ""
        if flags.contains(.control) { modifiers |= UInt32(controlKey); label += "⌃" }
        if flags.contains(.option) { modifiers |= UInt32(optionKey); label += "⌥" }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey); label += "⇧" }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey); label += "⌘" }
        guard let key = Self.keyLabel(for: event) else { return true }
        let combination = HotKeyCombination(code: UInt32(event.keyCode), modifiers: modifiers, label: label + key)
        recordingAction = nil
        if controller.changeHotKey(combination, for: action) {
            if controller.store.notice?.message.contains("快捷键") == true {
                controller.store.clearNotice()
            }
            errorMessage = nil
        }
        return true
    }

    private static func keyLabel(for event: NSEvent) -> String? {
        switch Int(event.keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return, kVK_ANSI_KeypadEnter: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Delete, kVK_ForwardDelete: return "Delete"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_DownArrow: return "↓"
        case kVK_UpArrow: return "↑"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        default:
            guard let chars = event.charactersIgnoringModifiers, let first = chars.first else { return nil }
            let value = String(first)
            return value == " " ? "Space" : value.uppercased()
        }
    }

    private func handleScreenshotEvent(_ event: NSEvent) -> Bool {
        guard !isRecording else { return false }
        guard window.attachedSheet == nil, !controller.captureTools.isSelecting,
              let shortcut = controller.hotKey.registeredShortcut(for: .screenshot),
              shortcut.code == UInt32(event.keyCode),
              shortcut.flags == event.modifierFlags.intersection([.control, .option, .command, .shift])
        else { return false }
        if !event.isARepeat { controller.hotKey.onPress?(.screenshot) }
        return true
    }

    // MARK: - Annotation settings

    func refreshAnnotation() {
        guard page.parent == .annotation else {
            annotationRows = []
            return
        }
        annotationRows = annotation.build(page)
    }

    func applyAnnotation(_ title: String, value: String) {
        guard page.parent == .annotation else { return }
        do {
            _ = annotation.build(page)
            try annotation.apply(title: title, value: value)
            errorMessage = nil
        } catch {
            errorMessage = title.contains("色板")
                ? "请输入最多 10 个有效的十六进制颜色，用空格分隔。"
                : error.localizedDescription
        }
        refreshAnnotation()
    }

    // MARK: - Translation engines

    var engineEntries: [TranslationEnginePreference] {
        controller.settings.translationEnginePreferences
    }

    func engineTag(_ entry: TranslationEnginePreference) -> String {
        switch entry.engine {
        case .apple: "A"
        case .online: "AI"
        case .youdao: "有"
        case .deepL: "D"
        }
    }

    func engineStatus(_ entry: TranslationEnginePreference) -> String {
        let settings = controller.settings
        switch entry.engine {
        case .apple:
            return "设备端"
        case .online:
            return entry.configuration?.apiProtocol.title ?? "未配置"
        case .youdao:
            return settings.youdaoUsesOfficialAPI
                ? (settings.youdaoTranslationConfigured ? "官方 API" : "缺少密钥")
                : "免密钥"
        case .deepL:
            return settings.deepLUsesOfficialAPI
                ? (settings.deepLTranslationConfigured ? "官方 API" : "缺少密钥")
                : "免密钥"
        }
    }

    func engineEnabledLabel(_ entry: TranslationEnginePreference) -> String {
        guard entry.enabled else { return "未启用" }
        return controller.settings.isTranslationEngineAvailable(entry) ? "已启用" : "待配置"
    }

    func engineIsAvailable(_ entry: TranslationEnginePreference) -> Bool {
        controller.settings.isTranslationEngineAvailable(entry)
    }

    func engineUsesOfficialAPI(_ entry: TranslationEnginePreference) -> Bool {
        switch entry.engine {
        case .youdao: controller.settings.youdaoUsesOfficialAPI
        case .deepL: controller.settings.deepLUsesOfficialAPI
        case .apple, .online: false
        }
    }

    func engineIsConfigured(_ entry: TranslationEnginePreference) -> Bool {
        switch entry.engine {
        case .youdao: controller.settings.youdaoTranslationConfigured
        case .deepL: controller.settings.deepLTranslationConfigured
        case .apple, .online: true
        }
    }

    func engine(_ id: TranslationEngineID) throws -> TranslationEnginePreference {
        guard let entry = engineEntries.first(where: { $0.id == id }) else {
            throw AppActionError.missingRecord
        }
        return entry
    }

    func openEngine(_ id: TranslationEngineID) {
        guard engineEntries.contains(where: { $0.id == id }) else { return }
        navigate(.engineDetail, engine: id)
    }

    func setEngineEnabled(_ id: TranslationEngineID, enabled: Bool) throws {
        _ = try engine(id)
        controller.translation.setEntry(id, enabled: enabled)
        errorMessage = nil
    }

    func moveEngine(_ id: TranslationEngineID, up: Bool) throws {
        let id = try engine(id).id
        guard let index = controller.settings.translationEnginePreferences.firstIndex(where: { $0.id == id }) else {
            throw AppActionError.missingRecord
        }
        let count = controller.settings.translationEnginePreferences.count
        let destination = up ? index - 1 : index + 2
        guard destination >= 0, destination <= count else { return }
        controller.settings.moveTranslationEngines(from: IndexSet(integer: index), to: destination)
        errorMessage = nil
    }

    func beginAddModel() {
        guard editor == nil else { return }
        editor = .addModel(ModelTranslationConfiguration())
        editorDirty = false
        errorMessage = nil
        page = .addModel
    }

    func beginEditModel(_ id: TranslationEngineID) throws {
        let entry = try engine(id)
        guard let configuration = entry.configuration else { throw AppActionError.missingRecord }
        guard editor == nil else { return }
        editor = .editModel(.model(configuration.id))
        editorDirty = false
        errorMessage = nil
        page = .editModel
    }

    func beginCredentials(_ id: TranslationEngineID) throws {
        let entry = try engine(id)
        guard entry.engine == .youdao || entry.engine == .deepL else { throw AppActionError.missingRecord }
        guard editor == nil else { return }
        editor = .credentials(entry.engine)
        editorDirty = false
        errorMessage = nil
        page = .credentials
    }

    func setOfficialAPI(_ id: TranslationEngineID, enabled: Bool) throws {
        let entry = try engine(id)
        let settings = controller.settings
        switch entry.engine {
        case .youdao:
            settings.youdaoUsesOfficialAPI = enabled
            if enabled, !settings.youdaoTranslationConfigured { try beginCredentials(id) }
        case .deepL:
            settings.deepLUsesOfficialAPI = enabled
            if enabled, !settings.deepLTranslationConfigured { try beginCredentials(id) }
        case .apple, .online:
            break
        }
        errorMessage = nil
    }

    func saveModel(_ draft: ModelTranslationConfiguration, key: String) throws {
        try controller.translation.saveModel(draft, key: key)
        finishEditing()
    }

    func deleteModelFromEditor(_ id: UUID) throws {
        try controller.translation.deleteModel(id)
        finishEditing()
    }

    func deleteModel(_ id: TranslationEngineID) throws {
        guard case .model(let modelID) = id, engineEntries.contains(where: { $0.id == id }) else {
            throw AppActionError.missingRecord
        }
        try controller.translation.deleteModel(modelID)
        if selectedEngine == id {
            selectedEngine = nil
            if editor != nil {
                finishEditing()
            } else {
                page = .engines
            }
        }
        errorMessage = nil
    }

    func requestDeleteModel(_ id: TranslationEngineID) {
        guard case .model = id, let entry = try? engine(id) else { return }
        let alert = NSAlert()
        alert.messageText = "删除「\(entry.title)」？"
        alert.informativeText = "模型配置和对应密钥会一并移除。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "删除")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            do { try self?.deleteModel(id) }
            catch { self?.errorMessage = error.localizedDescription }
        }
    }

    // MARK: - Page metadata

    func path(for page: SettingsPage) -> [SettingsPage] {
        switch page {
        case .annotationGeneral, .behavior, .tools, .palette, .shortcuts, .style:
            return [.capture, .annotation, page]
        case .annotation:
            return [.capture, .annotation]
        case .engines:
            return [.translate, .engines]
        case .engineDetail:
            return [.translate, .engines, .engineDetail]
        case .addModel:
            return [.translate, .engines, .addModel]
        case .editModel, .credentials:
            return [.translate, .engines, .engineDetail, page]
        default:
            return [page]
        }
    }

    func title(for page: SettingsPage) -> String {
        switch page {
        case .general: "通用"
        case .history: "剪贴板历史"
        case .capture: "屏幕捕获"
        case .translate: "翻译"
        case .appearance: "外观"
        case .annotation: "截图标注设置"
        case .annotationGeneral: "通用"
        case .tools: "工具栏"
        case .style: "默认样式"
        case .behavior: "工具行为"
        case .palette: "色板"
        case .shortcuts: "快捷键"
        case .engines: "翻译引擎管理"
        case .engineDetail: activeEntry?.title ?? "引擎配置"
        case .addModel: "添加翻译模型"
        case .editModel: "编辑翻译模型"
        case .credentials: "服务凭据"
        }
    }
}
