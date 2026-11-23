import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

private enum Appearance {
    static let iconSize: CGFloat = 38
    static let corner: CGFloat = 10
}

private extension LibraryFilter {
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

private extension EnvironmentValues {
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

private struct PanelHover: ViewModifier {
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

private struct QuickRowHover: ViewModifier {
    let isSelected: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .listRowBackground(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(hovering && !isSelected ? 0.05 : 0))
                    .padding(.horizontal, 4)
            )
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
    @State private var thumbnail: RecordImage?
    @State private var filePresentation: FileRowPresentation?

    var body: some View {
        HStack(spacing: 12) {
            recordIcon
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(record.displayTitle).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if record.isFavorite { Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(.secondary) }
                }
                Text(subtitle)
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(compact ? 1 : 2)
            }
            Spacer(minLength: 3)
            if !compact {
                Text(record.touchedAt, format: .dateTime.month(.twoDigits).day(.twoDigits))
                    .font(.system(size: 10)).monospacedDigit().foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, compact ? 5 : 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var recordIcon: some View {
        if record.kind == .image {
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
        ZStack {
            RoundedRectangle(cornerRadius: Appearance.corner).fill(.quaternary.opacity(0.8))
            content()
        }
        .frame(width: Appearance.iconSize, height: Appearance.iconSize)
        .clipShape(RoundedRectangle(cornerRadius: Appearance.corner))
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

    func makeNSGestureRecognizer(context: Context) -> Recognizer { Recognizer() }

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
    @FocusState private var searchFocused: Bool
    @FocusState private var appearanceFocused: Bool
    @FocusState private var fileDetailFocused: Bool
    @State private var searchSelection: TextSelection?
    @State private var dropTargeted = false
    @State private var hoveredFilter: LibraryFilter?

    var body: some View {
        let record = controller.quickDetail
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if record != nil {
                    Button("返回", systemImage: "chevron.left") { controller.closeQuickDetail() }
                        .help("返回列表 Esc")
                        .modifier(PanelHover())
                } else {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 17, weight: .medium))
                    Text("ZaFe").font(.system(size: 15, weight: .semibold))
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
            .buttonStyle(.borderless).padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 9)
            appearanceControls

            if let record {
                VStack(spacing: 0) {
                    Divider()
                    RecordDetailView(record: record, controller: controller, origin: .quickPanel, showsBackground: false,
                                     fileDetailFocus: $fileDetailFocused).id(record.id)
                    StatusArea(controller: controller)
                }
                .defaultFocus($fileDetailFocused, record.kind == .files)
            } else {
                recordList
            }
        }
        .frame(minWidth: QuickPanel.minimumSize.width, maxWidth: .infinity,
               minHeight: QuickPanel.minimumSize.height, maxHeight: .infinity)
        .environment(\.quickPanelHover, true)
        .background(Color(nsColor: .windowBackgroundColor).opacity(reduceTransparency ? 1 : 1 - controller.settings.quickPanelTransparency))
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 10).stroke(.tint, lineWidth: 2).padding(4).allowsHitTesting(false) } }
        .fileDropDestination(controller: controller, origin: .quickPanel, isTargeted: $dropTargeted)
        .deletionConfirmation(controller: controller, origin: .quickPanel)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            guard let window = notification.object as? QuickPanel, window.delegate === controller else { return }
            searchFocused = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusQuickSearch)) { _ in
            focusSearchAtEnd()
        }
        .onChange(of: controller.quickDetail?.id) { _, id in
            if id == nil { controller.closeQuickDetail() }
            searchFocused = id == nil && !controller.isAdjustingPanelAppearance
        }
        .onChange(of: controller.quickQuery) { _, _ in
            if controller.quickDetail == nil { controller.quickSelection = nil }
        }
        .onChange(of: controller.quickFilter) { _, _ in
            if controller.quickDetail == nil { controller.quickSelection = nil }
        }
        .onChange(of: controller.isAdjustingPanelAppearance) { _, expanded in
            searchFocused = !expanded && controller.quickDetail == nil
            appearanceFocused = expanded && !reduceTransparency
        }
    }

    private var appearanceButton: some View {
        Button { controller.isAdjustingPanelAppearance.toggle() } label: {
            Image(systemName: "circle.lefthalf.filled")
                .foregroundStyle(controller.isAdjustingPanelAppearance ? .primary : .secondary)
        }
        .help("外观").accessibilityLabel("外观")
        .accessibilityValue(controller.isAdjustingPanelAppearance ? "已展开" : "已收起")
        .modifier(PanelHover())
    }

    @ViewBuilder private var appearanceControls: some View {
        @Bindable var settings = controller.settings
        if controller.isAdjustingPanelAppearance {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text("通透度").font(.system(size: 12))
                    Slider(value: $settings.quickPanelTransparency, in: 0...1)
                        .focused($appearanceFocused).disabled(reduceTransparency)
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
            .padding(.horizontal, 18).padding(.bottom, 12)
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

    private var recordList: some View {
        let records = controller.quickRecords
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
            .padding(11).background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 16)

            HStack(spacing: 4) {
                ForEach(LibraryFilter.quickFilters) { filter in
                    Button { controller.quickFilter = filter } label: {
                        Text(filter.label).font(.system(size: 12, weight: controller.quickFilter == filter ? .semibold : .regular))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.primary.opacity(controller.quickFilter == filter ? 0.08 : hoveredFilter == filter ? 0.05 : 0), in: Capsule())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(controller.quickFilter == filter ? [.isSelected] : [])
                        .onHover { hovering in
                            if hovering { hoveredFilter = filter }
                            else if hoveredFilter == filter { hoveredFilter = nil }
                        }
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).padding(.vertical, 12)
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
                            HStack(spacing: 6) {
                                rowContent(record)
                                if record.kind != .note {
                                    Button { controller.activateFromQuick(record) } label: { Image(systemName: "doc.on.doc").foregroundStyle(.secondary) }
                                        .buttonStyle(.borderless).help("复制").accessibilityLabel("复制 \(record.displayTitle)")
                                        .modifier(PanelHover())
                                }
                            }
                            .tag(record.id)
                            .contentShape(Rectangle())
                            .modifier(QuickRowHover(isSelected: controller.quickSelection == record.id))
                            .contextMenu { RecordMenu(record: record, controller: controller, origin: .quickPanel) }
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
                Text("\(records.count) 项").font(.system(size: 11)).foregroundStyle(.secondary)
                Text(controller.settings.hotKeyLabel).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
                Button { controller.showSettings() } label: { Image(systemName: "gearshape") }
                    .help("设置").accessibilityLabel("设置")
                    .modifier(PanelHover())
            }
            .buttonStyle(.borderless).padding(.horizontal, 18).padding(.vertical, 8)
        }
        .onAppear { focusSearchAtEnd() }
    }

    private func focusSearchAtEnd() {
        searchFocused = controller.quickDetail == nil && !controller.isAdjustingPanelAppearance
        // AppKit selects the field contents when focus is restored; apply the caret after that transition.
        DispatchQueue.main.async {
            guard searchFocused, controller.quickDetail == nil else { return }
            searchSelection = TextSelection(insertionPoint: controller.quickQuery.endIndex)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            guard searchFocused, controller.quickDetail == nil else { return }
            searchSelection = TextSelection(insertionPoint: controller.quickQuery.endIndex)
        }
    }
}

