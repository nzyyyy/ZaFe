import SwiftUI

extension NativeQuickPanelController {
    func active(_ id: UUID) -> LibraryRecord? {
        controller.store.records.first { $0.id == id && $0.deletedAt == nil }
    }

    func open(_ id: UUID) {
        guard let record = active(id) else { return }
        hovered = nil
        keyboardID = nil
        controller.showQuickDetail(record)
    }

    func copy(_ id: UUID) {
        if let record = active(id) { controller.copyQuickRecord(record) }
    }

    func retry(_ notice: LibraryNotice) {
        guard controller.store.notice?.id == notice.id else { return }
        switch notice.action {
        case .retrySave:
            if controller.retryNativeDrafts(), controller.store.notice?.id == notice.id { controller.store.clearNotice() }
        case let .relocate(id, referenceID):
            guard let record = active(id), let reference = record.references.first(where: { $0.id == referenceID }) else { return }
            controller.relocate(record, reference: reference)
        case nil: break
        }
    }

    func perform(_ command: WebRecordMenu.Command, id: UUID) {
        guard let record = active(id) else { return }
        switch command {
        case .copy: controller.copyQuickRecord(record)
        case .preview: controller.preview(record, origin: .quickPanel)
        case .pin:
            do { try controller.pinRecord(record) }
            catch { controller.store.report(error, record: record) }
        case .star: if controller.finishLibraryDraft() { controller.store.setFavorite(record, !record.isFavorite) }
        case .convert: controller.convertToNote(record, origin: .quickPanel)
        case .save: controller.saveImage(record, origin: .quickPanel)
        case .index:
            if record.kind == .image { controller.store.imageOCR.enqueue(id, source: .manual) }
        case .open: controller.openFile(record)
        case .reveal: controller.revealFile(record)
        case .path: _ = controller.copy(record, pathsOnly: true)
        case .edit: if finishEditing() { controller.openNoteEditor(record) }
        case .desktop: if finishEditing() { controller.showDesktopNote(record) }
        case .delete:
            guard finishEditing() else { return }
            controller.requestDeletion(of: [record], origin: .quickPanel)
        case .restore: break
        }
    }

    func navigate(_ keyCode: UInt16) -> Bool {
        guard !rows.isEmpty else { return false }
        let current = rows.firstIndex { $0.id == keyboardID }
        switch keyCode {
        case 125: keyboardID = rows[min((current ?? -1) + 1, rows.count - 1)].id
        case 126: keyboardID = rows[max((current ?? rows.count) - 1, 0)].id
        case 36, 76:
            guard let keyboardID else { return false }
            open(keyboardID)
        default: return false
        }
        return true
    }
}

final class QuickHostingView: PanelHostingView<NativeQuickPanel> {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSource == nil && sender.draggingPasteboard.availableType(from: [.fileURL]) != nil ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingSource == nil,
              let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                  options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty,
              rootView.model.finishEditing() else { return false }
        return rootView.model.controller.addDroppedFiles(urls, isLocal: false, origin: .quickPanel)
    }
}

struct QuickRowTarget: NSViewRepresentable {
    let model: NativeQuickPanelController
    let id: UUID
    let inset: CGFloat

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.row = self }

    final class Target: NSView, NSDraggingSource {
        var row: QuickRowTarget!
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, let scroll = enclosingScrollView { row?.model.listScroll = scroll }
        }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard row?.model.controller.quickDetailID == nil else { return nil }
            return super.hitTest(point)
        }
        private var start: NSPoint?
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { start = event.locationInWindow }

        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            let point = convert(event.locationInWindow, from: nil)
            guard start != nil, visibleRect.contains(point) else { return }
            let time = CGRect(x: bounds.maxX - row.inset - 40, y: bounds.midY - 15, width: 40, height: 30)
            if time.contains(point) { row.model.copy(row.id) }
            else { row.model.open(row.id) }
        }

        override func rightMouseDown(with event: NSEvent) {
            let id = row.id
            guard let record = row.model.active(id), let command = row.model.recordMenu.chooseCommand(for: record) else { return }
            row.model.perform(command, id: id)
        }

        override func mouseDragged(with event: NSEvent) {
            let point = event.locationInWindow
            guard let start, hypot(point.x - start.x, point.y - start.y) >= 4,
                  let record = row.model.active(row.id) else { return }
            self.start = nil
            do {
                let writers = try row.model.controller.draggingWriters(for: record)
                guard !writers.isEmpty else { return }
                let items = writers.map { writer in
                    let item = NSDraggingItem(pasteboardWriter: writer)
                    item.setDraggingFrame(NSRect(origin: convert(point, from: nil), size: NSSize(width: 32, height: 32)),
                                          contents: NSImage(systemSymbolName: record.kind.symbol, accessibilityDescription: record.kind.label))
                    return item
                }
                beginDraggingSession(with: items, event: event, source: self)
            } catch { row.model.controller.store.report(error, record: record) }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }
}
