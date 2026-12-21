import AppKit
import Darwin
import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

struct ImageContentMetadata: Equatable {
    let pixelWidth: Int
    let pixelHeight: Int
    let typeIdentifier: String
    let fileExtension: String
}

enum ImageContent {
    static func metadata(for data: Data) throws -> ImageContentMetadata {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw LibraryError.invalidImage }
        return try metadata(for: source)
    }

    static func metadata(at url: URL) throws -> ImageContentMetadata {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw LibraryError.invalidImage }
        return try metadata(for: source)
    }

    private static func metadata(for source: CGImageSource) throws -> ImageContentMetadata {
        guard let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw LibraryError.invalidImage }
        let fileExtension = UTType(type)?.preferredFilenameExtension ?? (type == UTType.tiff.identifier ? "tiff" : "png")
        return ImageContentMetadata(pixelWidth: width, pixelHeight: height, typeIdentifier: type, fileExtension: fileExtension)
    }
}

struct NoteImageMetadata: Codable, Equatable, Identifiable {
    let id: UUID
    let storedName: String
    let originalName: String
    let typeIdentifier: String
    let pixelWidth: Int
    let pixelHeight: Int
    let byteCount: Int
    var displayWidthRatio: Double

    static let ratioRange = 0.1...1.0

    static func normalizedRatio(_ ratio: Double) -> Double {
        ratio.isFinite ? min(ratioRange.upperBound, max(ratioRange.lowerBound, ratio)) : 1
    }

    static func initialRatio(pixelWidth: Int, availableWidth: CGFloat) -> Double {
        normalizedRatio(Double(pixelWidth) / Double(max(1, availableWidth)))
    }

    func displaySize(availableWidth: CGFloat) -> CGSize {
        let width = max(1, availableWidth) * CGFloat(Self.normalizedRatio(displayWidthRatio))
        let aspectRatio = pixelWidth > 0 && pixelHeight > 0 ? CGFloat(pixelHeight) / CGFloat(pixelWidth) : 1
        return CGSize(width: width, height: max(1, width * aspectRatio))
    }

    func hasSameStructure(as other: Self) -> Bool {
        id == other.id && storedName == other.storedName && originalName == other.originalName
            && typeIdentifier == other.typeIdentifier && pixelWidth == other.pixelWidth
            && pixelHeight == other.pixelHeight && byteCount == other.byteCount
    }
}

struct NoteDocument: Codable, Equatable {
    static let currentVersion = 1
    var version: Int
    var blocks: [Block]

    enum Block: Codable, Equatable {
        case text(String)
        case image(NoteImageMetadata)
    }

    init(blocks: [Block]) {
        version = Self.currentVersion
        self.blocks = Self.normalized(blocks).blocks
    }

    var plainText: String {
        blocks.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
    }

    var images: [NoteImageMetadata] {
        blocks.compactMap { if case .image(let image) = $0 { image } else { nil } }
    }

    func image(id: UUID) -> NoteImageMetadata? {
        images.first { $0.id == id }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Self.normalized(blocks))
    }

    static func decode(_ data: Data) throws -> Self {
        do {
            let document = try JSONDecoder().decode(Self.self, from: data)
            guard document.version == currentVersion else { throw LibraryError.invalidNoteDocument }
            return document
        } catch {
            throw LibraryError.invalidNoteDocument
        }
    }

    func hasSameStructure(as other: Self) -> Bool {
        guard blocks.count == other.blocks.count else { return false }
        return zip(blocks, other.blocks).allSatisfy { lhs, rhs in
            switch (lhs, rhs) {
            case (.text(let lhs), .text(let rhs)): lhs == rhs
            case (.image(let lhs), .image(let rhs)): lhs.hasSameStructure(as: rhs)
            default: false
            }
        }
    }

    private static func normalized(_ blocks: [Block]) -> Self {
        var normalized: [Block] = []
        for block in blocks {
            switch block {
            case .text(let text):
                guard !text.isEmpty else { continue }
                if case .text(let previous) = normalized.last {
                    normalized[normalized.count - 1] = .text(previous + text)
                } else {
                    normalized.append(.text(text))
                }
            case .image(var image):
                image.displayWidthRatio = NoteImageMetadata.normalizedRatio(image.displayWidthRatio)
                normalized.append(.image(image))
            }
        }
        return Self(version: currentVersion, blocks: normalized)
    }

    private init(version: Int, blocks: [Block]) {
        self.version = version
        self.blocks = blocks
    }

    @MainActor
    static func attributedString(for document: Self, availableWidth: CGFloat,
                                 imageProvider: (NoteImageMetadata) -> NSImage?) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        for block in document.blocks {
            switch block {
            case .text(let text):
                result.append(NSAttributedString(string: text))
            case .image(let metadata):
                let attachment = NoteImageAttachment(metadata: metadata, image: imageProvider(metadata))
                attachment.bounds = CGRect(origin: .zero, size: metadata.displaySize(availableWidth: availableWidth))
                result.append(NSAttributedString(attachment: attachment))
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 6
        result.addAttributes([.font: NSFont.systemFont(ofSize: 14), .paragraphStyle: paragraph],
                             range: NSRange(location: 0, length: result.length))
        return result
    }

    @MainActor
    init(attributedString: NSAttributedString) throws {
        var blocks: [Block] = []
        var cursor = 0
        var invalidAttachment = false
        func appendText(upTo location: Int) {
            guard location > cursor else { return }
            let text = attributedString.attributedSubstring(from: NSRange(location: cursor, length: location - cursor)).string
            if !text.isEmpty { blocks.append(.text(text)) }
        }
        attributedString.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attributedString.length)) { value, range, _ in
            guard let value else { return }
            appendText(upTo: range.location)
            guard let attachment = value as? NoteImageAttachment else {
                invalidAttachment = true
                return
            }
            blocks.append(.image(attachment.metadata))
            cursor = range.location + range.length
        }
        guard !invalidAttachment else { throw LibraryError.invalidImage }
        appendText(upTo: attributedString.length)
        self.init(blocks: blocks)
    }
}

