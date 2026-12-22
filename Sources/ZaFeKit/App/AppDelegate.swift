import AppKit

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSDraggingDestination, NSMenuItemValidation {
    private var controller: AppController?
    private var statusItem: NSStatusItem?
    private var statusDropPanel: StatusDropPanel?
    private var dismissStatusDrop: Task<Void, Never>?
    private var statusDragMonitor: Any?
    private var statusDragTracking: Task<Void, Never>?
    private var statusMenuSource: NSRunningApplication?
    private enum StatusMenuState { case idle, tracking, openSettings }
    private var statusMenuState = StatusMenuState.idle

    public override init() { super.init() }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let settings = AppSettings()
            let directory = try LibraryStore.applicationDirectory()
            let newLibrary = !FileManager.default.fileExists(atPath: directory.path)
            let store = try LibraryStore(directory: directory, settings: settings)
            let controller = AppController(store: store, settings: settings)
            self.controller = controller
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = AppController.statusIcon
            item.button?.target = self
            item.button?.action = #selector(statusClicked)
            item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            item.button?.toolTip = "打开快捷面板 · \(settings.hotKeyLabel)"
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
            controller.onDockChange = { [weak self] in self?.updateDockIcon() }
            controller.captureTools.onPreviewDockChange = controller.onDockChange
            updateDockIcon()
            let otherInstance = NSWorkspace.shared.runningApplications.contains {
                $0.processIdentifier != ProcessInfo.processInfo.processIdentifier &&
                    ($0.bundleIdentifier == Bundle.main.bundleIdentifier && $0.bundleIdentifier != nil ||
                     $0.executableURL?.lastPathComponent == "ZaFe")
            }
            if !otherInstance {
                TemporaryContentStore.cleanAbandoned(in: FileManager.default.temporaryDirectory)
                if newLibrary {
                    controller.showingWelcome = true
                    controller.showQuickPanel()
                }
                controller.captureTools.recoverRecordings()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法打开 ZaFe 内容库"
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
        if statusDropPanel?.showingResult != true { finishStatusDrag() }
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
        guard let controller, sender.draggingSource == nil else { return false }
        let previous = controller.store.notice(for: .library)?.id
        let added = controller.addDroppedFiles(urls, isLocal: false)
        if let notice = controller.store.notice(for: .library), notice.id != previous, notice.level != .success,
           let (anchor, visible) = statusDropAnchor() {
            showStatusDropPanel(below: anchor, in: visible)
            statusDropPanel?.showResult(notice.message)
            dismissStatusDrop = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                self?.hideStatusDropPanel()
            }
        } else if added && controller.windows.mainWindow?.isVisible != true {
            controller.flashCopyConfirmation()
        }
        return added
    }

    private func hideStatusDropPanel() {
        dismissStatusDrop?.cancel()
        dismissStatusDrop = nil
        guard let panel = statusDropPanel, panel.isVisible else { return }
        panel.orderOut(nil)
        panel.setTargeted(false)
    }

    private func addShortcut(_ action: HotKeyAction, to menu: NSMenu) {
        let selector = HotKeyAction.translationActions.contains(action)
            ? #selector(translationCommand(_:)) : #selector(captureCommand(_:))
        let item = menu.addItem(withTitle: action.title, action: selector, keyEquivalent: "")
        item.tag = Int(action.rawValue)
        item.target = self
    }

    func withStatusMenu<Result>(in menu: NSMenu, pins: PinShelf, perform: (NSMenu) throws -> Result) rethrows -> Result {
        // Keep the application menu attached while AppKit tracks the context menu.
        let original = menu.items
        menu.removeAllItems()
        defer {
            menu.removeAllItems()
            for item in original { menu.addItem(item) }
        }
        populateStatusMenu(menu, pins: pins)
        return try perform(menu)
    }

    private func populateStatusMenu(_ menu: NSMenu, pins: PinShelf) {
        func add(_ title: String, _ selector: Selector, key: String = "", to parent: NSMenu? = nil) {
            (parent ?? menu).addItem(withTitle: title, action: selector, keyEquivalent: key).target = self
        }
        func attach(_ submenu: NSMenu) {
            guard submenu.numberOfItems > 0 else { return }
            menu.addItem(withTitle: submenu.title, action: nil, keyEquivalent: "").submenu = submenu
        }

        add("打开管理窗口", #selector(showManager), key: "0")
        add("新建桌面便签", #selector(newDesktopNote))
        menu.addItem(.separator())
        addShortcut(.screenshot, to: menu)
        addShortcut(.pinClipboard, to: menu)

        let management = NSMenu(title: "贴图管理")
        if pins.canRestoreLast { addShortcut(.restorePin, to: management) }
        let tile = pins.canTileMultiple
        let restore = pins.canRestoreLayout
        if tile || restore {
            if management.numberOfItems > 0 { management.addItem(.separator()) }
            if tile { add("平铺贴图", #selector(tilePins), to: management) }
            if restore { add("恢复上次排列", #selector(restorePinLayout), to: management) }
        }
        let visibility = pins.pinVisibility
        let passThrough = pins.hasPassThrough
        if visibility.hidden || visibility.visible || passThrough {
            if management.numberOfItems > 0 { management.addItem(.separator()) }
            if visibility.hidden { add("显示全部贴图", #selector(showPins), to: management) }
            if visibility.visible { add("隐藏全部贴图", #selector(hidePins), to: management) }
            if passThrough { add("解除所有贴图的鼠标穿透", #selector(disablePinPassThrough), to: management) }
        }
        attach(management)
        add("窗口画中画…", #selector(chooseWindowPin))
        if pins.hasMinimizedPreview { add("恢复画中画", #selector(restorePreview)) }
        let translation = NSMenu(title: "翻译")
        for action in HotKeyAction.translationActions { addShortcut(action, to: translation) }
        attach(translation)
        menu.addItem(.separator())
        add("设置…", #selector(showSettings), key: ",")
        add("退出 ZaFe", #selector(quit), key: "q")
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
        for action in HotKeyAction.captureActions { addShortcut(action, to: app) }
        add("窗口画中画…", #selector(chooseWindowPin))
        add("恢复画中画", #selector(restorePreview))
        add("桌面悬浮球", #selector(toggleDesktopFloatingBall))
        add("平铺贴图", #selector(tilePins))
        add("恢复上次排列", #selector(restorePinLayout))
        add("显示全部贴图", #selector(showPins))
        add("隐藏全部贴图", #selector(hidePins))
        add("解除所有贴图的鼠标穿透", #selector(disablePinPassThrough))
        app.addItem(.separator())
        app.addItem(.sectionHeader(title: "翻译"))
        for action in HotKeyAction.translationActions { addShortcut(action, to: app) }
        app.addItem(.separator())
        let dockMenu = NSMenu(title: "Dock 图标")
        for mode in DockMode.allCases {
            let item = dockMenu.addItem(withTitle: mode.title, action: #selector(selectDockMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
        }
        app.addItem(withTitle: dockMenu.title, action: nil, keyEquivalent: "").submenu = dockMenu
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
        if menuItem.action == #selector(restorePreview) { return controller?.captureTools.hasMinimizedPreview == true }
        if menuItem.action == #selector(selectDockMode(_:)) {
            menuItem.state = controller?.settings.dockMode.rawValue == (menuItem.representedObject as? String) ? .on : .off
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
        if let event = NSApp.currentEvent, event.type == .rightMouseUp, let button = statusItem?.button,
           let pins = controller?.captureTools.pins, let menu = NSApp.mainMenu?.items.first?.submenu {
            statusMenuState = .tracking
            statusMenuSource = NSWorkspace.shared.frontmostApplication
            controller?.captureTools.trackingMenu = menu
            let timer = controller?.hotKey.trackScreenshotDuringMenu()
            defer {
                timer?.invalidate()
                controller?.captureTools.trackingMenu = nil
                statusMenuSource = nil
                if statusMenuState == .openSettings { enqueueSettings() }
                statusMenuState = .idle
            }
            withStatusMenu(in: menu, pins: pins) { attachedMenu in
                NSMenu.popUpContextMenu(attachedMenu, with: event, for: button)
            }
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
        let policy: NSApplication.ActivationPolicy = controller.shouldShowDockIcon ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
    @objc private func selectDockMode(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String, let mode = DockMode(rawValue: value) else { return }
        controller?.setDockMode(mode)
    }
    @objc private func restorePreview() {
        _ = controller?.captureTools.restoreMinimizedPreview()
    }
    @objc private func showSettings() {
        if statusMenuState != .idle {
            statusMenuState = .openSettings
        } else {
            enqueueSettings()
        }
    }

    private func enqueueSettings() {
        // Dispatch wakes the main loop even if the user sends no further input.
        DispatchQueue.main.async { [weak self] in self?.controller?.showSettings() }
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
