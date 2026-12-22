import AppKit
import ApplicationServices
import AVFoundation
import Observation
import Translation

@MainActor @Observable
final class TranslationController: NSObject, NSWindowDelegate {
    private static let normalPanelHeight: CGFloat = 560
    private static let minimumPanelHeight: CGFloat = 380
    private static let maximumPanelHeight: CGFloat = 760
    let model: TranslationModel
    let settings: AppSettings
    private(set) var issue: Issue?
    private var collapsedRuns: [TranslationEngineID: UUID] = [:]
    @ObservationIgnored var isSelectingScreen = false {
        didSet {
            if isSelectingScreen { selectionTask?.cancel() }
        }
    }
    var isPinned = false
    @ObservationIgnored var onManageEngines: ((TranslationEngineID?) -> Void)?
    @ObservationIgnored private let clipboard: ClipboardMonitor
    @ObservationIgnored private var panel: QuickPanel?
    @ObservationIgnored private var native: NativeTranslationPanelController?
    @ObservationIgnored private var isDismissing = false
    @ObservationIgnored private var returnApplication: NSRunningApplication?
    @ObservationIgnored private weak var returnWindow: NSWindow?
    @ObservationIgnored private weak var returnResponder: NSResponder?
    @ObservationIgnored private var selectionTask: Task<Void, Never>?
    @ObservationIgnored private var speech: AVSpeechSynthesizer?
    @ObservationIgnored private var resizeTask: Task<Void, Never>?
    @ObservationIgnored private var hasPresented = false

