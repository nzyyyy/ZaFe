import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

private enum Appearance {
    static let iconSize: CGFloat = 38
    static let corner: CGFloat = 10
}

private extension EnvironmentValues {
    @Entry var quickPanelHover = false
}

private extension View {
    func fileDropDestination(controller: AppController, isTargeted: Binding<Bool>) -> some View {
        dropDestination(for: URL.self, isEnabled: true) { urls, session in
            controller.addDroppedFiles(urls, isLocal: session.localSession != nil)
        }
        .dropConfiguration { session in
            DropConfiguration(operation: session.localSession == nil ? .copy : .forbidden)
        }
        .onDropSessionUpdated { session in
            isTargeted.wrappedValue = session.localSession == nil && (session.phase == .entering || session.phase == .active)
        }
    }
}

private struct PanelHover: ViewModifier {
    @Environment(\.quickPanelHover) private var enabled
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(enabled && isEnabled && hovering ? 0.07 : 0))
                    .padding(-4).allowsHitTesting(false)
            }
            .onHover { hovering = $0 }
            .onDisappear { hovering = false }
    }
}

private struct ClearScrollTrack: NSViewRepresentable {
    func makeNSView(context: Context) -> Attachment { Attachment() }
    func updateNSView(_ nsView: Attachment, context: Context) {}

    final class Attachment: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            // Wait for SwiftUI to attach the list's AppKit scroll view.
            Task { @MainActor [weak self] in
                guard let content = self?.window?.contentView,
                      let scrollView = Self.firstScrollView(in: content),
                      let current = scrollView.verticalScroller,
                      !(current is TracklessScroller) else { return }

                let scroller = TracklessScroller(frame: current.frame)
                scroller.controlSize = current.controlSize
                scrollView.verticalScroller = scroller
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }

        private static func firstScrollView(in view: NSView) -> NSScrollView? {
            if let scrollView = view as? NSScrollView { return scrollView }
            for subview in view.subviews {
                if let scrollView = firstScrollView(in: subview) { return scrollView }
            }
            return nil
        }
    }
}

private final class TracklessScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override var isOpaque: Bool { false }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
}

struct RecordRow: View {
    let record: LibraryRecord
    let store: LibraryStore
    var compact = false
    @State private var thumbnail: CGImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: Appearance.corner).fill(.quaternary.opacity(0.65))
                if record.kind == .image, let thumbnail {
                    Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                        .frame(width: Appearance.iconSize, height: Appearance.iconSize).clipped()
                } else {
                    Image(systemName: record.kind.symbol).font(.system(size: 17, weight: .regular)).foregroundStyle(.secondary)
                }
            }
            .frame(width: Appearance.iconSize, height: Appearance.iconSize)
            .clipShape(RoundedRectangle(cornerRadius: Appearance.corner))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(record.displayTitle).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if record.isFavorite { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.secondary) }
                }
                Text(subtitle)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(compact ? 1 : 2)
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
        .task(id: record.imageName) { await loadThumbnail() }
    }

    private var subtitle: String {
        if compact, record.kind == .text, record.isClipboard {
            let copiedAt = record.lastCopiedAt ?? record.touchedAt
            return "复制于 \(copiedAt.formatted(.dateTime.year().month().day().hour().minute().second()))"
        }
        let subtitle = record.subtitle
        return subtitle.isEmpty ? record.kind.label : subtitle
    }

    private func loadThumbnail() async {
        thumbnail = nil
        guard record.kind == .image, let url = store.imageURL(for: record) else { return }
        let image = await Task.detached(priority: .utility) { Self.makeThumbnail(at: url) }.value
        guard !Task.isCancelled else { return }
        thumbnail = image
    }

    nonisolated private static func makeThumbnail(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 100,
            kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary)
    }
}

private struct FileDrag: NSGestureRecognizerRepresentable {
    let record: LibraryRecord
    let store: LibraryStore

    func makeNSGestureRecognizer(context: Context) -> Recognizer { Recognizer() }

