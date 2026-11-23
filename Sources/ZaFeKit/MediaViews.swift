import SwiftUI

struct ZoomableRecordImageView: View {
    let record: LibraryRecord
    let store: LibraryStore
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
        GeometryReader { proxy in
            if let loaded {
                let fit = fittedSize(for: loaded, in: proxy.size)
                ScrollView([.horizontal, .vertical]) {
                    Image(decorative: loaded.image, scale: 1)
                        .resizable()
                        .frame(width: fit.width * zoom, height: fit.height * zoom)
                        .frame(minWidth: proxy.size.width, minHeight: proxy.size.height, alignment: .center)
                        .accessibilityLabel("已保存的图片，\(loaded.pixelWidth) 乘 \(loaded.pixelHeight) 像素")
                }
                .overlay(alignment: .bottom) { controls(for: loaded, fit: fit) }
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
            Text("\(image.pixelWidth)×\(image.pixelHeight) · \(record.subtitle)")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .padding(12)
        .frame(maxWidth: .infinity)
    }
}
