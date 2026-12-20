import AppKit
import SwiftUI

private extension NSWindow {
    func clearAutomaticLibraryFocus() {
        // SwiftUI may select its first control after the window becomes key.
        DispatchQueue.main.async { [weak self] in
            guard let self, attachedSheet == nil, let responder = firstResponder as? NSView,
                  !(responder is NSTextView), !(responder is NSTextField) else { return }
            makeFirstResponder(nil)
        }
    }
}

private struct ScopePopoverFocus: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.clearAutomaticLibraryFocus()
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}

private final class LibraryWindow: NSWindow {
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        if let host = delegate as? NativeLibraryController {
            host.searchFocused = host.searchField?.currentEditor() != nil
        }
        return accepted
    }

    override func sendEvent(_ event: NSEvent) {
        (delegate as? NativeLibraryController)?.dismissSearchIfNeeded(event)
        super.sendEvent(event)
    }
}

/// 内容库的原生宿主：管理窗口、观察资料库状态并执行内容库动作。
@MainActor @Observable
final class NativeLibraryController: NSObject, LibraryWindowHost, NSWindowDelegate, NoteDetailHost, QuickSearchHost {
    let controller: AppController
    let recordMenu = RecordMenu()
    let window: NSWindow

    private(set) var rows: [LibraryRecord] = []
    private(set) var counts: [LibraryFilter: Int] = [:]
    var hovered: UUID?
    private(set) var keyboardTarget: UUID?
    @ObservationIgnored private var lastRevision = -1
    @ObservationIgnored private var lastOptions = LibraryOptions()
    var trashSelection: UUID?
    var checkedTrashIDs = Set<UUID>()
    var pendingPurge: Set<UUID>?
    var searchFocused = false
    @ObservationIgnored weak var searchField: QuickInput.Field?
    @ObservationIgnored weak var titleField: QuickInput.Field?
    @ObservationIgnored weak var editor: NoteTextView?
    @ObservationIgnored weak var listScroll: NSScrollView?
    private var previousQuery = ""
    private var previousFilter = LibraryFilter.all
    private var observation: ViewObservation?

    static let railGroups: [(label: String?, filters: [LibraryFilter])] = [
        (nil, [.all, .favorites]),
        ("内容类型", [.text, .images, .files, .notes]),
        (nil, [.trash]),
    ]

