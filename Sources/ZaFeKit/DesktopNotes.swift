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
    var pinned = true
    var collapsed = false
    var tint = Tint.standard
}

@MainActor
final class DesktopNoteManager: NSObject, NSWindowDelegate {
    private unowned let controller: AppController
    private(set) var panels: [UUID: DesktopNotePanel] = [:]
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

    @objc private func refit() {
        for panel in panels.values { panel.fit() }
    }

    func windowDidMove(_ notification: Notification) { moved(notification) }
    func windowDidResize(_ notification: Notification) { moved(notification) }

    private func moved(_ notification: Notification) {
        guard let panel = notification.object as? DesktopNotePanel else { return }
        panel.rememberFrame()
        scheduleSave()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.makeFirstResponder(nil) && controller.store.flush()
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? DesktopNotePanel else { return }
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
    private(set) var state: DesktopNoteState
    var changed: (() -> Void)?
    override var canBecomeKey: Bool { true }

    init(record: LibraryRecord, controller: AppController, state: DesktopNoteState) {
        self.state = state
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
        guard makeFirstResponder(nil) else { return }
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

    var body: some View {
        if let panel { note(panel) }
    }

    private func note(_ panel: DesktopNotePanel) -> some View {
        let collapsed = panel.state.collapsed
        let pinned = panel.state.pinned
        let tint = panel.state.tint
        let theme = controller.settings.workspaceTheme
        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                Text(collapsed ? record.displayTitle : "便签")
                    .font(.headline).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: DesktopNotePanel.headerHeight)
                    .overlay(NoteDragArea())
                Button { editor.insertImage() } label: { Image(systemName: "photo.badge.plus") }
                    .disabled(collapsed).help("插入图片").accessibilityLabel("插入图片")
                Menu {
                    Picker("便签颜色", selection: Binding(get: { tint }, set: { panel.setTint($0) })) {
                        ForEach(DesktopNoteState.Tint.allCases, id: \.self) { color in
                            Text(color.rawValue).tag(color)
                        }
                    }.pickerStyle(.inline)
                } label: { Image(systemName: "paintpalette") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("便签颜色").accessibilityLabel("便签颜色")
                Button { panel.togglePin() } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                }.help(pinned ? "取消置顶" : "置顶").accessibilityLabel(pinned ? "取消置顶" : "置顶")
                Button { panel.toggleCollapse() } label: {
                    Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                }.help(collapsed ? "展开" : "折叠").accessibilityLabel(collapsed ? "展开" : "折叠")
                Button { panel.performClose(nil) } label: { Image(systemName: "xmark") }
                    .help("关闭桌面便签，保留内容库记录").accessibilityLabel("关闭桌面便签")
            }
            .buttonStyle(.plain).padding(.horizontal, 14)
            .frame(height: DesktopNotePanel.headerHeight)
            .background(tint.color.opacity(0.16))
            if !collapsed {
                WorkspaceDivider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("标题", text: Binding(get: { record.title }, set: { controller.store.updateNote(record, title: $0) }))
                            .font(theme.titleFont(19)).textFieldStyle(.plain).accessibilityLabel("便签标题")
                        RichNoteEditor(record: record, controller: controller, origin: .manager, editor: editor)
                            .accessibilityLabel("便签正文")
                    }.padding(16)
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
            else { panel.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ nsView: Handle, context: Context) {}
}
