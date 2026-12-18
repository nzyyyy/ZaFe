import AppKit
import SwiftUI

@MainActor
protocol NotePreviewHost: AnyObject {
    var window: NoteImagePreviewWindow { get }
    func show(record: LibraryRecord, image: NoteImageMetadata)
    func applyTheme()
    func close()
}

/// 便签附件预览的原生宿主，复用可缩放图片视图。
@MainActor
final class NativeNotePreviewController: NotePreviewHost {
    private let store: LibraryStore
    private let settings: AppSettings
    let window: NoteImagePreviewWindow

    init(store: LibraryStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
        window = NoteImagePreviewWindow(
            contentRect: NSRect(x: 0, y: 0, width: 710, height: 506),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.level = .statusBar
        window.minSize = NSSize(width: 480, height: 360)
        settings.workspaceTheme.apply(to: window)
        window.center()
    }

    func show(record: LibraryRecord, image: NoteImageMetadata) {
        window.title = image.originalName
        let content = PanelHostingView(rootView: NoteAttachmentPreview(record: record, image: image, store: store, settings: settings))
        content.sizingOptions = []
        content.themeProvider = { [settings] in settings.workspaceTheme }
        window.contentView = content
        applyTheme()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
    }

    func applyTheme() {
        settings.workspaceTheme.apply(to: window, opaque: true)
        window.backgroundColor = settings.workspaceTheme.palette?.canvas ?? .windowBackgroundColor
    }

    func close() {
        window.close()
    }
}
