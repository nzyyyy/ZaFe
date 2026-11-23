import AppKit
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

@MainActor
final class TemporaryContentStore {
    let directory: URL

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