@MainActor
final class NoteImageAttachment: NSTextAttachment {
    nonisolated(unsafe) var metadata: NoteImageMetadata

    init(metadata: NoteImageMetadata, image: NSImage?) {
        self.metadata = metadata
        super.init(data: nil, ofType: nil)
        self.image = image
    }

    required init?(coder: NSCoder) {
        guard let data = coder.decodeObject(forKey: "ZaFeNoteImageMetadata") as? Data,
              let metadata = try? JSONDecoder().decode(NoteImageMetadata.self, from: data) else { return nil }
        self.metadata = metadata
        super.init(coder: coder)
    }

    override func encode(with coder: NSCoder) {
        super.encode(with: coder)
        if let data = try? JSONEncoder().encode(metadata) { coder.encode(data, forKey: "ZaFeNoteImageMetadata") }
    }
}

extension URL {
    func isLocalItem(_ type: FileAttributeType) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == type
    }

    var isGeneratedImage: Bool {
        UUID(uuidString: deletingPathExtension().lastPathComponent) != nil &&
            UTType(filenameExtension: pathExtension)?.conforms(to: .image) == true && isLocalItem(.typeRegular)
    }
}

@MainActor
final class TemporaryContentStore {
    let directory: URL
    private var copies = [UUID: URL]()
    private var pending = Set<UUID>()
    var previewURLs: [URL] = [] { didSet { purge([]) } }
    var draggingID: UUID? { didSet { purge([]) } }

    func purge(_ ids: Set<UUID>) {
        pending.formUnion(ids.filter { copies[$0] != nil })
        for id in pending where id != draggingID {
            guard let url = copies[id], !previewURLs.contains(url) else { continue }
            if url.isLocalItem(.typeRegular) {
                do { try FileManager.default.removeItem(at: url) } catch { continue }
            }
            pending.remove(id)
            copies[id] = nil
        }
    }

    static func cleanAbandoned(in root: URL) {
        let manager = FileManager.default
        let prefix = "ZaFeContent-"
        for folder in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let name = folder.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  folder.isLocalItem(.typeDirectory) else { continue }
            for url in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                guard UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                      url.isLocalItem(.typeRegular), url.pathExtension == "txt" || url.isGeneratedImage else { continue }
                try? manager.removeItem(at: url)
            }
            _ = rmdir(folder.path)
        }
    }

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("ZaFeContent-" + UUID().uuidString, isDirectory: true)
    }

    func url(for record: LibraryRecord, store: LibraryStore) throws -> URL {
        let data: Data
        let fileExtension: String
        switch record.kind {
        case .text:
            data = Data(record.body.utf8)
            fileExtension = "txt"
        case .image:
            data = try store.imageData(for: record)
            fileExtension = try ImageContent.metadata(for: data).fileExtension
        case .files, .note:
            throw LibraryError.invalidFile
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(record.id.uuidString).appendingPathExtension(fileExtension)
        if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url, options: .atomic) }
        copies[record.id] = url
        return url
    }

    @discardableResult
    func exportImage(_ record: LibraryRecord, to url: URL, store: LibraryStore) throws -> ImageContentMetadata {
        let data = try store.imageData(for: record)
        let metadata = try ImageContent.metadata(for: data)
        try data.write(to: url, options: .atomic)
        return metadata
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }
}

struct RecordImage: Sendable {
    let image: CGImage
    let pixelWidth: Int
    let pixelHeight: Int
}

private final class RecordImageEntry {
    let value: RecordImage
    init(_ value: RecordImage) { self.value = value }
}

final class RecordImageCache: @unchecked Sendable {
    static let shared = RecordImageCache()
    private let cache = NSCache<NSString, RecordImageEntry>()

    private init() {
        cache.countLimit = 80
        cache.totalCostLimit = 256 * 1_024 * 1_024
    }

    func image(name: String, url: URL, maximumPixelSize: Int) async -> RecordImage? {
        let key = "\(name)-\(maximumPixelSize)" as NSString
        if let cached = cache.object(forKey: key) { return cached.value }
        let loaded = await Task.detached(priority: .utility) { () -> RecordImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
                    kCGImageSourceCreateThumbnailWithTransform: true
                  ] as CFDictionary) else { return nil }
            let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
            let swapsAxes = (5...8).contains(orientation)
            return RecordImage(image: image, pixelWidth: swapsAxes ? height : width, pixelHeight: swapsAxes ? width : height)
        }.value
        guard let loaded, !Task.isCancelled else { return nil }
        cache.setObject(RecordImageEntry(loaded), forKey: key, cost: loaded.image.width * loaded.image.height * 4)
        return loaded
    }
}