    @ObservationIgnored var requestSelectionAccess: () -> Bool = {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    enum Issue {
        case clipboardEmpty, clipboardDenied, selectionDenied
    }

    init(settings: AppSettings, clipboard: ClipboardMonitor, model: TranslationModel = TranslationModel()) {
        self.settings = settings
        self.clipboard = clipboard
        self.model = model
    }

    func applyWorkspaceTheme() {
        panel?.applyWorkspaceTheme(settings.workspaceTheme)
        native?.refreshTheme()
    }

    var isKey: Bool { panel?.isKeyWindow == true }
    var isComposing: Bool { native?.isComposing == true }
    var nativeHost: NativeTranslationPanelController? { native }

    func open(_ origin: TranslationOrigin, from application: NSRunningApplication?, menuAnchor: CGRect?) {
        native?.endEditingSession()
        selectionTask?.cancel()
        selectionTask = nil
        if panel?.isVisible != true {
            returnWindow = NSApp.keyWindow
            returnResponder = returnWindow?.firstResponder
            returnApplication = application
        } else if let application, application.processIdentifier != returnApplication?.processIdentifier {
            returnWindow = nil
            returnResponder = nil
            returnApplication = application
        }
        let pointer = NSEvent.mouseLocation
        switch origin {
        case .input:
            present(menuAnchor: menuAnchor, pointer: pointer)
        case .clipboard:
            do {
                let text = try clipboard.readTranslationText() ?? ""
                let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                present(text: empty ? "" : text, issue: empty ? .clipboardEmpty : nil, menuAnchor: menuAnchor, pointer: pointer)
            } catch {
                present(issue: .clipboardDenied, menuAnchor: menuAnchor, pointer: pointer)
            }
        case .selection:
            guard requestSelectionAccess() else {
                present(issue: .selectionDenied, menuAnchor: menuAnchor, pointer: pointer)
                return
            }
            guard let application, !application.isTerminated else {
                present(menuAnchor: menuAnchor, pointer: pointer)
                return
            }
            let pid = application.processIdentifier
            let clipboard = self.clipboard
            selectionTask = Task.detached(priority: .userInitiated) { [weak self] in
                guard !Task.isCancelled else { return }
                let selection = await TranslationSelection.read(pid: pid, clipboard: clipboard)
                await self?.showSelection(selection, from: pid, menuAnchor: menuAnchor, pointer: pointer)
            }
        }
    }

    private func showSelection(_ selection: TranslationSelection?, from pid: pid_t,
                               menuAnchor: CGRect?, pointer: CGPoint) {
        guard !Task.isCancelled else { return }
        selectionTask = nil
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        guard let selection else {
            present(menuAnchor: menuAnchor, pointer: pointer)
            return
        }
        present(text: selection.text, menuAnchor: menuAnchor, pointer: pointer)
    }

    func dismissInputIssue() { issue = nil }

    var outdatedEntries: [TranslationEnginePreference] {
        settings.enabledTranslationEntries.filter {
            model.needsUpdate($0.id) && !model.isRunning($0.id) && settings.isTranslationEngineAvailable($0)
        }
    }

    func updateOutdated() {
        for entry in outdatedEntries { translate(entry.id) }
    }

    func translate(_ id: TranslationEngineID) {
        guard let entry = settings.enabledTranslationEntries.first(where: { $0.id == id }) else { return }
        guard model.canTranslate else {
            native?.focusSource()
            return
        }
        model.translate(id, service: settings.remoteTranslationService(for: entry))
    }

    func isExpanded(_ run: TranslationRun) -> Bool { collapsedRuns[run.id] != run.job.id }

    func shouldRefreshOnExpansion(_ run: TranslationRun) -> Bool {
        guard case .success = run.state else { return false }
        return !isExpanded(run) && model.needsUpdate(run.id)
    }

    func toggleEngine(_ entry: TranslationEnginePreference) {
        guard settings.isTranslationEngineAvailable(entry) else {
            onManageEngines?(entry.id)
            return
        }
        if let run = model.run(for: entry.id), !shouldRefreshOnExpansion(run) {
            collapsedRuns[run.id] = isExpanded(run) ? run.job.id : nil
        } else {
            translate(entry.id)
        }
    }

    func submit() {
        guard let entry = settings.firstAvailableTranslationEntry else { return }
        translate(entry.id)
    }

    func setEntry(_ id: TranslationEngineID, enabled: Bool) {
        settings.setTranslationEntry(id, enabled: enabled)
        if !enabled { model.invalidate(id) }
    }

    func saveModel(_ configuration: ModelTranslationConfiguration, key: String) throws {
        if try settings.saveTranslationModel(configuration, key: key) {
            model.invalidate(.model(configuration.id))
        }
    }

    func deleteModel(_ id: UUID) throws {
        try settings.deleteTranslationModel(id)
        model.invalidate(.model(id))
    }

    func copy(_ engine: TranslationEngineID) {
        model.copy(engine, using: clipboard.copyTextWithoutHistory)
        if model.copyErrors[engine] != nil { collapsedRuns[engine] = nil }
    }

    func lookUp(_ word: String, engine: TranslationEngineID) {
        model.text = word
        translate(engine)
    }

    func pronounce(_ word: String, language: String) {
        guard let voice = AVSpeechSynthesisVoice(language: language) else { return }
        let synthesizer = speech ?? AVSpeechSynthesizer()
        speech = synthesizer
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: word)
        utterance.voice = voice
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        speech?.stopSpeaking(at: .immediate)
    }

