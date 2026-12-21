import AppKit
import SwiftUI

struct DesktopNoteState: Codable, Equatable {
    enum Tint: String, Codable, CaseIterable {
        case standard = "跟随主题", yellow = "浅黄", mint = "薄荷", blue = "天蓝", pink = "玫瑰"
        var color: Color {
            switch self {
            case .standard: .clear
            case .yellow: .yellow
            case .mint: .mint
            case .blue: .blue
            case .pink: .pink
            }
        }
    }

    let id: UUID
    var frame: CGRect
    var dockEdge: PinDockEdge? = nil
    var pinned = true
    var collapsed = false
    var tint = Tint.standard
}

@MainActor
final class DesktopNoteManager: NSObject, NSWindowDelegate {
    private unowned let controller: AppController
    private(set) var panels: [UUID: DesktopNotePanel] = [:]
    private let drag = DockDrag()
    private(set) var tabs: [UUID: PinDockTab] = [:]
    private var pendingSave: Task<Void, Never>?
    private var url: URL { controller.store.directory.appendingPathComponent("desktop-notes.json") }

    init(controller: AppController) {
        self.controller = controller
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(refit),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func restore() {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let states = try JSONDecoder().decode([DesktopNoteState].self, from: Data(contentsOf: url))
            for state in states where panels[state.id] == nil {
                guard let record = controller.store.records.first(where: {
                    $0.id == state.id && $0.kind == .note && $0.deletedAt == nil
                }) else { continue }
                let panel = create(record, state: state)
                if let edge = state.dockEdge, let screen = panel.screen ?? NSScreen.main,
                   dock(panel, edge: edge, screen: screen) { continue }
                panel.setDockEdge(nil)
                panel.orderFrontRegardless()
                panel.clearAutomaticFocus()
            }
        } catch { controller.store.notify("无法恢复桌面便签：\(error.localizedDescription)") }
    }

    func show(_ record: LibraryRecord) {
        guard record.kind == .note, record.deletedAt == nil else { return }
        let panel: DesktopNotePanel
        if let existing = panels[record.id] {
            panel = existing
            if let tab = tabs[record.id], tab.isVisible { expand(record.id) }
            if panel.state.collapsed { panel.toggleCollapse() }
        } else {
            let point = NSEvent.mouseLocation
            let area = NSScreen.screens.first { $0.visibleFrame.contains(point) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
            let offset = CGFloat(panels.count % 8) * 24
            let frame = CGRect(x: area.midX - 160 + offset, y: area.midY - 180 - offset, width: 320, height: 360)
            panel = create(record, state: DesktopNoteState(id: record.id, frame: frame))
            save()
        }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.clearAutomaticFocus()
    }

    private func create(_ record: LibraryRecord, state: DesktopNoteState) -> DesktopNotePanel {
        let panel = DesktopNotePanel(record: record, controller: controller, state: state)
        panels[state.id] = panel
        panel.delegate = self
        panel.changed = { [weak self] in self?.scheduleSave() }
        return panel
    }

    func beginDrag(_ panel: DesktopNotePanel) {
        drag.begin(panel.state.id, frame: panel.frame) { [weak self] in self?.finishDrag() }
    }

    func finishDrag() {
        guard let id = drag.id, let panel = panels[id], panel.frame.origin != drag.origin else {
            drag.cancel()
            return
        }
        let target = drag.candidate(panel, current: tabs[id])
        drag.cancel()
        if let (edge, screen, _) = target, dock(panel, edge: edge, screen: screen) { return }
        undock(panel)
    }

    private func discardTab(_ id: UUID) {
        tabs.removeValue(forKey: id)?.retire()
    }

    func undock(_ panel: DesktopNotePanel) {
        discardTab(panel.state.id)
        panel.setDockEdge(nil)
        panel.rememberFrame()
        scheduleSave()
    }

    private func dock(_ panel: DesktopNotePanel, edge: PinDockEdge, screen: NSScreen) -> Bool {
        let id = panel.state.id
        guard panel.attachedSheet == nil, panel.inputHost.finishEditing(),
              let position = edge.placement(panel.frame, on: screen, excluding: tabs[id]) else { return false }
        discardTab(id)
        panel.setDockEdge(edge)
        panel.setFrame(position.window, display: false)
        panel.rememberFrame()
        let tab = PinDockTab(edge: edge, frame: position.tab, title: "展开桌面便签")
        tab.onExpand = { [weak self] in self?.expand(id) }
        tabs[id] = tab
        panel.orderOut(nil)
        tab.orderFrontRegardless()
        scheduleSave()
        return true
    }

    func expand(_ id: UUID) {
        guard let panel = panels[id], let tab = tabs[id], tab.isVisible else { return }
        tab.orderOut(nil)
        panel.orderFrontRegardless()
        panel.clearAutomaticFocus()
        tab.watchExit(of: panel) { [weak self, weak panel] in
            self?.drag.id == id || (panel?.isKeyWindow == true && panel?.firstResponder is NSTextView)
        } retract: { [weak self, weak panel, weak tab] in
            guard let self, let panel, let tab else { return }
            if let screen = panel.screen, dock(panel, edge: tab.edge, screen: screen) { return }
            undock(panel)
        }
    }

    @objc private func refit() {
        drag.cancel()
        for panel in panels.values {
            panel.fit()
            guard let edge = panel.state.dockEdge else { continue }
            if let screen = panel.screen, !panel.isVisible, dock(panel, edge: edge, screen: screen) { continue }
            undock(panel)
            panel.orderFrontRegardless()
        }
    }

    func windowDidMove(_ notification: Notification) { moved(notification) }
    func windowDidResize(_ notification: Notification) { moved(notification) }

    private func moved(_ notification: Notification) {
        guard let panel = notification.object as? DesktopNotePanel else { return }
        if drag.id == panel.state.id {
            drag.showHint(drag.candidate(panel, current: tabs[panel.state.id]))
            return
        }
        panel.rememberFrame()
        scheduleSave()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        (sender as? DesktopNotePanel)?.inputHost.finishEditing() ?? false
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? DesktopNotePanel else { return }
        if drag.id == panel.state.id { drag.cancel() }
        discardTab(panel.state.id)
        panel.changed = nil
        panel.contentView = nil
        panels.removeValue(forKey: panel.state.id)
        save()
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            self?.save()
        }
    }

