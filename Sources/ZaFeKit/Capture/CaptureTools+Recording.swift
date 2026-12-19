import AppKit

@MainActor
extension CaptureTools {
    func startRecording(from selection: CaptureSelection, host: NSWindow) {
        guard recorder == nil, let rect = selection.sourceRect, let pixels = selection.pixelSize else { return }
        let frame = host.convertToScreen(selection.convert(rect, to: nil))
        let recorder = CaptureRecording(displayID: selection.displayID, rect: rect, pixelSize: pixels,
                                        directory: store.directory.appendingPathComponent("Recording Work", isDirectory: true),
                                        native: nativeControls)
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

    func showPlayback(_ source: URL) {
        recorder = nil
        onCaptureActivityChanged?()
        let playback = RecordingPlayback(source: source, native: nativeControls)
        playback.workspaceTheme = store.settings.workspaceTheme
        playback.onClose = { [weak self] in self?.playbacks.removeValue(forKey: source) }
        playback.onFavorite = { [weak self] file in
            _ = self?.store.addFiles([file], favorite: true)
        }
        playbacks[source] = playback
        playback.show()
    }

    func confirmQuit() -> Bool {
        guard recorder?.hasUnsavedWork == true || playbacks.values.contains(where: { $0.lastExport == nil || $0.exporting }) else {
            return true
        }
        return RecordingPlayback.confirmDiscard()
    }
}
