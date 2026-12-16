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
        if origin == .quickPanel { closeQuickPanel(returnFocus: false) }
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
        guard let record = store.addFiles(urls) else {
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
            MainActor.assumeIsolated { self?.store.relocate(record, referenceID: reference.id, to: url) }
        }
    }

    func openFile(_ record: LibraryRecord) {
        do {
            for url in try store.resolvedFiles(for: record) {
                if !NSWorkspace.shared.open(url) { store.notify("无法打开 \(url.lastPathComponent)") }
            }
        } catch { store.report(error, record: record) }
    }

    func revealFile(_ record: LibraryRecord) {
        do { NSWorkspace.shared.activateFileViewerSelecting(try store.resolvedFiles(for: record)) }
        catch { store.report(error, record: record) }
    }

    func canPreview(_ record: LibraryRecord) -> Bool {
        record.deletedAt == nil && record.kind != .note
    }

    func previewItemURLs(for record: LibraryRecord) throws -> [URL] {
        switch record.kind {
        case .files: try store.resolvedFiles(for: record)
        case .text, .image: [try temporaryContent.url(for: record, store: store)]
        case .note: []
        }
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
        let returnWindow = NSApp.keyWindow
        if returnWindow !== notePreviewWindow {
            notePreviewReturnWindow = returnWindow
            notePreviewReturnResponder = returnWindow?.firstResponder
        }
        if previewWeb == nil || notePreviewWindow == nil {
            let web = WebPreviewController(store: store, settings: settings)
            web.window.delegate = self
            previewWeb = web
            notePreviewWindow = web.window
        }
        previewWeb?.show(record: record, image: image)
    }

    private func presentPreview(_ urls: [URL], origin: OperationOrigin) {
        previewURLs = urls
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

    func saveImage(_ record: LibraryRecord, origin: OperationOrigin) {
        guard record.kind == .image, record.deletedAt == nil else { return }
        do {
            guard let imageURL = store.imageURL(for: record) else { throw LibraryError.missingImage }
            let metadata = try ImageContent.metadata(at: imageURL)
            let picker = NSSavePanel()
            picker.nameFieldStringValue = "图片." + metadata.fileExtension
            if let type = UTType(metadata.typeIdentifier) { picker.allowedContentTypes = [type] }
            picker.prompt = "导出"
            if origin == .quickPanel { closeQuickPanel(returnFocus: false) }
            NSApp.activate()
            picker.begin { [weak self] result in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if result == .OK, let url = picker.url {
                        do {
                            _ = try self.temporaryContent.exportImage(record, to: url, store: self.store)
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
        guard record.deletedAt == nil, record.kind == .image else { return nil }
        return try? temporaryContent.url(for: record, store: store)
    }

    func draggingWriters(for record: LibraryRecord) throws -> [NSPasteboardWriting] {        guard record.deletedAt == nil else { return [] }
        switch record.kind {
        case .text:
            return [record.body as NSString]
        case .image:
            let data = try store.imageData(for: record)
            let metadata = try ImageContent.metadata(for: data)
            let url = try temporaryContent.url(for: record, store: store)
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            item.setData(data, forType: NSPasteboard.PasteboardType(metadata.typeIdentifier))
            return [item]
        case .files:
            return try store.readableFiles(for: record).map { $0 as NSURL }
        case .note:
            return []
        }
    }

    func requestDeletion(of records: [LibraryRecord], origin: OperationOrigin) {
        let active = records.filter { $0.deletedAt == nil }
        guard !active.isEmpty else { return }
        let permanentCount = active.filter { !$0.isProtected }.count
        if permanentCount == 0, active.count == 1 {
            store.clearNotice()
            if store.delete([active[0].id]), store.notice == nil {
                store.notify("已移到最近删除", level: .success)
            }
            return
        }
        pendingDeletion = DeleteRequest(origin: origin, ids: Set(active.map(\.id)), protectedCount: active.count - permanentCount,
                                        permanentCount: permanentCount, includesFiles: active.contains { $0.kind == .files })
    }

    func confirmPendingDeletion() {
        guard let request = pendingDeletion else { return }
        pendingDeletion = nil
        store.clearNotice()
        if store.delete(request.ids), store.notice == nil {
            store.notify(request.permanentCount > 0 ? "所选记录已删除" : "所选记录已移到最近删除", level: .success)
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { previewURLs[index] as NSURL }

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { !previewURLs.isEmpty }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = self; panel.delegate = self }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = nil; panel.delegate = nil; previewURLs = [] }
    }
}
