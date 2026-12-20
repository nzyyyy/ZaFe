import AppKit

@MainActor
extension CaptureTools {
    func startRecording(from selection: CaptureSelection, host: NSWindow) {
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

    func showPlayback(_ source: URL) {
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

    func confirmQuit() -> Bool {
        var reasons: [String] = []
        if recorder?.hasUnsavedWork == true { reasons.append("当前录屏将中止。") }
        let exporting = playbacks.values.filter(\.exporting).count
        let unsaved = playbacks.values.filter { $0.lastExport == nil }.count
        if exporting > 0 { reasons.append("\(exporting) 个导出任务将中断。") }
        if unsaved > 0 { reasons.append("\(unsaved) 段未导出的录屏将丢失，无法恢复。") }
        guard !reasons.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "仍有录屏工作未完成，退出 ZaFe？"
        alert.informativeText = reasons.joined(separator: "\n")
        alert.addButton(withTitle: "取消退出")
        alert.addButton(withTitle: "放弃并退出").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
