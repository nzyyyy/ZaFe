import AppKit
import ImageIO
import Observation
import UniformTypeIdentifiers

struct ClipboardChangeTracker {
    private var lastCount: Int

    init(initialCount: Int) { lastCount = initialCount }
    mutating func didWrite(changeCount: Int) { lastCount = changeCount }
    mutating func shouldCapture(changeCount: Int) -> Bool {
        guard changeCount != lastCount else { return false }
        lastCount = changeCount
        return true
    }
}

@MainActor @Observable
final class ClipboardMonitor {
    static func openClipboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") {
            NSWorkspace.shared.open(url)
        }
    }

    enum State: Equatable { case running, needsConsent, denied }
    enum AccessPolicy { case allowed, ask, denied }
    private(set) var state: State = .running
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored private let accessPolicy: () -> AccessPolicy
    @ObservationIgnored private var tracker: ClipboardChangeTracker
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var captureSuspensions = 0

    init(store: LibraryStore, pasteboard: NSPasteboard = .general, accessPolicy: (() -> AccessPolicy)? = nil) {
        self.store = store
        self.pasteboard = pasteboard
        tracker = ClipboardChangeTracker(initialCount: pasteboard.changeCount)
        self.accessPolicy = accessPolicy ?? {
            switch pasteboard.accessBehavior {
            case .alwaysDeny: .denied
            case .ask: .ask
            default: .allowed
            }
        }
    }

    func start() {
        updateAccessState()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func updateAccessState() {
        switch accessPolicy() {
        case .denied: state = .denied
        case .ask: state = .needsConsent
        case .allowed: state = .running
        }
    }

    func resumeByUser() {
        updateAccessState()
        if state == .denied {
            store.notify("剪贴板访问已被系统拒绝，请在系统设置中允许后重试。", level: .warning)
            return
        }
        captureCurrent()
        updateAccessState()
        if state == .needsConsent { store.notify("后台记录需要在系统设置中允许始终读取剪贴板。", level: .warning) }
        tracker = ClipboardChangeTracker(initialCount: pasteboard.changeCount)
    }

    func poll() {
        updateAccessState()
        guard captureSuspensions == 0, state == .running,
              tracker.shouldCapture(changeCount: pasteboard.changeCount) else { return }
        captureCurrent()
    }

    /// Ignore pasteboard changes made by a temporary operation such as reading a
    /// selection through the app's own Copy command.
    func suspendCapture() { captureSuspensions += 1 }

    func resumeCapture() {
        captureSuspensions = max(0, captureSuspensions - 1)
        guard captureSuspensions == 0 else { return }
        tracker = ClipboardChangeTracker(initialCount: pasteboard.changeCount)
    }

    private func captureCurrent() {
        do {
            guard let payload = try Self.read(from: pasteboard) else { return }
            try store.capture(payload)
        } catch { store.notify(error.localizedDescription) }
        updateAccessState()
    }

    static func read(from pasteboard: NSPasteboard) throws -> ClipboardPayload? {
        let offered = pasteboard.types ?? []
        let types = Set(offered)
        if types.contains(.fileURL) {
            guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return nil }
            return .files(urls)
        }
        let imageTypes = [NSPasteboard.PasteboardType.png, .tiff] + offered.filter {
            UTType($0.rawValue)?.conforms(to: .image) == true
        }
        if let data = imageTypes.lazy.filter({ types.contains($0) }).compactMap({ pasteboard.data(forType: $0) }).first {
            guard data.count <= HistoryLimits.maximumItemBytes else { throw LibraryError.tooLarge }
            try LibraryStore.validateImage(data)
            return .image(data)
        }
        let textType: NSPasteboard.PasteboardType = types.contains(.string) ? .string : .URL
        if types.contains(textType), let string = pasteboard.string(forType: textType), !string.isEmpty {
            guard string.utf8.count <= HistoryLimits.maximumItemBytes else { throw LibraryError.tooLarge }
            return .text(string)
        }
        return nil
    }

    func readTranslationText() throws -> String? {
        if accessPolicy() == .denied { throw CocoaError(.fileReadNoPermission) }
        defer { updateAccessState() }
        return pasteboard.string(forType: .string)
    }

    func copyTextWithoutHistory(_ text: String) throws {
        try write([text as NSString])
        tracker.didWrite(changeCount: pasteboard.changeCount)
    }

    func copyCapture(_ payload: ClipboardPayload) throws {
        let objects: [NSPasteboardWriting]
        switch payload {
        case .text(let text):
            objects = [text as NSString]
        case .image(let png):
            let item = NSPasteboardItem()
            guard item.setData(png, forType: .png) else { throw LibraryError.invalidImage }
            objects = [item]
        case .files(let urls):
            guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { throw LibraryError.invalidFile }
            for url in urls { try FileReference.checkReadable(url) }
            objects = urls.map { $0 as NSURL }
        }
        try write(objects)
    }

    private func write(_ objects: [NSPasteboardWriting]) throws {
        // Validate and load everything before replacing the user's current clipboard.
        pasteboard.clearContents()
        guard pasteboard.writeObjects(objects), pasteboard.pasteboardItems?.count == objects.count else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    @discardableResult
    func copy(_ record: LibraryRecord, pathsOnly: Bool = false) -> Bool {
        do {
            let objects: [NSPasteboardWriting]
            if pathsOnly {
                let paths = try store.resolvedFiles(for: record).map(\.path).joined(separator: "\n")
                objects = [paths as NSString]
            } else {
                switch record.kind {
                case .text: objects = [record.body as NSString]
                case .note: return false
                case .files:
                    objects = try store.readableFiles(for: record).map { $0 as NSURL }
                case .image:
                    let data = try store.imageData(for: record)
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source) else {
                        throw LibraryError.invalidImage
                    }
                    let item = NSPasteboardItem()
                    guard item.setData(data, forType: NSPasteboard.PasteboardType(type as String)) else { throw LibraryError.invalidImage }
                    objects = [item]
                }
            }
            try write(objects)
            tracker.didWrite(changeCount: pasteboard.changeCount)
            _ = store.recordCopied(record)
            return true
        } catch let error as FileReferenceError where (error.underlying as? CocoaError)?.code == .fileReadNoPermission {
            store.notify("无权读取文件。请在系统设置的“隐私与安全性 → 文件与文件夹”中允许 ZaFe 访问，或重新选择该文件。",
                         level: .warning, action: .relocate(recordID: record.id, referenceID: error.referenceID))
            return false
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            let action = record.references.first.map { LibraryNotice.Action.relocate(recordID: record.id, referenceID: $0.id) }
            store.notify("无权读取文件。请在系统设置的“隐私与安全性 → 文件与文件夹”中允许 ZaFe 访问，或重新选择该文件。", level: .warning, action: action)
            return false
        } catch { store.report(error, record: record); return false }
    }
}
