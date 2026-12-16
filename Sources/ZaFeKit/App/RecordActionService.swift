import AppKit

/// 记录级动作：剪贴板写入、文件引用操作、预览地址和拖拽数据准备。
@MainActor
final class RecordActionService {
    private let store: LibraryStore
    private let clipboard: ClipboardMonitor
    private let temporaryContent: TemporaryContentStore

    init(store: LibraryStore, clipboard: ClipboardMonitor, temporaryContent: TemporaryContentStore) {
        self.store = store
        self.clipboard = clipboard
        self.temporaryContent = temporaryContent
    }

    @discardableResult
    func copy(_ record: LibraryRecord, pathsOnly: Bool = false) -> Bool {
        store.clearNotice()
        guard clipboard.copy(record, pathsOnly: pathsOnly) else { return false }
        if store.notice?.level != .warning {
            store.notify(pathsOnly ? "已复制路径" : "已复制", level: .success)
        }
        return true
    }

    func copyTextWithoutHistory(_ text: String) throws {
        try clipboard.copyTextWithoutHistory(text)
    }

    func addFiles(_ urls: [URL]) -> LibraryRecord? {
        store.addFiles(urls)
    }

    func relocate(_ record: LibraryRecord, referenceID: UUID, to url: URL) {
        store.relocate(record, referenceID: referenceID, to: url)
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

    func exportImage(_ record: LibraryRecord, to url: URL) throws {
        _ = try temporaryContent.exportImage(record, to: url, store: store)
    }

    /// 网页列表拖出图片前由桥接调用，准备带正确扩展名的临时文件。
    func prepareDragURL(for record: LibraryRecord) -> URL? {
        guard record.deletedAt == nil, record.kind == .image else { return nil }
        return try? temporaryContent.url(for: record, store: store)
    }

    func draggingWriters(for record: LibraryRecord) throws -> [NSPasteboardWriting] {
        guard record.deletedAt == nil else { return [] }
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
}
