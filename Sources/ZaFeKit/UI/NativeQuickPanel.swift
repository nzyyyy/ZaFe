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
final class NativeQuickPanelController: QuickPanelHost {
    let controller: AppController
    let recordMenu = WebRecordMenu()
    let panel: QuickPanel
    var isPresented: Bool { panel.isVisible }
    var isEditingText: Bool { false } // AppController checks the native first responder.
    @ObservationIgnored weak var titleField: QuickInput.Field?
    @ObservationIgnored weak var editor: NoteTextView?
    var hovered: UUID?
    var keyboardID: UUID?
    private(set) var listReset = 0
    @ObservationIgnored weak var listScroll: NSScrollView?
    private var anchor: (id: UUID, next: UUID?, previous: UUID?, offset: CGFloat)?
    private var previousQuery = ""
    private var previousFilter = LibraryFilter.all
    private(set) var rows: [LibraryRecord] = []
    private var observation: WebObservation?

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
        observation = WebObservation(read: { [weak controller] in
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
        controller.store.beforeNotesDeleted = { [weak self] ids in
            guard let self, let id = controller.quickDetailID, ids.contains(id) else { return true }
            return finishEditing()
        }
    }

    private var stride: CGFloat {
        let metrics = WorkspacePanelStyle(theme: controller.settings.workspaceTheme, scheme: .light, reduceTransparency: false).metrics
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
            listReset &+= 1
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

    func hide() { panel.orderOut(nil) }
    func close() {
        observation = nil
        hide()
        panel.contentView = nil
    }
    func finishEditing() -> Bool {
        if let input = panel.firstResponder as? NSTextView, input.hasMarkedText() {
            input.unmarkText()
        }
        guard panel.makeFirstResponder(nil) else { return false }
        if let titleField, titleField.dirty, !titleField.commit() { return false }
        if let editor, editor.hasPendingQuickEdit {
            editor.commitDocument()
            if editor.hasPendingQuickEdit { return false }
        }
        return controller.store.flush()
    }

    func flushPendingNote() { panel.makeFirstResponder(nil) }
    func flushForTermination() async -> Bool { finishEditing() }

    func withHoveredRecord(_ action: @escaping @MainActor (AppController, LibraryRecord) -> Void) {
        guard let id = hovered ?? keyboardID, let record = active(id),
              record.matches(controller.quickQuery, filter: controller.quickFilter) else { return }
        action(controller, record)
    }

    func search(_ query: String) {
        guard query.utf8.count <= 2_000 else { controller.store.notify("搜索内容过长"); return }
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var style: WorkspacePanelStyle {
        WorkspacePanelStyle(theme: theme, scheme: scheme, reduceTransparency: reduceTransparency)
    }

    var body: some View {
        let detail = controller.quickDetail
        VStack(spacing: 0) {
            header
            if controller.isAdjustingPanelAppearance {
                Picker("主题", selection: Binding(get: { theme }, set: controller.changeWorkspaceTheme)) {
                    ForEach(WorkspaceTheme.allCases) { Text($0.title).tag($0) }
                }.frame(width: 170).padding(6)
            }
            ZStack {
                // Keep the scroll view mounted, including its fractional row offset.
                list.opacity(detail == nil ? 1 : 0).allowsHitTesting(detail == nil)
                    .accessibilityHidden(detail != nil).disabled(detail != nil)
                if let detail {
                    RecordDetailView(record: detail, controller: controller, origin: .quickPanel).id(detail.id)
                }
            }
            feedback
            footer
        }
        .font(.system(size: 13)).foregroundStyle(style.ink)
        .padding(style.edge).background(style.glass)
        .overlay(RoundedRectangle(cornerRadius: theme.panelRadius).strokeBorder(style.separator, lineWidth: style.edge).allowsHitTesting(false))
        .clipShape(RoundedRectangle(cornerRadius: theme.panelRadius))
        .workspaceTheme(theme)
        .ignoresSafeArea()
        .alert("彻底删除？此操作无法恢复。", isPresented: Binding(
            get: { controller.pendingDeletion?.origin == .quickPanel },
            set: { if !$0, controller.pendingDeletion?.origin == .quickPanel { controller.pendingDeletion = nil } }
        ), presenting: controller.pendingDeletion) { request in
            Button("彻底删除", role: .destructive) {
                guard controller.pendingDeletion?.id == request.id else { return }
                controller.confirmPendingDeletion()
            }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("普通剪贴板历史删除后无法恢复。") }
    }

    private var header: some View {
        HStack(spacing: 11) {
            let detail = controller.quickDetail != nil
            Label(detail ? "记录详情" : "快捷面板", systemImage: detail ? "note.text" : "bolt").bold()
                .padding(.horizontal, theme == .collage ? 10 : 0).padding(.vertical, 4)
                .background(theme == .collage ? Color(nsColor: WorkspaceTheme.Palette.color(0xdbc2ed)) : .clear)
                .rotationEffect(.degrees(theme == .collage ? -2 : 0))
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 48)
                .contentShape(Rectangle()).gesture(WindowDragGesture())
            if detail {
                style.tool("chevron.left", label: "返回列表", action: controller.closeQuickDetail)
            }
            style.tool("slider.horizontal.3", label: "外观", selected: controller.isAdjustingPanelAppearance, action: controller.toggleQuickPanelAppearance)
            style.tool(controller.isPinned ? "pin.fill" : "pin", label: controller.isPinned ? "取消置顶" : "置顶", selected: controller.isPinned) { controller.isPinned.toggle() }
            style.tool("rectangle.split.3x1", label: "打开内容库", action: controller.showManager)
        }
        .foregroundStyle(theme == .native ? style.ink : theme.chromeInk)
        .padding(.horizontal, 13).frame(height: 52 + style.edge).background(style.chrome)
        .overlay(alignment: .bottom) { style.separator.frame(height: style.edge) }
    }

    private var list: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                style.search("搜索全部记录", query: Binding(get: { controller.quickQuery }, set: model.search), host: model)
                style.categories(LibraryFilter.quickFilters, selection: Binding(get: { controller.quickFilter }, set: {
                    controller.quickFilter = $0
                    model.keyboardID = nil
                    controller.quickSelection = nil
                }))
            }
            .padding(.horizontal, 12).padding(.top, 11)
            .frame(height: style.metrics.top - 52 - 2 * style.edge, alignment: .top)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: style.metrics.gap) {
                        if model.rows.isEmpty {
                            style.message(controller.quickQuery.isEmpty ? "暂无记录" : "没有匹配的记录", symbol: "magnifyingglass")
                                .padding(.top, 28)
                        }
                        ForEach(model.rows, id: \.id) { record in
                            NativeQuickRow(model: model, record: record, style: style)
                        }
                    }.padding(.horizontal, 7)
                }
                .onChange(of: model.keyboardID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
                .onChange(of: model.listReset) {
                    if let first = model.rows.first { proxy.scrollTo(first.id, anchor: .top) }
                }
            }
        }
    }

    @ViewBuilder private var feedback: some View {
        if controller.clipboard.state != .running {
            HStack {
                Text("剪贴板记录已暂停")
                if controller.clipboard.state == .denied {
                    Button("打开系统设置", action: WebRecordActions.openClipboardSettings)
                } else {
                    Button("恢复记录", action: controller.clipboard.resumeByUser)
                }
            }.padding(5)
        }
        if let notice = controller.store.notice {
            HStack {
                Text(notice.message).lineLimit(2).help(notice.message)
                Spacer()
                if let action = notice.action {
                    Button(action == .retrySave ? "重试保存" : "重新定位") { model.retry(notice) }
                }
                Button("关闭提示", systemImage: "xmark") {
                    if controller.store.notice?.id == notice.id { controller.store.clearNotice() }
                }.labelStyle(.iconOnly)
            }.font(.caption).padding(8).background(style.control)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if controller.quickDetail == nil {
                Text("\(controller.quickQuery.isEmpty ? "" : "找到 ")\(model.rows.count) 项").font(.system(size: 11)).foregroundStyle(style.muted)
                if controller.store.imageOCR.pending > 0 {
                    Button("识别中 \(controller.store.imageOCR.pending)") { controller.showSettings(imageOCR: true) }
                        .font(.caption).buttonStyle(.plain)
                }
            }
            Spacer()
            style.tool("plus", label: "添加文件", plain: true) { controller.chooseFiles(origin: .quickPanel) }
            style.tool("note.text", label: "新建便签", plain: true) { controller.newNote() }
            style.tool("gearshape", label: "设置", plain: true) { controller.showSettings() }
        }
        .padding(.horizontal, 13).frame(height: 45)
        .background(theme == .native ? style.chrome : theme.surface)
        .overlay(alignment: .top) { style.separator.frame(height: 1) }
    }
}

