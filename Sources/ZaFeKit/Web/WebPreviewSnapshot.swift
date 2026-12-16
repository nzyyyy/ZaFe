import Foundation

/// 便签附件预览窗的网页快照。图片通过受限的 `zafe-resource` 入口读取。
struct WebPreviewSnapshot: Encodable, Equatable {
    let name: String
    let detail: String
    let url: String
    let theme: String
}

@MainActor
enum WebPreviewSnapshotBuilder {
    static func make(record: LibraryRecord, image: NoteImageMetadata, settings: AppSettings) -> WebPreviewSnapshot {
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(image.byteCount), countStyle: .file)
        return WebPreviewSnapshot(
            name: image.originalName,
            detail: "\(image.pixelWidth) × \(image.pixelHeight) · \(bytes)",
            url: "\(ZaFeResourceSchemeHandler.scheme)://note/\(record.id.uuidString)/\(image.id.uuidString)",
            theme: settings.workspaceTheme.rawValue
        )
    }
}
