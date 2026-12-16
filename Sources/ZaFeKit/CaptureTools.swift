import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
final class CaptureTools {
    private let store: LibraryStore
    private let clipboard: ClipboardMonitor
    private let pasteboard: NSPasteboard
    private let pins: PinShelf
    private var panels: [CapturePanel] = []
    private var windowPicker: WindowPinPicker?
    private var captureTask: Task<Void, Never>?
    private var ocrWindow: CaptureOCRWindow?
    private var selected: CaptureSelection?
    private var returnApplication: NSRunningApplication?
    private var recorder: CaptureRecording?
    private var playbacks: [URL: RecordingPlayback] = [:]
    private var annotationSettingsWindow: NSWindow?
    private var annotationPreferencesWindow: CaptureAnnotationPreferencesWindow?
    private var restoreFocusAfterCapture: (() -> Void)?
    weak var trackingMenu: NSMenu?
    var onCaptureActivityChanged: (() -> Void)?
    private(set) var isSelecting = false
    var isCapturing: Bool { isSelecting || recorder != nil }

    @MainActor private struct Overlay {
        let screen: NSScreen
        let panel: CapturePanel
        let selection: CaptureSelection
    }

    init(store: LibraryStore, clipboard: ClipboardMonitor, pasteboard: NSPasteboard) {
        self.store = store
        self.clipboard = clipboard
        self.pasteboard = pasteboard
        pins = PinShelf(directory: store.directory.appendingPathComponent("Pins", isDirectory: true))
        pins.workspaceTheme = store.settings.workspaceTheme
        pins.report = { [weak self] error in self?.store.notify(error.localizedDescription) }
        pins.onCommand = { [weak self] command, canvas, window in self?.perform(command, canvas: canvas, host: window) }
    }

    func applyWorkspaceTheme() {
        let theme = store.settings.workspaceTheme
        pins.workspaceTheme = theme
        windowPicker?.model.theme = theme
        theme.apply(to: windowPicker)
        for panel in panels {
            theme.apply(to: panel)
            (panel.contentView as? CaptureSelection)?.workspaceTheme = theme
        }
        ocrWindow?.applyWorkspaceTheme(theme)
        recorder?.workspaceTheme = theme
        for playback in playbacks.values { playback.workspaceTheme = theme }
        theme.apply(to: annotationSettingsWindow, opaque: true)
        (annotationSettingsWindow?.contentViewController as? CaptureOptions)?.workspaceTheme = theme
        annotationPreferencesWindow?.applyTheme(theme)
    }

    func prepareSelection() {
        guard !isCapturing else { return }
        let current = NSWorkspace.shared.frontmostApplication
        returnApplication = current?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : current
        let window = NSApp.keyWindow
        restoreFocusAfterCapture = { [weak window, weak responder = window?.firstResponder, returnApplication] in
            if let window, window.isVisible, !window.isMiniaturized {
                if !window.styleMask.contains(.nonactivatingPanel) { NSApp.activate() }
                window.makeKeyAndOrderFront(nil)
                if let responder, window.firstResponder !== responder { window.makeFirstResponder(responder) }
            } else if let returnApplication, !returnApplication.isTerminated {
                returnApplication.activate()
            }
        }

        isSelecting = true
        NSCursor.crosshair.set()
        onCaptureActivityChanged?()
    }

    func begin() {
        if isSelecting {
            endSelection(restoreFocus: true)
            return
        }
        guard recorder == nil else {
            if recorder?.phase == .ready { recorder?.message = "请先关闭录屏准备窗口再截图" }
            NSSound.beep()
            return
        }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            trackingMenu?.cancelTrackingWithoutAnimation()
            showError(CaptureFailure.screenPermission, settings: true)
            return
        }
        prepareSelection()
        let windows = Self.visibleWindows()
        let smartSelectionEnabled = store.settings.smartSelectionEnabled
        let mouse = NSEvent.mouseLocation
        var overlays: [Overlay] = []
        for screen in NSScreen.screens {
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { continue }
            let selection = CaptureSelection(displayID: id, frame: screen.frame, windowRects: windows,
                                             smartSelectionEnabled: smartSelectionEnabled)
            selection.entryHintEnabled = !store.settings.hasCompletedScreenshotSelection
            selection.workspaceTheme = store.settings.workspaceTheme
            overlays.append(Overlay(screen: screen, panel: makePanel(frame: screen.frame, selection: selection),
                                    selection: selection))
        }
        guard !overlays.isEmpty else {
            trackingMenu?.cancelTrackingWithoutAnimation()
            endSelection(restoreFocus: true)
            showError(CaptureFailure.displayUnavailable)
            return
        }
        if let index = overlays.firstIndex(where: { $0.screen.frame.contains(mouse) }) { overlays.swapAt(0, index) }
        panels = overlays.map(\.panel)

