import SwiftUI

@MainActor
protocol QuickPanelHost: AnyObject {
    var panel: QuickPanel { get }
    var isPresented: Bool { get }
    var isEditingText: Bool { get }
    func show()
    func hide()
    func close()
    func flushPendingNote()
    func flushForTermination() async -> Bool
    func withHoveredRecord(_ action: @escaping @MainActor (AppController, LibraryRecord) -> Void)
}

@MainActor @Observable
final class NativeQuickPanelController: QuickPanelHost, NoteDetailHost, QuickSearchHost {
    let controller: AppController
    let recordMenu = RecordMenu()
    let panel: QuickPanel
    var isPresented: Bool { panel.isVisible }
    var isEditingText: Bool { false } // AppController checks the native first responder.
    var searchFocused = false
    var searchTooLong = false
    @ObservationIgnored weak var searchField: QuickInput.Field?
    @ObservationIgnored weak var titleField: QuickInput.Field?
    @ObservationIgnored weak var editor: NoteTextView?
    var hovered: UUID?
    var keyboardID: UUID?
    @ObservationIgnored weak var listScroll: NSScrollView?
    private var anchor: (id: UUID, next: UUID?, previous: UUID?, offset: CGFloat)?
    private var previousQuery = ""
    private var previousFilter = LibraryFilter.all
    private(set) var rows: [LibraryRecord] = []
    private var observation: ViewObservation?

    init(controller: AppController, panel: QuickPanel) {
        self.controller = controller
        self.panel = panel
    }

    func install() {
        let controller = self.controller
        let host = QuickHostingView(rootView: NativeQuickPanel(model: self))
        host.sizingOptions = []
        host.themeProvider = { controller.settings.workspaceTheme }
        host.registerForDraggedTypes([.fileURL])
        panel.contentView = host
        observation = ViewObservation(read: { [weak controller] in
            guard let controller else { return }
            _ = controller.quickQuery
            _ = controller.quickFilter
            _ = controller.quickDetailID
            _ = controller.store.revision
            _ = controller.store.records
        }, onChange: { [weak self] in
            guard let self, isPresented else { return }
            refresh()
        })
        observation?.start()
    }

    private var stride: CGFloat {
        let metrics = WorkspacePanelStyle(theme: controller.settings.workspaceTheme, scheme: .light, reduceTransparency: false, isQuickPanel: true).metrics
        return metrics.height + metrics.gap
    }

    func rememberPosition() {
        guard let scroll = listScroll, controller.quickDetailID == nil else { return }
        let y = max(0, scroll.contentView.bounds.minY)
        let index = Int(y / stride)
        guard rows.indices.contains(index) else { return }
        anchor = (rows[index].id, rows.indices.contains(index + 1) ? rows[index + 1].id : nil,
                  index > 0 ? rows[index - 1].id : nil, y - CGFloat(index) * stride)
    }

    func refresh() {
        if controller.quickDetailID != nil {
            hovered = nil
            if controller.quickDetail != nil { return }
            controller.closeQuickDetail()
        }
        rows = controller.quickRecords
        if previousQuery != controller.quickQuery || previousFilter != controller.quickFilter {
            previousQuery = controller.quickQuery
            previousFilter = controller.quickFilter
            hovered = nil
            if let scroll = listScroll {
                let clip = scroll.contentView
                clip.scroll(to: .zero)
                scroll.reflectScrolledClipView(clip)
            }
        } else if let anchor, let scroll = listScroll {
            let index = [anchor.id, anchor.next, anchor.previous].compactMap { $0 }
                .lazy.compactMap { id in self.rows.firstIndex { $0.id == id } }.first
            if let index {
                panel.contentView?.layoutSubtreeIfNeeded()
                let clip = scroll.contentView
                let point = NSPoint(x: 0, y: CGFloat(index) * stride + anchor.offset)
                clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: point, size: clip.bounds.size)).origin)
                scroll.reflectScrolledClipView(clip)
            }
        }
        anchor = nil
        if let keyboardID, !rows.contains(where: { $0.id == keyboardID }) { self.keyboardID = nil }
    }

    func show() {
        hovered = nil
        keyboardID = nil
        refresh()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(nil)
    }

    func hide() {
        panel.orderOut(nil)
        controller.showingWelcome = false
    }
    func close() {
        observation = nil
        hide()
        panel.contentView = nil
    }
    func finishEditing() -> Bool {
        guard commitDraft(in: panel) else { return false }
        return controller.store.flush()
    }

    func flushPendingNote() { panel.makeFirstResponder(nil) }
    func flushForTermination() async -> Bool { finishEditing() }

    func withHoveredRecord(_ action: @escaping @MainActor (AppController, LibraryRecord) -> Void) {
        guard let id = hovered ?? keyboardID, let record = active(id),
              record.matches(controller.quickQuery, filter: controller.quickFilter) else { return }
        action(controller, record)
    }

    var currentQuery: String { controller.quickQuery }
    func performSearch(_ query: String) { search(query) }

    func setFilter(_ filter: LibraryFilter) {
        controller.quickFilter = filter
        keyboardID = nil
        controller.quickSelection = nil
    }

    func search(_ query: String) {
        searchTooLong = query.utf8.count > 2_000
        guard !searchTooLong else { return }
        controller.quickQuery = query
        keyboardID = nil
        controller.quickSelection = nil
    }
}

