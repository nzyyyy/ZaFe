import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

private enum Appearance {
    static let iconSize: CGFloat = 38
    static let corner: CGFloat = 10
}

private extension LibraryFilter {
    static let workspaceFilters: [Self] = [.all, .clipboard, .files, .notes, .favorites, .trash]

    var emptyTitle: String {
        switch self {
        case .all: "留住有用的内容"
        case .clipboard: "暂无剪贴板记录"
        case .files: "暂无文件"
        case .notes: "暂无便签"
        case .favorites: "暂无收藏"
        case .trash: "最近删除为空"
        }
    }

    var emptyDescription: String {
        switch self {
        case .all: "复制文字或图片、添加文件，或者新建便签。"
        case .clipboard: "允许记录后，复制的文字、图片和文件会显示在这里。"
        case .files: "添加文件或文件夹后，可以快速打开、预览和拖出。"
        case .notes: "新建便签，保存需要长期保留的内容。"
        case .favorites: "收藏记录后会显示在这里，也不会参与普通历史清理。"
        case .trash: "移到最近删除的内容会保留 7 天。"
        }
    }
}

extension EnvironmentValues {
    @Entry var quickPanelHover = false
}

private extension View {
    func fileDropDestination(controller: AppController, origin: OperationOrigin, isTargeted: Binding<Bool>) -> some View {
        dropDestination(for: URL.self, isEnabled: true) { urls, session in
            controller.addDroppedFiles(urls, isLocal: session.localSession != nil, origin: origin)
        }
        .dropConfiguration { session in
            DropConfiguration(operation: session.localSession == nil ? .copy : .forbidden)
        }
        .onDropSessionUpdated { session in
            isTargeted.wrappedValue = session.localSession == nil && (session.phase == .entering || session.phase == .active)
        }
    }

    func deletionConfirmation(controller: AppController, origin: OperationOrigin) -> some View {
        confirmationDialog("确认删除所选记录？", isPresented: Binding(
            get: { controller.pendingDeletion?.origin == origin },
            set: { if !$0 { controller.pendingDeletion = nil } }
        ), titleVisibility: .visible, presenting: controller.pendingDeletion) { request in
            Button(request.permanentCount > 0 ? "确认删除" : "移到最近删除", role: .destructive) {
                controller.confirmPendingDeletion()
            }
        } message: { request in
            VStack {
                if request.permanentCount > 0 {
                    Text("\(request.permanentCount) 条普通历史将被永久删除，无法恢复。")
                }
                if request.protectedCount > 0 {
                    Text("\(request.protectedCount) 条记录将移到最近删除。")
                }
                if request.includesFiles {
                    Text("文件记录只删除 ZaFe 引用，不会删除原文件。")
                }
            }
        }
    }
}

struct PanelHover: ViewModifier {
    @Environment(\.quickPanelHover) private var enabled
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(enabled && isEnabled && hovering ? 0.08 : 0))
                    .allowsHitTesting(false)
            }
            .onHover { hovering = $0 }
            .onDisappear { hovering = false }
    }
}

private struct FileRowPresentation {
    let icon: NSImage
    let summary: String
}

@MainActor
private func fileRowPresentation(for record: LibraryRecord) -> FileRowPresentation? {
    let references = record.references
    guard let first = references.first else { return nil }
    let resolved = references.map { try? $0.resolved().url }
    let url = resolved[0] ?? URL(fileURLWithPath: first.path)
    let values = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey])
    let type = values?.contentType?.localizedDescription
        ?? UTType(filenameExtension: url.pathExtension)?.localizedDescription
        ?? (first.isDirectory ? "文件夹" : (url.pathExtension.isEmpty ? "文件" : url.pathExtension.uppercased()))
    let unavailable = resolved.contains(where: { $0 == nil })
    var components = [references.count > 1 ? "\(references.count) 项" : type]
    if references.count == 1, let size = values?.fileSize {
        components.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
    }
    if unavailable { components.append("引用不可用") }
    components.append(first.path)
    return FileRowPresentation(icon: NSWorkspace.shared.icon(forFile: url.path), summary: components.joined(separator: " · "))
}

struct RecordRow: View {
    let record: LibraryRecord
    let store: LibraryStore
    var compact = false
    @Environment(\.workspaceTheme) private var theme
    @State private var thumbnail: RecordImage?
    @State private var filePresentation: FileRowPresentation?

