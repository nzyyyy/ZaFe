import SwiftUI

struct ZoomableImageView: View {
    let image: RecordImage
    let detail: String
    @Binding var zoom: CGFloat
    var boxes: [CGRect] = []
    @State private var position = ScrollPosition()
    @Environment(\.workspaceTheme) private var theme

    var body: some View {
        GeometryReader { proxy in
            let fit = fittedSize(for: image, in: proxy.size)
            ScrollView([.horizontal, .vertical]) {
                Image(decorative: image.image, scale: 1)
                    .resizable()
                    .frame(width: fit.width * zoom, height: fit.height * zoom)
                    .overlay {
                        Canvas { context, size in
                            for box in boxes {
                                let rect = box.applying(CGAffineTransform(scaleX: size.width, y: size.height))
                                context.fill(Path(rect), with: .color(.yellow.opacity(0.35)))
                                context.stroke(Path(rect), with: .color(.orange), lineWidth: 1)
                            }
                        }.allowsHitTesting(false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .frame(minWidth: proxy.size.width, minHeight: proxy.size.height, alignment: .center)
                    .accessibilityLabel("已保存的图片，\(image.pixelWidth) 乘 \(image.pixelHeight) 像素")
            }
            .contentMargins(.bottom, boxes.isEmpty ? 0 : 64, for: .scrollContent)
            .scrollPosition($position)
            .onChange(of: boxes) { _, targets in
                guard let box = targets.first else { return }
                let x = fit.width * zoom * box.midX - proxy.size.width / 2
                let y = fit.height * zoom * box.midY - proxy.size.height / 2
                position.scrollTo(x: max(0, x), y: max(0, y))
            }
            .overlay(alignment: .bottom) {
                controls(for: image, fit: fit, compact: proxy.size.width < 465)
            }
        }
    }

    static func decodeSize(for zoom: CGFloat) -> Int {
        switch zoom {
        case ..<1.5: 2_048
        case ..<3: 4_096
        default: 8_192
        }
    }

    private func fittedSize(for image: RecordImage, in available: CGSize) -> CGSize {
        let width = CGFloat(image.pixelWidth)
        let height = CGFloat(image.pixelHeight)
        let scale = min(1, max(1, available.width) / width, max(1, available.height) / height)
        return CGSize(width: width * scale, height: height * scale)
    }

    private func controls(for image: RecordImage, fit: CGSize, compact: Bool) -> some View {
        HStack(spacing: 8) {
            Button { zoom = max(0.25, zoom / 1.25) } label: { FoldIcon("minus.magnifyingglass") }
                .disabled(zoom <= 0.25).help("缩小").accessibilityLabel("缩小图片")
            Text(zoom, format: .percent.precision(.fractionLength(0)))
                .font(.caption).monospacedDigit().frame(minWidth: 44)
            Button { zoom = min(8, zoom * 1.25) } label: { FoldIcon("plus.magnifyingglass") }
                .disabled(zoom >= 8).help("放大").accessibilityLabel("放大图片")
            Divider().frame(height: 16)
            Button("适应窗口") { zoom = 1 }.font(.caption)
            Button("实际大小") {
                let scale = CGFloat(image.pixelWidth) / fit.width
                zoom = scale
            }.font(.caption)
            if !compact {
                Divider().frame(height: 16)
                Text("\(image.pixelWidth)×\(image.pixelHeight)" + (detail.isEmpty ? "" : " · " + detail))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .buttonStyle(WorkspaceControlStyle())
        .lineLimit(1)
        .padding(.horizontal, compact ? 4 : 12).padding(.vertical, compact ? 2 : 9)
        .background(theme.surface,
                    in: RoundedRectangle(cornerRadius: theme.buttonRadius))
        .overlay { RoundedRectangle(cornerRadius: theme.buttonRadius).strokeBorder(theme.line).allowsHitTesting(false) }
        .padding(compact ? 4 : 12)
        .frame(maxWidth: .infinity)
    }
}

struct ZoomableRecordImageView: View {
    let record: LibraryRecord
    let store: LibraryStore
    var boxes: [CGRect] = []
    @State private var loaded: RecordImage?
    @State private var zoom: CGFloat = 1
    @State private var failed = false

    private var decodeSize: Int { ZoomableImageView.decodeSize(for: zoom) }

    var body: some View {
        Group {
            if let loaded {
                ZoomableImageView(image: loaded, detail: record.subtitle, zoom: $zoom, boxes: boxes)
            } else if failed {
                ContentUnavailableView { Label { Text("找不到图片") } icon: { FoldIcon("photo.badge.exclamationmark", size: 28) } }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: taskID) { await load() }
    }

    private var taskID: String { (record.imageName ?? "missing") + "-\(decodeSize)" }

    private func load() async {
        guard let name = record.imageName, let url = store.imageURL(for: record) else {
            failed = true
            return
        }
        let result = await RecordImageCache.shared.image(name: name, url: url, maximumPixelSize: decodeSize)
        guard !Task.isCancelled else { return }
        if let result {
            loaded = result
            failed = false
        } else {
            failed = true
        }
    }
}

struct ImageDetailView: View {
    let record: LibraryRecord
    let controller: AppController
    let origin: OperationOrigin
    @State private var index = 0
    @Environment(\.workspaceTheme) private var theme

    private var query: String { origin == .quickPanel ? controller.quickQuery : controller.mainQuery }

    var body: some View {
        let hit = ImageOCRHit.make(record, query: query, selected: true, index: index)
        VStack(alignment: .leading, spacing: 4) {
            if record.deletedAt == nil, let hit {
                ImageTextActions(record: record, controller: controller, origin: origin, hit: hit, index: $index)
                    .font(.caption).controlSize(.small).padding(.top, 6)
                    .frame(maxWidth: .infinity)
            }
            ZoomableRecordImageView(record: record, store: controller.store, boxes: hit?.boxes ?? [])
            if hit == nil && origin == .manager {
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(record.displayTitle).font(theme.titleFont(18)).lineLimit(1)
                        HStack {
                            Text(record.touchedAt, format: .dateTime.year().month().day().hour().minute())
                            Text(record.isClipboard ? "·　剪贴板" : "·　ZaFe")
                            Text("·　" + record.subtitle)
                        }.font(.system(size: 12)).foregroundStyle(theme.muted)
                    }.padding(.vertical, 12)
                    Text(record.displayTitle).lineLimit(1)
                }
            }
        }
        .onChange(of: record.ocrText) { index = 0 }
        .onChange(of: query) { index = 0 }
    }
}

struct ImageTextActions: View {
    let record: LibraryRecord
    let controller: AppController
    let origin: OperationOrigin
    var hit: ImageOCRHit?
    @Binding var index: Int
    private var query: String { origin == .quickPanel ? controller.quickQuery : controller.mainQuery }
    private var selection: UUID? { origin == .quickPanel ? controller.quickSelection : controller.mainSelection }

    var body: some View {
        let query = query
        let revision = controller.store.revision
        HStack {
            if let hit {
                Button { index = (hit.index + hit.count - 1) % hit.count } label: { FoldIcon("chevron.up", size: 14) }
                    .accessibilityLabel("上一处").help("上一处匹配文字")
                Text("\(hit.index + 1) / \(hit.count)").monospacedDigit()
                Button { index = (hit.index + 1) % hit.count } label: { FoldIcon("chevron.down", size: 14) }
                    .accessibilityLabel("下一处").help("下一处匹配文字")
                Button("复制匹配行") { run("copyImageLine", query, revision, hit.index) }
            }
            if record.ocrText?.isEmpty == false {
                Button("查看文字") { run("viewImageText", query, revision, hit?.index ?? 0) }
            } else if record.ocrStateRaw != nil {
                Text(status).lineLimit(1).help(status)
            }
            if controller.store.imageOCR.isPending(record.id) {
                ProgressView().controlSize(.small).accessibilityLabel("正在识别")
            } else {
                Button {
                    if origin == .quickPanel {
                        (controller.quickHost as? NativeQuickPanelController)?.perform(.index, id: record.id)
                    } else {
                        controller.store.imageOCR.enqueue(record.id, source: .manual)
                    }
                } label: {
                    if hit == nil && record.ocrStateRaw == nil {
                        HStack { FoldIcon("text.viewfinder"); Text("识别文字") }
                    } else {
                        Text(record.ocrStateRaw == nil ? "识别文字" : "重新识别")
                    }
                }
            }
        }
    }

    private var status: String {
        switch record.ocrStateRaw {
        case "empty": "未识别到文字"
        case "failed": "识别失败"
        case "missing": "找不到图片"
        default: controller.store.imageOCR.isPending(record.id) ? "正在识别" : "尚未识别"
        }
    }

    private func run(_ action: String, _ query: String, _ revision: Int, _ index: Int) {
        Task { @MainActor in
            if origin == .quickPanel {
                guard controller.quickDetail === record else { return }
            } else {
                guard controller.mainFilter != .trash, controller.mainSelection == record.id else { return }
            }
            do {
                _ = try await controller.imageOCRAction(action, record: record, revision: revision, requestedQuery: query,
                                                        index: index, quick: origin == .quickPanel, selection: selection)
            } catch { controller.store.notify(error.localizedDescription) }
        }
    }
}

struct NoteAttachmentPreview: View {
    let record: LibraryRecord
    let image: NoteImageMetadata
    let store: LibraryStore
    let settings: AppSettings
    @State private var loaded: RecordImage?
    @State private var failed = false
    @State private var zoom: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(image.originalName).font(.headline).lineLimit(1)
                Spacer()
                let bytes = ByteCountFormatter.string(fromByteCount: Int64(image.byteCount), countStyle: .file)
                Text("\(image.pixelWidth) × \(image.pixelHeight) · \(bytes)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).frame(height: 40)
            WorkspaceDivider()
            if let loaded {
                ZoomableImageView(image: loaded, detail: "", zoom: $zoom)
                    .workspaceTheme(settings.workspaceTheme)
            } else if failed {
                ContentUnavailableView { Label { Text("找不到图片") } icon: { FoldIcon("photo.badge.exclamationmark", size: 28) } }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(settings.workspaceTheme.canvas)
        .task(id: ZoomableImageView.decodeSize(for: zoom)) {
            guard let url = try? store.noteAttachmentURL(for: record, image: image) else {
                failed = true
                return
            }
            let result = await RecordImageCache.shared.image(name: image.storedName, url: url,
                                                             maximumPixelSize: ZoomableImageView.decodeSize(for: zoom))
            guard !Task.isCancelled else { return }
            if let result { loaded = result }
            failed = loaded == nil
        }
    }
}