    init(controller: AppController) {
        self.controller = controller
        window = LibraryWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1110, height: 594),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "ZaFe"
        window.configureFoldTitlebar()
        window.isMovableByWindowBackground = true
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.minSize = NSSize(width: 900, height: 520)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.nextResponder = controller
        applyTheme(controller.settings.workspaceTheme)
        window.center()
        install()
    }

    private func install() {
        let host = LibraryHostingView(rootView: NativeLibraryView(model: self))
        host.sizingOptions = []
        host.themeProvider = { [weak controller] in controller?.settings.workspaceTheme ?? .native }
        host.registerForDraggedTypes([.fileURL])
        window.contentView = host
        observation = ViewObservation(read: { [weak self] in
            guard let self else { return }
            _ = controller.store.records
            _ = controller.store.revision
            _ = controller.mainFilter
            _ = controller.mainOptions
            _ = controller.mainQuery
        }, onChange: { [weak self] in
            guard let self, window.isVisible else { return }
            refresh()
        })
        observation?.start()
    }

    // MARK: - LibraryWindowHost

    var isEditingText: Bool { false } // AppController checks the native first responder.
    var currentQuery: String { controller.mainQuery }

    func show(onPresented: ((Bool) -> Void)? = nil) {
        guard !controller.captureTools.isSelecting else { onPresented?(false); return }
        refresh()
        WindowCoordinator.bringForward(window)
        window.makeFirstResponder(nil)
        onPresented?(window.isVisible)
    }

    func close() {
        observation = nil
        window.delegate = nil
        window.contentView = nil
        window.close()
    }

    func applyTheme(_ theme: WorkspaceTheme) {
        theme.applyShell(to: window, glass: controller.settings.liquidGlassEnabled)
    }

    func flushForTermination() async -> Bool { finishEditing() }

    // MARK: - Window delegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard finishEditing() else { return false }
        sender.makeFirstResponder(nil)
        return controller.store.flush()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        window.clearAutomaticLibraryFocus()
    }

    func windowDidResignKey(_ notification: Notification) {
        _ = finishEditing()
    }

    func finishEditing() -> Bool {
        guard commitDraft(in: window) else { return false }
        return controller.store.flush()
    }

    // MARK: - State

    var currentFilter: LibraryFilter { controller.mainFilter ?? .all }
    var options: LibraryOptions { controller.mainOptions }

    var selectedID: UUID? {
        currentFilter == .trash ? trashSelection ?? rows.first?.id : controller.mainSelection
    }

    var selectedRecord: LibraryRecord? {
        guard let id = selectedID else { return nil }
        return rows.first { $0.id == id }
    }

    var multiIDs: Set<UUID> {
        if currentFilter == .trash { return checkedTrashIDs }
        return controller.mainSelectedIDs.count > 1 ? controller.mainSelectedIDs : []
    }

    var allTrashChecked: Bool {
        !rows.isEmpty && rows.allSatisfy { checkedTrashIDs.contains($0.id) }
    }

    var hasScope: Bool { options.source != .all || options.favoritesOnly }

    static func filterLabel(_ filter: LibraryFilter) -> String {
        switch filter {
        case .all: "全部记录"
        case .favorites: "我的收藏"
        default: filter.label
        }
    }

    var searchPrompt: String {
        switch currentFilter {
        case .all: "搜索全部记录"
        case .favorites: "搜索收藏"
        case .text: "搜索文本"
        case .images: "搜索图片名称、大小或图中文字"
        case .files: "搜索文件名或路径"
        case .notes: "搜索便签"
        case .trash: "搜索最近删除"
        }
    }

    func count(for filter: LibraryFilter) -> Int { counts[filter] ?? 0 }

    func record(_ id: UUID) -> LibraryRecord? {
        controller.store.records.first { $0.id == id }
    }

    func active(_ id: UUID) -> LibraryRecord? {
        record(id).flatMap { $0.deletedAt == nil ? $0 : nil }
    }

    func refresh() {
        let filter = currentFilter
        let changedScope = previousQuery != controller.mainQuery || previousFilter != filter || lastOptions != options
        guard changedScope || lastRevision != controller.store.revision else { return }
        let next = controller.mainRecords
        if hasDraft, let id = controller.mainSelection, !next.contains(where: { $0.id == id }) {
            guard finishEditing() else { return }
        }
        lastRevision = controller.store.revision
        lastOptions = options
        rows = next
        if filter == .trash {
            let visible = Set(rows.map(\.id))
            checkedTrashIDs.formIntersection(visible)
            if trashSelection.map(visible.contains) != true { trashSelection = rows.first?.id }
        } else {
            controller.selection.reconcile(visible: rows)
        }
        counts = Self.filterCounts(store: controller.store, query: controller.mainQuery, options: options)
        if changedScope {
            keyboardTarget = nil
            previousQuery = controller.mainQuery
            previousFilter = filter
            hovered = nil
            if let scroll = listScroll {
                let clip = scroll.contentView
                clip.scroll(to: .zero)
                scroll.reflectScrolledClipView(clip)
            }
        }
    }

    private static func filterCounts(store: LibraryStore, query: String, options: LibraryOptions) -> [LibraryFilter: Int] {
        var result: [LibraryFilter: Int] = [:]
        for record in store.searchCandidates(query) {
            if record.deletedAt != nil {
                result[.trash, default: 0] += 1
                continue
            }
            guard record.matches("", filter: .all, options: options) else { continue }
            result[.all, default: 0] += 1
            switch record.kind {
            case .text: result[.text, default: 0] += 1
            case .image: result[.images, default: 0] += 1
            case .files: result[.files, default: 0] += 1
            case .note: result[.notes, default: 0] += 1
            }
            if record.isFavorite { result[.favorites, default: 0] += 1 }
        }
        return result
    }

    // MARK: - Search, filters and selection

    func performSearch(_ query: String) { search(query) }

    func search(_ query: String) {
        guard query.utf8.count <= 2_000 else { controller.store.notify("搜索内容过长"); return }
        guard controller.finishLibraryDraft(), controller.store.flush() else { return }
        controller.mainQuery = query
        refresh()
    }

    @discardableResult
    func setFilter(_ filter: LibraryFilter, source: LibraryOptions.Source? = nil, favoritesOnly: Bool? = nil) -> Bool {
        guard controller.finishLibraryDraft(), controller.store.flush() else { return false }
        var options = controller.mainOptions
        if let source, let favoritesOnly { options = LibraryOptions(source: source, favoritesOnly: favoritesOnly) }
        if filter == .trash { options = .init() }
        controller.mainOptions = options
        controller.mainFilter = filter
        trashSelection = filter == .trash && previousFilter == .trash ? rows.first?.id : nil
        checkedTrashIDs.removeAll()
        refresh()
        return true
    }

    @discardableResult
    func applyScope(_ options: LibraryOptions) -> Bool {
        guard controller.finishLibraryDraft(), controller.store.flush() else { return false }
        controller.mainOptions = options
        refresh()
        return true
    }

    func select(_ id: UUID, shift: Bool = false, command: Bool = false) {
        guard finishEditing() else { return }
        refresh()
        keyboardTarget = nil
        if currentFilter == .trash {
            trashSelection = id
            return
        }
        controller.selection.select(id, extending: shift, toggling: command, visible: rows) { id in
            rows.contains { $0.id == id }
        }
    }

    func toggleTrashCheck(_ id: UUID, checked: Bool) {
        if checked { checkedTrashIDs.insert(id) } else { checkedTrashIDs.remove(id) }
    }

    func toggleTrashAll(_ all: Bool) {
        checkedTrashIDs = all ? Set(rows.map(\.id)) : []
    }

    // MARK: - Actions

    func copy(_ id: UUID) {
        guard let record = active(id) else { return }
        _ = controller.copy(record)
    }

    func copySelected() {
        guard let id = selectedID, let record = active(id) else { return }
        _ = controller.copy(record)
    }

    func toggleFavorite(_ ids: Set<UUID>) {
        guard controller.finishLibraryDraft() else { return }
        defer { refresh() }
        if ids.count == 1, let id = ids.first, let record = active(id) {
            controller.store.setFavorite(record, !record.isFavorite)
            return
        }
        let targets = controller.store.records.filter { ids.contains($0.id) && $0.deletedAt == nil }
        guard !targets.isEmpty else { return }
        controller.store.setFavorite(Set(targets.map(\.id)), !targets.allSatisfy(\.isFavorite))
    }

    func bulkFavorite() { toggleFavorite(multiIDs) }

    func delete(_ ids: Set<UUID>) {
        guard finishEditing() else { return }
        let targets = controller.store.records.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        if currentFilter == .trash || targets.allSatisfy({ $0.deletedAt != nil }) {
            let trashed = Set(targets.filter { $0.deletedAt != nil }.map(\.id))
            guard !trashed.isEmpty else { return }
            pendingPurge = trashed
        } else {
            controller.requestDeletion(of: targets.filter { $0.deletedAt == nil }, origin: .manager)
        }
    }

    func confirmPendingDeletion() {
        controller.confirmPendingDeletion()
        if currentFilter == .trash {
            trashSelection = controller.mainRecords.first?.id
        } else {
            controller.reconcileMainSelection()
        }
        refresh()
    }

    func confirmPurge() {
        guard let ids = pendingPurge else { return }
        pendingPurge = nil
        controller.store.permanentlyDeleteTrashed(ids)
        checkedTrashIDs.subtract(ids)
        if let trashSelection, ids.contains(trashSelection) {
            self.trashSelection = controller.mainRecords.first?.id
        }
        controller.reconcileMainSelection()
        refresh()
    }

    func restore(_ ids: Set<UUID>) {
        controller.store.restore(ids)
        checkedTrashIDs.subtract(ids)
        if let trashSelection, ids.contains(trashSelection) {
            self.trashSelection = controller.mainRecords.first?.id
        }
        controller.reconcileMainSelection()
        refresh()
    }

    func bulkDelete() { delete(multiIDs) }
    func bulkRestore() { restore(multiIDs) }

    func retry(_ notice: LibraryNotice) {
        guard controller.store.notice?.id == notice.id else { return }
        switch notice.action {
        case .retrySave:
            if controller.retryNativeDrafts(), controller.store.notice?.id == notice.id { controller.store.clearNotice() }
        case let .relocate(id, referenceID):
            guard let record = active(id), let reference = record.references.first(where: { $0.id == referenceID }) else { return }
            controller.relocate(record, reference: reference)
        case nil: break
        }
    }

    func perform(_ command: RecordMenu.Command, id: UUID) {
        guard let record = record(id) else { return }
        switch command {
        case .restore: restore([id])
        case .delete: delete([id])
        case .copy: _ = controller.copy(record)
        case .preview: controller.preview(record, origin: .manager)
        case .pin:
            do { try controller.pinRecord(record) }
            catch { controller.store.report(error, record: record) }
        case .star: toggleFavorite([id])
        case .convert: controller.convertToNote(record, origin: .manager)
        case .save: controller.saveImage(record, origin: .manager)
        case .index:
            if record.kind == .image, record.deletedAt == nil { controller.store.imageOCR.enqueue(id, source: .manual) }
        case .open: controller.openFile(record)
        case .reveal: controller.revealFile(record)
        case .path: _ = controller.copy(record, pathsOnly: true)
        case .edit: if finishEditing() { controller.openNoteEditor(record) }
        case .desktop: if finishEditing() { controller.showDesktopNote(record) }
        }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if !event.isARepeat { copySelected() }
            return true
        }
        guard modifiers.subtracting(.shift).isEmpty else { return false }
        switch event.keyCode {
        case 125, 126:
            guard !rows.isEmpty else { return false }
            guard controller.finishLibraryDraft() else { return true }
            let current = rows.firstIndex { $0.id == selectedID }
            let delta = event.keyCode == 125 ? 1 : -1
            let target = max(0, min(rows.count - 1, (current ?? (delta > 0 ? -1 : rows.count)) + delta))
            let id = rows[target].id
            if currentFilter == .trash {
                trashSelection = id
            } else {
                controller.selection.select(id, extending: modifiers.contains(.shift), visible: rows) { _ in true }
            }
            keyboardTarget = id
            return true
        case 36, 76:
            guard selectedID != nil, active(selectedID ?? UUID()) != nil else { return false }
            if !event.isARepeat { copySelected() }
            return true
        default: return false
        }
    }

}

