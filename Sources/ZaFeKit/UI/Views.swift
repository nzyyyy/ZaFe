import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct RecordDetailView: View {
    @Bindable var record: LibraryRecord
    let controller: AppController
    let origin: OperationOrigin
    var inputHost: (any NoteDetailHost)? = nil
    @State private var confirmPermanentDelete = false
    @State private var noteEditor = NoteEditorController()
    @Environment(\.workspaceTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: origin == .quickPanel ? 4 : 12) {
                Label(record.kind.label, systemImage: record.kind.symbol)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if record.deletedAt != nil {
                    Button("恢复", systemImage: "arrow.uturn.backward") { controller.store.restore(record) }
                    Button(role: .destructive) { confirmPermanentDelete = true } label: { Image(systemName: "trash.slash") }
                        .help("彻底删除").accessibilityLabel("彻底删除")
                } else {
                    if record.kind == .note {
                        Button { noteEditor.insertImage() } label: { Image(systemName: "photo.badge.plus") }
                            .help("插入图片").accessibilityLabel("插入图片")
                    }
                    Button {
                        guard controller.finishLibraryDraft() else { return }
                        controller.store.setFavorite(record, !record.isFavorite)
                    } label: {
                        Image(systemName: record.isFavorite ? "star.fill" : "star")
                    }.help(record.isFavorite ? "取消收藏" : "收藏").accessibilityLabel(record.isFavorite ? "取消收藏" : "收藏")
                    if record.kind != .note {
                        Button { controller.preview(record, origin: origin) } label: { Image(systemName: "eye") }
                            .help("快速查看").accessibilityLabel("快速查看")
                        let copied = controller.copiedRecordID == record.id
                        Button { _ = controller.copy(record) } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .foregroundStyle(copied ? Color.accentColor : Color.secondary)
                        }
                        .help(copied ? "已复制" : "复制").accessibilityLabel(copied ? "已复制" : "复制")
                    }
                    if record.kind == .text {
                        Button { controller.convertToNote(record, origin: origin) } label: { Image(systemName: "note.text") }
                            .help("转为便签并保留原记录").accessibilityLabel("转为便签")
                    }
                    if record.kind == .image {
                        Button { controller.saveImage(record, origin: origin) } label: { Image(systemName: "square.and.arrow.down") }
                            .help("图片另存为").accessibilityLabel("图片另存为")
                    }
                    if origin == .quickPanel, let host = controller.quickHost as? NativeQuickPanelController {
                        if record.kind == .note {
                            Button { host.perform(.desktop, id: record.id) } label: { Image(systemName: "macwindow") }
                                .help("放到桌面").accessibilityLabel("放到桌面")
                            Button { host.perform(.edit, id: record.id) } label: { Image(systemName: "square.and.pencil") }
                                .help("独立编辑").accessibilityLabel("独立编辑")
                        } else {
                            Button { host.perform(.pin, id: record.id) } label: { Image(systemName: "pin") }
                                .help("贴到桌面").accessibilityLabel("贴到桌面")
                        }
                    } else if record.kind == .note {
                        Button { controller.showDesktopNote(record) } label: { Image(systemName: "macwindow") }
                            .help("放到桌面").accessibilityLabel("放到桌面")
                        Button { controller.openNoteEditor(record) } label: { Image(systemName: "square.and.pencil") }
                            .help("独立编辑").accessibilityLabel("独立编辑")
                    } else {
                        Button {
                            do { try controller.pinRecord(record) }
                            catch { controller.store.report(error, record: record) }
                        } label: { Image(systemName: "pin") }
                            .help("贴到桌面").accessibilityLabel("贴到桌面")
                    }
                    Button(role: .destructive) { controller.requestDeletion(of: [record], origin: origin) } label: { Image(systemName: "trash") }
                        .help(record.deletionTitle).accessibilityLabel(record.deletionTitle)
                }
            }.buttonStyle(WorkspaceControlStyle()).padding(.horizontal, 17).padding(.vertical, 10)
                .background(theme == .native ? .clear : theme.surface)
            WorkspaceDivider()
            if let deletedAt = record.deletedAt {
                HStack {
                    Image(systemName: "clock")
                    Text("保留至 \(deletedAt.addingTimeInterval(Double(HistoryLimits.trashDays) * 86_400).formatted(date: .abbreviated, time: .omitted))")
                    Spacer()
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.top, 14)
            }
            detailContent.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            WorkspaceDivider()
            HStack {
                Text(record.touchedAt, format: .dateTime.year().month().day().hour().minute())
                Spacer()
                if record.kind == .note || record.kind == .text { Text("\(record.body.count) 字") }
            }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.vertical, 12)
        }
        .background(theme.canvas)
        .confirmationDialog("彻底删除？此操作无法恢复。", isPresented: $confirmPermanentDelete, titleVisibility: .visible) {
            Button("彻底删除", role: .destructive) { controller.store.permanentlyDeleteTrashed([record.id]) }
        }
    }

    @ViewBuilder private var detailContent: some View {
        switch record.kind {
        case .note:
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Group {
                        if let inputHost {
                            QuickInput(controller: controller, note: record, prompt: "标题", origin: origin,
                                       getSearchValue: { "" }, onSearch: { _ in },
                                       onField: { [weak inputHost] field in inputHost?.titleField = field }).frame(height: 34)
                        } else {
                            TextField("标题", text: Binding(get: { record.title }, set: { controller.store.updateNote(record, title: $0) }))
                        }
                    }
                        .font(theme.titleFont(25)).foregroundStyle(theme.ink).textFieldStyle(.plain).disabled(record.deletedAt != nil)
                        .accessibilityLabel("便签标题")
                    if theme == .geometry || theme == .deco {
                        Rectangle().fill(theme.accent).frame(width: 32, height: theme == .geometry ? 4 : 1)
                            .accessibilityHidden(true)
                    }
                    RichNoteEditor(record: record, controller: controller, origin: origin, editor: noteEditor,
                                   onEditor: inputHost.map { host in { [weak host] textView in host?.editor = textView } })
                        .accessibilityLabel("便签正文")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
        case .text:
            ScrollView {
                Text(record.body).font(.system(size: 14)).lineSpacing(6).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }
        case .image:
            ImageDetailView(record: record, controller: controller, origin: origin)
        case .files:
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(record.references) { reference in fileCard(reference) }
                    if record.deletedAt == nil {
                        HStack(spacing: 12) {
                            Button("打开", systemImage: "arrow.up.forward.app") { controller.openFile(record) }
                                .buttonStyle(.borderedProminent).tint(.primary)
                            Button("快速查看", systemImage: "eye") { controller.preview(record, origin: origin) }.buttonStyle(.bordered)
                        }
                        HStack(spacing: 16) {
                            Button("Finder 定位") { controller.revealFile(record) }
                            Button("复制路径") { _ = controller.copy(record, pathsOnly: true) }
                        }.buttonStyle(.link).font(.caption)
                    }
                }.padding(28).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func fileCard(_ reference: FileReference) -> some View {
        let resolved = try? reference.resolved().url
        let available = resolved != nil
        let url = resolved ?? URL(fileURLWithPath: reference.path)
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey])
        let type = values?.contentType?.localizedDescription ?? (reference.isDirectory ? "文件夹" : "文件")
        return VStack(alignment: .leading, spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().scaledToFit().frame(width: 56, height: 56).padding(.vertical, 6)
            Text(reference.name).font(.system(size: 21, weight: .semibold)).textSelection(.enabled)
                .help("仅保存文件引用，不会移动或删除原文件。")
            HStack(spacing: 8) {
                Text(type)
                if let size = values?.fileSize {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                }
            }.font(.caption).foregroundStyle(.secondary)
            Text(reference.path).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if !available {
                Label("找不到文件或暂时无法访问", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
            }
            if record.deletedAt == nil {
                Button(available ? "更改关联…" : "重新定位…") { controller.relocate(record, reference: reference) }
                    .buttonStyle(.link).font(.caption)
            }
        }
        .padding(12)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.buttonRadius))
        .overlay { RoundedRectangle(cornerRadius: theme.buttonRadius).strokeBorder(theme.line).allowsHitTesting(false) }
        .overlay(alignment: .topLeading) {
            if theme == .collage {
                Rectangle().fill(Color(nsColor: WorkspaceTheme.Palette.color(0xebd081)))
                    .frame(width: 38, height: 10).rotationEffect(.degrees(-7)).offset(x: 13, y: -4)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

struct RichNoteEditor: NSViewRepresentable {
    struct Signature: Equatable {
        let documentData: Data?
        let body: String
        init(_ record: LibraryRecord) {
            documentData = record.noteDocumentData
            body = record.body
        }
    }

    let record: LibraryRecord
    let controller: AppController
    let origin: OperationOrigin
    let editor: NoteEditorController
    var onEditor: ((NoteTextView) -> Void)? = nil
    @Environment(\.workspaceTheme) private var theme

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var isLoading = false
        var lastSignature: Signature?
        func textDidChange(_ notification: Notification) {
            guard !isLoading, let textView = notification.object as? NoteTextView,
                  !textView.isLayingOut, !textView.isResizingImage else { return }
            textView.invalidateIntrinsicContentSize()
            textView.commitDocument()
        }
        func load(_ textView: NoteTextView) {
            isLoading = true
            textView.reloadFromRecord()
            lastSignature = Signature(textView.record)
            textView.isEditable = textView.record.deletedAt == nil && !textView.documentLoadFailed
            isLoading = false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NoteTextView {
        let textView = NoteTextView(frame: .zero)
        textView.store = controller.store
        textView.appController = controller
        textView.record = record
        textView.origin = origin
        textView.editorController = editor
        textView.noteCoordinator = context.coordinator
        textView.delegate = context.coordinator
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.heightTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: 240, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = .zero
        textView.isRichText = true
        textView.importsGraphics = true
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.workspaceTheme = theme
        textView.setAccessibilityLabel("便签正文")
        textView.registerForDraggedTypes([.fileURL, .png, .tiff, .rtfd, .rtf, .string])
        editor.attach(textView)
        onEditor?(textView)
        context.coordinator.load(textView)
        return textView
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NoteTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: nsView.measuredHeight(forWidth: width))
    }

    func updateNSView(_ textView: NoteTextView, context: Context) {
        textView.workspaceTheme = theme
        textView.origin = origin
        editor.attach(textView)
        let signature = Signature(record)
        if textView.record !== record {
            textView.record = record
            context.coordinator.load(textView)
        } else if signature != context.coordinator.lastSignature, !textView.hasPendingEdit, !textView.hasMarkedText() {
            if textView.isResizingImage { textView.cancelImageResize() }
            if let data = record.noteDocumentData, let document = try? NoteDocument.decode(data),
               let current = try? NoteDocument(attributedString: textView.content), document.hasSameStructure(as: current) {
                textView.applyExternalRatios(document)
                context.coordinator.lastSignature = signature
            } else {
                context.coordinator.load(textView)
            }
        }
        textView.isEditable = record.deletedAt == nil && !textView.documentLoadFailed
    }
}

private enum NoteImageCorner {
    case topLeft, topRight, bottomLeft, bottomRight
    var horizontalDirection: CGFloat {
        switch self { case .topLeft, .bottomLeft: -1; case .topRight, .bottomRight: 1 }
    }
}

private enum NoteImageHandles {
    /// 画出来的手柄大小。
    static let visualSize: CGFloat = 10
    /// 命中区域比视觉手柄向外扩，指针更容易抓住。
    static let hitInset: CGFloat = 7

    static func rects(in frame: NSRect) -> [(NoteImageCorner, NSRect)] {
        let size = visualSize
        return [
            (.topLeft, NSRect(x: frame.minX - size / 2, y: frame.maxY - size / 2, width: size, height: size)),
            (.topRight, NSRect(x: frame.maxX - size / 2, y: frame.maxY - size / 2, width: size, height: size)),
            (.bottomLeft, NSRect(x: frame.minX - size / 2, y: frame.minY - size / 2, width: size, height: size)),
            (.bottomRight, NSRect(x: frame.maxX - size / 2, y: frame.minY - size / 2, width: size, height: size))
        ]
    }

    static func hitRects(in frame: NSRect) -> [(NoteImageCorner, NSRect)] {
        rects(in: frame).map { ($0.0, $0.1.insetBy(dx: -hitInset, dy: -hitInset)) }
    }
}

@MainActor
final class NoteEditorController {
    weak var textView: NoteTextView?
    func attach(_ textView: NoteTextView) { self.textView = textView }

    func insertImage() {
        guard let textView, let window = textView.window, textView.isEditable else { return }
        let recordID = textView.record.id
        let selectedRange = textView.selectedRange
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = false
        picker.allowedContentTypes = [.image]
        picker.prompt = "插入"
        picker.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = picker.url, let textView = self.textView,
                      textView.record.id == recordID else { return }
                textView.selectedRange = selectedRange
                window.makeFirstResponder(textView)
                _ = self.insert(urls: [url], into: textView)
            }
        }
    }

    func insert(from pasteboard: NSPasteboard, at range: NSRange, into textView: NoteTextView) -> Bool {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            textView.selectedRange = range
            return insert(urls: urls, into: textView)
        }
        if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            textView.selectedRange = range
            do { _ = try textView.insertImageData(data, originalName: "粘贴的图片") }
            catch { textView.store.notify(error.localizedDescription) }
            return true
        }
        if let data = pasteboard.data(forType: .rtfd), let richText = NSAttributedString(rtfd: data, documentAttributes: nil) {
            textView.selectedRange = range
            do { try textView.insertRichText(richText, replacing: range) }
            catch { textView.store.notify(error.localizedDescription) }
            return true
        }
        if let data = pasteboard.data(forType: .rtf), let richText = NSAttributedString(rtf: data, documentAttributes: nil) {
            textView.selectedRange = range
            do { try textView.insertRichText(richText, replacing: range) }
            catch { textView.store.notify(error.localizedDescription) }
            return true
        }
        return false
    }

    private func insert(urls: [URL], into textView: NoteTextView) -> Bool {
        for url in urls {
            do {
                _ = try textView.insertImageData(Data(contentsOf: url), originalName: url.lastPathComponent)
            } catch {
                textView.store.notify(error.localizedDescription)
                return true
            }
        }
        return true
    }

    static func hasFileOrImage(_ pasteboard: NSPasteboard) -> Bool {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { return true }
        return pasteboard.data(forType: .png) != nil || pasteboard.data(forType: .tiff) != nil
            || pasteboard.data(forType: .rtfd) != nil || pasteboard.data(forType: .rtf) != nil
    }
}

