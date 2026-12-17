import AppKit
import SwiftUI

/// 管理内容库、设置、翻译、便签编辑器与附件预览等辅助窗口的生命周期。
/// 快捷面板与主窗口焦点/热键强相关，仍由 `AppController` 直接协调。
@MainActor
final class WindowCoordinator {
    private weak var controller: AppController?

    var mainWindow: NSWindow?
    var webManager: WebLibraryController?
    var settingsWindow: NSWindow?
    var settingsWeb: WebSettingsController?
    var noteEditorID: UUID?
    var noteEditorWindow: NSWindow?
    var notePreviewWindow: NSWindow?
    var previewWeb: WebPreviewController?
    weak var notePreviewReturnWindow: NSWindow?
    weak var notePreviewReturnResponder: NSResponder?
    var previewURLs: [URL] = []

    init(controller: AppController) {
        self.controller = controller
    }

    func showManager(onPresented: ((Bool) -> Void)? = nil) {
        guard let controller else { return }
        settingsWeb?.cancelFrontRequest()
        if webManager == nil {
            let manager = WebLibraryController(controller: controller)
            webManager = manager
            mainWindow = manager.window
        }
        webManager?.show(onPresented: onPresented)
    }

    func showSettings(page: SettingsPage? = nil) {
        guard let controller else { return }
        if settingsWeb == nil {
            let web = WebSettingsController(controller: controller)
            settingsWeb = web
            settingsWindow = web.window
        }
        settingsWeb?.show(page: page)
    }

    static func bringForward(_ window: NSWindow, focus: NSView? = nil) {
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        if let focus, window.firstResponder === window { window.makeFirstResponder(focus) }
    }

    func openNoteEditor(_ record: LibraryRecord) {
        guard let controller else { return }
        guard noteEditorWindow?.makeFirstResponder(nil) != false, controller.store.flush() else { return }
        if let noteEditorWindow {
            noteEditorWindow.close()
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 620),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = record.displayTitle
        window.isReleasedWhenClosed = false
        window.delegate = controller
        let content = PanelHostingView(rootView: RecordDetailView(record: record, controller: controller, origin: .manager))
        content.themeProvider = { [settings = controller.settings] in settings.workspaceTheme }
        window.contentView = content
        controller.settings.workspaceTheme.apply(to: window, opaque: true)
        window.center()
        noteEditorID = record.id
        noteEditorWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
    }

    func presentNotePreview(_ record: LibraryRecord, image: NoteImageMetadata) {
        guard let controller else { return }
        let returnWindow = NSApp.keyWindow
        if returnWindow !== notePreviewWindow {
            notePreviewReturnWindow = returnWindow
            notePreviewReturnResponder = returnWindow?.firstResponder
        }
        if previewWeb == nil || notePreviewWindow == nil {
            let web = WebPreviewController(store: controller.store, settings: controller.settings)
            web.window.delegate = controller
            previewWeb = web
            notePreviewWindow = web.window
        }
        previewWeb?.show(record: record, image: image)
    }

    func applyTheme(_ theme: WorkspaceTheme) {
        theme.apply(to: mainWindow, opaque: true)
        theme.apply(to: settingsWindow, opaque: true)
        theme.apply(to: notePreviewWindow)
        previewWeb?.applyTheme()
        theme.apply(to: noteEditorWindow, opaque: true)
        webManager?.applyTheme(theme)
        settingsWeb?.applyTheme(theme)
    }

    func windowWillClose(_ window: NSWindow) {
        if window === noteEditorWindow {
            noteEditorID = nil
            noteEditorWindow = nil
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

    func closeAll() {
        notePreviewWindow?.close()
        noteEditorWindow?.close()
        noteEditorWindow = nil
        settingsWeb?.close()
        settingsWeb = nil
        webManager?.close()
        webManager = nil
    }
}