// MARK: - View

struct NativeLibraryView: View {
    let model: NativeLibraryController
    @State private var showScope = false
    @State private var draftSource: LibraryOptions.Source = .all
    @State private var draftFavorites = false

    private var controller: AppController { model.controller }
    private var theme: WorkspaceTheme { controller.settings.workspaceTheme }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var style: WorkspacePanelStyle {
        WorkspacePanelStyle(theme: theme, scheme: scheme, reduceTransparency: reduceTransparency)
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let visible = controller.settings.sidebarVisible
                let remaining = proxy.size.width - (visible ? 191 : 14)
                HStack(spacing: 0) {
                    if visible { rail.frame(width: 184) }
                    HStack(spacing: 0) {
                        listPane(collapsed: !visible)
                            .frame(width: max(285, remaining * (visible ? 0.32 : 0.36)))
                            .overlay(alignment: .trailing) { divider }
                        detailPane.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 15))
                    .padding([.vertical, .trailing], 7).padding(.leading, visible ? 0 : 7)
                }
            }
            if controller.clipboard.state != .running || controller.store.notice != nil { statusBar }
        }
        .font(.system(size: 13)).foregroundStyle(style.ink)
        .foldShell(theme, glass: controller.settings.liquidGlassEnabled && !reduceTransparency)
        .workspaceTheme(theme)
        .ignoresSafeArea()
        .alert("确认删除所选记录？", isPresented: Binding(
            get: { controller.pendingDeletion?.origin == .manager },
            set: { if !$0, controller.pendingDeletion?.origin == .manager { controller.pendingDeletion = nil } }
        ), presenting: controller.pendingDeletion) { request in
            Button(request.confirmTitle, role: .destructive) {
                guard controller.pendingDeletion?.id == request.id else { return }
                model.confirmPendingDeletion()
            }
            Button("取消", role: .cancel) {}
        } message: { request in
            Text(request.message)
        }
    }

    private var divider: some View {
        Rectangle().fill(style.line).frame(width: 1).allowsHitTesting(false)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button { controller.setSidebarVisible(!controller.settings.sidebarVisible) } label: {
                FoldIcon("sidebar.left")
            }
            .buttonStyle(WorkspaceControlStyle())
            .keyboardShortcut("s", modifiers: [.control, .command])
            .help(controller.settings.sidebarVisible ? "收起边栏" : "展开边栏")
            .accessibilityLabel("切换边栏")
            Text(NativeLibraryController.filterLabel(model.currentFilter))
                .font(theme.titleFont(18)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle()).gesture(WindowDragGesture())
            if !controller.settings.sidebarVisible {
                style.tool("gearshape", label: "设置") { controller.showSettings() }
            }
            style.tool("plus", label: "新建便签") { controller.newNote(origin: .manager) }
        }
        // When collapsed the first list control must clear the zoom button.
        .padding(.leading, controller.settings.sidebarVisible ? 16 : 92)
        .padding(.trailing, 16).frame(height: 61)
        .alert("彻底删除？此操作无法恢复。", isPresented: Binding(
            get: { model.pendingPurge != nil },
            set: { if !$0 { model.pendingPurge = nil } }
        )) {
            Button("彻底删除", role: .destructive) { model.confirmPurge() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(purgeMessage)
        }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 4) {
            FoldBrand().padding(.leading, 19).padding(.top, FoldBrand.topInset)
                .padding(.bottom, 18)
                .gesture(WindowDragGesture())
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(NativeLibraryController.railGroups.enumerated()), id: \.offset) { _, group in
                        if let label = group.label {
                            Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(style.muted)
                                .padding(.horizontal, 12).padding(.top, 17).padding(.bottom, 6)
                        } else if group.filters.first == .trash {
                            WorkspaceDivider().padding(.vertical, 12)
                        }
                        ForEach(group.filters) { filter in
                            let selected = filter == model.currentFilter
                            Button { model.setFilter(filter) } label: {
                                HStack(spacing: 0) {
                                    FoldIcon(filter.symbol).foregroundStyle(selected ? theme.highlight : style.ink)
                                        .padding(.trailing, 11)
                                    Text(NativeLibraryController.filterLabel(filter)).lineLimit(1).minimumScaleFactor(0.85)
                                    Spacer(minLength: 11)
                                    Text("\(model.count(for: filter))").font(.custom("Menlo", size: 12)).foregroundStyle(selected ? theme.onBrand : style.muted).fixedSize()
                                }
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(selected ? theme.onBrand : style.ink)
                                .padding(.horizontal, 12).frame(height: 42)
                                .background(selected ? theme.brand : .clear, in: FoldShape())
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                .padding(.horizontal, 13).padding(.bottom, 10)
            }
            HStack(spacing: 4) {
                Button { controller.showSettings() } label: {
                    HStack(spacing: 11) { FoldIcon("gearshape"); Text("设置") }
                        .padding(.leading, 5).frame(height: 42)
                }.buttonStyle(WorkspaceControlStyle())
                Spacer(minLength: 0)
                style.tool("bolt", label: "快捷面板") { controller.toggleQuickPanel() }
                style.tool("folder", label: "添加文件") { controller.chooseFiles(origin: .manager) }
            }.padding(.horizontal, 13).padding(.bottom, 16)
        }
    }

    private func listPane(collapsed: Bool) -> some View {
        let filter = model.currentFilter
        let progress = !controller.mainQuery.isEmpty && controller.store.imageOCR.pending > 0
            ? " · 待识别 \(controller.store.imageOCR.pending) 张" : ""
        return VStack(spacing: 0) {
            header
            if collapsed {
                style.categories(NativeLibraryController.railGroups.flatMap(\.filters),
                    selection: Binding(get: { model.currentFilter }, set: { model.setFilter($0) }))
                    .padding(.horizontal, 12)
            }
            HStack(spacing: 8) {
                style.search(model.searchPrompt, query: Binding(get: { controller.mainQuery }, set: { model.search($0) }),
                             host: model, origin: .manager)
                if filter != .trash {
                    Button {
                        let current = controller.mainOptions
                        draftSource = current.source
                        draftFavorites = current.favoritesOnly
                        showScope = true
                    } label: {
                        FoldIcon("slider.horizontal.3").frame(width: 30, height: 30)
                    }
                    .buttonStyle(WorkspaceControlStyle()).accessibilityLabel("筛选").help("筛选")
                    .popover(isPresented: $showScope, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 12) {
                            Picker("来源", selection: $draftSource) {
                                Text("全部来源").tag(LibraryOptions.Source.all)
                                Text("剪贴板").tag(LibraryOptions.Source.clipboard)
                                Text("手动添加或创建").tag(LibraryOptions.Source.manual)
                            }
                            Toggle("仅显示收藏", isOn: $draftFavorites)
                            HStack {
                                Button("重置") { model.applyScope(.init()); showScope = false }
                                Spacer()
                                Button("完成") {
                                    model.applyScope(LibraryOptions(source: draftSource, favoritesOnly: draftFavorites))
                                    showScope = false
                                }.buttonStyle(.borderedProminent)
                            }
                        }
                        .padding(12).frame(width: 220).workspaceTheme(theme)
                        .background(ScopePopoverFocus())
                    }
                    .onChange(of: showScope) { _, shown in
                        if !shown { model.window.clearAutomaticLibraryFocus() }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, collapsed ? 10 : 0).padding(.bottom, 12)
            if filter != .trash && model.hasScope { scopeTags }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: style.metrics.gap) {
                        if model.rows.isEmpty {
                            emptyView.padding(.top, 28)
                        } else {
                            ForEach(model.rows, id: \.id) { record in
                                LibraryRowView(model: model, record: record, style: style)
                            }
                        }
                    }
                    .padding(.horizontal, 9).padding(.bottom, 7)
                }
                .onChange(of: model.keyboardTarget) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            HStack {
                Text("\(model.rows.count) 条记录\(progress)")
                Spacer()
                if filter == .trash && !model.rows.isEmpty {
                    Toggle("全选", isOn: Binding(get: { model.allTrashChecked }, set: { model.toggleTrashAll($0) }))
                        .toggleStyle(.checkbox)
                } else { Text("按时间排序") }
            }.font(.system(size: 12)).foregroundStyle(style.muted)
                .padding(.horizontal, 18).frame(height: 40)
                .overlay(alignment: .top) { divider.frame(height: 1) }
        }
        .background(theme.surface)
    }

    private var scopeTags: some View {
        let options = controller.mainOptions
        return HStack(spacing: 6) {
            if options.source != .all {
                scopeTag(sourceTitle(options.source)) {
                    model.applyScope(LibraryOptions(source: .all, favoritesOnly: options.favoritesOnly))
                }
            }
            if options.favoritesOnly {
                scopeTag("仅收藏") {
                    model.applyScope(LibraryOptions(source: options.source, favoritesOnly: false))
                }
            }
            if options.source != .all && options.favoritesOnly {
                scopeTag("清除筛选") { model.applyScope(.init()) }
            }
        }
        .padding(.horizontal, 13).padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scopeTag(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).lineLimit(1)
                FoldIcon("xmark").font(.system(size: 9))
            }
            .font(.system(size: 11)).padding(.horizontal, 6).frame(height: 24)
            .background(style.control, in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(style.line) }
        }
        .buttonStyle(.plain).accessibilityLabel(title)
    }

    private func sourceTitle(_ source: LibraryOptions.Source) -> String {
        switch source {
        case .all: "全部来源"
        case .clipboard: "剪贴板"
        case .manual: "手动添加或创建"
        }
    }

    private var emptyView: some View {
        let filter = model.currentFilter
        let query = controller.mainQuery
        let options = controller.mainOptions
        let scoped = options.source != .all || options.favoritesOnly
        let title: String
        let body: String
        let buttons: [(String, () -> Void)]
        if !query.isEmpty && (filter != .all || scoped) {
            title = "无匹配记录"; body = ""
            buttons = [("在全部记录中搜索", { model.setFilter(.all, source: .all, favoritesOnly: false) }),
                       ("清除搜索", { model.search("") })]
        } else if !query.isEmpty {
            title = "无匹配记录"; body = ""
            buttons = [("清除搜索", { model.search("") })]
        } else if scoped {
            title = "没有符合筛选条件的记录"; body = ""
            buttons = [("清除筛选", { model.applyScope(.init()) })]
        } else if filter == .images {
            title = "暂无图片"; body = "复制图片后可在本机识别图中文字。"
            buttons = [("图片文字搜索设置", { controller.showSettings(imageOCR: true) })]
        } else {
            title = filter == .trash ? "最近删除为空" : "暂无记录"
            body = filter == .all ? "添加文件、复制内容或新建便签。" : ""
            if filter == .notes {
                buttons = [("新建便签", { controller.newNote(origin: .manager) })]
            } else if filter == .files {
                buttons = [("添加文件", { controller.chooseFiles(origin: .manager) })]
            } else if filter != .all && filter != .trash {
                buttons = [("查看全部", { model.setFilter(.all) })]
            } else {
                buttons = []
            }
        }
        return VStack(spacing: 8) {
            FoldIcon(query.isEmpty ? "square.stack.3d.up" : "magnifyingglass").font(.system(size: 26)).foregroundStyle(style.muted)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 13, weight: .semibold))
            if !body.isEmpty { Text(body).font(.system(size: 11)).foregroundStyle(style.muted).multilineTextAlignment(.center) }
            if !buttons.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(buttons.enumerated()), id: \.offset) { _, item in
                        Button(item.0, action: item.1).buttonStyle(WorkspaceControlStyle()).font(.system(size: 12))
                    }
                }.padding(.top, 4)
            }
        }
        .padding(12).frame(maxWidth: .infinity)
        .background(style.control, in: RoundedRectangle(cornerRadius: theme.buttonRadius))
        .accessibilityElement(children: .contain)
    }

    private var detailPane: some View {
        VStack(spacing: 0) {
            if let record = model.selectedRecord {
                RecordDetailView(record: record, controller: controller, origin: .manager, inputHost: model)
                    .id(record.id)
            } else {
                VStack(spacing: 8) {
                    FoldIcon("rectangle.split.2x1").font(.system(size: 26)).foregroundStyle(style.muted)
                    Text("选择一条记录").font(.system(size: 13, weight: .semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if !model.multiIDs.isEmpty { multiBar }
        }
        .background(theme.canvas)
    }

    private var multiBar: some View {
        let count = model.multiIDs.count
        let trash = model.currentFilter == .trash
        return HStack(spacing: 8) {
            Text("\(count) 项已选").font(.system(size: 11)).foregroundStyle(style.muted)
            Spacer()
            if trash {
                Button("批量恢复", action: model.bulkRestore).buttonStyle(WorkspaceControlStyle()).font(.system(size: 12))
                Button("彻底删除…", action: model.bulkDelete).buttonStyle(WorkspaceControlStyle()).font(.system(size: 12))
            } else {
                Button("批量收藏", action: model.bulkFavorite).buttonStyle(WorkspaceControlStyle()).font(.system(size: 12))
                Button("删除所选…", action: model.bulkDelete).buttonStyle(WorkspaceControlStyle()).font(.system(size: 12))
            }
        }
        .padding(.horizontal, 13).frame(minHeight: 38)
        .background(theme.surface)
        .overlay(alignment: .top) { divider }
    }

    private var statusBar: some View {
        VStack(spacing: 0) {
            Rectangle().fill(style.line).frame(height: 1)
            HStack(spacing: 9) {
                let clipboard = controller.clipboard.state
                if clipboard != .running {
                    FoldIcon("shield")
                    Text(clipboard == .needsConsent ? "等待剪贴板授权" : "剪贴板访问被拒绝")
                    Button(clipboard == .needsConsent ? "开启记录" : "重试") { controller.clipboard.resumeByUser() }
                        .buttonStyle(WorkspaceControlStyle()).font(.system(size: 11))
                    Button("系统设置") { ClipboardMonitor.openClipboardSettings() }
                        .buttonStyle(WorkspaceControlStyle()).font(.system(size: 11))
                }
                if let notice = controller.store.notice {
                    if clipboard != .running { Spacer() }
                    Text(notice.message)
                        .foregroundStyle(notice.level == .success ? style.accent : Color(nsColor: .systemRed))
                        .lineLimit(2).help(notice.message)
                    Spacer()
                    if let action = notice.action {
                        Button(action == .retrySave ? "重试保存" : "重新定位") { model.retry(notice) }
                            .buttonStyle(WorkspaceControlStyle()).font(.system(size: 11))
                    }
                    Button {
                        if controller.store.notice?.id == notice.id { controller.store.clearNotice() }
                    } label: { FoldIcon("xmark", size: 14) }.accessibilityLabel("关闭提示").buttonStyle(.plain)
                }
                if clipboard == .running && controller.store.notice == nil { Spacer() }
            }
            .font(.system(size: 11)).foregroundStyle(style.muted)
            .padding(.horizontal, 13).frame(minHeight: 34)
        }
        .background(theme.surface)
    }

    private var purgeMessage: String {
        let ids = model.pendingPurge ?? []
        let includesFiles = model.rows.contains { ids.contains($0.id) && $0.kind == .files }
        return includesFiles ? "文件记录只删除 ZaFe 引用，不会删除原文件。" : "所选记录将从本机移除。"
    }
}

private struct LibraryRowView: View {
    let model: NativeLibraryController
    let record: LibraryRecord
    let style: WorkspacePanelStyle
    @State private var thumbnail: CGImage?
    @State private var copyHover = false

    var body: some View {
        let controller = model.controller
        let isTrash = model.currentFilter == .trash
        let isSelected = model.selectedID == record.id
        let isMulti = model.multiIDs.contains(record.id)
        let hit = record.kind == .image ? ImageOCRHit.make(record, query: controller.mainQuery, selected: false, index: 0) : nil
        HStack(spacing: 2) {
            if isTrash {
                let checked = model.checkedTrashIDs.contains(record.id)
                Button { model.toggleTrashCheck(record.id, checked: !checked) } label: {
                    FoldIcon(checked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 13)).foregroundStyle(checked ? style.accent : style.muted)
                        .frame(width: 22, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("勾选 \(record.displayTitle)")
                .accessibilityAddTraits(checked ? .isSelected : [])
            }
            style.recordRow(record, summary: controller.store.listSummary(for: record), hit: hit,
                            selected: isSelected || isMulti, hovered: model.hovered == record.id,
                            copyHovered: !isTrash && copyHover, copied: controller.copiedRecordID == record.id,
                            thumbnail: thumbnail, multi: isMulti, onCopyHover: { copyHover = $0 })
                .overlay(alignment: .leading) {
                    if isMulti { Rectangle().fill(style.accent).frame(width: 3).allowsHitTesting(false) }
                }
                .overlay(LibraryRowTarget(model: model, id: record.id, inset: 11))
                .onHover { inside in
                    if inside { model.hovered = record.id }
                    else if model.hovered == record.id { model.hovered = nil }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.select(record.id) }
                .accessibilityActions {
                    if !isTrash { Button("复制") { model.copy(record.id) } }
                }
                .task(id: record.imageName) {
                    thumbnail = nil
                    guard let name = record.imageName, let url = controller.store.imageURL(for: record) else { return }
                    let image = await RecordImageCache.shared.image(name: name, url: url, maximumPixelSize: 96)
                    if !Task.isCancelled, record.imageName == name { thumbnail = image?.image }
                }
        }
    }
}

struct LibraryRowTarget: NSViewRepresentable {
    let model: NativeLibraryController
    let id: UUID
    let inset: CGFloat

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.row = self }

    final class Target: NSView, NSDraggingSource {
        var row: LibraryRowTarget!
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, let scroll = enclosingScrollView { row?.model.listScroll = scroll }
        }
        private var start: NSPoint?
        private var startModifiers: NSEvent.ModifierFlags = []
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            startModifiers = event.modifierFlags
        }

        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            let point = convert(event.locationInWindow, from: nil)
            guard start != nil, visibleRect.contains(point) else { return }
            let time = CGRect(x: bounds.maxX - row.inset - 40, y: bounds.midY - 15, width: 40, height: 30)
            if row.model.currentFilter != .trash, time.contains(point),
               startModifiers.intersection([.command, .control, .shift, .option]).isEmpty {
                if event.clickCount == 1 { row.model.copy(row.id) }
                return
            }
            if event.clickCount >= 2, let record = row.model.active(row.id), record.kind == .files, record.deletedAt == nil {
                row.model.controller.openFile(record)
                return
            }
            row.model.select(row.id,
                             shift: startModifiers.contains(.shift),
                             command: startModifiers.contains(.command) || startModifiers.contains(.control))
        }

        override func rightMouseDown(with event: NSEvent) {
            let id = row.id
            guard let record = row.model.record(id), let command = row.model.recordMenu.chooseCommand(for: record) else { return }
            row.model.perform(command, id: id)
        }

        override func mouseDragged(with event: NSEvent) {
            let point = event.locationInWindow
            guard let start, hypot(point.x - start.x, point.y - start.y) >= 4,
                  let record = row.model.active(row.id) else { return }
            self.start = nil
            do {
                let writers = try row.model.controller.draggingWriters(for: record)
                guard !writers.isEmpty else { return }
                let items = writers.map { writer in
                    let item = NSDraggingItem(pasteboardWriter: writer)
                    item.setDraggingFrame(NSRect(origin: convert(point, from: nil), size: NSSize(width: 32, height: 32)),
                                          contents: FoldIcon.image(record.kind.symbol, size: 21))
                    return item
                }
                beginDraggingSession(with: items, event: event, source: self)
            } catch { row.model.controller.store.report(error, record: record) }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }
}

final class LibraryHostingView: PanelHostingView<NativeLibraryView> {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSource == nil && sender.draggingPasteboard.availableType(from: [.fileURL]) != nil ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingSource == nil,
              let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                  options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty,
              rootView.model.finishEditing() else { return false }
        return rootView.model.controller.addDroppedFiles(urls, isLocal: false, origin: .manager)
    }
}