    func updatePanelHeight(contentHeight: CGFloat, viewportHeight: CGFloat) {
        guard contentHeight > 0, viewportHeight > 0 else { return }
        resizeTask?.cancel()
        let delta = contentHeight - viewportHeight
        guard abs(delta) > 1 else { return }
        resizeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            self?.applyPanelHeight(delta: delta)
            self?.resizeTask = nil
        }
    }

    private func applyPanelHeight(delta: CGFloat) {
        guard let panel, panel.isVisible, let screen = panel.screen else { return }
        let available = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let minimum = min(Self.minimumPanelHeight, available.height)
        let maximum = min(Self.maximumPanelHeight, available.height)
        let target = min(max(panel.frame.height + delta, minimum), maximum)
        guard abs(target - panel.frame.height) > 1 else { return }
        let frame = Self.frame(for: panel.frame, visible: screen.visibleFrame, height: target)
        panel.setFrame(frame, display: true)
    }

    func stop() {
        dismiss(returnFocus: false)
        native?.close()
        native = nil
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }

    func dismiss(returnFocus: Bool = true) {
        guard !isDismissing else { return }
        isDismissing = true
        native?.endEditingSession()
        defer { isDismissing = false }
        speech?.stopSpeaking(at: .immediate)
        resizeTask?.cancel()
        resizeTask = nil
        selectionTask?.cancel()
        selectionTask = nil
        let wasKey = panel?.isKeyWindow == true
        let sourceApplication = returnApplication
        let sourceWindow = returnWindow
        let sourceResponder = returnResponder
        returnApplication = nil
        returnWindow = nil
        returnResponder = nil
        issue = nil
        panel?.orderOut(nil)
        guard returnFocus, wasKey else { return }
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if let sourceApplication, !sourceApplication.isTerminated {
            if frontmostPID == ProcessInfo.processInfo.processIdentifier { sourceApplication.activate() }
        } else if frontmostPID == ProcessInfo.processInfo.processIdentifier, let sourceWindow, sourceWindow.isVisible {
            sourceWindow.makeKey()
            if let sourceResponder { sourceWindow.makeFirstResponder(sourceResponder) }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel,
              panel.isVisible, native?.languagePicker == nil, !isSelectingScreen, !isPinned, panel.attachedSheet == nil else { return }
        dismiss(returnFocus: false)
    }

    private func present(text: String = "", issue: Issue? = nil,
                         menuAnchor: CGRect? = nil, pointer: CGPoint) {
        resizeTask?.cancel()
        resizeTask = nil
        self.issue = issue
        if hasPresented && (text.isEmpty || text == model.text) {
            model.resume(preferences: settings.translationLanguagePreferences)
        } else {
            collapsedRuns.removeAll()
            model.begin(text: text, target: .init(storageValue: settings.translationTarget),
                        preferences: settings.translationLanguagePreferences)
        }
        hasPresented = true
        if panel == nil {
            let window = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 510, height: Self.normalPanelHeight),
                                    styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
            window.title = "ZaFe 翻译"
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
            window.delegate = self
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
            let native = NativeTranslationPanelController(translation: self, panel: window)
            self.native = native
            window.applyWorkspaceTheme(settings.workspaceTheme)
            panel = window
        }
        guard let panel else { return }
        if !panel.isVisible {
            let point = menuAnchor.map { CGPoint(x: $0.midX, y: $0.midY) } ?? pointer
            let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
            if let screen {
                panel.setFrame(Self.frame(in: screen.visibleFrame, anchor: menuAnchor,
                                          pointer: point), display: true)
            } else { panel.center() }
        }
        native?.focusSource()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        panel.makeFirstResponder(nil)
    }

    static func frame(in visible: CGRect, anchor: CGRect?, pointer: CGPoint) -> CGRect {
        let available = visible.insetBy(dx: 8, dy: 8)
        let width = min(510, available.width)
        let height = min(normalPanelHeight, available.height)
        let x = (anchor?.midX ?? pointer.x) - width / 2
        let below = (anchor?.minY ?? pointer.y) - height - 8
        let y = anchor.flatMap { below < available.minY ? $0.maxY + 8 : nil } ?? below
        return CGRect(x: min(max(x, available.minX), available.maxX - width),
                      y: min(max(y, available.minY), available.maxY - height), width: width, height: height)
    }

    static func frame(for current: CGRect, visible: CGRect, height: CGFloat) -> CGRect {
        let available = visible.insetBy(dx: 8, dy: 8)
        let height = min(max(height, 0), available.height)
        var frame = current
        frame.size.height = height
        frame.origin.y = current.maxY - height
        if frame.minY < available.minY { frame.origin.y = available.minY }
        if frame.maxY > available.maxY { frame.origin.y = available.maxY - height }
        return frame
    }

    static func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}
