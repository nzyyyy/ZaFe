import AppKit
import ImageIO
import Observation

extension CaptureOCRResult {
    private struct Position: Codable {
        let range: NSRange
        let box: CGRect
        let line: Int
    }

    func encodedLayout() throws -> Data {
        try PropertyListEncoder().encode(zip(words, ranges).map { Position(range: $1, box: $0.box, line: $0.line) })
    }

    init?(text: String, layout: Data?) {
        guard let layout, let positions = try? PropertyListDecoder().decode([Position].self, from: layout) else { return nil }
        var words: [CaptureWord] = []
        let length = text.utf16.count
        for p in positions {
            guard p.range.location >= 0, p.range.location <= length, p.range.length > 0,
                  p.range.length <= length - p.range.location, let range = Range(p.range, in: text),
                  CGRect(x: 0, y: 0, width: 1, height: 1).contains(p.box), !p.box.isEmpty else { return nil }
            words.append(CaptureWord(text: String(text[range]), box: p.box, line: p.line))
        }
        self.init(words: words)
        guard self.text == text, self.ranges == positions.map(\.range) else { return nil }
    }
}

enum ImageOCR {
    static func image(_ url: URL) async throws -> CGImage {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw LibraryError.missingImage }
        guard data.count <= HistoryLimits.maximumItemBytes else { throw LibraryError.tooLarge }
        try LibraryStore.validateImage(data)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 4096]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw LibraryError.invalidImage }
        return image
    }

    static func process(_ url: URL, using recognize: @Sendable (URL) async throws -> CaptureOCRResult)
        async throws -> (CaptureOCRResult, Data) {
        let result = try await recognize(url)
        try Task.checkCancellation()
        return (result, try result.encodedLayout())
    }

    static func recognize(_ url: URL) async throws -> CaptureOCRResult {
        let input = try await image(url)
        try Task.checkCancellation()
        return try await CaptureOCR.recognize(input, priority: .utility)
    }
}

@MainActor @Observable
final class ImageOCRIndex {
    nonisolated static let version = 1
    enum Source { case manual, automatic, history }
    private weak var store: LibraryStore?
    private var manual: [UUID] = []
    private var automatic: [UUID] = []
    private var history: [UUID] = []
    private(set) var paused = false
    private var active: (id: UUID, source: Source)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored var recognize: @Sendable (URL) async throws -> CaptureOCRResult = ImageOCR.recognize
    @ObservationIgnored var viewer: (id: UUID, window: CaptureOCRWindow)?
    @ObservationIgnored var opening: UUID?

    init(store: LibraryStore) { self.store = store }

    func isPending(_ id: UUID) -> Bool { active?.id == id || manual.contains(id) || automatic.contains(id) || history.contains(id) }

    var pending: Int { manual.count + automatic.count + history.count + (active == nil ? 0 : 1) }

    var progressLabel: String? {
        guard pending > 0 else { return nil }
        return paused ? "后台识别已暂停" : "待识别 \(pending) 张"
    }

    struct Stats: Encodable, Equatable {
        var ready = 0, empty = 0, failed = 0, missing = 0, pending = 0
        var paused = false
    }

    var stats: Stats {
        var counts = Stats(pending: pending, paused: paused)
        var processing = Set(manual + automatic + history)
        if let active { processing.insert(active.id) }
        for record in store?.records ?? [] where record.kind == .image && record.deletedAt == nil {
            if processing.contains(record.id) { continue }
            if record.ocrVersion != Self.version { counts.missing += 1 }
            else if record.ocrStateRaw == "ready" { counts.ready += 1 }
            else if record.ocrStateRaw == "empty" { counts.empty += 1 }
            else { counts.failed += 1 }
        }
        return counts
    }

    func backfill(failed: Bool) {
        var seen = Set(manual + automatic + history)
        if let active, task?.isCancelled != true { seen.insert(active.id) }
        for record in store?.records ?? [] where record.kind == .image && record.deletedAt == nil {
            let needsWork = failed ? ["failed", "missing"].contains(record.ocrStateRaw ?? "")
                                   : record.ocrVersion != Self.version
            if needsWork && seen.insert(record.id).inserted { history.append(record.id) }
        }
        paused = false
        advance()
    }

    func enqueue(_ id: UUID, source: Source) {
        guard active?.id != id || task?.isCancelled == true, !manual.contains(id) else { return }
        history.removeAll { $0 == id }
        automatic.removeAll { $0 == id }
        if source == .manual { manual.append(id) } else { automatic.append(id) }
        advance()
    }

    func setPaused(_ value: Bool) {
        paused = value
        if !value { advance() }
    }

    func disableAutomatic() {
        automatic.removeAll()
        if active?.source == .automatic { task?.cancel() }
        if pending == 0 { paused = false }
    }

    func invalidate(_ ids: Set<UUID>) {
        manual.removeAll { ids.contains($0) }
        automatic.removeAll { ids.contains($0) }
        history.removeAll { ids.contains($0) }
        if let active, ids.contains(active.id) { task?.cancel() }
        if pending == 0 { paused = false }
        if let opening, ids.contains(opening) { self.opening = nil }
        if let viewer, ids.contains(viewer.id) { viewer.window.close(); self.viewer = nil }
    }

    func cancelAll() {
        task?.cancel()
        automatic.removeAll()
        manual.removeAll()
        history.removeAll()
        paused = false
        opening = nil
        viewer?.window.close()
        viewer = nil
    }

    private func advance() {
        guard task == nil, let store else { return }
        while true {
            let job: (id: UUID, source: Source)
            if !manual.isEmpty { job = (manual.removeFirst(), .manual) }
            else if !paused, !automatic.isEmpty { job = (automatic.removeFirst(), .automatic) }
            else if !paused, !history.isEmpty { job = (history.removeFirst(), .history) }
            else {
                if pending == 0 { paused = false }
                return
            }
            guard let record = store.records.first(where: { $0.id == job.id && $0.deletedAt == nil }),
                  record.kind == .image, let url = store.imageURL(for: record) else { continue }
            let fingerprint = record.fingerprint
            active = job
            task = Task(priority: .utility) { [weak self, weak store, recognize] in
                defer {
                    self?.active = nil
                    self?.task = nil
                    self?.advance()
                }
                guard !Task.isCancelled else { return }
                let output: (CaptureOCRResult, Data)?
                var missing = false
                do { output = try await ImageOCR.process(url, using: recognize) }
                catch LibraryError.missingImage { output = nil; missing = true }
                catch { output = nil }
                guard !Task.isCancelled else { return }
                while store?.canSaveOCR == false && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                guard !Task.isCancelled, let store,
                      job.source != .automatic || store.settings.automaticImageOCR,
                      let current = store.records.first(where: { $0.id == job.id && $0.deletedAt == nil }),
                      current.fingerprint == fingerprint, store.imageURL(for: current) == url else { return }
                store.saveOCR(current, result: output?.0, layout: output?.1, missing: missing)
            }
            return
        }
    }
}