struct NativeQuickPanel: View {
    let model: NativeQuickPanelController
    private var controller: AppController { model.controller }
    private var theme: WorkspaceTheme { controller.settings.workspaceTheme }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var style: WorkspacePanelStyle {
        WorkspacePanelStyle(theme: theme, scheme: scheme, reduceTransparency: reduceTransparency, isQuickPanel: true)
    }

    var body: some View {
        let detail = controller.quickDetail
        VStack(spacing: 0) {
            if controller.showingWelcome {
                QuickWelcome(controller: controller)
                    .transition(reduceMotion ? .identity : .offset(x: -16).combined(with: .opacity))
            } else {
                panelContent(detail: detail)
                    .transition(reduceMotion ? .identity : .offset(x: 16).combined(with: .opacity))
            }
            if !controller.showingWelcome && controller.clipboard.state != .running {
                ClipboardStatus(clipboard: controller.clipboard)
            }
            if let notice = controller.store.notice(for: .quick), notice.level != .success {
                WorkspaceFeedback(controller: controller, notice: notice).padding(6)
            }
            if !controller.showingWelcome { footer }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: controller.showingWelcome)
        .font(.system(size: 13)).foregroundStyle(style.ink)
        .background(theme.canvas, in: RoundedRectangle(cornerRadius: 14))
        .padding(style.edge)
        .foldShell(theme, glass: controller.settings.liquidGlassEnabled && !reduceTransparency)
        .clipShape(RoundedRectangle(cornerRadius: theme.panelRadius))
        .workspaceTheme(theme)
        .ignoresSafeArea()
        .alert(controller.pendingDeletion?.title ?? "删除记录？", isPresented: Binding(
            get: { controller.pendingDeletion?.origin == .quickPanel },
            set: { if !$0, controller.pendingDeletion?.origin == .quickPanel { controller.pendingDeletion = nil } }
        ), presenting: controller.pendingDeletion) { request in
            Button(request.confirmTitle, role: .destructive) {
                guard controller.pendingDeletion?.id == request.id else { return }
                controller.confirmPendingDeletion()
            }
            Button("取消", role: .cancel) {}
        } message: { request in Text(request.message) }
    }

    @ViewBuilder private func panelContent(detail: LibraryRecord?) -> some View {
        header
        ZStack {
            // Keep the scroll view mounted, including its fractional row offset.
            list.opacity(detail == nil ? 1 : 0)
                .offset(x: detail == nil || reduceMotion ? 0 : -16)
                .allowsHitTesting(detail == nil)
                .accessibilityHidden(detail != nil).disabled(detail != nil)
            if let detail {
                RecordDetailView(record: detail, controller: controller, origin: .quickPanel, inputHost: model)
                    .id(detail.id)
                    .transition(reduceMotion ? .identity : .offset(x: 16).combined(with: .opacity))
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: detail != nil)
    }

    private var header: some View {
        HStack(spacing: 11) {
            let detail = controller.quickDetail != nil
            HStack(spacing: 9) {
                FoldIcon(detail ? "note.text" : "bolt", size: 21)
                Text(detail ? "记录详情" : "快捷面板").font(theme.titleFont(18))
            }
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 48)
                .contentShape(Rectangle()).gesture(WindowDragGesture())
            if detail {
                style.tool("chevron.left", label: "返回列表", action: controller.closeQuickDetail)
            }
            style.tool(controller.isPinned ? "pin.fill" : "pin", label: controller.isPinned ? "取消置顶" : "置顶", selected: controller.isPinned) { controller.isPinned.toggle() }
            style.tool("rectangle.split.3x1", label: "打开内容库", action: controller.showManager)
        }
        .foregroundStyle(style.ink)
        .padding(.horizontal, 18).frame(height: 60)
    }