@MainActor
final class NoteTextView: NSTextView {
    struct AttachmentHit {
        let attachment: NoteImageAttachment
        let range: NSRange
        let frame: NSRect
    }
    private struct ResizeSession {
        let id: UUID
        let corner: NoteImageCorner
        let startX: CGFloat
        let initialRatio: Double
        var currentRatio: Double
    }

    var store: LibraryStore!
    var appController: AppController!
    var record: LibraryRecord!
    var origin: OperationOrigin = .manager
    weak var editorController: NoteEditorController?
    weak var noteCoordinator: RichNoteEditor.Coordinator?
    var workspaceTheme: WorkspaceTheme = .native {
        didSet { if workspaceTheme != oldValue { needsDisplay = true } }
    }
    private(set) var documentLoadFailed = false
    private(set) var isLayingOut = false
    private var hoveredAttachmentID: UUID?
    private(set) var selectedAttachmentID: UUID?
    private var resizeSession: ResizeSession?
    private var hoverTrackingArea: NSTrackingArea?
    private var lastLayoutWidth: CGFloat = 0
    var isResizingImage: Bool { resizeSession != nil }
    var content: NSTextStorage { textStorage! }

    private var availableWidth: CGFloat {
        max(1, (textContainer?.containerSize.width ?? 1) - 2 * (textContainer?.lineFragmentPadding ?? 0))
    }

