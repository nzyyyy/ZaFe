import SwiftUI

struct ZoomableImageView: View {
    let image: RecordImage
    let detail: String
    @Binding var zoom: CGFloat
    var boxes: [CGRect] = []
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
                    .frame(minWidth: proxy.size.width, minHeight: proxy.size.height, alignment: .center)
                    .accessibilityLabel("已保存的图片，\(image.pixelWidth) 乘 \(image.pixelHeight) 像素")
            }
            .overlay(alignment: .bottom) { controls(for: image, fit: fit) }
        }
    }

    private func fittedSize(for image: RecordImage, in available: CGSize) -> CGSize {
        let width = CGFloat(image.pixelWidth)
        let height = CGFloat(image.pixelHeight)
        let scale = min(1, max(1, available.width) / width, max(1, available.height) / height)
        return CGSize(width: width * scale, height: height * scale)
    }

    private func controls(for image: RecordImage, fit: CGSize) -> some View {
        HStack(spacing: 8) {
            Button { zoom = max(0.25, zoom / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                .disabled(zoom <= 0.25).help("缩小").accessibilityLabel("缩小图片")
            Text(zoom, format: .percent.precision(.fractionLength(0)))
                .font(.caption).monospacedDigit().frame(minWidth: 44)
            Button { zoom = min(8, zoom * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                .disabled(zoom >= 8).help("放大").accessibilityLabel("放大图片")
            Divider().frame(height: 16)
            Button("适应窗口") { zoom = 1 }.font(.caption)
            Button("实际大小") {
                let scale = CGFloat(image.pixelWidth) / fit.width
                zoom = scale
            }.font(.caption)
            Divider().frame(height: 16)
            Text("\(image.pixelWidth)×\(image.pixelHeight) · \(detail)")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .buttonStyle(WorkspaceControlStyle())
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(theme == .native ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(theme.surface),
                    in: RoundedRectangle(cornerRadius: theme == .native ? 24 : theme.buttonRadius))
        .overlay { RoundedRectangle(cornerRadius: theme == .native ? 24 : theme.buttonRadius).strokeBorder(theme.line).allowsHitTesting(false) }
        .padding(12)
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

    private var decodeSize: Int {
        switch zoom {
        case ..<1.5: 2_048
        case ..<3: 4_096
        default: 8_192
        }
    }

    var body: some View {
        Group {
            if let loaded {
                ZoomableImageView(image: loaded, detail: record.subtitle, zoom: $zoom, boxes: boxes)
            } else if failed {
                ContentUnavailableView("找不到图片", systemImage: "photo.badge.exclamationmark")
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

struct QuickImageDetail: View {
    let record: LibraryRecord
    let controller: AppController
    @State private var index = 0

    var body: some View {
        let query = controller.quickQuery
        let revision = controller.store.revision
        let hit = ImageOCRHit.make(record, query: query, selected: true, index: index)
        VStack(spacing: 4) {
            HStack {
                if let hit {
                    Button("上一处", systemImage: "chevron.up") { index = (hit.index + hit.count - 1) % hit.count }
                        .labelStyle(.iconOnly)
                    Text("\(hit.index + 1) / \(hit.count)").monospacedDigit()
                    Button("下一处", systemImage: "chevron.down") { index = (hit.index + 1) % hit.count }
                        .labelStyle(.iconOnly)
                    Button("复制匹配行") { run("copyImageLine", query, revision, hit.index) }
                }
                if record.ocrText?.isEmpty == false {
                    Button("查看文字") { run("viewImageText", query, revision, hit?.index ?? 0) }
                } else {
                    Text(status).lineLimit(1)
                }
                if controller.store.imageOCR.isPending(record.id) {
                    ProgressView().controlSize(.small).accessibilityLabel("正在识别")
                } else {
                    Button(record.ocrStateRaw == nil ? "识别文字" : "重新识别") {
                        (controller.quickHost as? NativeQuickPanelController)?.perform(.index, id: record.id)
                    }
                }
            }.font(.caption).controlSize(.small).padding(.top, 6)
            ZoomableRecordImageView(record: record, store: controller.store, boxes: hit?.boxes ?? [])
        }.onChange(of: record.ocrText) { index = 0 }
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
            guard controller.quickDetail === record else { return }
            do {
                _ = try await controller.imageOCRAction(action, record: record, revision: revision, requestedQuery: query,
                                                        index: index, quick: true, selection: controller.quickSelection)
            } catch { controller.store.notify(error.localizedDescription) }
        }
    }
}
