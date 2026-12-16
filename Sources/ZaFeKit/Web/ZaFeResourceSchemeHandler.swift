import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// 受限的 `zafe-resource://` 入口：网页只能按记录 ID 读取图片和便签附件，
/// 不暴露资料库目录或安全书签。
@MainActor
final class ZaFeResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "zafe-resource"

    private let thumbnails = NSCache<NSURL, NSData>()
    private var pending: [ObjectIdentifier: Task<Void, Never>] = [:]
    private let store: LibraryStore

    init(store: LibraryStore) {
        self.store = store
        thumbnails.countLimit = 200
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        do {
            if let url = urlSchemeTask.request.url, url.host == "thumbnail" {
                guard url.scheme == Self.scheme, let id = UUID(uuidString: String(url.path.dropFirst())),
                      let record = store.records.first(where: { $0.id == id && $0.kind == .image }),
                      let file = store.imageURL(for: record) else { throw LibraryError.missingImage }
                if let data = thumbnails.object(forKey: file as NSURL) {
                    finish(urlSchemeTask, Resource(url: url, mimeType: "image/png", data: data as Data))
                    return
                }
                let key = ObjectIdentifier(urlSchemeTask)
                pending[key] = Task {
                    let data = await Self.thumbnail(file)
                    guard !Task.isCancelled else { return }
                    pending[key] = nil
                    guard let data else { urlSchemeTask.didFailWithError(LibraryError.missingImage); return }
                    thumbnails.setObject(data as NSData, forKey: file as NSURL)
                    finish(urlSchemeTask, Resource(url: url, mimeType: "image/png", data: data))
                }
                return
            }
            finish(urlSchemeTask, try resource(for: urlSchemeTask.request.url))
        } catch {
            urlSchemeTask.didFailWithError(error)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        pending.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }

    private func finish(_ task: WKURLSchemeTask, _ resource: Resource) {
        task.didReceive(URLResponse(url: resource.url, mimeType: resource.mimeType,
                                    expectedContentLength: resource.data.count, textEncodingName: nil))
        task.didReceive(resource.data)
        task.didFinish()
    }

    @concurrent private static func thumbnail(_ file: URL) async -> Data? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 96]
        let data = NSMutableData()
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        return CGImageDestinationFinalize(output) ? data as Data : nil
    }

    private struct Resource {
        let url: URL
        let mimeType: String
        let data: Data
    }

    private func resource(for url: URL?) throws -> Resource {
        guard let url, url.scheme == Self.scheme, let host = url.host else {
            throw LibraryError.missingImage
        }
        let components = url.path.split(separator: "/").map(String.init)
        switch host {
        case "image":
            guard components.count == 1, let id = UUID(uuidString: components[0]),
                  let record = store.records.first(where: { $0.id == id && $0.kind == .image }) else {
                throw LibraryError.missingImage
            }
            let data = try store.imageData(for: record)
            let metadata = try ImageContent.metadata(for: data)
            let mime = UTType(metadata.typeIdentifier)?.preferredMIMEType ?? "image/png"
            return Resource(url: url, mimeType: mime, data: data)
        case "note":
            guard components.count == 2,
                  let noteID = UUID(uuidString: components[0]),
                  let imageID = UUID(uuidString: components[1]),
                  let record = store.records.first(where: { $0.id == noteID && $0.kind == .note }),
                  let documentData = record.noteDocumentData,
                  let document = try? NoteDocument.decode(documentData),
                  let image = document.image(id: imageID) else {
                throw LibraryError.missingImage
            }
            let data = try store.noteAttachmentData(for: record, image: image)
            let extensionName = (image.storedName as NSString).pathExtension
            let mime = UTType(image.typeIdentifier)?.preferredMIMEType
                ?? UTType(filenameExtension: extensionName)?.preferredMIMEType
                ?? "image/png"
            return Resource(url: url, mimeType: mime, data: data)
        default:
            throw LibraryError.missingImage
        }
    }
}
