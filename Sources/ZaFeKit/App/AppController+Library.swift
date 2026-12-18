import AppKit
import Quartz
import UniformTypeIdentifiers

extension AppController {
    func chooseFiles(origin: OperationOrigin = .background) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = true
        picker.prompt = "添加"
        if origin == .quickPanel, !closeQuickPanel(returnFocus: false) { return }
        NSApp.activate()
        picker.begin { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                if result == .OK { _ = self.addFiles(picker.urls, origin: origin) }
                else if origin == .quickPanel { self.showQuickPanel() }
            }
        }
    }

    @discardableResult
    func addFiles(_ urls: [URL], origin: OperationOrigin = .background) -> Bool {
        guard (origin == .quickPanel ? finishQuickEditing() : finishLibraryDraft()) else { return false }
        guard let record = actions.addFiles(urls) else {
            if origin == .quickPanel { showQuickPanel() }
            return false
        }
        switch origin {
        case .quickPanel:
            quickFilter = .files
            quickQuery = ""
            quickDetailID = nil
            quickSelection = nil
            showQuickPanel()
        case .manager:
            showManager()
            mainFilter = .files
            mainOptions = .init()
            mainQuery = ""
            mainSelection = record.id
        case .background:
            mainFilter = .files
            mainOptions = .init()
            mainQuery = ""
            mainSelection = record.id
        }
        return true
    }

    @discardableResult
    func addDroppedFiles(_ urls: [URL], isLocal: Bool, origin: OperationOrigin = .background) -> Bool {
        guard !isLocal else { return false }
        return addFiles(urls.filter(\.isFileURL), origin: origin)
    }

    func pasteFiles(origin: OperationOrigin = .background) {
        guard let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else {
            store.notify("剪贴板中没有文件。", level: .warning)
            return
        }
        addFiles(urls, origin: origin)
    }

    func relocate(_ record: LibraryRecord, reference: FileReference) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = true
        picker.prompt = "重新关联"
        picker.message = reference.name
        picker.begin { [weak self] result in
            guard result == .OK, let url = picker.url else { return }
            MainActor.assumeIsolated { self?.actions.relocate(record, referenceID: reference.id, to: url) }
        }
    }

    func openFile(_ record: LibraryRecord) {
        actions.openFile(record)
    }

    func revealFile(_ record: LibraryRecord) {
        actions.revealFile(record)
    }

    func canPreview(_ record: LibraryRecord) -> Bool {
        actions.canPreview(record)
    }

    func previewItemURLs(for record: LibraryRecord) throws -> [URL] {
        try actions.previewItemURLs(for: record)
    }

    func preview(_ record: LibraryRecord, origin: OperationOrigin = .manager) {
        guard canPreview(record) else { return }
        do { presentPreview(try previewItemURLs(for: record), origin: origin) }
        catch { store.report(error, record: record) }
    }

    func previewNoteAttachment(_ record: LibraryRecord, attachmentID: UUID, origin: OperationOrigin) {
        guard record.kind == .note, record.deletedAt == nil, let data = record.noteDocumentData,
              let document = try? NoteDocument.decode(data), let image = document.image(id: attachmentID) else { return }
        do {
            let url = try store.noteAttachmentURL(for: record, image: image)
            guard FileManager.default.fileExists(atPath: url.path) else { throw LibraryError.missingImage }
            presentNotePreview(record, image: image)
        } catch { store.report(error, record: record) }
    }

    private func presentNotePreview(_ record: LibraryRecord, image: NoteImageMetadata) {
        windows.presentNotePreview(record, image: image)
    }

    private func presentPreview(_ urls: [URL], origin: OperationOrigin) {
        windows.previewURLs = urls
        NSApp.activate()
        guard let previewPanel = QLPreviewPanel.shared() else { return }
        // Keep the originating window in the responder chain until Quick Look takes control.
        previewPanel.updateController()
        previewPanel.dataSource = self
        previewPanel.delegate = self
        previewPanel.reloadData()
        previewPanel.makeKeyAndOrderFront(nil)
        if origin == .quickPanel, !isPinned { closeQuickPanel(returnFocus: false) }
    }

    func pinRecord(_ record: LibraryRecord) throws {
        guard store.records.contains(where: { $0 === record }), record.deletedAt == nil, !captureTools.isSelecting else {
            throw WebActionError.invalidRequest
        }
        do {
            let content: ClipboardPayload
            switch record.kind {
            case .text: content = .text(record.body)
            case .image: content = .image(try store.imageData(for: record))
            case .files: content = .files(try store.readableFiles(for: record))
            case .note: throw WebActionError.invalidRequest
            }
            try captureTools.pins.open(content)
        } catch let error as WebActionError { throw error }
        catch { store.report(error, record: record) }
    }

    func saveImage(_ record: LibraryRecord, origin: OperationOrigin) {
        guard record.kind == .image, record.deletedAt == nil else { return }
        do {
            guard let imageURL = store.imageURL(for: record) else { throw LibraryError.missingImage }
            let metadata = try ImageContent.metadata(at: imageURL)
            let picker = NSSavePanel()
            picker.nameFieldStringValue = "图片." + metadata.fileExtension
            if let type = UTType(metadata.typeIdentifier) { picker.allowedContentTypes = [type] }
            picker.prompt = "导出"
            if origin == .quickPanel, !closeQuickPanel(returnFocus: false) { return }
            NSApp.activate()
            picker.begin { [weak self] result in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if result == .OK, let url = picker.url {
                        do {
                            try self.actions.exportImage(record, to: url)
                            self.store.notify("图片已导出", level: .success)
                        } catch { self.store.notify("图片导出失败：\(error.localizedDescription)") }
                    }
                    if origin == .quickPanel { self.showQuickPanel() }
                }
            }
        } catch { store.notify(error.localizedDescription) }
    }

    /// 网页列表拖出图片前由桥接调用，准备带正确扩展名的临时文件。
    func prepareDragURL(for record: LibraryRecord) -> URL? {
        actions.prepareDragURL(for: record)
    }

    func draggingWriters(for record: LibraryRecord) throws -> [NSPasteboardWriting] {
        try actions.draggingWriters(for: record)
    }

    func requestDeletion(of records: [LibraryRecord], origin: OperationOrigin) {
        let active = records.filter { $0.deletedAt == nil }
        guard !active.isEmpty else { return }
        let permanentIDs = Set(active.filter { !$0.isProtected }.map(\.id))
        if permanentIDs.isEmpty, active.count == 1 {
            store.clearNotice()
            if store.delete([active[0].id]), store.notice == nil {
                store.notify("已移到最近删除", level: .success)
            }
            return
        }
        pendingDeletion = DeleteRequest(origin: origin, ids: Set(active.map(\.id)), permanentIDs: permanentIDs, includesFiles: active.contains { $0.kind == .files })
    }

    func confirmPendingDeletion() {
        guard let request = pendingDeletion else { return }
        pendingDeletion = nil
        let active = store.records.filter { request.ids.contains($0.id) && $0.deletedAt == nil }
        let permanent = Set(active.filter { !$0.isProtected }.map(\.id))
        guard active.count == request.ids.count, permanent == request.permanentIDs else {
            store.notify("记录或保护状态已变化，请重新确认删除。", level: .warning)
            guard !active.isEmpty else { return }
            let updated = DeleteRequest(origin: request.origin, ids: Set(active.map(\.id)), permanentIDs: permanent,
                                        includesFiles: active.contains { $0.kind == .files })
            // Wait until SwiftUI has dismissed the previous alert.
            DispatchQueue.main.async { [weak self] in
                if self?.pendingDeletion == nil { self?.pendingDeletion = updated }
            }
            return
        }
        store.clearNotice()
        if store.delete(request.ids), store.notice == nil {
            store.notify(request.permanentCount > 0 ? "所选记录已删除" : "所选记录已移到最近删除", level: .success)
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { windows.previewURLs.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { windows.previewURLs[index] as NSURL }

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { !windows.previewURLs.isEmpty }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = self; panel.delegate = self }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = nil; panel.delegate = nil; windows.previewURLs = [] }
    }
}
