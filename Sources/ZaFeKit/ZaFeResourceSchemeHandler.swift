import AppKit
import UniformTypeIdentifiers
import WebKit

/// 受限的 `zafe-resource://` 入口：网页只能按记录 ID 读取图片和便签附件，
/// 不暴露资料库目录或安全书签。
@MainActor
final class ZaFeResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "zafe-resource"

    private let store: LibraryStore

    init(store: LibraryStore) {
        self.store = store
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        do {
            let resource = try resource(for: urlSchemeTask.request.url)
            let response = URLResponse(url: resource.url, mimeType: resource.mimeType,
                                       expectedContentLength: resource.data.count, textEncodingName: nil)
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(resource.data)
            urlSchemeTask.didFinish()
        } catch {
            urlSchemeTask.didFailWithError(error)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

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
