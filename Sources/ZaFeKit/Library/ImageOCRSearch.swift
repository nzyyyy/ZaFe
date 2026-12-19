import AppKit

struct ImageOCRHit: Encodable, Equatable {
    let before: String
    let match: String
    let after: String
    let index: Int
    let count: Int
    let boxes: [CGRect]

    static func ranges(in text: String, query: String, firstOnly: Bool = false) -> [NSRange] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        let source = text as NSString
        var results: [NSRange] = []
        var offset = 0
        while offset < source.length {
            let range = source.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive],
                                     range: NSRange(location: offset, length: source.length - offset), locale: .current)
            guard range.location != NSNotFound, range.length > 0 else { break }
            results.append(range)
            if firstOnly { break }
            offset = NSMaxRange(range)
        }
        return results
    }

    static func make(_ record: LibraryRecord, query: String, selected: Bool, index: Int) -> Self? {
        guard let text = record.ocrText else { return nil }
        let hits = ranges(in: text, query: query, firstOnly: !selected)
        guard let first = hits.first, let range = Range(first, in: text) else { return nil }
        let current = hits.indices.contains(index) ? index : 0
        var lines: [Int: CGRect] = [:]
        if selected, let result = CaptureOCRResult(text: text, layout: record.ocrLayout) {
            for (word, span) in zip(result.words, result.ranges) where NSIntersectionRange(span, hits[current]).length > 0 {
                lines[word.line] = (lines[word.line] ?? .null).union(word.box)
            }
        }
        return Self(before: String(text[..<range.lowerBound].suffix(24)), match: String(text[range].prefix(60)),
                    after: String(text[range.upperBound...].prefix(32)), index: current, count: hits.count,
                    boxes: lines.keys.sorted().compactMap { lines[$0] })
    }
}

@MainActor
extension AppController {
    func imageOCRAction(_ action: String, record: LibraryRecord, payload: [String: Any], quick: Bool,
                        selection: UUID?) async throws -> Int? {
        try await imageOCRAction(action, record: record, revision: payload["revision"] as? Int,
                                 requestedQuery: payload["query"] as? String, index: payload["index"] as? Int,
                                 quick: quick, selection: selection)
    }

    func imageOCRAction(_ action: String, record: LibraryRecord, revision: Int?, requestedQuery: String?,
                        index: Int?, quick: Bool, selection: UUID?) async throws -> Int? {
        let query = quick ? quickQuery : mainQuery
        let filter = quick ? quickFilter : mainFilter ?? .all
        guard record.kind == .image,
              record.matches(query, filter: filter, options: quick ? .init() : mainOptions) else {
            throw WebActionError.invalidRequest
        }
        if action == "indexImage" {
            guard record.deletedAt == nil else { throw WebActionError.invalidRequest }
            store.imageOCR.enqueue(record.id, source: .manual)
            return nil
        }
        guard record.id == selection, let text = record.ocrText,
              revision == store.revision, requestedQuery == query, let index else { throw WebActionError.invalidRequest }
        let ranges = ImageOCRHit.ranges(in: text, query: query)
        if action == "moveImageHit", ranges.indices.contains(index) { return index }
        guard record.deletedAt == nil else { throw WebActionError.invalidRequest }
        if action == "copyImageLine", ranges.indices.contains(index) {
            let string = text as NSString
            let line = string.substring(with: string.lineRange(for: ranges[index])).trimmingCharacters(in: .newlines)
            do { try clipboard.copyTextWithoutHistory(line) }
            catch { store.notify("复制失败"); return nil }
            store.notify("已复制匹配行", level: .success)
            return nil
        }
        guard action == "viewImageText", let url = store.imageURL(for: record),
              ranges.indices.contains(index) || (ranges.isEmpty && index == 0) else {
            throw WebActionError.invalidRequest
        }
        let id = record.id
        let manager = store.imageOCR
        manager.opening = id
        defer { if manager.opening == id { manager.opening = nil } }
        let image: CGImage
        do { image = try await ImageOCR.image(url) }
        catch { store.notify(error.localizedDescription); return nil }
        guard manager.opening == id, revision == store.revision,
              !quick || (quickDetailID == id && quickQuery == query),
              store.records.contains(where: { $0 === record }),
              record.deletedAt == nil, record.ocrText == text else { return nil }
        let result = CaptureOCRResult(text: text, layout: record.ocrLayout)
            ?? CaptureOCRResult(words: [CaptureWord(text: text, box: .zero, line: 0)])
        let window = manager.viewer?.window ?? CaptureOCRWindow(native: nativeCaptureControls, copyText: { [weak self] value in
            do { try self?.clipboard.copyTextWithoutHistory(value) }
            catch { self?.store.notify("复制失败") }
        }, favoriteText: { [weak self] value in
            do { _ = try self?.store.capture(.text(value), favorite: true) }
            catch { self?.store.notify("收藏失败") }
        })
        manager.viewer = (id, window)
        window.applyWorkspaceTheme(settings.workspaceTheme)
        window.loadIndexed(image, result: result, selection: ranges.isEmpty ? nil : ranges[index])
        window.present(on: NSScreen.main)
        return nil
    }
}