    override func layout() {
        super.layout()
        refreshAttachmentWidth()
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        guard let textContainer, let layoutManager else { return 140 }
        if abs(textContainer.containerSize.width - width) > 0.5 {
            textContainer.containerSize.width = width
            refreshAttachmentWidth()
        }
        layoutManager.ensureLayout(for: textContainer)
        let textHeight = max(layoutManager.usedRect(for: textContainer).maxY, layoutManager.extraLineFragmentRect.maxY)
        return max(140, ceil(textHeight + textContainerInset.height * 2 + 4))
    }

    private func refreshAttachmentWidth() {
        let width = availableWidth
        if abs(width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = width
            updateAttachmentBounds()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if workspaceTheme == .paper { drawPaperLines(in: dirtyRect) }
        super.draw(dirtyRect)
        for (attachment, range) in attachmentItems() {
            let id = attachment.metadata.id
            guard id == hoveredAttachmentID || id == selectedAttachmentID, let frame = attachmentFrame(for: range) else { continue }
            NSColor.controlAccentColor.withAlphaComponent(id == selectedAttachmentID ? 1 : 0.6).setStroke()
            let border = NSBezierPath(rect: frame.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = id == selectedAttachmentID ? 2 : 1
            border.stroke()
            guard isEditable else { continue }
            for (_, rect) in NoteImageHandles.rects(in: frame) {
                let path = NSBezierPath(rect: rect)
                NSColor.white.setFill()
                path.fill()
                NSColor.controlAccentColor.setStroke()
                path.lineWidth = 1.5
                path.stroke()
            }
        }
    }

    private func drawPaperLines(in dirtyRect: NSRect) {
        guard let layoutManager, let textContainer, let color = workspaceTheme.palette?.line else { return }
        let origin = textContainerOrigin
        let endX = bounds.maxX - origin.x
        let glyphs = layoutManager.glyphRange(forBoundingRect: dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
        let rules = NSBezierPath()
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, _, _ in
            // Draw at the TextKit line boundary in document coordinates, including lines containing attachments.
            let y = origin.y + fragment.maxY - 0.5
            if y >= dirtyRect.minY && y <= dirtyRect.maxY {
                rules.move(to: CGPoint(x: origin.x, y: y))
                rules.line(to: CGPoint(x: endX, y: y))
            }
        }
        color.setStroke()
        rules.lineWidth = 0.55
        rules.stroke()
    }

    func reloadFromRecord() {
        isLayingOut = true
        documentLoadFailed = false
        resizeSession = nil
        selectedAttachmentID = nil
        hoveredAttachmentID = nil
        if let data = record.noteDocumentData {
            do {
                let document = try NoteDocument.decode(data)
                content.setAttributedString(NoteDocument.attributedString(for: document, availableWidth: availableWidth) { metadata in
                    if let url = try? store.noteAttachmentURL(for: record, image: metadata), let image = NSImage(contentsOf: url) { return image }
                    return NSImage(systemSymbolName: "photo", accessibilityDescription: "找不到图片")
                })
            } catch {
                store.notify(error.localizedDescription)
                documentLoadFailed = true
                string = record.body
            }
        } else {
            let document = NoteDocument(blocks: [.text(record.body)])
            content.setAttributedString(NoteDocument.attributedString(for: document, availableWidth: availableWidth) { _ in nil })
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 6
        typingAttributes = [.font: NSFont.systemFont(ofSize: 14), .paragraphStyle: paragraph]
        lastLayoutWidth = availableWidth
        updateAttachmentBounds()
        isLayingOut = false
    }

    private(set) var hasPendingEdit = false

    func commitDocument() {
        guard !documentLoadFailed, record.deletedAt == nil else { return }
        hasPendingEdit = true
        guard !hasMarkedText() else { return }
        let document: NoteDocument
        do { document = try NoteDocument(attributedString: content) }
        catch {
            store.notify(error.localizedDescription, action: .retrySave)
            return
        }
        if let base = noteCoordinator?.lastSignature, base != RichNoteEditor.Signature(record) {
            do {
                try store.saveQuickConflict(record, title: record.displayTitle, document: document, origin: origin)
                hasPendingEdit = false
                noteCoordinator?.load(self)
            } catch {
                store.notify(error.localizedDescription, action: .retrySave)
            }
            return
        }
        if store.updateNote(record, document: document) {
            hasPendingEdit = false
            noteCoordinator?.lastSignature = RichNoteEditor.Signature(record)
        }
    }

    func applyExternalRatios(_ document: NoteDocument) {
        for image in document.images { setLocalRatio(NoteImageMetadata.normalizedRatio(image.displayWidthRatio), for: image.id) }
    }

    private func attachmentItems() -> [(NoteImageAttachment, NSRange)] {
        var items: [(NoteImageAttachment, NSRange)] = []
        content.enumerateAttribute(.attachment, in: NSRange(location: 0, length: content.length)) { value, range, _ in
            if let attachment = value as? NoteImageAttachment { items.append((attachment, range)) }
        }
        return items
    }

    private func updateAttachmentBounds() {
        let wasLayingOut = isLayingOut
        isLayingOut = true
        for (attachment, range) in attachmentItems() {
            attachment.bounds = CGRect(origin: .zero, size: attachment.metadata.displaySize(availableWidth: availableWidth))
            content.addAttribute(.attachment, value: attachment, range: range)
            layoutManager?.invalidateDisplay(forCharacterRange: range)
        }
        needsDisplay = true
        isLayingOut = wasLayingOut
    }

    private func setLocalRatio(_ ratio: Double, for id: UUID) {
        guard let (attachment, range) = attachmentItems().first(where: { $0.0.metadata.id == id }) else { return }
        attachment.metadata.displayWidthRatio = ratio
        attachment.bounds = CGRect(origin: .zero, size: attachment.metadata.displaySize(availableWidth: availableWidth))
        let wasLayingOut = isLayingOut
        isLayingOut = true
        content.addAttribute(.attachment, value: attachment, range: range)
        layoutManager?.invalidateDisplay(forCharacterRange: range)
        invalidateIntrinsicContentSize()
        needsDisplay = true
        isLayingOut = wasLayingOut
    }

    private func makeImageAttributedString(_ data: Data, originalName: String) throws -> (NoteImageMetadata, NSAttributedString) {
        var metadata = try store.addNoteAttachment(to: record, data: data, originalName: originalName)
        metadata.displayWidthRatio = NoteImageMetadata.initialRatio(pixelWidth: metadata.pixelWidth, availableWidth: availableWidth)
        let attachment = NoteImageAttachment(metadata: metadata, image: NSImage(data: data))
        attachment.bounds = CGRect(origin: .zero, size: metadata.displaySize(availableWidth: availableWidth))
        let attributed = NSMutableAttributedString()
        attributed.append(NSAttributedString(attachment: attachment))
        return (metadata, attributed)
    }

    func insertImageData(_ data: Data, originalName: String) throws -> NoteImageMetadata {
        guard isEditable else { throw LibraryError.invalidFile }
        let (metadata, attributed) = try makeImageAttributedString(data, originalName: originalName)
        let location = min(selectedRange.location, content.length)
        let range = NSRange(location: location, length: min(selectedRange.length, content.length - location))
        insertText(attributed, replacementRange: range)
        selectedRange = NSRange(location: location + 1, length: 0)
        return metadata
    }

    func insertRichText(_ richText: NSAttributedString, replacing range: NSRange) throws {
        guard isEditable else { throw LibraryError.invalidFile }
        let result = NSMutableAttributedString()
        var cursor = 0
        var insertionError: Error?
        func appendText(upTo location: Int) {
            guard location > cursor else { return }
            result.append(NSAttributedString(string: richText.attributedSubstring(from: NSRange(location: cursor, length: location - cursor)).string))
        }
        richText.enumerateAttribute(.attachment, in: NSRange(location: 0, length: richText.length)) { value, attachmentRange, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            appendText(upTo: attachmentRange.location)
            let data = attachment.fileWrapper?.regularFileContents ?? attachment.contents ?? attachment.image?.tiffRepresentation
            do {
                guard let data else { throw LibraryError.invalidImage }
                let image = try makeImageAttributedString(data, originalName: attachment.fileWrapper?.filename ?? "粘贴的图片")
                result.append(image.1)
            } catch { insertionError = error }
            cursor = attachmentRange.location + attachmentRange.length
        }
        if let insertionError { throw insertionError }
        appendText(upTo: richText.length)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 6
        result.addAttributes([.font: NSFont.systemFont(ofSize: 14), .paragraphStyle: paragraph],
                             range: NSRange(location: 0, length: result.length))
        insertText(result, replacementRange: range)
        selectedRange = NSRange(location: range.location + result.length, length: 0)
    }

    override func paste(_ sender: Any?) {
        if let editorController, editorController.insert(from: .general, at: selectedRange, into: self) { return }
        super.paste(sender)
    }

    override func draggingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSDragOperation {
        NoteEditorController.hasFileOrImage(draggingInfo.draggingPasteboard) ? .copy : super.draggingUpdated(draggingInfo)
    }

    override func performDragOperation(_ draggingInfo: any NSDraggingInfo) -> Bool {
        let point = convert(draggingInfo.draggingLocation, from: nil)
        let location = characterIndexForInsertion(at: point)
        if let editorController,
           editorController.insert(from: draggingInfo.draggingPasteboard, at: NSRange(location: location, length: 0), into: self) { return true }
        return super.performDragOperation(draggingInfo)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        updateHover(at: point)
        guard isEditable, let hit = attachmentHit(at: point) else { return }
        if NoteImageHandles.hitRects(in: hit.frame).contains(where: { $0.1.contains(point) }) {
            NSCursor.crosshair.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        updateHoveredAttachment(nil)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if beginImageResize(at: point) { return }
        if handleImageClick(at: point, clickCount: event.clickCount) { return }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if resizeSession != nil {
            updateImageResize(to: convert(event.locationInWindow, from: nil))
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if resizeSession != nil {
            finishImageResize()
            return
        }
        super.mouseUp(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, resizeSession != nil {
            cancelImageResize()
            return
        }
        if event.keyCode == 53, selectedAttachmentID != nil {
            clearImageSelection()
            return
        }
        super.keyDown(with: event)
    }

    @discardableResult
    func handleImageClick(at point: NSPoint, clickCount: Int) -> Bool {
        guard let hit = attachmentHit(at: point) else {
            clearImageSelection()
            return false
        }
        selectedAttachmentID = hit.attachment.metadata.id
        hoveredAttachmentID = hit.attachment.metadata.id
        needsDisplay = true
        if clickCount >= 2 {
            appController.previewNoteAttachment(record, attachmentID: hit.attachment.metadata.id, origin: origin)
        }
        return true
    }

    func clearImageSelection() {
        guard selectedAttachmentID != nil else { return }
        selectedAttachmentID = nil
        needsDisplay = true
    }

    var hasSelectedImage: Bool { selectedAttachmentID != nil }

    func beginImageResize(at point: NSPoint) -> Bool {
        guard isEditable, let hit = attachmentHit(at: point),
              let (corner, _) = NoteImageHandles.hitRects(in: hit.frame).first(where: { $0.1.contains(point) }) else { return false }
        let ratio = NoteImageMetadata.normalizedRatio(hit.attachment.metadata.displayWidthRatio)
        resizeSession = ResizeSession(id: hit.attachment.metadata.id, corner: corner, startX: point.x,
                                      initialRatio: ratio, currentRatio: ratio)
        selectedAttachmentID = hit.attachment.metadata.id
        needsDisplay = true
        return true
    }

    func updateImageResize(to point: NSPoint) {
        guard var session = resizeSession else { return }
        let delta = (point.x - session.startX) * session.corner.horizontalDirection
        let ratio = NoteImageMetadata.normalizedRatio(session.initialRatio + Double(delta / availableWidth))
        session.currentRatio = ratio
        resizeSession = session
        setLocalRatio(ratio, for: session.id)
    }

    func finishImageResize() {
        guard let session = resizeSession else { return }
        resizeSession = nil
        if session.currentRatio != session.initialRatio {
            undoManager?.registerUndo(withTarget: self) { target in
                target.applyUndoRatio(session.initialRatio, for: session.id)
            }
            undoManager?.setActionName("调整图片大小")
            commitDocument()
        }
    }

    func cancelImageResize() {
        guard let session = resizeSession else { return }
        resizeSession = nil
        setLocalRatio(session.initialRatio, for: session.id)
    }

    private func applyUndoRatio(_ ratio: Double, for id: UUID) {
        let current = attachmentItems().first { $0.0.metadata.id == id }?.0.metadata.displayWidthRatio ?? ratio
        undoManager?.registerUndo(withTarget: self) { target in target.applyUndoRatio(current, for: id) }
        setLocalRatio(ratio, for: id)
        commitDocument()
    }

    private func updateHover(at point: NSPoint) {
        updateHoveredAttachment(isEditable ? attachmentHit(at: point)?.attachment.metadata.id : nil)
    }

    private func updateHoveredAttachment(_ id: UUID?) {
        guard hoveredAttachmentID != id else { return }
        hoveredAttachmentID = id
        needsDisplay = true
    }

    func attachmentHit(at point: NSPoint) -> AttachmentHit? {
        guard let layoutManager, let textContainer, content.length > 0 else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        for (attachment, range) in attachmentItems() {
            guard let frame = attachmentFrame(for: range), frame.insetBy(dx: -6, dy: -6).contains(point) else { continue }
            return AttachmentHit(attachment: attachment, range: range, frame: frame)
        }
        return nil
    }

    private func attachmentFrame(for range: NSRange) -> NSRect? {
        guard let layoutManager, let textContainer else { return nil }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }
}
