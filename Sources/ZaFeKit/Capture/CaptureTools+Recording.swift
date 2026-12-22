import AppKit
@preconcurrency import AVFoundation

@MainActor
extension CaptureTools {
    private var recordingDirectory: URL { store.directory.appendingPathComponent("Recording Work", isDirectory: true) }

    static func abandonedRecordings(in folder: URL) throws -> [URL] {
        guard folder.isLocalItem(.typeDirectory) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter {
            $0.pathExtension == "mov" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil &&
                $0.isLocalItem(.typeRegular)
        }
    }

    func recoverRecordings() {
        do {
            let files = try Self.abandonedRecordings(in: recordingDirectory)
            guard !files.isEmpty else { return }
            Task { @MainActor in
                for file in files {
                    let asset = AVURLAsset(url: file)
                    let playable = (try? await asset.load(.isPlayable)) == true
                    guard file.isLocalItem(.typeRegular), playbacks[file] == nil else { continue }
                    let alert = NSAlert()
                    alert.messageText = playable ? "发现上次保留的录屏" : "发现无法播放的录屏"
                    alert.informativeText = "\(file.lastPathComponent)\n稍后处理会保留原片至下次启动。删除后无法恢复。"
                    alert.addButton(withTitle: "稍后处理")
                    alert.addButton(withTitle: playable ? "恢复回放" : "在 Finder 中显示")
                    alert.addButton(withTitle: "删除原片").hasDestructiveAction = true
                    switch alert.runModal() {
                    case .alertSecondButtonReturn:
                        if playable { openPlayback(file) }
                        else { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    case .alertThirdButtonReturn:
                        guard file.isLocalItem(.typeRegular) else { continue }
                        do { try FileManager.default.removeItem(at: file) }
                        catch { store.notify("删除录屏失败：\(error.localizedDescription)") }
                    default: break
                    }
                }
            }
        } catch { store.notify("检查未导出的录屏失败：\(error.localizedDescription)") }
    }

    func startRecording(from selection: CaptureSelection, host: NSWindow) {
        guard recorder == nil, let rect = selection.sourceRect, let pixels = selection.pixelSize else { return }
        let frame = host.convertToScreen(selection.convert(rect, to: nil))
        let recorder = CaptureRecording(displayID: selection.displayID, rect: rect, pixelSize: pixels,
                                        directory: recordingDirectory, windowTarget: selection.recordingWindow)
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
        openPlayback(source)
    }

    private func openPlayback(_ source: URL) {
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
        let unsaved = playbacks.values.filter(\.needsOriginal).count
        if exporting > 0 { reasons.append("\(exporting) 个导出任务将中断。") }
        if unsaved > 0 { reasons.append("\(unsaved) 段录屏尚无完整 MP4，退出将删除原片。可取消退出，关闭回放并选择保留到下次启动。") }
        guard !reasons.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "仍有录屏工作未完成，退出 ZaFe？"
        alert.informativeText = reasons.joined(separator: "\n")
        alert.addButton(withTitle: "取消退出")
        alert.addButton(withTitle: "放弃并退出").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
