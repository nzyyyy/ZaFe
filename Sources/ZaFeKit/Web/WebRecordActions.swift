import AppKit

/// 快捷面板与内容库共用的记录动作；各 surface 的选择/删除策略仍由各自控制器负责。
@MainActor
final class WebRecordActions {
    private let controller: AppController

    init(controller: AppController) {
        self.controller = controller
    }

    func copy(_ payload: [String: Any]) throws {
        let record = try WebRecordPayload.record(payload, store: controller.store)
        _ = controller.copy(record, pathsOnly: payload["pathsOnly"] as? Bool == true)
    }

    func preview(_ payload: [String: Any], origin: OperationOrigin) throws {
        controller.preview(try WebRecordPayload.record(payload, store: controller.store), origin: origin)
    }

    func pinRecord(_ payload: [String: Any]) throws {
        let store = controller.store
        let record = try WebRecordPayload.record(payload, store: store)
        guard record.deletedAt == nil, !controller.captureTools.isSelecting else {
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
            try controller.captureTools.pins.open(content)
        } catch let error as WebActionError { throw error }
        catch { store.report(error, record: record) }
    }

    func saveImage(_ payload: [String: Any], origin: OperationOrigin) throws {
        controller.saveImage(try WebRecordPayload.record(payload, store: controller.store), origin: origin)
    }

    func convertToNote(_ payload: [String: Any], origin: OperationOrigin) throws {
        controller.convertToNote(try WebRecordPayload.record(payload, store: controller.store), origin: origin)
    }

    func openNativeNoteEditor(_ payload: [String: Any], flushBeforeOpen: Bool = false) throws {
        let record = try WebRecordPayload.record(payload, store: controller.store)
        guard record.kind == .note, record.deletedAt == nil else {
            throw WebActionError.invalidRequest
        }
        if flushBeforeOpen { _ = controller.store.flush() }
        controller.openNoteEditor(record)
    }

    func openFile(_ payload: [String: Any]) throws {
        controller.openFile(try WebRecordPayload.record(payload, store: controller.store))
    }

    func revealFile(_ payload: [String: Any]) throws {
        controller.revealFile(try WebRecordPayload.record(payload, store: controller.store))
    }

    func showDesktopNote(_ payload: [String: Any]) throws {
        let note = try WebRecordPayload.record(payload, store: controller.store)
        guard note.kind == .note, note.deletedAt == nil else { throw WebActionError.invalidRequest }
        controller.showDesktopNote(note)
    }

    static func openClipboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") {
            NSWorkspace.shared.open(url)
        }
    }
}
