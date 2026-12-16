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
    var enginesWeb: WebEnginesController?
    var translationModelWindow: NSWindow?
    var translationCredentialWindow: NSWindow?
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

    func showManager() {
        guard let controller else { return }
        if webManager == nil {
            let manager = WebLibraryController(controller: controller)
            webManager = manager
            mainWindow = manager.window
        }
        NSApp.activate()
        webManager?.show()
    }

    func showSettings(imageOCR: Bool = false) {
        guard let controller else { return }
        if settingsWeb == nil {
            let web = WebSettingsController(controller: controller)
            settingsWeb = web
            settingsWindow = web.window
        }
        NSApp.activate()
        settingsWeb?.show(imageOCR: imageOCR)
    }

    func showTranslationEngines() {
        guard let controller else { return }
        if enginesWeb == nil {
            let web = WebEnginesController(controller: controller)
            web.window.delegate = controller
            enginesWeb = web
        }
        enginesWeb?.show()
    }

    func openTranslationModelEditor(_ configuration: ModelTranslationConfiguration?) {
        guard let controller else { return }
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
        window.delegate = controller
        let content = PanelHostingView(rootView: TranslationModelEditor(configuration: config, isNew: isNew) { [weak self] draft, key in
            guard let self, let controller = self.controller else { return }
            try controller.translation.saveModel(draft, key: key)
            self.translationModelWindow?.close()
            self.translationModelWindow = nil
        } delete: { [weak self] in
            guard let self, let controller = self.controller else { return }
            try controller.translation.deleteModel(config.id)
            self.translationModelWindow?.close()
            self.translationModelWindow = nil
        } cancelNew: { [weak self] in
            self?.translationModelWindow?.close()
            self?.translationModelWindow = nil
        })
        content.themeProvider = { [settings = controller.settings] in settings.workspaceTheme }
        window.contentView = content
        controller.settings.workspaceTheme.apply(to: window, opaque: true)
        window.center()
        translationModelWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
    }

    func openTranslationCredentialEditor(_ engine: TranslationEngine) {
        guard let controller else { return }
        translationCredentialWindow?.close()
        translationCredentialWindow = nil
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "\(engine.title) 凭据"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 320)
        window.delegate = controller
        let content = PanelHostingView(rootView: TranslationEngineDetail(engine: engine, settings: controller.settings))
        content.themeProvider = { [settings = controller.settings] in settings.workspaceTheme }
        window.contentView = content
        controller.settings.workspaceTheme.apply(to: window, opaque: true)
        window.center()
        translationCredentialWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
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
        theme.apply(to: translationModelWindow, opaque: true)
        theme.apply(to: translationCredentialWindow, opaque: true)
        enginesWeb?.applyTheme()
        webManager?.applyTheme(theme)
        settingsWeb?.applyTheme(theme)
    }

    func windowWillClose(_ window: NSWindow) {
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

    func closeAll() {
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
        webManager?.close()
        webManager = nil
    }
}
