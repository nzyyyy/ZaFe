import AppKit
import UniformTypeIdentifiers

@MainActor
extension CaptureTools {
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
}
