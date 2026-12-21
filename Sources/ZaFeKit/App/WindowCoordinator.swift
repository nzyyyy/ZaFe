import AppKit
import SwiftUI

@MainActor
protocol LibraryWindowHost: AnyObject {
    var window: NSWindow { get }
    var isEditingText: Bool { get }
    func show(onPresented: ((Bool) -> Void)?)
    func close()
    func applyTheme(_ theme: WorkspaceTheme)
    func flushForTermination() async -> Bool
}

@MainActor
protocol SettingsWindowHost: AnyObject {
    var window: NSWindow { get }
    func show(page: SettingsPage?, engine: TranslationEngineID?)
    func cancelFrontRequest()
    func close()
    func applyTheme(_ theme: WorkspaceTheme)
}

@MainActor
final class NoteWindowHost: NoteDetailHost {
    weak var controller: AppController?
    weak var titleField: QuickInput.Field?
    weak var editor: NoteTextView?

    init(controller: AppController) {
        self.controller = controller
    }

    func finishEditing() -> Bool {
        guard let window = editor?.window ?? titleField?.window else { return controller?.store.flush() ?? true }
        guard commitDraft(in: window) else { return false }
        return controller?.store.flush() ?? true
    }
}

/// 管理内容库、设置、翻译、便签编辑器与附件预览等辅助窗口的生命周期。
/// 快捷面板与主窗口焦点/热键强相关，仍由 `AppController` 直接协调。
struct NoteEditorWindowContent: View {
    @Bindable var record: LibraryRecord
    let controller: AppController
    let host: NoteWindowHost

    private var showsDeletion: Bool {
        controller.pendingDeletion?.origin == .manager && controller.windows.mainWindow?.isVisible != true
    }

    var body: some View {
        VStack(spacing: 0) {
            RecordDetailView(record: record, controller: controller, origin: .manager, inputHost: host)
            if let notice = controller.store.notice(for: .editor(record.id)) {
                WorkspaceFeedback(controller: controller, notice: notice).padding(6)
            }
        }.workspaceTheme(controller.settings.workspaceTheme)
            .alert(controller.pendingDeletion?.title ?? "删除记录？", isPresented: Binding(
                get: { showsDeletion },
                set: { if !$0, showsDeletion { controller.pendingDeletion = nil } }
            ), presenting: controller.pendingDeletion) { request in
                Button(request.confirmTitle, role: .destructive) {
                    guard controller.pendingDeletion?.id == request.id else { return }
                    controller.confirmPendingDeletion()
                }
                Button("取消", role: .cancel) {}
            } message: { request in
                Text(request.message)
            }
    }
}

@MainActor
final class WindowCoordinator {
    private weak var controller: AppController?

    // 只跟踪打开与关闭。最小化、隐藏应用或切换空间时窗口仍然存在。
    private var dockWindows: Set<ObjectIdentifier> = []
    var hasDockWindow: Bool { !dockWindows.isEmpty }

    func willPresentDockWindow(_ window: NSWindow) {
        if dockWindows.insert(ObjectIdentifier(window)).inserted { controller?.onDockChange?() }
    }

    var mainWindow: NSWindow?
    var libraryHost: (any LibraryWindowHost)?
    var settingsWindow: NSWindow?
    var settingsHost: (any SettingsWindowHost)?
    var noteEditorID: UUID?
    var noteEditorWindow: NSWindow?
    var noteEditorHost: NoteWindowHost?
    var notePreviewWindow: NSWindow?
    var previewHost: (any NotePreviewHost)?
    weak var notePreviewReturnWindow: NSWindow?
    weak var notePreviewReturnResponder: NSResponder?
    var previewURLs: [URL] = []

    init(controller: AppController) {
        self.controller = controller
    }

    func showManager(onPresented: ((Bool) -> Void)? = nil) {
        guard let controller else { return }
        settingsHost?.cancelFrontRequest()
        if libraryHost == nil {
            let host: any LibraryWindowHost = NativeLibraryController(controller: controller)
            libraryHost = host
            mainWindow = host.window
        }
        libraryHost?.show(onPresented: onPresented)
    }

    func showSettings(page: SettingsPage? = nil, engine: TranslationEngineID? = nil) {
        guard let controller else { return }
        if settingsHost == nil {
            let host: any SettingsWindowHost = NativeSettingsController(controller: controller)
            settingsHost = host
            settingsWindow = host.window
        }
        settingsHost?.show(page: page, engine: engine)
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
        guard noteEditorHost?.finishEditing() != false, controller.store.flush() else { return }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 620),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        willPresentDockWindow(window)
        noteEditorWindow?.close()
        window.title = record.displayTitle
        window.isReleasedWhenClosed = false
        window.delegate = controller
        let host = NoteWindowHost(controller: controller)
        let content = PanelHostingView(rootView: NoteEditorWindowContent(record: record, controller: controller, host: host))
        content.themeProvider = { [settings = controller.settings] in settings.workspaceTheme }
        window.contentView = content
        controller.settings.workspaceTheme.apply(to: window, opaque: true)
        window.center()
        noteEditorID = record.id
        noteEditorWindow = window
        noteEditorHost = host
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
    }

    func finishNoteEditorEditing() -> Bool {
        guard let host = noteEditorHost else { return true }
        return host.finishEditing()
    }

    func presentNotePreview(_ record: LibraryRecord, image: NoteImageMetadata) {
        guard let controller else { return }
        let returnWindow = NSApp.keyWindow
        if returnWindow !== notePreviewWindow {
            notePreviewReturnWindow = returnWindow
            notePreviewReturnResponder = returnWindow?.firstResponder
        }
        if previewHost == nil || notePreviewWindow == nil {
            let host: any NotePreviewHost = NativeNotePreviewController(store: controller.store, settings: controller.settings)
            host.window.delegate = controller
            previewHost = host
            notePreviewWindow = host.window
        }
        previewHost?.show(record: record, image: image)
    }

    func applyTheme(_ theme: WorkspaceTheme) {
        theme.apply(to: mainWindow, opaque: true)
        theme.apply(to: settingsWindow, opaque: true)
        theme.apply(to: notePreviewWindow)
        previewHost?.applyTheme()
        theme.apply(to: noteEditorWindow, opaque: true)
        libraryHost?.applyTheme(theme)
        settingsHost?.applyTheme(theme)
    }

    func windowWillClose(_ window: NSWindow) {
        if dockWindows.remove(ObjectIdentifier(window)) != nil { controller?.onDockChange?() }
        if window === noteEditorWindow {
            noteEditorID = nil
            noteEditorWindow = nil
            noteEditorHost = nil
            return
        }
        guard window === notePreviewWindow else { return }
        notePreviewWindow = nil
        previewHost = nil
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
        noteEditorHost = nil
        settingsHost?.close()
        settingsHost = nil
        settingsWindow = nil
        libraryHost?.close()
        libraryHost = nil
        mainWindow = nil
        dockWindows.removeAll()
    }
}