    func handleNSGestureRecognizerAction(_ recognizer: Recognizer, context: Context) {
        guard recognizer.state == .began, let event = recognizer.mouseDownEvent,
              let view = event.window?.contentView else { return }
        do {
            let urls = try store.readableFiles(for: record)
            let location = view.convert(event.locationInWindow, from: nil)
            let size = Appearance.iconSize
            let frame = NSRect(x: location.x - size / 2, y: location.y - size / 2, width: size, height: size)
            let items = urls.map { url in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                item.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(forFile: url.path))
                return item
            }
            view.beginDraggingSession(with: items, event: event, source: recognizer).draggingFormation = .stack
        } catch {
            store.notice = error.localizedDescription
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
    var body: some View {
        if record.deletedAt != nil {
            Button("恢复", systemImage: "arrow.uturn.backward") { controller.store.restore(record) }
        } else {
            if record.kind == .note {
                Button("查看与编辑", systemImage: "square.and.pencil") { controller.showQuickDetail(record) }
            } else {
                Button("复制", systemImage: "doc.on.doc") { _ = controller.clipboard.copy(record) }
            }
            if record.kind == .files {
                Button("打开", systemImage: "arrow.up.forward.app") { controller.openFile(record) }
                Button("快速查看", systemImage: "eye") { controller.preview(record) }
                Button("在 Finder 中显示", systemImage: "folder") { controller.revealFile(record) }
                Button("复制路径", systemImage: "link") { _ = controller.clipboard.copy(record, pathsOnly: true) }
            }
            Divider()
            Button(record.isFavorite ? "取消收藏" : "收藏", systemImage: record.isFavorite ? "star.slash" : "star") {
                controller.store.setFavorite(record, !record.isFavorite)
            }
            Button("删除", systemImage: "trash", role: .destructive) { controller.store.delete(record) }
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
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    Text(notice).font(.caption).lineLimit(2).help(notice).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button { _ = controller.store.flush() } label: { Image(systemName: "arrow.clockwise") }
                        .help("重试保存").accessibilityLabel("重试保存")
                        .modifier(PanelHover())
                    Button { controller.store.notice = nil } label: { Image(systemName: "xmark") }
                        .help("关闭提示").accessibilityLabel("关闭提示")
                        .modifier(PanelHover())
                }
                .buttonStyle(.plain).padding(10).background(.orange.opacity(0.07))
            }
        }
    }
}

