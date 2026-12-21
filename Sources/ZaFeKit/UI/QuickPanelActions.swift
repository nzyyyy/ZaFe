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

    func retry(_ notice: LibraryNotice) { controller.handleNotice(notice) }

    func perform(_ command: RecordMenu.Command, id: UUID) {
        guard let record = active(id) else { return }
        switch command {
        case .copy: controller.copyQuickRecord(record)
        case .preview: controller.preview(record, origin: .quickPanel)
        case .pin:
            do { try controller.pinRecord(record) }
            catch { controller.store.report(error, record: record) }
        case .star: if controller.finishLibraryDraft() { controller.setFavorite([record.id], !record.isFavorite, origin: .quickPanel) }
        case .convert: controller.convertToNote(record, origin: .quickPanel)
        case .save: controller.saveImage(record, origin: .quickPanel)
        case .index:
            if record.kind == .image { controller.store.imageOCR.enqueue(id, source: .manual) }
        case .open: controller.openFile(record)
        case .reveal: controller.revealFile(record)
        case .path: _ = controller.copy(record, pathsOnly: true, origin: .quickPanel)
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
    @Binding var copyHover: Bool
    @Binding var copyPressed: Bool

    static let copySize = CGSize(width: 46, height: 30)
    static let horizontalInset: CGFloat = 11

    static func copyRect(in bounds: CGRect) -> CGRect {
        CGRect(x: bounds.maxX - horizontalInset - copySize.width, y: bounds.midY - copySize.height / 2,
               width: copySize.width, height: copySize.height)
    }

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.row = self }

    final class Target: NSView, NSDraggingSource {
        var row: QuickRowTarget!
        private var copyArea: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let copyArea { removeTrackingArea(copyArea) }
            let area = NSTrackingArea(rect: QuickRowTarget.copyRect(in: bounds),
                                      options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
            addTrackingArea(area)
            copyArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            if event.trackingArea === copyArea, row?.model.controller.quickDetailID == nil { row?.copyHover = true }
        }

        override func mouseExited(with event: NSEvent) {
            if event.trackingArea === copyArea { row?.copyHover = false }
        }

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
        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            row.copyPressed = QuickRowTarget.copyRect(in: bounds).contains(convert(event.locationInWindow, from: nil))
        }

        override func mouseUp(with event: NSEvent) {
            defer {
                start = nil
                row.copyPressed = false
            }
            let point = convert(event.locationInWindow, from: nil)
            guard start != nil, visibleRect.contains(point) else { return }
            guard QuickRowTarget.copyRect(in: bounds).contains(point) == row.copyPressed else { return }
            if row.copyPressed { row.model.copy(row.id) }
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
            row.copyPressed = false
            row.copyHover = false
            do {
                let writers = try row.model.controller.draggingWriters(for: record)
                guard !writers.isEmpty else { return }
                let items = writers.map { writer in
                    let item = NSDraggingItem(pasteboardWriter: writer)
                    item.setDraggingFrame(NSRect(origin: convert(point, from: nil), size: NSSize(width: 32, height: 32)),
                                          contents: FoldIcon.image(record.kind.symbol, size: 21))
                    return item
                }
                row.model.controller.temporaryContent.draggingID = record.id
                beginDraggingSession(with: items, event: event, source: self)
            } catch { row.model.controller.store.report(error, record: record) }
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            row.model.controller.temporaryContent.draggingID = nil
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }
}