    var body: some View {
        HStack(spacing: 12) {
            recordIcon
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(record.displayTitle).font(.body.weight(.medium)).foregroundStyle(theme.ink).lineLimit(1)
                    if record.isFavorite { Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(theme.muted) }
                }
                Text(subtitle)
                    .font(.callout).foregroundStyle(theme.muted).lineLimit(compact ? 1 : 2)
            }
            Spacer(minLength: 3)
            if !compact {
                Text(record.touchedAt, format: .dateTime.month(.twoDigits).day(.twoDigits))
                    .font(.subheadline.monospacedDigit()).foregroundStyle(theme.muted)
            }
        }
        .padding(.vertical, compact ? min(5, theme.rowPadding) : theme.rowPadding)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var recordIcon: some View {
        if theme == .geometry && record.kind == .text {
            WorkspaceTriangle().fill(Color(nsColor: WorkspaceTheme.Palette.color(0xffe274)))
                .overlay(alignment: .bottom) {
                    Image(systemName: record.kind.symbol).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.ink).padding(.bottom, 5)
                }
                .frame(width: Appearance.iconSize, height: Appearance.iconSize)
                .accessibilityHidden(true)
        } else if theme == .pixel || theme == .geometry {
            icon { WorkspaceRecordIcon(theme: theme, kind: record.kind) }
        } else if record.kind == .image {
            icon {
                if let thumbnail {
                    Image(decorative: thumbnail.image, scale: 1).resizable().scaledToFill()
                        .frame(width: Appearance.iconSize, height: Appearance.iconSize).clipped()
                } else {
                    Image(systemName: record.kind.symbol).font(.system(size: 17)).foregroundStyle(.secondary)
                }
            }
            .task(id: record.imageName) { await loadThumbnail() }
        } else if record.kind == .files {
            icon {
                if let filePresentation {
                    Image(nsImage: filePresentation.icon).resizable().scaledToFit().padding(4)
                } else {
                    Image(systemName: record.kind.symbol).font(.system(size: 17)).foregroundStyle(.secondary)
                }
            }
            .task(id: record.referencesData) { filePresentation = fileRowPresentation(for: record) }
        } else {
            icon { Image(systemName: record.kind.symbol).font(.system(size: 17)).foregroundStyle(.secondary) }
        }
    }

    private func icon<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let isCircle = theme == .geometry && record.kind == .note
        let radius = isCircle ? Appearance.iconSize / 2 : theme == .native ? Appearance.corner : theme.buttonRadius
        let shape = RoundedRectangle(cornerRadius: radius)
        let fill = theme == .geometry ? (record.kind == .image ? Color(nsColor: WorkspaceTheme.Palette.color(0xad2a31)) : theme.accent)
            : theme.palette.map { Color(nsColor: $0.control) } ?? Color.primary.opacity(0.08)
        return ZStack {
            shape.fill(fill)
            if theme == .pixel || theme == .blueprint || theme == .comic || theme == .deco {
                shape.strokeBorder(theme.line, style: StrokeStyle(lineWidth: theme == .deco ? 2 : 1, dash: theme == .blueprint ? [2, 2] : []))
            }
            content()
        }
        .frame(width: Appearance.iconSize, height: Appearance.iconSize)
        .clipShape(shape)
        .accessibilityHidden(true)
    }

    private var subtitle: String {
        if compact, record.kind == .text, record.isClipboard {
            let copiedAt = record.lastCopiedAt ?? record.touchedAt
            return "复制于 \(copiedAt.formatted(.dateTime.year().month().day().hour().minute().second()))"
        }
        switch record.kind {
        case .image:
            let size = record.subtitle
            if let thumbnail { return "\(thumbnail.pixelWidth)×\(thumbnail.pixelHeight) · \(size)" }
            return size
        case .files:
            return filePresentation?.summary ?? record.subtitle
        case .text, .note:
            return record.subtitle.isEmpty ? record.kind.label : record.subtitle
        }
    }

    private func loadThumbnail() async {
        thumbnail = nil
        guard record.kind == .image, let name = record.imageName, let url = store.imageURL(for: record) else { return }
        thumbnail = await RecordImageCache.shared.image(name: name, url: url, maximumPixelSize: 100)
    }
}

private struct RecordDrag: NSGestureRecognizerRepresentable {
    let record: LibraryRecord
    let controller: AppController
    var delaysPrimaryMouseButtonEvents = true

    func makeNSGestureRecognizer(context: Context) -> Recognizer {
        let recognizer = Recognizer()
        recognizer.delaysPrimaryMouseButtonEvents = delaysPrimaryMouseButtonEvents
        return recognizer
    }

    func handleNSGestureRecognizerAction(_ recognizer: Recognizer, context: Context) {
        guard recognizer.state == .began, let event = recognizer.mouseDownEvent,
              let view = event.window?.contentView else { return }
        do {
            let writers = try controller.draggingWriters(for: record)
            guard !writers.isEmpty else { return }
            let location = view.convert(event.locationInWindow, from: nil)
            let size = Appearance.iconSize
            let frame = NSRect(x: location.x - size / 2, y: location.y - size / 2, width: size, height: size)
            let items = writers.map { writer in
                let item = NSDraggingItem(pasteboardWriter: writer)
                let icon: NSImage?
                if record.kind == .files, let url = writer as? NSURL {
                    icon = NSWorkspace.shared.icon(forFile: url.path ?? "")
                } else if record.kind == .image, let url = try? controller.temporaryContent.url(for: record, store: controller.store) {
                    icon = NSImage(contentsOf: url)
                } else {
                    icon = NSImage(systemSymbolName: record.kind.symbol, accessibilityDescription: nil)
                }
                item.setDraggingFrame(frame, contents: icon)
                return item
            }
            view.beginDraggingSession(with: items, event: event, source: recognizer).draggingFormation = .stack
        } catch {
            controller.store.report(error, record: record)
        }
    }

    final class Recognizer: NSPanGestureRecognizer, NSDraggingSource {
        private(set) var mouseDownEvent: NSEvent?

        override func mouseDown(with event: NSEvent) {
            mouseDownEvent = event
            super.mouseDown(with: event)
        }

        override func reset() {
            mouseDownEvent = nil
            super.reset()
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }
    }
}

struct RecordMenu: View {
    let record: LibraryRecord
    let controller: AppController
    let origin: OperationOrigin
    var body: some View {
        if record.deletedAt != nil {
            Button("恢复", systemImage: "arrow.uturn.backward") { controller.store.restore(record) }
        } else {
            if record.kind == .note {
                Button("查看与编辑", systemImage: "square.and.pencil") { controller.editNote(record, origin: origin) }
            } else {
                Button("复制", systemImage: "doc.on.doc") { _ = controller.copy(record) }
                Button("快速查看", systemImage: "eye") { controller.preview(record, origin: origin) }
            }
            if record.kind == .text {
                Button("转为便签", systemImage: "note.text.badge.plus") { controller.convertToNote(record, origin: origin) }
            }
            if record.kind == .image {
                Button("图片另存为…", systemImage: "square.and.arrow.down") { controller.saveImage(record, origin: origin) }
            }
            if record.kind == .files {
                Button("打开", systemImage: "arrow.up.forward.app") { controller.openFile(record) }
                Button("在 Finder 中显示", systemImage: "folder") { controller.revealFile(record) }
                Button("复制路径", systemImage: "link") { _ = controller.copy(record, pathsOnly: true) }
            }
            Divider()
            Button(record.isFavorite ? "取消收藏" : "收藏", systemImage: record.isFavorite ? "star.slash" : "star") {
                controller.store.setFavorite(record, !record.isFavorite)
            }
            Button(record.deletionTitle + (record.isProtected ? "" : "…"), systemImage: "trash", role: .destructive) {
                controller.requestDeletion(of: [record], origin: origin)
            }
        }
    }
}