struct ManagerView: View {
    @Bindable var controller: AppController
    @State private var dropTargeted = false
    @State private var trashDetailSelection: UUID?
    @State private var checkedTrashIDs = Set<UUID>()
    @State private var pendingTrashDeletion = Set<UUID>()

    private var visibleCheckedTrashIDs: Set<UUID> {
        checkedTrashIDs.intersection(controller.mainRecords.map(\.id))
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up.fill").font(.system(size: 23)).foregroundStyle(.secondary)
                    Text("ZaFe").font(.system(size: 20, weight: .semibold))
                    Spacer()
                }.padding(.horizontal, 18).padding(.top, 22).padding(.bottom, 8)
                List(selection: $controller.mainFilter) {
                    Section {
                        ForEach([LibraryFilter.all, .clipboard, .files, .notes]) { filter in sidebarRow(filter) }
                    }
                    Section {
                        sidebarRow(.favorites)
                        sidebarRow(.trash)
                    }
                }.listStyle(.sidebar)
                HStack {
                    Button { controller.showSettings() } label: { Image(systemName: "gearshape") }.help("设置").accessibilityLabel("设置")
                    Spacer()
                    Text("仅在本机").font(.system(size: 10)).foregroundStyle(.tertiary)
                }.buttonStyle(.borderless).padding(16)
            }.navigationSplitViewColumnWidth(min: 166, ideal: 184, max: 220)
        } content: {
            let records = controller.mainRecords
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索", text: $controller.mainQuery).textFieldStyle(.plain).accessibilityLabel("搜索内容库")
                    if !controller.mainQuery.isEmpty {
                        Button { controller.mainQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.tertiary).accessibilityLabel("清除搜索")
                    }
                }.padding(11).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8)).padding(12)
                HStack {
                    Text((controller.mainFilter ?? .all).label).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    if controller.mainFilter == .trash, !records.isEmpty {
                        Toggle("全选", sources: records.map { trashCheck(for: $0.id) }, isOn: \.self)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 12))
                    }
                    Text("\(records.count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.tertiary)
                }.padding(.horizontal, 16).padding(.bottom, 10)
                Divider()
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
                        trashRow(record).tag(record.id)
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
            .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 430)
        } detail: {
            let inTrash = controller.mainFilter == .trash
            let selected = inTrash ? visibleCheckedTrashIDs : controller.mainSelectedIDs.intersection(controller.mainRecords.map(\.id))
            if selected.count > 1 || (inTrash && !selected.isEmpty) {
                ContentUnavailableView {
                    Label("\(inTrash ? "已勾选" : "已选择") \(selected.count) 条记录", systemImage: inTrash ? "trash" : "checkmark.circle")
                } actions: {
                    if inTrash { trashActions(selected).buttonStyle(.bordered) }
                    else { batchActions(selected).buttonStyle(.bordered) }
                }
            } else if let record = controller.mainRecords.first(where: { $0.id == (inTrash ? trashDetailSelection : controller.mainSelection) }) {
                RecordDetailView(record: record, controller: controller, origin: .manager).id(record.id)
            } else if !controller.mainRecords.isEmpty {
                ContentUnavailableView("选择一条记录", systemImage: "sidebar.right", description: Text("在列表中选择记录以查看详情；可使用 Shift 或 Command 多选。"))
            } else {
                ContentUnavailableView {
                    Label("随时取用", systemImage: "square.stack.3d.up")
                } actions: {
                    Button("新建便签") { controller.newNote(origin: .manager) }.buttonStyle(.bordered)
                    Button("添加文件") { controller.chooseFiles(origin: .manager) }.buttonStyle(.borderless)
                }
            }
        }
        .navigationTitle("ZaFe")
        .onAppear { controller.reconcileMainSelection() }
        .onChange(of: controller.mainRecords.map(\.id)) { _, visibleIDs in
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
        .toolbar {
            ToolbarItemGroup {
                AddFilesMenu(controller: controller, origin: .manager)
                Button { controller.newNote(origin: .manager) } label: { Label("新建便签", systemImage: "square.and.pencil") }
                    .help("新建便签 ⌘N")
            }
        }
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 10).stroke(.tint, lineWidth: 3).padding(6).allowsHitTesting(false) } }
        .fileDropDestination(controller: controller, origin: .manager, isTargeted: $dropTargeted)
        .deletionConfirmation(controller: controller, origin: .manager)
    }

    @ViewBuilder private func managerRecordRow(_ record: LibraryRecord) -> some View {
        let row = RecordRow(record: record, store: controller.store).tag(record.id)
            .contextMenu { RecordMenu(record: record, controller: controller, origin: .manager) }
            .onTapGesture(count: 2) {
                controller.mainSelection = record.id
                if record.deletedAt == nil, record.kind == .files { controller.openFile(record) }
            }
        if record.kind == .note { row }
        else { row.gesture(RecordDrag(record: record, controller: controller)) }
    }

    @ViewBuilder private func batchActions(_ ids: Set<UUID>) -> some View {
        let selected = controller.mainRecords.filter { ids.contains($0.id) }
        let allFavorite = !selected.isEmpty && selected.allSatisfy(\.isFavorite)
        Button(allFavorite ? "取消收藏所选" : "收藏所选", systemImage: allFavorite ? "star.slash" : "star") {
            controller.store.setFavorite(ids, !allFavorite)
        }
        Button("删除所选…", systemImage: "trash", role: .destructive) {
            controller.requestDeletion(of: selected, origin: .manager)
        }
    }

    private func trashRow(_ record: LibraryRecord) -> some View {
        let id = record.id
        return HStack(spacing: 10) {
            Toggle("勾选 \(record.displayTitle)", isOn: trashCheck(for: id))
                .toggleStyle(.checkbox)
                .labelsHidden()
            RecordRow(record: record, store: controller.store)
        }
        .contentShape(Rectangle())
        .contextMenu {
            let checked = visibleCheckedTrashIDs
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

    private func sidebarRow(_ filter: LibraryFilter) -> some View {
        Label(filter.label, systemImage: filter.symbol).tag(filter)
            .padding(.vertical, 3)
    }
}

struct RecordDetailView: View {
    @Bindable var record: LibraryRecord
    let controller: AppController
    let origin: OperationOrigin
    var showsBackground = true
    var fileDetailFocus: FocusState<Bool>.Binding?
    @State private var confirmPermanentDelete = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                let kindLabel = Label(record.kind.label, systemImage: record.kind.symbol)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                if record.kind == .files, let fileDetailFocus {
                    kindLabel.focusable(interactions: .edit).focused(fileDetailFocus).focusEffectDisabled()
                } else {
                    kindLabel
                }
                Spacer()
                if record.deletedAt != nil {
                    Button("恢复", systemImage: "arrow.uturn.backward") { controller.store.restore(record) }
                        .modifier(PanelHover())
                    Button(role: .destructive) { confirmPermanentDelete = true } label: { Image(systemName: "trash.slash") }
                        .help("彻底删除").accessibilityLabel("彻底删除")
                        .modifier(PanelHover())
                } else {
                    Button { controller.store.setFavorite(record, !record.isFavorite) } label: {
                        Image(systemName: record.isFavorite ? "star.fill" : "star")
                    }.help(record.isFavorite ? "取消收藏" : "收藏").accessibilityLabel(record.isFavorite ? "取消收藏" : "收藏")
                        .modifier(PanelHover())
                    if record.kind != .note {
                        Button { controller.preview(record, origin: origin) } label: { Image(systemName: "eye") }
                            .help("快速查看").accessibilityLabel("快速查看")
                            .modifier(PanelHover())
                        Button { _ = controller.copy(record) } label: { Image(systemName: "doc.on.doc") }
                            .help("复制").accessibilityLabel("复制")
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
            }.buttonStyle(.borderless).padding(.horizontal, 24).padding(.vertical, 17)
            Divider()
            if let deletedAt = record.deletedAt {
                HStack {
                    Image(systemName: "clock")
                    Text("保留至 \(deletedAt.addingTimeInterval(Double(HistoryLimits.trashDays) * 86_400).formatted(date: .abbreviated, time: .omitted))")
                    Spacer()
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.top, 14)
            }
            detailContent.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            HStack {
                Text(record.touchedAt, format: .dateTime.year().month().day().hour().minute())
                Spacer()
                if record.kind == .note || record.kind == .text { Text("\(record.body.count) 字") }
            }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.vertical, 12)
        }
        .background(showsBackground ? Color(nsColor: .textBackgroundColor) : .clear)
        .confirmationDialog("彻底删除？此操作无法恢复。", isPresented: $confirmPermanentDelete, titleVisibility: .visible) {
            Button("彻底删除", role: .destructive) { controller.store.permanentlyDeleteTrashed([record.id]) }
        }
    }

    @ViewBuilder private var detailContent: some View {
        switch record.kind {
        case .note:
            VStack(alignment: .leading, spacing: 16) {
                TextField("标题", text: Binding(get: { record.title }, set: { controller.store.updateNote(record, title: $0) }))
                    .font(.system(size: 24, weight: .semibold)).textFieldStyle(.plain).disabled(record.deletedAt != nil)
                    .accessibilityLabel("便签标题")
                TextEditor(text: Binding(get: { record.body }, set: { controller.store.updateNote(record, body: $0) }))
                    .font(.system(size: 14)).lineSpacing(6).scrollContentBackground(.hidden)
                    .disabled(record.deletedAt != nil).accessibilityLabel("便签正文")
            }.padding(24)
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
    }
}

struct SettingsView: View {
    @Bindable var controller: AppController
    @State private var days = 30
    @State private var count = 1000
    @State private var megabytes = 1000

    var body: some View {
        VStack(spacing: 0) {
            Form {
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
                Section {
                    LabeledContent("资料库", value: "本机存储")
                    Button("在 Finder 中显示资料库") { NSWorkspace.shared.activateFileViewerSelecting([controller.store.directory]) }
                }
            }.formStyle(.grouped)
            StatusArea(controller: controller)
        }.frame(width: 500, height: 460)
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
    let onChange: (HotKeyCombination) -> Bool
    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.bezelStyle = .rounded
        button.setAccessibilityLabel("设置快捷面板快捷键")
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