struct AddFilesMenu: View {
    let controller: AppController
    var body: some View {
        Menu {
            Button("选择文件…", systemImage: "folder.badge.plus") { controller.chooseFiles() }
            Button("从剪贴板添加", systemImage: "clipboard") { controller.pasteFiles() }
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
    @State private var hoveredRecordID: UUID?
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
            .buttonStyle(.borderless).padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 13)
            appearanceControls

            if let record {
                VStack(spacing: 0) {
                    Divider()
                    RecordDetailView(record: record, controller: controller, showsBackground: false,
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
        .fileDropDestination(controller: controller, isTargeted: $dropTargeted)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            guard let window = notification.object as? QuickPanel, window.delegate === controller else { return }
            searchFocused = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusQuickSearch)) { _ in
            searchFocused = controller.quickDetail == nil && !controller.isAdjustingPanelAppearance
            // Apply the insertion point after the field's default focus selection.
            DispatchQueue.main.async {
                guard searchFocused else { return }
                searchSelection = TextSelection(insertionPoint: controller.quickQuery.endIndex)
            }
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
                    Text("通透度").font(.system(size: 11))
                    Slider(value: $settings.quickPanelTransparency, in: 0...1)
                        .focused($appearanceFocused).disabled(reduceTransparency)
                        .accessibilityLabel("通透度")
                        .accessibilityValue(controller.settings.quickPanelTransparency.formatted(.percent.precision(.fractionLength(0))))
                    Text(controller.settings.quickPanelTransparency, format: .percent.precision(.fractionLength(0)))
                        .font(.system(size: 11)).monospacedDigit().frame(width: 38, alignment: .trailing)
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
        if record.kind == .files {
            RecordRow(record: record, store: controller.store, compact: true)
                .onTapGesture { controller.showQuickDetail(record) }
                .gesture(FileDrag(record: record, store: controller.store))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { controller.showQuickDetail(record) }
                .help("点击查看详情，按住拖出文件")
        } else if record.kind == .note || record.isClipboard {
            Button { controller.showQuickDetail(record) } label: {
                RecordRow(record: record, store: controller.store, compact: true)
            }
            .buttonStyle(.plain)
            .help(record.kind == .note ? "查看与编辑便签" : "查看详情")
        } else {
            RecordRow(record: record, store: controller.store, compact: true)
                .onTapGesture(count: 2) { controller.activateFromQuick(record) }
        }
    }

    private var recordList: some View {
        VStack(spacing: 0) {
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
                        Text(filter.label).font(.system(size: 11, weight: controller.quickFilter == filter ? .semibold : .regular))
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
            if controller.quickRecords.isEmpty {
                ContentUnavailableView {
                    Label(controller.quickQuery.isEmpty ? "留住有用的内容" : "没有找到记录", systemImage: controller.quickQuery.isEmpty ? "square.stack.3d.up" : "magnifyingglass")
                } actions: {
                    Button("新建便签") { controller.newNote() }.modifier(PanelHover())
                    Button("添加文件") { controller.chooseFiles() }.modifier(PanelHover())
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(selection: $controller.quickSelection) {
                        ForEach(controller.quickRecords) { record in
                            HStack(spacing: 6) {
                                rowContent(record)
                                if record.kind != .note {
                                    Button { controller.activateFromQuick(record) } label: { Image(systemName: "doc.on.doc").foregroundStyle(.secondary) }
                                        .buttonStyle(.borderless).help("复制").accessibilityLabel("复制 \(record.displayTitle)")
                                        .modifier(PanelHover())
                                }
                            }
                            .tag(record.id).id(record.id)
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                if hovering { hoveredRecordID = record.id }
                                else if hoveredRecordID == record.id { hoveredRecordID = nil }
                            }
                            .listRowBackground(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.primary.opacity(hoveredRecordID == record.id && controller.quickSelection != record.id ? 0.05 : 0))
                                    .padding(.horizontal, 4)
                            )
                            .contextMenu { RecordMenu(record: record, controller: controller) }
                        }
                    }
                    .listStyle(.plain).scrollContentBackground(.hidden)
                    .background { ClearScrollTrack().frame(width: 0, height: 0) }
                    .onDisappear { hoveredRecordID = nil }
                    .onChange(of: controller.quickSelection, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
            StatusArea(controller: controller)
            Divider()
            HStack(spacing: 14) {
                Button { controller.newNote() } label: { Image(systemName: "square.and.pencil") }
                    .help("新建便签 ⌘N").accessibilityLabel("新建便签")
                    .modifier(PanelHover())
                AddFilesMenu(controller: controller).labelStyle(.iconOnly).menuIndicator(.hidden)
                Spacer()
                Text("\(controller.quickRecords.count) 项").font(.system(size: 10)).foregroundStyle(.tertiary)
                Text(controller.settings.hotKeyLabel).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
                Button { controller.showSettings() } label: { Image(systemName: "gearshape") }
                    .help("设置").accessibilityLabel("设置")
                    .modifier(PanelHover())
            }
            .buttonStyle(.borderless).padding(.horizontal, 18).padding(.vertical, 12)
        }
        .onAppear { searchFocused = true }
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
                    ContentUnavailableView(controller.mainQuery.isEmpty ? "暂无记录" : "没有找到记录", systemImage: controller.mainQuery.isEmpty ? (controller.mainFilter ?? .all).symbol : "magnifyingglass")
                        .frame(maxHeight: .infinity)
                } else if controller.mainFilter == .trash {
                    List(records, selection: $trashDetailSelection) { record in
                        trashRow(record).tag(record.id)
                    }
                    .listStyle(.inset).scrollContentBackground(.hidden)
                } else {
                    List(records, selection: $controller.mainSelection) { record in
                        RecordRow(record: record, store: controller.store).tag(record.id)
                            .contextMenu { RecordMenu(record: record, controller: controller) }
                            .onTapGesture(count: 2) {
                                controller.mainSelection = record.id
                                if record.deletedAt == nil, record.kind == .files { controller.openFile(record) }
                            }
                            .onTapGesture { controller.mainSelection = record.id }
                    }.listStyle(.inset).scrollContentBackground(.hidden)
                    // Avoid diffing hundreds of unrelated rows when changing filters.
                    .id(controller.mainFilter)
                }
                StatusArea(controller: controller)
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 430)
        } detail: {
            let inTrash = controller.mainFilter == .trash
            let selected = inTrash ? visibleCheckedTrashIDs : []
            if !selected.isEmpty {
                ContentUnavailableView {
                    Label("已勾选 \(selected.count) 条记录", systemImage: "trash")
                } actions: {
                    trashActions(selected).buttonStyle(.bordered)
                }
            } else if let record = controller.mainRecords.first(where: { $0.id == (inTrash ? trashDetailSelection : controller.mainSelection) }) {
                RecordDetailView(record: record, controller: controller).id(record.id)
            } else {
                ContentUnavailableView {
                    Label("随时取用", systemImage: "square.stack.3d.up")
                } actions: {
                    Button("新建便签") { controller.newNote() }.buttonStyle(.bordered)
                    Button("添加文件") { controller.chooseFiles() }.buttonStyle(.borderless)
                }
            }
        }
        .navigationTitle("ZaFe")
        .onChange(of: controller.mainRecords.map(\.id)) { _, visibleIDs in
            checkedTrashIDs.formIntersection(visibleIDs)
        }
        .onChange(of: controller.mainFilter) { _, _ in
            checkedTrashIDs.removeAll()
            trashDetailSelection = nil
        }
        .confirmationDialog("彻底删除 \(pendingTrashDeletion.count) 条记录？此操作无法恢复。",
                            isPresented: Binding(get: { !pendingTrashDeletion.isEmpty },
                                                 set: { if !$0 { pendingTrashDeletion.removeAll() } }),
                            titleVisibility: .visible, presenting: pendingTrashDeletion) { ids in
            Button("彻底删除", role: .destructive) { controller.store.permanentlyDeleteTrashed(ids) }
        }
        .toolbar {
            ToolbarItemGroup {
                AddFilesMenu(controller: controller)
                Button { controller.newNote() } label: { Label("新建便签", systemImage: "square.and.pencil") }
                    .help("新建便签 ⌘N")
            }
        }
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 10).stroke(.tint, lineWidth: 3).padding(6).allowsHitTesting(false) } }
        .fileDropDestination(controller: controller, isTargeted: $dropTargeted)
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
                        Button { _ = controller.clipboard.copy(record) } label: { Image(systemName: "doc.on.doc") }
                            .help("复制").accessibilityLabel("复制")
                            .modifier(PanelHover())
                    }
                    Button(role: .destructive) { controller.store.delete(record) } label: { Image(systemName: "trash") }
                        .help("删除").accessibilityLabel("删除")
                        .modifier(PanelHover())
                }
            }.buttonStyle(.borderless).padding(.horizontal, 24).padding(.vertical, 17)
            Divider()
            if let deletedAt = record.deletedAt {
                HStack {
                    Image(systemName: "clock")
                    Text("保留至 \(deletedAt.addingTimeInterval(7 * 86_400).formatted(date: .abbreviated, time: .omitted))")
                    Spacer()
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.top, 14)
            }
            detailContent.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            HStack {
                Text(record.touchedAt, format: .dateTime.year().month().day().hour().minute())
                Spacer()
                if record.kind == .note || record.kind == .text { Text("\(record.body.count) 字") }
            }.font(.system(size: 10)).foregroundStyle(.tertiary).padding(.horizontal, 24).padding(.vertical, 12)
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
            if let url = controller.store.imageURL(for: record), let image = NSImage(contentsOf: url) {
                VStack {
                    Spacer()
                    Image(nsImage: image).resizable().scaledToFit().padding(24).accessibilityLabel("已保存的图片")
                    Spacer()
                    Text(record.subtitle).font(.caption).foregroundStyle(.secondary).padding(.bottom, 16)
                }
            } else { ContentUnavailableView("找不到图片", systemImage: "photo.badge.exclamationmark") }
        case .files:
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(record.references) { reference in fileCard(reference) }
                    if record.deletedAt == nil {
                        HStack(spacing: 12) {
                            Button("打开", systemImage: "arrow.up.forward.app") { controller.openFile(record) }
                                .buttonStyle(.borderedProminent).tint(.primary)
                            Button("快速查看", systemImage: "eye") { controller.preview(record) }.buttonStyle(.bordered)
                        }
                        HStack(spacing: 16) {
                            Button("Finder 定位") { controller.revealFile(record) }
                            Button("复制路径") { _ = controller.clipboard.copy(record, pathsOnly: true) }
                        }.buttonStyle(.link).font(.caption)
                    }
                }.padding(28).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func fileCard(_ reference: FileReference) -> some View {
        let available = controller.store.fileIsAvailable(reference)
        return VStack(alignment: .leading, spacing: 12) {
            Image(systemName: reference.isDirectory ? "folder.fill" : "doc.fill")
                .font(.system(size: 48, weight: .light)).foregroundStyle(.secondary).padding(.vertical, 10)
            Text(reference.name).font(.system(size: 21, weight: .semibold)).textSelection(.enabled)
            Text(reference.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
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