struct StatusArea: View {
    let controller: AppController
    var body: some View {
        VStack(spacing: 0) {
            if controller.clipboard.state != .running {
                HStack(spacing: 8) {
                    Image(systemName: "clipboard").foregroundStyle(.secondary)
                    Text(controller.clipboard.state == .denied ? "剪贴板访问被拒绝" : "剪贴板等待授权").font(.caption)
                    Spacer()
                    Button(controller.clipboard.state == .denied ? "重试" : "开启记录") { controller.clipboard.resumeByUser() }
                        .controlSize(.small).modifier(PanelHover())
                    Button("系统设置") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") { NSWorkspace.shared.open(url) }
                    }.controlSize(.small).modifier(PanelHover())
                }.padding(10).background(.quaternary.opacity(0.4))
            }
            if let notice = controller.store.notice {
                let color: Color = switch notice.level {
                case .success: .green
                case .warning: .orange
                case .error: .red
                }
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: notice.level == .success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(color)
                    Text(notice.message).font(.caption).lineLimit(3).help(notice.message).textSelection(.enabled)
                    Spacer(minLength: 0)
                    if notice.action == .retrySave {
                        Button { _ = controller.store.flush() } label: { Image(systemName: "arrow.clockwise") }
                            .help("重试保存").accessibilityLabel("重试保存")
                            .modifier(PanelHover())
                    }
                    if case let .relocate(recordID, referenceID)? = notice.action,
                       let record = controller.store.records.first(where: { $0.id == recordID }),
                       let reference = record.references.first(where: { $0.id == referenceID }) {
                        Button("重新定位") { controller.relocate(record, reference: reference) }
                            .controlSize(.small).modifier(PanelHover())
                    }
                    Button { controller.store.clearNotice() } label: { Image(systemName: "xmark") }
                        .help("关闭提示").accessibilityLabel("关闭提示")
                        .modifier(PanelHover())
                }
                .buttonStyle(.plain).padding(.horizontal, 10).padding(.vertical, 6).background(color.opacity(0.08))
            }
        }
    }
}

struct AddFilesMenu: View {
    let controller: AppController
    let origin: OperationOrigin
    var body: some View {
        Menu {
            Button("选择文件…", systemImage: "folder.badge.plus") { controller.chooseFiles(origin: origin) }
            Button("从剪贴板添加", systemImage: "clipboard") { controller.pasteFiles(origin: origin) }
        } label: { Label("添加文件", systemImage: "folder.badge.plus") }
        .help("添加文件或文件夹")
        .modifier(PanelHover())
    }
}

struct QuickPanelView: View {
    @Bindable var controller: AppController
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var searchSelection: TextSelection?
    @State private var dropTargeted = false
    @State private var hoveredFilter: LibraryFilter?
    @State private var hoveredRowID: UUID?
    private var theme: WorkspaceTheme { controller.settings.workspaceTheme }