    private var list: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                style.search(controller.quickFilter.searchPrompt, query: Binding(get: { controller.quickQuery }, set: model.search), host: model)
                style.categories(LibraryFilter.quickFilters, selection: Binding(get: { controller.quickFilter }, set: model.setFilter))
            }
            .padding(.horizontal, PanelScrollStyling.columnInset).padding(.top, 11)
            .frame(height: style.metrics.top - 52 - 2 * style.edge, alignment: .top)
            ScrollViewReader { proxy in
                PanelScrollView {
                    LazyVStack(spacing: style.metrics.gap) {
                        if model.rows.isEmpty {
                            if controller.quickQuery.isEmpty {
                                style.message("暂无记录", symbol: "square.stack.3d.up").padding(.top, 28)
                            } else {
                                style.emptySearch(scoped: controller.quickFilter != .all, searchAll: {
                                    model.setFilter(.all)
                                }, clear: { model.search("") }).padding(.top, 28)
                            }
                        }
                        ForEach(model.rows, id: \.id) { record in
                            NativeQuickRow(model: model, record: record, style: style)
                                .padding(.leading, -PanelScrollStyling.rowLeadingInset)
                        }
                    }
                }
                .onChange(of: model.keyboardID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let notice = controller.store.toast(for: .quick) {
                WorkspaceFeedback(controller: controller, notice: notice)
            } else if controller.quickDetail == nil {
                Group {
                    let count = Text("\(model.rows.count) 条记录")
                    if model.keyboardID != nil {
                        ViewThatFits(in: .horizontal) {
                            Text("↵  查看详情　 ⌘ C  复制")
                            count
                        }
                    } else {
                        count
                    }
                }.font(.system(size: 12)).foregroundStyle(style.muted)
                if let progress = controller.store.imageOCR.progressLabel {
                    Button(progress) { controller.showSettings(imageOCR: true) }
                        .font(.caption).buttonStyle(.plain)
                }
            }
            Spacer()
            style.tool("plus", label: "添加文件") { controller.chooseFiles(origin: .quickPanel) }
            style.tool("note.text", label: "新建便签") { controller.newNote() }
            style.tool("gear", label: "设置") { controller.showSettings() }
        }
        .padding(.horizontal, 13).frame(height: 45)
        .background(style.chrome)
        .overlay(alignment: .top) { style.separator.frame(height: 1) }
    }
}

private struct NativeQuickRow: View {
    let model: NativeQuickPanelController
    let record: LibraryRecord
    let style: WorkspacePanelStyle
    @State private var thumbnail: CGImage?
    @State private var copyHover = false
    @State private var copyPressed = false

    var body: some View {
        let controller = model.controller
        let hit = record.kind == .image ? ImageOCRHit.make(record, query: controller.quickQuery, selected: false, index: 0) : nil
        style.recordRow(record, summary: controller.store.listSummary(for: record), hit: hit,
                        selected: model.keyboardID == record.id, hovered: model.hovered == record.id,
                        copyHovered: copyHover || copyPressed, copyPressed: copyPressed,
                        copied: controller.copiedRecordID == record.id && controller.copyOrigin == .quickPanel, thumbnail: thumbnail)
            .overlay(QuickRowTarget(model: model, id: record.id, copyHover: $copyHover, copyPressed: $copyPressed))
            .onHover { inside in
                if inside { model.hovered = record.id }
                else {
                    copyHover = false
                    if model.hovered == record.id { model.hovered = nil }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.open(record.id) }
            .accessibilityAction(named: record.kind == .note ? "复制正文" : "复制") { model.copy(record.id) }
            .task(id: record.imageName) {
                thumbnail = nil
                guard let name = record.imageName, let url = controller.store.imageURL(for: record) else { return }
                let image = await RecordImageCache.shared.image(name: name, url: url, maximumPixelSize: 96)
                if !Task.isCancelled, record.imageName == name { thumbnail = image?.image }
            }
    }
}

private struct QuickWelcome: View {
    let controller: AppController
    @State private var skippedAccess = false
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let access = controller.clipboard.state
        let needsAccess = access != .running && !skippedAccess
        return VStack(spacing: 24) {
            FoldBrand().gesture(WindowDragGesture())
            if needsAccess {
                VStack(spacing: 12) {
                    Text("开启剪贴板记录").font(theme.titleFont(22))
                    Text("开启后，本机会保存当前和之后复制的内容。")
                    if access == .denied {
                        Text("请在系统设置中允许 ZaFe 访问剪贴板。").foregroundStyle(theme.muted)
                    }
                }
                HStack(spacing: 12) {
                    Button("暂时跳过") { skippedAccess = true }
                        .buttonStyle(WorkspaceControlStyle())
                    Button(access == .denied ? "打开系统设置" : "开启记录") {
                        if access == .denied {
                            ClipboardMonitor.openClipboardSettings()
                        } else {
                            controller.clipboard.resumeByUser()
                        }
                    }
                    .buttonStyle(WorkspaceControlStyle(primary: true))
                }
            } else {
                VStack(spacing: 12) {
                    Text(access == .running ? "剪贴板记录已开启" : "快捷面板").font(theme.titleFont(22))
                    if access == .running { Text("新复制的内容会保存在这台 Mac 上。") }
                }
                if let shortcut = controller.hotKey.registeredShortcut(for: .quickPanel) {
                    VStack(spacing: 8) {
                        Text(shortcut.label).font(theme.titleFont(24))
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(theme.surface, in: FoldShape())
                            .accessibilityLabel("快捷面板快捷键 \(shortcut.label)")
                        Text("按下快捷键打开面板。").foregroundStyle(theme.muted)
                    }
                } else {
                    Text("点击菜单栏的 ZaFe 图标，随时打开面板。").foregroundStyle(theme.muted)
                }
                Button("打开面板") { controller.toggleQuickPanel() }
                    .buttonStyle(WorkspaceControlStyle(primary: true))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: needsAccess)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