private struct NativeQuickRow: View {
    let model: NativeQuickPanelController
    let record: LibraryRecord
    let style: WorkspacePanelStyle
    @State private var thumbnail: CGImage?
    @State private var copyHover = false

    var body: some View {
        let controller = model.controller
        let hit = record.kind == .image ? ImageOCRHit.make(record, query: controller.quickQuery, selected: false, index: 0) : nil
        style.recordRow(record, summary: controller.store.listSummary(for: record), hit: hit,
                        selected: model.keyboardID == record.id, hovered: model.hovered == record.id,
                        copyHovered: copyHover, copied: controller.copiedRecordID == record.id, thumbnail: thumbnail, onCopyHover: { copyHover = $0 })
            .overlay(QuickRowTarget(model: model, id: record.id, inset: style.metrics.height == 50 ? 7 : 8))
            .onHover { inside in
                if inside { model.hovered = record.id }
                else if model.hovered == record.id { model.hovered = nil }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.open(record.id) }
            .accessibilityAction(named: "复制") { model.copy(record.id) }
            .task(id: record.imageName) {
                thumbnail = nil
                guard let name = record.imageName, let url = controller.store.imageURL(for: record) else { return }
                let image = await RecordImageCache.shared.image(name: name, url: url, maximumPixelSize: 96)
                if !Task.isCancelled, record.imageName == name { thumbnail = image?.image }
            }
    }
}