    var body: some View {
        let record = controller.quickDetail
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if record != nil {
                    Button("返回", systemImage: "chevron.left") { controller.closeQuickDetail() }
                        .help("返回列表 Esc")
                        .modifier(PanelHover())
                } else {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 17, weight: .medium)).foregroundStyle(theme.chromeInk)
                    Text("ZaFe").font(theme.titleFont(15)).foregroundStyle(theme.chromeInk)
                }
                Spacer()
                if record != nil {
                    Button { controller.newNote() } label: { Image(systemName: "square.and.pencil") }
                        .help("新建便签 ⌘N").accessibilityLabel("新建便签")
                        .modifier(PanelHover())
                }
                appearanceButton
                Button { controller.isPinned.toggle() } label: {
                    Image(systemName: controller.isPinned ? "pin.fill" : "pin")
                        .foregroundStyle(controller.isPinned ? .primary : .secondary)
                }.help(controller.isPinned ? "取消固定" : "固定面板")
                    .accessibilityLabel(controller.isPinned ? "取消固定面板" : "固定面板")
                    .modifier(PanelHover())
                Button { controller.showManager() } label: { Image(systemName: "sidebar.left") }
                    .help("打开管理窗口").accessibilityLabel("打开管理窗口")
                    .modifier(PanelHover())
            }
            .buttonStyle(WorkspaceControlStyle()).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 9)
            .background(theme == .native ? .clear : theme.chrome)
            appearanceControls

            ZStack {
                if let record {
                    VStack(spacing: 0) {
                        WorkspaceDivider()
                        RecordDetailView(record: record, controller: controller, origin: .quickPanel, showsBackground: false)
                            .id(record.id)
                        StatusArea(controller: controller)
                    }
                    .transition(.opacity)
                } else {
                    recordList
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: controller.quickDetail?.id)
        }
        .frame(minWidth: QuickPanel.minimumSize.width, maxWidth: .infinity,
               minHeight: QuickPanel.minimumSize.height, maxHeight: .infinity)
        .environment(\.quickPanelHover, true)
        .background(theme == .native ? theme.surface.opacity(reduceTransparency ? 1 : controller.settings.quickPanelScrimOpacity) : theme.canvas)
        .workspaceTheme(theme)
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 10).stroke(.tint, lineWidth: 2).padding(6).allowsHitTesting(false) } }
        .fileDropDestination(controller: controller, origin: .quickPanel, isTargeted: $dropTargeted)
        .deletionConfirmation(controller: controller, origin: .quickPanel)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            guard let window = notification.object as? QuickPanel, window.delegate === controller else { return }
            searchFocused = false
        }
        .onChange(of: controller.quickDetail?.id) { _, id in
            if id == nil { controller.closeQuickDetail() }
            searchFocused = false
        }
        .onChange(of: controller.quickQuery) { _, _ in
            if controller.quickDetail == nil { controller.quickSelection = nil }
        }
        .onChange(of: controller.quickFilter) { _, _ in
            if controller.quickDetail == nil { controller.quickSelection = nil }
        }
    }

    private var appearanceButton: some View {
        Button { controller.toggleQuickPanelAppearance() } label: {
            Image(systemName: "circle.lefthalf.filled")
                .foregroundStyle(controller.isAdjustingPanelAppearance ? .primary : .secondary)
        }
        .help("外观").accessibilityLabel("外观")
        .accessibilityValue(controller.isAdjustingPanelAppearance ? "已展开" : "已收起")
        .focusEffectDisabled()
        .modifier(PanelHover())
    }

    @ViewBuilder private var appearanceControls: some View {
        @Bindable var settings = controller.settings
        if controller.isAdjustingPanelAppearance {
            VStack(alignment: .leading, spacing: 8) {
                WorkspaceAppearancePickers(controller: controller).pickerStyle(.menu)
                if theme == .native {
                    HStack(spacing: 12) {
                        Text("通透度").font(.system(size: 12))
                        Slider(value: $settings.quickPanelTransparency, in: 0...AppSettings.maximumQuickPanelTransparency)
                            .disabled(reduceTransparency)
                            .accessibilityLabel("通透度")
                            .accessibilityValue(controller.settings.quickPanelTransparency.formatted(.percent.precision(.fractionLength(0))))
                        Text(controller.settings.quickPanelTransparency, format: .percent.precision(.fractionLength(0)))
                            .font(.system(size: 12)).monospacedDigit().frame(width: 38, alignment: .trailing)
                    }
                    if reduceTransparency {
                        Text("系统已开启“减少透明度”，暂时使用实色背景。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(theme.surface)
        }
    }

    @ViewBuilder private func rowContent(_ record: LibraryRecord) -> some View {
        if record.kind == .note {
            Button { controller.showQuickDetail(record) } label: {
                RecordRow(record: record, store: controller.store, compact: true)
            }
            .buttonStyle(.plain)
            .help("查看与编辑便签")
        } else {
            RecordRow(record: record, store: controller.store, compact: true)
                .contentShape(Rectangle())
                .onTapGesture { controller.showQuickDetail(record) }
                .gesture(RecordDrag(record: record, controller: controller))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { controller.showQuickDetail(record) }
                .help("点击查看详情，按住可拖出内容")
        }
    }

    @ViewBuilder private func quickRow(_ record: LibraryRecord) -> some View {
        let isSelected = controller.quickSelection == record.id
        let isCopied = controller.copiedRecordID == record.id
        let showsCopy = record.kind != .note && (isSelected || hoveredRowID == record.id)
        HStack(spacing: 6) {
            rowContent(record)
            if showsCopy {
                Button { controller.activateFromQuick(record) } label: {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(isCopied ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(isCopied ? "已复制" : "复制")
                .accessibilityLabel(isCopied ? "已复制 \(record.displayTitle)" : "复制 \(record.displayTitle)")
                .modifier(PanelHover())
                .transition(.opacity)
            }
        }
        .tag(record.id)
        .contentShape(Rectangle())
        .listRowBackground(WorkspaceRowFill(theme: theme, selected: isSelected, hovered: hoveredRowID == record.id))
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.12)) {
                if hovering { hoveredRowID = record.id }
                else if hoveredRowID == record.id { hoveredRowID = nil }
            }
        }
        .contextMenu { RecordMenu(record: record, controller: controller, origin: .quickPanel) }
    }

    private var recordList: some View {
        let records = controller.quickRecords
        let counts = controller.quickFilterCounts
        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索记录", text: $controller.quickQuery, selection: $searchSelection).textFieldStyle(.plain)
                    .focused($searchFocused).accessibilityLabel("搜索记录")
                if !controller.quickQuery.isEmpty {
                    Button { controller.quickQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                        .buttonStyle(.plain).accessibilityLabel("清除搜索")
                        .modifier(PanelHover())
                }
            }
            .padding(11).modifier(WorkspaceFieldSurface())
            .padding(.horizontal, 16)

            HStack(spacing: 4) {
                ForEach(LibraryFilter.quickFilters) { filter in
                    let selected = controller.quickFilter == filter
                    let count = counts[filter] ?? 0
                    Button { controller.quickFilter = filter } label: {
                        HStack(spacing: 4) {
                            Text(filter.label)
                            Text(count > 999 ? "999+" : "\(count)").font(.system(size: 11)).monospacedDigit()
                                .foregroundStyle(selected ? .primary : .secondary)
                        }
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(selected
                                    ? AnyShapeStyle(theme.selection)
                                    : AnyShapeStyle(Color.primary.opacity(hoveredFilter == filter ? 0.06 : 0)),
                                    in: RoundedRectangle(cornerRadius: theme.buttonRadius))
                    }.buttonStyle(.plain)
                        .accessibilityLabel(count > 0 ? "\(filter.label)，\(count) 项" : filter.label)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                        .onHover { hovering in
                            if hovering { hoveredFilter = filter }
                            else if hoveredFilter == filter { hoveredFilter = nil }
                        }
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).padding(.vertical, 12)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: controller.quickFilter)
                .onDisappear { hoveredFilter = nil }

            Divider()
            if records.isEmpty {
                ContentUnavailableView {
                    Label(controller.quickQuery.isEmpty ? controller.quickFilter.emptyTitle : "没有找到记录",
                          systemImage: controller.quickQuery.isEmpty ? controller.quickFilter.symbol : "magnifyingglass")
                } description: {
                    Text(controller.quickQuery.isEmpty ? controller.quickFilter.emptyDescription : "尝试其他关键词，或清除搜索和筛选。")
                } actions: {
                    if !controller.quickQuery.isEmpty {
                        Button("清除搜索") { controller.quickQuery = "" }.modifier(PanelHover())
                    } else {
                        if controller.quickFilter != .all {
                            Button("查看全部") { controller.quickFilter = .all }.modifier(PanelHover())
                        }
                        if controller.quickFilter == .notes || controller.quickFilter == .all {
                            Button("新建便签") { controller.newNote(origin: .quickPanel) }.modifier(PanelHover())
                        }
                        if controller.quickFilter == .files || controller.quickFilter == .all {
                            Button("添加文件") { controller.chooseFiles(origin: .quickPanel) }.modifier(PanelHover())
                        }
                        if controller.quickFilter == .clipboard, controller.clipboard.state != .running {
                            Button("开启记录") { controller.clipboard.resumeByUser() }.modifier(PanelHover())
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(selection: $controller.quickSelection) {
                        ForEach(records) { record in
                            quickRow(record)
                        }
                    }
                    .listStyle(.plain).scrollContentBackground(.hidden)
                    .onChange(of: controller.quickSelection, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
            StatusArea(controller: controller)
            Divider()
            HStack(spacing: 14) {
                Button { controller.newNote() } label: { Image(systemName: "square.and.pencil") }
                    .help("新建便签 ⌘N").accessibilityLabel("新建便签")
                    .modifier(PanelHover())
                AddFilesMenu(controller: controller, origin: .quickPanel).labelStyle(.iconOnly).menuIndicator(.hidden)
                Spacer()
                Text("\(records.count) 项").font(.subheadline).foregroundStyle(.secondary)
                Text(controller.settings.hotKeyLabel).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
                Button { controller.showSettings() } label: { Image(systemName: "gearshape") }
                    .help("设置").accessibilityLabel("设置")
                    .modifier(PanelHover())
            }
            .buttonStyle(.borderless).padding(.horizontal, 16).padding(.vertical, 8)
        }
    }
}

struct ManagerView: View {
    @Bindable var controller: AppController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dropTargeted = false
    @State private var trashDetailSelection: UUID?
    @State private var checkedTrashIDs = Set<UUID>()
    @State private var pendingTrashDeletion = Set<UUID>()

    var body: some View {
        let records = controller.mainRecords
        let visibleIDs = records.map(\.id)
        VStack(spacing: 0) {
            managerHeader
            WorkspaceDivider()
            if controller.settings.workspaceLayout == .stack {
                VSplitView {
                    managerRecords(records, visibleIDs: visibleIDs).frame(minHeight: 185, idealHeight: 258)
                    managerDetail(records: records, visibleIDs: visibleIDs).frame(minHeight: 240)
                }
            } else {
                HSplitView {
                    if controller.settings.workspaceLayout == .columns { managerSidebar }
                    managerRecords(records, visibleIDs: visibleIDs).frame(minWidth: 240, idealWidth: 335, maxWidth: 510)
                    managerDetail(records: records, visibleIDs: visibleIDs).frame(minWidth: 275)
                }
            }
        }
        .background(theme.canvas)
        .workspaceTheme(theme)
        .onAppear { controller.reconcileMainSelection() }
        .onChange(of: visibleIDs) { _, visibleIDs in
            checkedTrashIDs.formIntersection(visibleIDs)
            if let trashDetailSelection, !visibleIDs.contains(trashDetailSelection) { self.trashDetailSelection = nil }
            controller.reconcileMainSelection()
        }
        .onChange(of: controller.mainFilter) { _, _ in
            _ = controller.store.flush()
            checkedTrashIDs.removeAll()
            trashDetailSelection = nil
            controller.reconcileMainSelection()
        }
        .onChange(of: controller.mainSelectedIDs) { _, _ in
            _ = controller.store.flush()
        }
        .confirmationDialog("彻底删除 \(pendingTrashDeletion.count) 条记录？此操作无法恢复。",
                            isPresented: Binding(get: { !pendingTrashDeletion.isEmpty },
                                                 set: { if !$0 { pendingTrashDeletion.removeAll() } }),
                            titleVisibility: .visible, presenting: pendingTrashDeletion) { ids in
            Button("彻底删除", role: .destructive) { controller.store.permanentlyDeleteTrashed(ids) }
        }
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 10).stroke(.tint, lineWidth: 2).padding(6).allowsHitTesting(false) } }
        .fileDropDestination(controller: controller, origin: .manager, isTargeted: $dropTargeted)
        .deletionConfirmation(controller: controller, origin: .manager)
    }

    private var theme: WorkspaceTheme { controller.settings.workspaceTheme }

    private var managerHeader: some View {
        HStack(spacing: 10) {
            Label("ZaFe · 内容库", systemImage: "square.stack.3d.up")
                .font(theme.titleFont(15))
                .foregroundStyle(theme.chromeInk)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            AddFilesMenu(controller: controller, origin: .manager)
            Button("新建便签", systemImage: "square.and.pencil") { controller.newNote(origin: .manager) }
                .help("新建便签 ⌘N")
            Menu("外观与布局", systemImage: "slider.horizontal.3") {
                WorkspaceAppearancePickers(controller: controller, includesLayout: true)
            }
            Button("设置", systemImage: "gearshape") { controller.showSettings() }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(WorkspaceControlStyle())
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(theme.chrome)
    }

    private var managerSidebar: some View {
        VStack(spacing: 8) {
            List(selection: $controller.mainFilter) {
                Section {
                    ForEach([LibraryFilter.all, .clipboard, .files, .notes]) { filter in sidebarRow(filter) }
                } header: { Text("内容库").foregroundStyle(theme.muted) }
                Section {
                    sidebarRow(.favorites)
                    sidebarRow(.trash)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            Label("仅在本机", systemImage: "checkmark.shield")
                .font(.caption).foregroundStyle(theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 15).padding(.bottom, 12)
        }
        .background { WorkspaceRailSurface(theme: theme) }
        .frame(minWidth: 144, idealWidth: 172, maxWidth: 220)
    }

    private func managerRecords(_ records: [LibraryRecord], visibleIDs: [UUID]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索", text: $controller.mainQuery).textFieldStyle(.plain).accessibilityLabel("搜索内容库")
                if !controller.mainQuery.isEmpty {
                    Button { controller.mainQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.tertiary).accessibilityLabel("清除搜索")
                }
                if controller.settings.workspaceLayout != .columns {
                    Picker("分类", selection: $controller.mainFilter) {
                        ForEach(LibraryFilter.workspaceFilters) { filter in
                            Label(filter.label, systemImage: filter.symbol).tag(Optional(filter))
                        }
                    }
                    .labelsHidden().fixedSize()
                    .accessibilityLabel("记录分类")
                }
            }
            .padding(10).modifier(WorkspaceFieldSurface()).padding(12)
            HStack {
                Text((controller.mainFilter ?? .all).label).font(.system(size: 12, weight: .semibold))
                Spacer()
                if controller.mainFilter == .trash, !records.isEmpty {
                    Toggle("全选", sources: records.map { trashCheck(for: $0.id) }, isOn: \.self)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12))
                }
                Text("\(records.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }.padding(.horizontal, 16).padding(.bottom, 10)
            WorkspaceDivider()
            if records.isEmpty {
                ContentUnavailableView {
                    Label(controller.mainQuery.isEmpty ? (controller.mainFilter ?? .all).emptyTitle : "没有找到记录",
                          systemImage: controller.mainQuery.isEmpty ? (controller.mainFilter ?? .all).symbol : "magnifyingglass")
                } description: {
                    Text(controller.mainQuery.isEmpty ? (controller.mainFilter ?? .all).emptyDescription : "尝试其他关键词，或清除搜索。")
                } actions: {
                    if !controller.mainQuery.isEmpty {
                        Button("清除搜索") { controller.mainQuery = "" }
                    } else if controller.mainFilter == .notes {
                        Button("新建便签") { controller.newNote(origin: .manager) }
                    } else if controller.mainFilter == .files {
                        Button("添加文件") { controller.chooseFiles(origin: .manager) }
                    } else if controller.mainFilter != .all && controller.mainFilter != .trash {
                        Button("查看全部") { controller.mainFilter = .all }
                    }
                }
                .frame(maxHeight: .infinity)
            } else if controller.mainFilter == .trash {
                List(records, selection: $trashDetailSelection) { record in
                    trashRow(record, visibleIDs: visibleIDs).tag(record.id)
                }
                .listStyle(.inset).scrollContentBackground(.hidden)
            } else {
                List(records, selection: $controller.mainSelectedIDs) { record in
                    managerRecordRow(record)
                }.listStyle(.inset).scrollContentBackground(.hidden)
                // Avoid diffing hundreds of unrelated rows when changing filters.
                .id(controller.mainFilter)
            }
            StatusArea(controller: controller)
        }
        .background(theme == .paper || theme == .geometry ? theme.canvas : theme.surface)
    }

    @ViewBuilder private func managerRecordRow(_ record: LibraryRecord) -> some View {
        let row = RecordRow(record: record, store: controller.store).tag(record.id)
            .listRowBackground(WorkspaceRowFill(theme: theme, selected: controller.mainSelectedIDs.contains(record.id),
                                                 multi: controller.mainSelectedIDs.count > 1))
            .contextMenu { RecordMenu(record: record, controller: controller, origin: .manager) }
        let drag = RecordDrag(record: record, controller: controller, delaysPrimaryMouseButtonEvents: false)
        if record.kind == .note { row }
        else if record.kind == .files {
            row.gesture(drag)
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    controller.mainSelection = record.id
                    if record.deletedAt == nil { controller.openFile(record) }
                })
        } else { row.gesture(drag) }
    }

    @ViewBuilder private func batchActions(_ selected: [LibraryRecord]) -> some View {
        let allFavorite = !selected.isEmpty && selected.allSatisfy(\.isFavorite)
        Button(allFavorite ? "取消收藏所选" : "收藏所选", systemImage: allFavorite ? "star.slash" : "star") {
            controller.store.setFavorite(Set(selected.map(\.id)), !allFavorite)
        }
        Button("删除所选…", systemImage: "trash", role: .destructive) {
            controller.requestDeletion(of: selected, origin: .manager)
        }
    }

    private func trashRow(_ record: LibraryRecord, visibleIDs: [UUID]) -> some View {
        let id = record.id
        return HStack(spacing: 10) {
            Toggle("勾选 \(record.displayTitle)", isOn: trashCheck(for: id))
                .toggleStyle(.checkbox)
                .labelsHidden()
            RecordRow(record: record, store: controller.store)
        }
        .contentShape(Rectangle())
        .contextMenu {
            let checked = checkedTrashIDs.intersection(visibleIDs)
            trashActions(checked.contains(id) ? checked : [id])
        }
    }

    private func trashCheck(for id: UUID) -> Binding<Bool> {
        Binding(get: { checkedTrashIDs.contains(id) }, set: { checked in
            if checked { checkedTrashIDs.insert(id) }
            else { checkedTrashIDs.remove(id) }
        })
    }

    @ViewBuilder private func trashActions(_ ids: Set<UUID>) -> some View {
        Button("恢复", systemImage: "arrow.uturn.backward") { controller.store.restore(ids) }
        Button("彻底删除…", systemImage: "trash.slash", role: .destructive) { pendingTrashDeletion = ids }
    }

    @ViewBuilder private func managerDetail(records: [LibraryRecord], visibleIDs: [UUID]) -> some View {
        let inTrash = controller.mainFilter == .trash
        let selected = (inTrash ? checkedTrashIDs : controller.mainSelectedIDs).intersection(visibleIDs)
        // 多选时仍然展示主选中项，批量操作放在底部操作条里，避免详情整块消失。
        let detailID = inTrash ? trashDetailSelection : controller.mainSelection
        let shown = records.first { $0.id == detailID } ?? records.first { selected.contains($0.id) }
        let showsBatchBar = selected.count > 1 || (inTrash && !selected.isEmpty)
        VStack(spacing: 0) {
            Group {
                if let shown {
                    RecordDetailView(record: shown, controller: controller, origin: .manager)
                        .id(shown.id)
                        .transition(.opacity)
                } else if !records.isEmpty {
                    ContentUnavailableView("选择一条记录", systemImage: "sidebar.right",
                                           description: Text("在列表中选择记录以查看详情；可使用 Shift 或 Command 多选。"))
                } else {
                    ContentUnavailableView {
                        Label("随时取用", systemImage: "square.stack.3d.up")
                    } actions: {
                        Button("新建便签") { controller.newNote(origin: .manager) }.buttonStyle(.bordered)
                        Button("添加文件") { controller.chooseFiles(origin: .manager) }.buttonStyle(.borderless)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: shown?.id)

            if showsBatchBar {
                batchBar(selected: selected, inTrash: inTrash, records: records)
            }
        }
    }

    private func batchBar(selected: Set<UUID>, inTrash: Bool, records: [LibraryRecord]) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Label("\(inTrash ? "已勾选" : "已选择") \(selected.count) 条", systemImage: inTrash ? "trash" : "checkmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if inTrash { trashActions(selected) }
                else { batchActions(records.filter { selected.contains($0.id) }) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .background(.bar)
    }

    private func sidebarRow(_ filter: LibraryFilter) -> some View {
        Label(filter.label, systemImage: filter.symbol).tag(filter)
            .padding(.vertical, 3)
            .foregroundStyle(theme.ink)
            .listRowBackground(WorkspaceRowFill(theme: theme, selected: controller.mainFilter == filter))
    }
}

struct RecordDetailView: View {
    @Bindable var record: LibraryRecord
    let controller: AppController
    let origin: OperationOrigin
    var showsBackground = true
    @State private var confirmPermanentDelete = false
    @State private var noteEditor = NoteEditorController()
    @Environment(\.workspaceTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label(record.kind.label, systemImage: record.kind.symbol)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if record.deletedAt != nil {
                    Button("恢复", systemImage: "arrow.uturn.backward") { controller.store.restore(record) }
                        .modifier(PanelHover())
                    Button(role: .destructive) { confirmPermanentDelete = true } label: { Image(systemName: "trash.slash") }
                        .help("彻底删除").accessibilityLabel("彻底删除")
                        .modifier(PanelHover())
                } else {
                    if record.kind == .note {
                        Button { noteEditor.insertImage() } label: { Image(systemName: "photo.badge.plus") }
                            .help("插入图片").accessibilityLabel("插入图片")
                            .modifier(PanelHover())
                    }
                    Button { controller.store.setFavorite(record, !record.isFavorite) } label: {
                        Image(systemName: record.isFavorite ? "star.fill" : "star")
                    }.help(record.isFavorite ? "取消收藏" : "收藏").accessibilityLabel(record.isFavorite ? "取消收藏" : "收藏")
                        .modifier(PanelHover())
                    if record.kind != .note {
                        Button { controller.preview(record, origin: origin) } label: { Image(systemName: "eye") }
                            .help("快速查看").accessibilityLabel("快速查看")
                            .modifier(PanelHover())
                        let copied = controller.copiedRecordID == record.id
                        Button { _ = controller.copy(record) } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .foregroundStyle(copied ? Color.accentColor : Color.secondary)
                        }
                        .help(copied ? "已复制" : "复制").accessibilityLabel(copied ? "已复制" : "复制")
                        .modifier(PanelHover())
                    }
                    if record.kind == .text {
                        Button { controller.convertToNote(record, origin: origin) } label: { Image(systemName: "note.text") }
                            .help("转为便签并保留原记录").accessibilityLabel("转为便签")
                            .modifier(PanelHover())
                    }
                    if record.kind == .image {
                        Button { controller.saveImage(record, origin: origin) } label: { Image(systemName: "square.and.arrow.down") }
                            .help("图片另存为").accessibilityLabel("图片另存为")
                            .modifier(PanelHover())
                    }
                    Button(role: .destructive) { controller.requestDeletion(of: [record], origin: origin) } label: { Image(systemName: "trash") }
                        .help(record.deletionTitle).accessibilityLabel(record.deletionTitle)
                        .modifier(PanelHover())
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
        .background(showsBackground ? theme.canvas : .clear)
        .confirmationDialog("彻底删除？此操作无法恢复。", isPresented: $confirmPermanentDelete, titleVisibility: .visible) {
            Button("彻底删除", role: .destructive) { controller.store.permanentlyDeleteTrashed([record.id]) }
        }
    }

    @ViewBuilder private var detailContent: some View {
        switch record.kind {
        case .note:
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField("标题", text: Binding(get: { record.title }, set: { controller.store.updateNote(record, title: $0) }))
                        .font(theme.titleFont(25)).foregroundStyle(theme.ink).textFieldStyle(.plain).disabled(record.deletedAt != nil)
                        .accessibilityLabel("便签标题")
                    if theme == .geometry || theme == .deco {
                        Rectangle().fill(theme.accent).frame(width: 32, height: theme == .geometry ? 4 : 1)
                            .accessibilityHidden(true)
                    }
                    RichNoteEditor(record: record, controller: controller, origin: origin, editor: noteEditor)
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
            ZoomableRecordImageView(record: record, store: controller.store)
        case .files:
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("ZaFe 仅保存文件引用，不会移动或删除原文件。")
                        .font(.caption).foregroundStyle(.secondary)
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

struct SettingsView: View {
    @Bindable var controller: AppController
    @State private var days = 30
    @State private var count = 1000
    @State private var megabytes = 1000
    @State private var page = Page.appearance

    private enum Page: String, CaseIterable, Identifiable {
        case general = "通用", history = "剪贴板历史", capture = "屏幕捕获", translation = "翻译", appearance = "外观"
        var id: Self { self }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .history: "clipboard"
            case .capture: "viewfinder"
            case .translation: "character.book.closed"
            case .appearance: "slider.horizontal.3"
            }
        }
    }

    var body: some View {
        @Bindable var settings = controller.settings
        let theme = settings.workspaceTheme
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Page.allCases) { item in
                    Button {
                        page = item
                    } label: {
                        Label(item.rawValue, systemImage: item.symbol)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                            .background { WorkspaceRowFill(theme: theme, selected: page == item) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(page == item ? [.isSelected] : [])
                }
                Spacer()
            }
            .padding(10).frame(width: 145)
            .background { WorkspaceRailSurface(theme: theme) }
            VStack(spacing: 0) {
                Label(page.rawValue, systemImage: page.symbol)
                    .font(theme.titleFont(17)).foregroundStyle(theme.chromeInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(13)
                    .background(theme.chrome)
                WorkspaceDivider()
                Form {
                    switch page {
                    case .general:
                        Section("通用") {
                            LabeledContent("快捷面板") {
                                HotKeyRecorder(label: controller.settings.hotKeyLabel) { controller.changeHotKey($0) }.frame(width: 160, height: 25)
                            }
                            Toggle("登录时启动", isOn: Binding(get: { controller.loginItems.enabled }, set: { controller.loginItems.setEnabled($0) }))
                            if controller.loginItems.needsApproval {
                                Button("在系统设置中允许启动…") { controller.loginItems.openSystemSettings() }
                            }
                            if let error = controller.loginItems.error { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
                        }
                        Section {
                            LabeledContent("资料库", value: "本机存储")
                            Button("在 Finder 中显示资料库") { NSWorkspace.shared.activateFileViewerSelecting([controller.store.directory]) }
                        }
                    case .history:
                        Section("普通剪贴板历史") {
                            limitField("保留天数", value: $days, suffix: "天")
                            limitField("最多条目", value: $count, suffix: "条")
                            limitField("容量上限", value: $megabytes, suffix: "MB")
                            HStack {
                                Text("收藏与手动内容不自动清理").font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("应用") { applyLimits() }
                            }
                        }
                    case .capture:
                        Section("屏幕捕获") {
                            Toggle("桌面悬浮球", isOn: Binding(get: { controller.settings.desktopFloatingBallEnabled },
                                                            set: { controller.setDesktopFloatingBallEnabled($0) }))
                            Toggle("智能选区", isOn: $settings.smartSelectionEnabled)
                            ForEach(HotKeyAction.captureActions) { action in
                                LabeledContent(action.title) {
                                    HotKeyRecorder(label: controller.settings.shortcut(for: action).label, actionTitle: action.title) {
                                        controller.changeHotKey($0, for: action)
                                    }.frame(width: 160, height: 25)
                                }
                            }
                            Button("截图标注设置…") { controller.captureTools.openAnnotationSettings() }
                            Button("在系统设置中管理智能选区授权…") { controller.captureTools.openAccessibilitySettings() }
                        }
                    case .translation:
                        TranslationSettingsSections(controller: controller)
                    case .appearance:
                        Section {
                            WorkspaceAppearancePickers(controller: controller, includesLayout: true)
                            if theme == .native {
                                LabeledContent("快捷面板通透度") {
                                    Slider(value: $settings.quickPanelTransparency, in: 0...AppSettings.maximumQuickPanelTransparency)
                                        .accessibilityLabel("快捷面板通透度")
                                }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .id(page)
                StatusArea(controller: controller)
            }
            .background(theme.canvas)
        }
        .frame(width: 680, height: 520)
        .workspaceTheme(theme)
        .onAppear {
            days = controller.settings.historyDays
            count = controller.settings.historyCount
            megabytes = controller.settings.historyMegabytes
        }
    }

    private func limitField(_ label: String, value: Binding<Int>, suffix: String) -> some View {
        LabeledContent(label) {
            TextField(label, value: value, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 90)
                .onSubmit { applyLimits() }.accessibilityLabel(label)
            Text(suffix).foregroundStyle(.secondary).frame(width: 25, alignment: .leading)
        }
    }

    private func applyLimits() {
        days = min(3650, max(1, days))
        count = min(100_000, max(1, count))
        megabytes = min(100_000, max(1, megabytes))
        controller.settings.historyDays = days
        controller.settings.historyCount = count
        controller.settings.historyMegabytes = megabytes
        controller.store.cleanup()
    }
}

struct HotKeyRecorder: NSViewRepresentable {
    let label: String
    var actionTitle = "快捷面板"
    let onChange: (HotKeyCombination) -> Bool
    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.bezelStyle = .rounded
        button.setAccessibilityLabel("设置\(actionTitle)快捷键")
        button.onChange = onChange
        button.label = label
        button.title = label
        return button
    }
    func updateNSView(_ button: RecorderButton, context: Context) {
        button.label = label
        button.onChange = onChange
        if !button.recording { button.title = label }
    }
}

@MainActor
final class RecorderButton: NSButton {
    var onChange: ((HotKeyCombination) -> Bool)?
    var label = ""
    var recording = false
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(beginRecording)
    }
    required init?(coder: NSCoder) { return nil }
    override var acceptsFirstResponder: Bool { true }
    @objc private func beginRecording() {
        recording = true
        title = "请按快捷键…"
        window?.makeFirstResponder(self)
    }
    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if event.keyCode == 53 { finish(); return }
        guard let combination = HotKeyCombination(event: event) else { NSSound.beep(); return }
        if onChange?(combination) == true { label = combination.label; finish() }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }
    override func resignFirstResponder() -> Bool { finish(); return super.resignFirstResponder() }
    private func finish() { recording = false; title = label }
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
        } else if signature != context.coordinator.lastSignature {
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

    func commitDocument() {
        guard !documentLoadFailed, record.deletedAt == nil else { return }
        do {
            let document = try NoteDocument(attributedString: content)
            if store.updateNote(record, document: document) {
                noteCoordinator?.lastSignature = RichNoteEditor.Signature(record)
            }
        } catch {
            store.notify(error.localizedDescription)
            noteCoordinator?.load(self)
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
