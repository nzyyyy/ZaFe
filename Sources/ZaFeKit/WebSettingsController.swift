import AppKit
import WebKit

/// 设置页的 Web 宿主：系统标题栏 + 网页设置表单。
@MainActor
final class WebSettingsController: NSObject {
    private let controller: AppController
    private let bridge = WebSettingsMessageBridge()
    private let host: WebWorkspaceHost
    let window: NSWindow

    private var snapshotTask: Task<Void, Never>?
    private var isLoading = false
    private var isLoaded = false
    private var selectedTab = "general"

    init(controller: AppController) {
        self.controller = controller
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "zafe")
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.ZAFE_BOOT={mode:'settings',window:'native'};",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        host = WebWorkspaceHost(
            frame: NSRect(x: 0, y: 0, width: 760, height: 548),
            configuration: configuration
        )
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 548),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()

        bridge.owner = self
        window.title = "设置"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 620, height: 460)
        window.contentView = host.webView
        window.backgroundColor = chromeColor(for: controller.settings.workspaceTheme)
        window.center()
        startObserving()
    }

    func show(imageOCR: Bool = false) {
        if imageOCR { selectedTab = "history" }
        controller.loginItems.refresh()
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
        isLoading = true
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
                controller.store.notify("设置网页加载失败：\(error.localizedDescription)")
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
        let snapshot = WebSettingsSnapshotBuilder.make(controller: controller, tab: selectedTab)
        do {
            try await host.applySnapshot(snapshot, method: "applySettingsSnapshot")
        } catch {}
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
            case "setSettingsTab": try setSettingsTab(payload)
            case "setHotKey": try setHotKey(payload)
            case "applyHistory": try applyHistory(payload)
            case "setLogin": controller.loginItems.setEnabled(payload["enabled"] as? Bool == true)
            case "setAutomaticImageOCR":
                guard let enabled = payload["enabled"] as? Bool else { throw WebLibraryActionError.invalidRequest }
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
                if alert.runModal() == .alertFirstButtonReturn { controller.store.imageOCR.backfill(failed: failed) }
            case "pauseImages":
                controller.store.imageOCR.setPaused(!controller.store.imageOCR.paused)
            case "clearImageIndex":
                let alert = NSAlert()
                alert.messageText = "关闭并清除图片文字索引？"
                alert.informativeText = "停止所有识别任务，清除包括最近删除在内的识别文字和位置。原图和其他记录将保留。"
                alert.addButton(withTitle: "取消")
                alert.addButton(withTitle: "关闭并清除")
                if alert.runModal() == .alertSecondButtonReturn { controller.store.clearOCR() }
            case "setAutoPinNotes":
                guard let enabled = payload["enabled"] as? Bool else { throw WebLibraryActionError.invalidRequest }
                controller.settings.autoPinNotes = enabled
            case "setFloatingBall": controller.setDesktopFloatingBallEnabled(payload["enabled"] as? Bool == true)
            case "setSmartSelection": controller.settings.smartSelectionEnabled = payload["enabled"] as? Bool == true
            case "setLayout": try setLayout(payload)
            case "setTheme": try setTheme(payload)
            case "revealLibrary": NSWorkspace.shared.activateFileViewerSelecting([controller.store.directory])
            case "openLoginSettings": controller.loginItems.openSystemSettings()
            case "openAnnotationSettings": controller.captureTools.openAnnotationSettings()
            case "openAccessibilitySettings": controller.captureTools.openAccessibilitySettings()
            case "openTranslationSettings": controller.openTranslationSettings()
            case "closeSettings": window.close()
            case "resumeClipboard": controller.clipboard.resumeByUser()
            case "openClipboardSettings": openClipboardSettings()
            default: return ["ok": false, "error": "未知操作：\(action)"]
            }
            scheduleSnapshot()
            return ["ok": true]
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    private func setSettingsTab(_ payload: [String: Any]) throws {
        guard let tab = payload["tab"] as? String,
              ["general", "history", "capture", "translate", "appearance"].contains(tab) else {
            throw WebLibraryActionError.invalidRequest
        }
        selectedTab = tab
    }

    private func setHotKey(_ payload: [String: Any]) throws {
        guard let actionValue = payload["action"] as? Int,
              let action = HotKeyAction(rawValue: UInt32(clamping: actionValue)),
              let code = payload["code"] as? Int,
              let modifiers = payload["modifiers"] as? Int,
              let label = payload["label"] as? String,
              !label.isEmpty, label.utf8.count <= 64,
              code >= 0, modifiers > 0 else {
            throw WebLibraryActionError.invalidRequest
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
            throw WebLibraryActionError.invalidRequest
        }
        controller.changeWorkspaceLayout(layout)
    }

    private func setTheme(_ payload: [String: Any]) throws {
        guard let value = payload["theme"] as? String,
              let theme = WorkspaceTheme(rawValue: value) else {
            throw WebLibraryActionError.invalidRequest
        }
        controller.changeWorkspaceTheme(theme)
    }

    private func openClipboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") {
            NSWorkspace.shared.open(url)
        }
    }
}

@MainActor
final class WebSettingsMessageBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: WebSettingsController?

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