    private func save() {
        pendingSave?.cancel()
        do {
            try JSONEncoder().encode(panels.values.map(\.state)).write(to: url, options: .atomic)
        } catch { controller.store.notify("桌面便签布局保存失败：\(error.localizedDescription)") }
    }

    func stop() {
        drag.cancel()
        for id in Array(tabs.keys) { discardTab(id) }
        if !panels.isEmpty { save() }
        for panel in panels.values {
            panel.delegate = nil
            panel.changed = nil
            panel.close()
            panel.contentView = nil
        }
        panels.removeAll()
    }
}

@MainActor @Observable
final class DesktopNotePanel: NSPanel {
    static let headerHeight: CGFloat = 40
    let inputHost: NoteWindowHost
    private(set) var state: DesktopNoteState
    var changed: (() -> Void)?
    override var canBecomeKey: Bool { true }

    init(record: LibraryRecord, controller: AppController, state: DesktopNoteState) {
        self.state = state
        inputHost = NoteWindowHost(controller: controller)
        super.init(contentRect: state.frame, styleMask: [.borderless, .resizable, .closable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        title = record.displayTitle
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        level = state.pinned ? .floating : .normal
        let view = DesktopNoteView(record: record, controller: controller, panel: self)
        let host = PanelHostingView(rootView: view)
        host.sizingOptions = []
        host.themeProvider = { [settings = controller.settings] in settings.workspaceTheme }
        contentView = host
        controller.settings.workspaceTheme.apply(to: self)
        fit()
    }

    override func becomeKey() {
        super.becomeKey()
        clearAutomaticFocus()
    }

    func clearAutomaticFocus() {
        // Keep the title field editor or body caret, but don't auto-select a toolbar button.
        if !(firstResponder is NSTextView) { makeFirstResponder(nil) }
    }

    // A borderless panel has no standard close button for AppKit to click.
    override func performClose(_ sender: Any?) {
        guard delegate?.windowShouldClose?(self) != false else { return }
        close()
    }

    func setDockEdge(_ edge: PinDockEdge?) { state.dockEdge = edge }

    func rememberFrame() {
        if state.collapsed {
            state.frame.origin = CGPoint(x: frame.minX, y: frame.maxY - state.frame.height)
            state.frame.size.width = frame.width
        } else {
            state.frame = frame
        }
    }

    func fit() {
        var rect = state.frame
        rect.size.width = max(256, rect.width)
        rect.size.height = max(160, rect.height)
        rect = PinShelf.visibleFrame(rect)
        state.frame = rect
        if state.collapsed {
            minSize = NSSize(width: 256, height: Self.headerHeight)
            maxSize = NSSize(width: 10000, height: Self.headerHeight)
        } else {
            maxSize = NSSize(width: 10000, height: 10000)
            minSize = NSSize(width: 256, height: 160)
        }
        if state.collapsed {
            rect.origin.y = rect.maxY - Self.headerHeight
            rect.size.height = Self.headerHeight
        }
        setFrame(rect, display: true)
    }

    func toggleCollapse() {
        guard inputHost.finishEditing() else { return }
        state.collapsed.toggle()
        fit()
        changed?()
    }

    func togglePin() {
        state.pinned.toggle()
        level = state.pinned ? .floating : .normal
        changed?()
    }

    func setTint(_ tint: DesktopNoteState.Tint) {
        state.tint = tint
        changed?()
    }
}

private struct DesktopNoteView: View {
    let record: LibraryRecord
    let controller: AppController
    weak var panel: DesktopNotePanel?
    @State private var editor = NoteEditorController()
    @State private var hovering = false
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let panel { note(panel) }
    }

    private func note(_ panel: DesktopNotePanel) -> some View {
        let collapsed = panel.state.collapsed
        let pinned = panel.state.pinned
        let quiet = !hovering && activeState == .inactive && contrast != .increased
        let tint = panel.state.tint
        let theme = controller.settings.workspaceTheme
        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                Text(collapsed ? record.displayTitle : "便签")
                    .font(.headline).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: DesktopNotePanel.headerHeight)
                    .overlay(NoteDragArea())
                HStack(spacing: 9) {
                    if panel.state.dockEdge != nil {
                        Button { controller.desktopNotes.undock(panel) } label: { FoldIcon("arrow.up.left.and.arrow.down.right") }
                            .help("解除边缘停靠").accessibilityLabel("解除边缘停靠")
                    }
                    Button { editor.insertImage() } label: { FoldIcon("photo.badge.plus") }
                        .disabled(collapsed).help("插入图片").accessibilityLabel("插入图片")
                    Menu {
                        Picker("便签颜色", selection: Binding(get: { tint }, set: { panel.setTint($0) })) {
                            ForEach(DesktopNoteState.Tint.allCases, id: \.self) { color in
                                Text(color.rawValue).tag(color)
                            }
                        }.pickerStyle(.inline)
                    } label: { FoldIcon("paintpalette") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("便签颜色").accessibilityLabel("便签颜色")
                    Button { panel.togglePin() } label: {
                        FoldIcon(pinned ? "pin.fill" : "pin")
                    }.help(pinned ? "取消置顶" : "置顶").accessibilityLabel(pinned ? "取消置顶" : "置顶")
                    Button { panel.toggleCollapse() } label: {
                        FoldIcon(collapsed ? "chevron.down" : "chevron.up")
                    }.help(collapsed ? "展开" : "折叠").accessibilityLabel(collapsed ? "展开" : "折叠")
                    Button { panel.performClose(nil) } label: { FoldIcon("xmark") }
                        .help("关闭桌面便签，保留内容库记录").accessibilityLabel("关闭桌面便签")
                }
                .opacity(quiet ? 0.68 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: quiet)
            }
            .buttonStyle(.plain).padding(.horizontal, 14)
            .frame(height: DesktopNotePanel.headerHeight)
            .background(tint.color.opacity(0.16))
            .onHover { hovering = $0 }
            if !collapsed {
                if let notice = controller.store.notice(for: .desktop(record.id)) {
                    WorkspaceFeedback(controller: controller, notice: notice).padding(5)
                }
                WorkspaceDivider()
                PanelScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        QuickInput(controller: controller, note: record, prompt: "便签标题", origin: .manager,
                                   titleFont: .systemFont(ofSize: 19, weight: .semibold), focusWhenEmpty: false,
                                   onField: { [weak panel] in panel?.inputHost.titleField = $0 })
                            .frame(height: 28).accessibilityLabel("便签标题")
                        RichNoteEditor(record: record, controller: controller, origin: .manager, editor: editor,
                                       onEditor: { [weak panel] in panel?.inputHost.editor = $0 })
                            .accessibilityLabel("便签正文")
                    }.padding(.vertical, 16)
                }
            }
        }
        .foregroundStyle(theme.ink)
        .background(tint.color.opacity(0.12).background(theme.canvas))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .environment(\.workspaceTheme, theme)
    }
}

private struct NoteDragArea: NSViewRepresentable {
    final class Handle: NSView {
        override func mouseDown(with event: NSEvent) {
            guard let panel = window as? DesktopNotePanel else { return }
            if event.clickCount == 2 { panel.toggleCollapse() }
            else {
                (panel.delegate as? DesktopNoteManager)?.beginDrag(panel)
                panel.performDrag(with: event)
            }
        }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ nsView: Handle, context: Context) {}
}