        let targets = overlays.map {
            LegacyDisplayCapture.Target(displayID: $0.selection.displayID, frame: $0.screen.frame)
        }
        if let snapshots = LegacyDisplayCapture.capture(targets) {
            present(overlays, snapshots: snapshots)
            return
        }

        // The status menu may still be running its nested event loop.
        let sizes = overlays.map { overlay in
            let screen = overlay.screen
            return (overlay.selection.displayID, Int((screen.frame.width * screen.backingScaleFactor).rounded()),
                    Int((screen.frame.height * screen.backingScaleFactor).rounded()))
        }
        captureTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<[CGDirectDisplayID: CGImage], Error>
            do {
                result = .success(try await Self.captureWithScreenCaptureKit(sizes))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            RunLoop.main.perform(inModes: [.default, .eventTracking]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.panels.first === overlays.first?.panel else { return }
                    self.captureTask = nil
                    switch result {
                    case .success(let snapshots):
                        self.present(overlays.filter { snapshots[$0.selection.displayID] != nil }, snapshots: snapshots)
                    case .failure(let error):
                        self.trackingMenu?.cancelTrackingWithoutAnimation()
                        self.endSelection(restoreFocus: true)
                        self.showError(error)
                    }
                }
            }
        }
    }

    private func present(_ overlays: [Overlay], snapshots: [CGDirectDisplayID: CGImage]) {
        // Freeze the menu in the image before unwinding AppKit's tracking loop.
        if let menu = trackingMenu {
            menu.cancelTrackingWithoutAnimation()
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.panels.contains(where: { $0 === overlays.first?.panel }) else { return }
                    self.showOverlays(overlays, snapshots: snapshots)
                }
            }
        } else {
            showOverlays(overlays, snapshots: snapshots)
        }
    }

    private func showOverlays(_ overlays: [Overlay], snapshots: [CGDirectDisplayID: CGImage]) {
        panels = overlays.map(\.panel)
        for overlay in overlays {
            guard let image = snapshots[overlay.selection.displayID] else { continue }
            overlay.panel.backgroundColor = .black
            overlay.panel.isOpaque = true
            overlay.selection.installSnapshot(image)
        }
        for panel in panels { panel.orderFrontRegardless() }
        let first = overlays[0]
        focus(first.panel, selection: first.selection)
        first.selection.updateHover(at: first.selection.convert(first.panel.mouseLocationOutsideOfEventStream, from: nil))
    }

    private nonisolated static func captureWithScreenCaptureKit(
        _ sizes: [(CGDirectDisplayID, Int, Int)]
    ) async throws -> [CGDirectDisplayID: CGImage] {
        try Task.checkCancellation()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var snapshots: [CGDirectDisplayID: CGImage] = [:]
        for (id, width, height) in sizes {
            try Task.checkCancellation()
            guard let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let config = SCStreamConfiguration()
            config.width = width
            config.height = height
            config.showsCursor = false
            let filter = SCContentFilter(display: display, excludingWindows: [])
            snapshots[id] = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
        guard !snapshots.isEmpty else { throw CaptureFailure.displayUnavailable }
        return snapshots
    }

    private static func visibleWindows() -> [CaptureWindow] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return selectionWindows(from: windows)
    }

    static func selectionWindows(from windows: [[String: Any]]) -> [CaptureWindow] {
        windows.compactMap { window in
            guard let layer = window[kCGWindowLayer as String] as? Int,
                  let processID = window[kCGWindowOwnerPID as String] as? Int32,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width >= 20, rect.height >= 20,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return nil }
            let isMenuBar = layer == NSWindow.Level.mainMenu.rawValue
            guard isMenuBar || layer == NSWindow.Level.normal.rawValue ||
                    layer == NSWindow.Level.popUpMenu.rawValue ||
                    (processID == ProcessInfo.processInfo.processIdentifier && layer == NSWindow.Level.floating.rawValue)
            else { return nil }
            return CaptureWindow(processID: processID, frame: rect, isMenuBar: isMenuBar)
        }
    }

    private func makePanel(frame: CGRect, selection: CaptureSelection) -> CapturePanel {
        let panel = CapturePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        store.settings.workspaceTheme.apply(to: panel)
        panel.isOpaque = false
        panel.backgroundColor = NSColor.black.withAlphaComponent(0.06)
        panel.hasShadow = false
        panel.contentView = selection
        // Capture clicks on the menu bar while keeping pop-up menus above the overlay.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.hidesOnDeactivate = false
        panel.captureKey = { [weak selection] in selection?.key($0) == true }
        selection.onHover = { [weak self, weak panel, weak selection] in
            guard let self, let panel, let selection, selected == nil, !panel.isKeyWindow else { return }
            focus(panel, selection: selection)
        }
        selection.onCancel = { [weak self] in self?.endSelection(restoreFocus: true) }
        selection.onSelection = { [weak self, weak panel, weak selection] in
            guard let self, let panel, let selection else { return }
            if selection.entryHintEnabled { store.settings.hasCompletedScreenshotSelection = true }
            selected = selection
            focus(panel, selection: selection)
            for other in panels where other !== panel {
                (other.contentView as? CaptureSelection)?.cancelPendingWork()
                other.orderOut(nil)
            }
        }
        selection.onCommand = { [weak self, weak selection, weak panel] command in
            guard let self, let selection, let panel, let canvas = selection.canvas else { return }
            if command == .fullScreen { selection.select(selection.bounds); return }
            if command == .record { startRecording(from: selection, host: panel); return }
            perform(command, canvas: canvas, host: panel)
        }
        return panel
    }

    private func focus(_ panel: CapturePanel, selection: CaptureSelection) {
        for overlay in panels {
            (overlay.contentView as? CaptureSelection)?.isCurrentDisplay = overlay === panel
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(selection.canvas ?? selection)
        if !selection.isSelected {
            panel.invalidateCursorRects(for: selection)
            selection.updateSelectionCursor()
            // AppKit can reset the cursor as the new panel becomes key.
            DispatchQueue.main.async { [weak selection] in selection?.updateSelectionCursor() }
        }
    }

    private func endSelection(restoreFocus: Bool) {
        let wasSelecting = isSelecting
        captureTask?.cancel()
        captureTask = nil
        isSelecting = false
        let closing = panels
        panels.removeAll()
        selected = nil
        let restore = restoreFocusAfterCapture
        restoreFocusAfterCapture = nil
        returnApplication = nil
        for panel in closing {
            (panel.contentView as? CaptureSelection)?.cancelPendingWork()
            if let sheet = panel.attachedSheet { panel.endSheet(sheet, returnCode: .cancel) }
            panel.orderOut(nil)
        }
        if wasSelecting { NSCursor.arrow.set() }
        if restoreFocus { restore?() }
        onCaptureActivityChanged?()
    }

    func otherApplicationActivated(_ processID: pid_t) {
        guard isSelecting, processID != returnApplication?.processIdentifier else { return }
        endSelection(restoreFocus: false)
    }

    func pinClipboard() {
        guard !isSelecting else { return }
        do {
            guard let payload = try ClipboardMonitor.read(from: pasteboard) else { throw CaptureFailure.emptyClipboard }
            try pins.open(payload)
        } catch { showError(error) }
    }

    func pinDrop(_ pasteboard: NSPasteboard) -> Bool {
        guard !isCapturing else { return false }
        do {
            guard let payload = try ClipboardMonitor.read(from: pasteboard) else { return false }
            if case .files(let urls) = payload, urls.count == 1,
               let url = urls.first, let image = try Self.droppedImage(at: url) {
                return try pins.open(.image(image))
            }
            return try pins.open(payload)
        } catch {
            Task { [weak self] in self?.showError(error) }
            return false
        }
    }

    static func droppedImage(at url: URL) throws -> Data? {
        guard url.isFileURL else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = url.resolvingSymlinksInPath()
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey])
        guard values.isRegularFile == true, values.contentType?.conforms(to: .image) == true else { return nil }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: HistoryLimits.maximumItemBytes + 1) ?? Data()
        guard data.count <= HistoryLimits.maximumItemBytes else { throw LibraryError.tooLarge }
        try LibraryStore.validateImage(data)
        return data
    }

    func chooseWindowPin(replacing preview: WindowPinView? = nil) {
        guard !isSelecting else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            showError(CaptureFailure.screenPermission, settings: true)
            return
        }
        windowPicker?.close()
        let replacing = preview != nil
        let picker = WindowPinPicker(theme: store.settings.workspaceTheme) { [weak self, weak preview] source in
            guard let self, !isSelecting else { return }
            if replacing {
                guard let preview, preview.window?.isVisible == true else { return }
                preview.replaceSource(source)
            } else {
                let view = WindowPinView(source: source)
                view.changeSource = { [weak self, weak view] in
                    guard let view else { return }
                    self?.chooseWindowPin(replacing: view)
                }
                pins.openWindow(view)
                view.start()
            }
        }
        windowPicker = picker
        picker.orderFrontRegardless()
        picker.makeKey()
    }

    func restoreOpenPins() { pins.restoreOpen() }
    var dockThumbnail: NSImage? { pins.dockThumbnail }
    var hasMinimizedPreview: Bool { pins.hasMinimizedPreview }
    var onPreviewDockChange: (() -> Void)? {
        get { pins.onPreviewDockChange }
        set { pins.onPreviewDockChange = newValue }
    }
    func restoreMinimizedPreview() -> Bool { pins.restoreMinimizedPreview() }
    func restoreLastPin() { pins.restoreLast() }
    func tilePins() { pins.tile() }
    func restorePinLayout() { pins.restoreLayout() }
    var canRestorePinLayout: Bool { pins.canRestoreLayout }
    func beginPinPeek() { pins.beginPeek() }
    func endPinPeek() { pins.endPeek() }
    func setPinsVisible(_ visible: Bool) { pins.setPinsVisible(visible) }
    func disablePinPassThrough() { pins.disablePassThrough() }

    func openAnnotationSettings() {
        if annotationPreferencesWindow == nil {
            annotationPreferencesWindow = CaptureAnnotationPreferencesWindow { [weak self] in
                self?.openAdvancedAnnotationSettings()
            }
        }
        annotationPreferencesWindow?.present(theme: store.settings.workspaceTheme)
    }

    private func openAdvancedAnnotationSettings() {
        if annotationSettingsWindow == nil {
            let settings = CaptureAnnotationSettings()
            let controller = CaptureOptions(build: settings.build)
            controller.workspaceTheme = store.settings.workspaceTheme
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 335, height: 460),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "截图标注设置"
            window.contentViewController = controller
            store.settings.workspaceTheme.apply(to: window, opaque: true)
            window.setContentSize(CGSize(width: 335, height: 460))
            window.center()
            annotationSettingsWindow = window
        }
        if let controller = annotationSettingsWindow?.contentViewController as? CaptureOptions, controller.isViewLoaded {
            controller.rebuild()
        }
        NSApp.activate()
        annotationSettingsWindow?.makeKeyAndOrderFront(nil)
        annotationSettingsWindow?.makeFirstResponder(nil)
    }

    func openAccessibilitySettings() {
        openPrivacySettings("Privacy_Accessibility")
    }

    private func openPrivacySettings(_ page: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func perform(_ command: CaptureCommand, canvas: CaptureCanvas, host: NSWindow) {
        if canvas.recognizingPrivacy, [.copy, .save, .pin, .favorite, .ocr].contains(command) {
            store.notify("隐私识别仍在进行，完成后再输出", level: .warning)
            return
        }
        canvas.finishTextEditing()
        _ = canvas.finishLine()
        let isSelection = panels.contains { $0 === host }
        do {
            switch command {
            case .copy:
                try clipboard.copyCapture(.image(canvas.document.png()))
                if isSelection { endSelection(restoreFocus: true) }
            case .save:
                savePNG(canvas.document, host: host, isSelection: isSelection)
            case .pin:
                let frame = canvas.convert(canvas.bounds, to: nil)
                try pins.openImage(canvas.document.image, marks: canvas.document.marks, near: host.convertToScreen(frame),
                                   effect: canvas.document.imageEffect)
                if isSelection { endSelection(restoreFocus: true) }
            case .ocr:
                try recognize(canvas, host: host, isSelection: isSelection)
            case .favorite:
                _ = try store.capture(.image(canvas.document.png()), favorite: true)
                store.notify("已收藏", level: .success)
                if isSelection { endSelection(restoreFocus: true) }
            case .record, .fullScreen:
                break
            }
        } catch { showError(error, host: host) }
    }

    private func savePNG(_ document: MarkupDocument, host: NSWindow, isSelection: Bool) {
        guard host.attachedSheet == nil else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.png]
        save.nameFieldStringValue = "ZaFe 截图.png"
        save.beginSheetModal(for: host) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .OK, let url = save.url else { return }
                do {
                    try document.png().write(to: url, options: .atomic)
                    if isSelection { self.endSelection(restoreFocus: true) }
                } catch { self.showError(error, host: host) }
            }
        }
    }

    private func recognize(_ canvas: CaptureCanvas, host: NSWindow, isSelection: Bool) throws {
        let image = try canvas.document.renderedImage()
        let screen = host.screen
        let restore = restoreFocusAfterCapture
        let window = ocrWindow ?? CaptureOCRWindow(copyText: { [weak self] text in
            guard let self else { return }
            do {
                try clipboard.copyCapture(.text(text))
            } catch {
                showError(error, host: ocrWindow)
            }
        }, favoriteText: { [weak self] text in
            guard let self else { return }
            do {
                _ = try store.capture(.text(text), favorite: true)
                store.notify("已收藏", level: .success)
            } catch {
                showError(error, host: ocrWindow)
            }
        })
        ocrWindow = window
        window.applyWorkspaceTheme(store.settings.workspaceTheme)
        window.onClose = { [weak host, weak window] in
            guard window?.isVisible != true else { return }
            if isSelection {
                restore?()
            } else if host?.isVisible == true { host?.makeKeyAndOrderFront(nil) }
        }
        if isSelection {
            endSelection(restoreFocus: false)
        }
        window.load(image)
        window.present(on: screen)
    }

    private func startRecording(from selection: CaptureSelection, host: NSWindow) {
        guard recorder == nil, let rect = selection.sourceRect, let pixels = selection.pixelSize else { return }
        let frame = host.convertToScreen(selection.convert(rect, to: nil))
        let recorder = CaptureRecording(displayID: selection.displayID, rect: rect, pixelSize: pixels,
                                        directory: store.directory.appendingPathComponent("Recording Work", isDirectory: true))
        recorder.workspaceTheme = store.settings.workspaceTheme
        recorder.canceled = { [weak self] in
            self?.recorder = nil
            self?.onCaptureActivityChanged?()
        }
        recorder.completed = { [weak self] in self?.showPlayback($0) }
        self.recorder = recorder
        endSelection(restoreFocus: true)
        recorder.show(near: frame)
    }

    private func showPlayback(_ source: URL) {
        recorder = nil
        onCaptureActivityChanged?()
        let playback = RecordingPlayback(source: source)
        playback.workspaceTheme = store.settings.workspaceTheme
        playback.onClose = { [weak self] in self?.playbacks.removeValue(forKey: source) }
        playback.onFavorite = { [weak self] file in
            _ = self?.store.addFiles([file], favorite: true)
        }
        playbacks[source] = playback
        playback.show()
    }

    private func showError(_ error: Error, host: NSWindow? = nil, settings: Bool = false) {
        store.notify(error.localizedDescription)
        let alert = NSAlert()
        alert.messageText = error.localizedDescription
        if settings { alert.addButton(withTitle: "打开系统设置") }
        alert.addButton(withTitle: "好")
        if let host, host.isVisible, host.attachedSheet == nil {
            alert.beginSheetModal(for: host, completionHandler: nil)
        } else if host == nil {
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn, settings { openPrivacySettings("Privacy_ScreenCapture") }
        }
    }

    func confirmQuit() -> Bool {
        guard recorder?.hasUnsavedWork == true || playbacks.values.contains(where: { $0.lastExport == nil || $0.exporting }) else {
            return true
        }
        return RecordingPlayback.confirmDiscard()
    }

    func stop() {
        annotationPreferencesWindow?.close()
        annotationPreferencesWindow = nil
        annotationSettingsWindow?.close()
        annotationSettingsWindow = nil
        ocrWindow?.onClose = nil
        ocrWindow?.close()
        endSelection(restoreFocus: false)
        recorder?.stop()
        for playback in playbacks.values { playback.stop() }
        playbacks.removeAll()
        windowPicker?.close()
        windowPicker = nil
        pins.stop()
    }
}
