import AppKit

enum PinContent: Codable {
    case image
    case text(String)
    case file(FileReference)
}

struct PinRecord: Codable, Identifiable {
    let id: UUID
    var content: PinContent
    var frame: CGRect
    var stackSelection: UUID? = nil
    var dockEdge: PinDockEdge? = nil
    var locked = false
    var passesMouse = false
    var marks: [CaptureMark] = []
    var closedAt: Date?
    var imageEffect: CaptureImageEffect? = nil
}

struct PinArchive {
    let directory: URL
    private var manifest: URL { directory.appendingPathComponent("pins.json") }

    func load() throws -> [PinRecord] {
        guard FileManager.default.fileExists(atPath: manifest.path) else { return [] }
        return try JSONDecoder().decode([PinRecord].self, from: Data(contentsOf: manifest))
    }

    func write(_ records: [PinRecord]) throws {
        try prepareDirectory()
        try JSONEncoder().encode(records).write(to: manifest, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifest.path)
    }

    func writeImage(_ png: Data, id: UUID) throws {
        try prepareDirectory()
        let url = imageURL(id)
        try png.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func imageURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString).appendingPathExtension("png") }

    static func prune(_ records: inout [PinRecord], keeping limit: Int = 20) -> [UUID] {
        let closed = records.filter { $0.closedAt != nil }.sorted { $0.closedAt! > $1.closedAt! }
        let removed = Set(closed.dropFirst(limit).map(\.id))
        records.removeAll { removed.contains($0.id) }
        return Array(removed)
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}

extension NSDockTile {
    @MainActor func showPinThumbnail(_ image: NSImage?) {
        contentView = image.map {
            let view = NSImageView(image: $0)
            view.frame = CGRect(origin: .zero, size: size)
            view.autoresizingMask = [.width, .height]
            view.imageScaling = .scaleProportionallyUpOrDown
            return view
        }
        display()
    }
}

@MainActor
final class PinShelf: NSObject, NSWindowDelegate {
    private let archive: PinArchive
    private var records: [PinRecord] = []
    private var loaded = false
    private var windows: [UUID: PinPanel] = [:]
    private(set) var tabs: [UUID: PinDockTab] = [:]
    private let drag = DockDrag()
    private var minimizedPreviews: [(id: UUID, thumbnail: NSImage?)] = []
    var dockThumbnail: NSImage? { minimizedPreviews.last?.thumbnail }
    var hasMinimizedPreview: Bool { !minimizedPreviews.isEmpty }
    var onPreviewDockChange: (() -> Void)?
    private var persistTask: Task<Void, Never>?
    var onCommand: ((CaptureCommand, CaptureCanvas, NSWindow) -> Void)?
    var report: ((Error) -> Void)?
    var workspaceTheme: WorkspaceTheme = .native {
        didSet { for panel in windows.values { panel.applyWorkspaceTheme(workspaceTheme) } }
    }

    init(directory: URL) {
        archive = PinArchive(directory: directory)
        super.init()
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(interruptPeek(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func restoreOpen() {
        guard load() else { return }
        var groups: [UUID: PinDockTab] = [:]
        for record in records where record.closedAt == nil && windows[record.id] == nil {
            do {
                try present(record, key: false, stack: record.stackSelection.flatMap { groups[$0] })
                if let key = record.stackSelection { groups[key] = tabs[record.id] }
            } catch { report?(error) }
        }
    }

    func restoreLast() {
        guard load(), let index = records.indices.filter({ records[$0].closedAt != nil })
            .max(by: { records[$0].closedAt! < records[$1].closedAt! }) else { return }
        do {
            try present(records[index], key: true)
            records[index].closedAt = nil
            persist()
        } catch { report?(error) }
    }

    func openWindow(_ preview: WindowPinView) {
        let scale = min(1, 460 / preview.size.width, 340 / preview.size.height)
        let size = CGSize(width: max(240, preview.size.width * scale), height: preview.size.height * scale + 52)
        let panel = PinPanel(frame: Self.visibleFrame(Self.defaultFrame(size: size)), miniaturizable: true)
        panel.delegate = self
        panel.showPreview(preview)
        panel.applyWorkspaceTheme(workspaceTheme)
        preview.freeze = { [weak self, weak panel] image in
            guard let self, let panel, load() else { return }
            do {
                try openImage(image, marks: [], near: panel.frame)
                panel.close()
            } catch { report?(error) }
        }
        windows[panel.pinID] = panel
        panel.present(key: false)
    }

    func restoreMinimizedPreview() -> Bool {
        guard let id = minimizedPreviews.last?.id, let panel = windows[id] else { return false }
        panel.deminiaturize(nil)
        return true
    }

    func openImage(_ image: CGImage, marks: [CaptureMark], near frame: CGRect?, effect: CaptureImageEffect? = nil) throws {
        let id = UUID()
        let size = CGSize(width: image.width, height: image.height)
        let scale = min(1, 620 / max(size.width, size.height))
        let suggested = frame ?? Self.defaultFrame(size: CGSize(width: max(120, size.width * scale), height: max(85, size.height * scale)))
        try add(PinRecord(id: id, content: .image, frame: suggested, marks: marks, imageEffect: effect),
                png: MarkupDocument.png(image))
    }

    @discardableResult
    func open(_ payload: ClipboardPayload) throws -> Bool {
        guard load() else { return false }
        switch payload {
        case .image(let bytes):
            try openImage(MarkupDocument.decode(bytes), marks: [], near: nil)
        case .text(let text):
            try add(PinRecord(id: UUID(), content: .text(text), frame: Self.defaultFrame(size: CGSize(width: 380, height: 230))))
        case .files(let files):
            let references = try files.map { try FileReference(url: $0) }
            for (index, reference) in references.enumerated() {
                let frame = Self.defaultFrame(size: CGSize(width: 350, height: 215)).offsetBy(dx: CGFloat(index % 8) * 16, dy: -CGFloat(index % 8) * 16)
                try add(PinRecord(id: UUID(), content: .file(reference), frame: frame))
            }
        }
        return true
    }

    private func add(_ record: PinRecord, png: Data? = nil) throws {
        guard load() else { return }
        if let png { try archive.writeImage(png, id: record.id) }
        do {
            try present(record, key: true)
            records.append(record)
            persist()
        } catch {
            if png != nil { try? FileManager.default.removeItem(at: archive.imageURL(record.id)) }
            throw error
        }
    }

    private func load() -> Bool {
        guard !loaded else { return true }
        do {
            records = try archive.load()
            loaded = true
            return true
        } catch {
            report?(error)
            return false
        }
    }

    private func present(_ record: PinRecord, key: Bool, stack: PinDockTab? = nil) throws {
        let panel = PinPanel(frame: Self.visibleFrame(record.frame), id: record.id, locked: record.locked, passesMouse: record.passesMouse)
        panel.applyWorkspaceTheme(workspaceTheme)
        panel.delegate = self
        panel.onReport = { [weak self] in self?.report?($0) }
        panel.onChange = { [weak self, weak panel] in
            guard let self, let panel else { return }
            update(panel)
        }
        panel.onCaptureCommand = { [weak self, weak panel] command, canvas in
            guard let panel else { return }
            self?.onCommand?(command, canvas, panel)
        }
        switch record.content {
        case .image:
            let image = try MarkupDocument.decode(Data(contentsOf: archive.imageURL(record.id)))
            panel.showImage(MarkupDocument(image: image, marks: record.marks, imageEffect: record.imageEffect ?? .init()))
        case .text(let text):
            panel.showText(text)
        case .file(let reference):
            panel.showFile(reference)
        }
        windows[record.id] = panel
        if let stack {
            join(record.id, to: stack, select: record.stackSelection == record.id)
            return
        }
        if let edge = record.dockEdge {
            if let screen = panel.screen ?? NSScreen.main, dock(record.id, edge: edge, on: screen) { return }
            update(panel)
        }
        panel.present(key: key)
    }

    private struct Position {
        let frame: CGRect
        let edge: PinDockEdge?
        let group: UUID?
        let visible: Bool
        let tabVisible: Bool
    }
    private var previousLayout: [UUID: Position] = [:]
    private var peek: [UUID: Position]?
    var canRestoreLayout: Bool { !previousLayout.isEmpty }

    private func snapshot() -> [UUID: Position] {
        var result: [UUID: Position] = [:]
        for (id, panel) in windows where panel.preview == nil {
            let tab = tabs[id]
            result[id] = Position(frame: panel.frame, edge: tab?.edge, group: tab?.selected,
                                  visible: panel.isVisible, tabVisible: tab?.isVisible == true)
        }
        return result
    }

    private func grid(for ids: Set<UUID>, onlyOverlapping: Bool = false) -> [UUID: CGRect] {
        let panels = records.compactMap { ids.contains($0.id) ? windows[$0.id] : nil }
        var result: [UUID: CGRect] = [:]
        for screen in NSScreen.screens {
            let group = panels.filter { ($0.screen ?? NSScreen.main) == screen }
            if onlyOverlapping && !group.contains(where: { panel in
                group.contains { $0 !== panel && $0.frame.intersects(panel.frame) }
            }) { continue }
            let frames = PinLayout.grid(count: group.count, in: screen.visibleFrame)
            for (panel, frame) in zip(group, frames) { result[panel.pinID] = frame }
        }
        return result
    }

    func tile() {
        endPeek()
        guard drag.id == nil else { return }
        let targets = snapshot().filter { id, _ in
            guard let panel = windows[id], !panel.locked, !panel.busy else { return false }
            if let tab = tabs[id] {
                return !members(of: tab).contains { windows[$0]?.locked == true || windows[$0]?.busy == true }
            }
            return true
        }
        guard !targets.isEmpty else { return }
        let grid = grid(for: Set(targets.keys))
        guard grid.count == targets.count else {
            report?(NSError(domain: "ZaFe.PinLayout", code: 1, userInfo: [NSLocalizedDescriptionKey: "屏幕空间不足，请减少贴图数量后重试。"]))
            return
        }
        guard targets.contains(where: { id, state in
            !state.visible || state.edge != nil || state.frame != grid[id]
        }) else { return }
        previousLayout = targets
        for (id, frame) in grid {
            guard let panel = windows[id] else { continue }
            clearDock(id)
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
            update(panel)
        }
    }

    func restoreLayout() {
        endPeek()
        guard drag.id == nil else { return }
        let saved = previousLayout.filter { windows[$0.key]?.locked == false && windows[$0.key]?.busy == false }
        for id in saved.keys { previousLayout[id] = nil }
        applyLayout(saved)
    }

    private func applyLayout(_ saved: [UUID: Position]) {
        for id in saved.keys { clearDock(id) }
        var groups: [UUID: PinDockTab] = [:]
        for record in records {
            let id = record.id
            guard let state = saved[id], let panel = windows[id] else { continue }
            panel.setFrame(Self.visibleFrame(state.frame), display: false)
            if let edge = state.edge, let screen = panel.screen ?? NSScreen.main {
                if let key = state.group, let tab = groups[key] {
                    join(id, to: tab, select: key == id)
                } else if dock(id, edge: edge, on: screen), let key = state.group {
                    groups[key] = tabs[id]
                }
            }
            if tabs[id] == nil {
                if state.visible || state.tabVisible { panel.orderFrontRegardless() }
                else { panel.orderOut(nil) }
            }
            update(panel)
        }
        for (id, state) in saved {
            guard let tab = tabs[id], tab.selected == id else { continue }
            if state.visible { expand(id) }
            else if !state.tabVisible { tab.orderOut(nil) }
        }
    }

    func beginPeek() {
        guard peek == nil, drag.id == nil else { return }
        let saved = snapshot()
        guard !saved.isEmpty else { return }
        peek = saved
        for id in saved.keys {
            guard let panel = windows[id] else { continue }
            tabs[id]?.orderOut(nil)
            panel.ignoresMouseEvents = true
            panel.orderFrontRegardless()
        }
        let movable = saved.keys.filter { windows[$0]?.locked == false && windows[$0]?.busy == false }
        for (id, frame) in grid(for: Set(movable), onlyOverlapping: true) {
            windows[id]?.setFrame(frame, display: true)
        }
    }

    @objc private func interruptPeek(_ notification: Notification) { endPeek() }

    func endPeek() {
        guard let saved = peek else { return }
        for (id, state) in saved {
            guard let panel = windows[id] else { continue }
            if !state.visible { panel.orderOut(nil) }
            if panel.frame != state.frame { panel.setFrame(state.frame, display: false) }
            panel.ignoresMouseEvents = panel.passesMouse
            if state.tabVisible { tabs[id]?.orderFrontRegardless() }
        }
        peek = nil
    }

    private func members(of tab: PinDockTab) -> [UUID] {
        records.map(\.id).filter { tabs[$0] === tab }
    }

    private func configure(_ tab: PinDockTab, selected: UUID) {
        let ids = members(of: tab)
        guard let index = ids.firstIndex(of: selected), let panel = windows[selected] else { return }
        tab.selected = selected
        tab.setStack(index: index, count: ids.count, title: "展开" + panel.dockTitle)
        tab.onExpand = { [weak self] in self?.expand(selected) }
        tab.onStep = nil
        if ids.count > 1 {
            tab.onStep = { [weak self] direction in self?.step(selected, by: direction) }
        }
        for i in records.indices where tabs[records[i].id] === tab {
            records[i].stackSelection = ids.count > 1 ? selected : nil
        }
    }

    private func join(_ id: UUID, to tab: PinDockTab, select: Bool) {
        guard let panel = windows[id], tabs[id] !== tab else { return }
        clearDock(id)
        if let old = tab.selected, let previous = windows[old] {
            tab.cancelRetraction()
            previous.orderOut(nil)
        }
        tabs[id] = tab
        panel.orderOut(nil)
        alignToTab(panel, tab)
        configure(tab, selected: select ? id : tab.selected ?? id)
        tab.orderFrontRegardless()
        update(panel)
    }

    private func alignToTab(_ panel: PinPanel, _ tab: PinDockTab) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: tab.frame.midX, y: tab.frame.midY)) }) else { return }
        var frame = panel.frame
        switch tab.edge {
        case .left, .right: frame.origin.y = tab.frame.midY - frame.height / 2
        case .top, .bottom: frame.origin.x = tab.frame.midX - frame.width / 2
        }
        panel.setFrame(tab.edge.snapped(frame, in: screen.visibleFrame), display: false)
    }

    func step(_ id: UUID, by direction: Int) {
        guard peek == nil, let tab = tabs[id], tab.selected == id, let panel = windows[id],
              !panel.busy, drag.id == nil else { return }
        let ids = members(of: tab)
        guard ids.count > 1, let index = ids.firstIndex(of: id) else { return }
        let next = ids[(index + direction + ids.count) % ids.count]
        tab.cancelRetraction()
        panel.orderOut(nil)
        configure(tab, selected: next)
        expand(next)
        update(panel)
    }

    func splitStack(_ id: UUID) {
        guard let tab = tabs[id], let screen = tab.screen ?? windows[id]?.screen else { return }
        let ids = members(of: tab)
        for member in ids where member != id {
            clearDock(member)
            if !dock(member, edge: tab.edge, on: screen), let panel = windows[member] {
                panel.orderFrontRegardless()
                update(panel)
            }
        }
    }

    private func stackTarget(_ panel: PinPanel) -> PinDockTab? {
        guard !panel.busy, !panel.locked, panel.frame.origin != drag.origin else { return nil }
        return tabs.values.first { tab in
            guard tab !== tabs[panel.pinID], tab.isVisible, let selected = tab.selected,
                  let owner = windows[selected], !owner.busy, !owner.locked, let screen = tab.screen,
                  screen.frame.contains(NSEvent.mouseLocation),
                  tab.edge.distance(panel.frame, in: screen.visibleFrame) <= 16,
                  panel.frame.intersects(screen.visibleFrame) else { return false }
            let mid = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
            let zone = tab.frame.insetBy(dx: -4, dy: -4)
            if zone.contains(NSEvent.mouseLocation) { return true }
            switch tab.edge {
            case .left, .right: return abs(tab.frame.midY - mid.y) <= 22
            case .bottom, .top: return abs(tab.frame.midX - mid.x) <= 22
            }
        }
    }

    private func dock(_ id: UUID, edge: PinDockEdge, on screen: NSScreen) -> Bool {
        guard let panel = windows[id], panel.preview == nil,
              let position = edge.placement(panel.frame, on: screen, excluding: tabs[panel.pinID]) else { return false }
        clearDock(id)
        let tab = PinDockTab(edge: edge, frame: position.tab, title: "展开" + panel.dockTitle)
        tabs[id] = tab
        configure(tab, selected: id)
        panel.setFrame(position.window, display: false)
        panel.orderOut(nil)
        tab.orderFrontRegardless()
        update(panel)
        return true
    }

    private func clearDock(_ id: UUID) {
        guard let tab = tabs.removeValue(forKey: id) else { return }
        if tab.selected == id { tab.cancelRetraction() }
        let remaining = members(of: tab)
        if let first = remaining.first {
            let next = tab.selected.flatMap { remaining.contains($0) ? $0 : nil } ?? first
            configure(tab, selected: next)
            if remaining.count == 1 && windows[next]?.isVisible == true { tab.orderOut(nil) }
            else { tab.orderFrontRegardless() }
        } else {
            tab.retire()
        }
    }

    func undock(_ id: UUID) {
        guard let panel = windows[id], !panel.locked, tabs[id] != nil else { return }
        clearDock(id)
        panel.orderFrontRegardless()
        update(panel)
    }

    func expand(_ id: UUID) {
        guard peek == nil, let panel = windows[id], let tab = tabs[id], tab.selected == id,
              tab.isVisible, !panel.isVisible else { return }
        if tab.onStep == nil { tab.orderOut(nil) }
        else { alignToTab(panel, tab) }
        panel.orderFrontRegardless()
        tab.watchExit(of: panel) { [weak self, weak panel] in
            self?.peek != nil || self?.drag.id == id || panel?.busy == true
        } retract: { [weak self, weak panel, weak tab] in
            guard let self, let panel, let tab else { return }
            if tab.onStep != nil {
                panel.orderOut(nil)
                tab.orderFrontRegardless()
            } else if let screen = panel.screen,
                      let position = tab.edge.placement(panel.frame, on: screen, excluding: tab) {
                panel.orderOut(nil)
                if position.window != panel.frame {
                    panel.setFrame(position.window, display: false)
                    update(panel)
                }
                tab.setFrame(position.tab, display: false)
                tab.orderFrontRegardless()
            } else {
                clearDock(id)
                update(panel)
            }
        }
    }

    func setPinsVisible(_ visible: Bool) {
        endPeek()
        drag.cancel()
        for (id, panel) in windows where panel.preview == nil {
            if !visible {
                tabs[id]?.cancelRetraction()
                panel.canvas?.finishTextEditing()
                panel.bodyView.tools?.closeOptions()
                panel.orderOut(nil)
                tabs[id]?.orderOut(nil)
            } else if let tab = tabs[id], !panel.isVisible {
                tab.orderFrontRegardless()
            } else {
                panel.orderFrontRegardless()
            }
        }
    }

    @objc private func screensChanged() {
        endPeek()
        drag.cancel()
        applyLayout(snapshot())
    }

    func windowWillMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, NSEvent.pressedMouseButtons & 1 != 0 else { return }
        beginDrag(window)
    }

    func beginDrag(_ window: NSWindow) {
        guard peek == nil, let panel = window as? PinPanel, panel.preview == nil, !panel.locked,
              !panel.inLiveResize, drag.id != panel.pinID else { return }
        drag.begin(panel.pinID, frame: panel.frame) { [weak self] in self?.finishDrag() }
    }

    private func candidate(_ panel: PinPanel) -> (PinDockEdge, NSScreen, CGRect)? {
        guard !panel.busy, !panel.locked else { return nil }
        return drag.candidate(panel, current: tabs[panel.pinID])
    }

    func finishDrag() {
        guard let id = drag.id, let panel = windows[id], panel.frame.origin != drag.origin else {
            drag.cancel()
            return
        }
        let stack = stackTarget(panel)
        let target = candidate(panel)
        drag.cancel()
        if let stack { join(id, to: stack, select: true); return }
        if let (edge, screen, _) = target, dock(id, edge: edge, on: screen) { return }
        clearDock(id)
        if let screen = panel.screen, !NSEvent.modifierFlags.contains(.option) {
            let others = windows.values.filter {
                $0 !== panel && $0.isVisible && $0.preview == nil && $0.screen == screen
            }.map(\.frame)
            let aligned = PinLayout.aligned(panel.frame, to: others, in: screen.visibleFrame)
            if aligned != panel.frame { panel.setFrame(aligned, display: true) }
        }
        update(panel)
    }

    func disablePassThrough() {
        for panel in windows.values where panel.passesMouse {
            panel.setPassThrough(false)
            update(panel)
        }
    }

    func stop() {
        endPeek()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        drag.cancel()
        for panel in windows.values {
            panel.preview?.stop()
            panel.canvas?.finishTextEditing()
            panel.closeMarkupOptions()
            panel.orderOut(nil)
        }
        // Releasing windows at shutdown must not dissolve the archived stacks.
        for tab in tabs.values { tab.retire() }
        tabs.removeAll()
        persistTask?.cancel()
        if loaded { persist() }
    }

    func windowWillMiniaturize(_ notification: Notification) {
        guard let panel = notification.object as? PinPanel, let preview = panel.preview else { return }
        let thumbnail = preview.dockThumbnail()
        minimizedPreviews.append((panel.pinID, thumbnail))
        panel.dockTile.showPinThumbnail(thumbnail)
        onPreviewDockChange?()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard let panel = notification.object as? PinPanel else { return }
        removeMinimizedPreview(panel)
    }

    private func removeMinimizedPreview(_ panel: PinPanel) {
        guard let index = minimizedPreviews.firstIndex(where: { $0.id == panel.pinID }) else { return }
        minimizedPreviews.remove(at: index)
        panel.dockTile.showPinThumbnail(nil)
        onPreviewDockChange?()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let panel = notification.object as? PinPanel else { return }
        panel.preview?.setVisible(panel.occlusionState.contains(.visible))
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel = notification.object as? PinPanel else { return }
        if drag.id == panel.pinID { drag.showHint(candidate(panel), stack: stackTarget(panel)) }
        else { update(panel) }
    }

    func windowDidResize(_ notification: Notification) {
        if let panel = notification.object as? PinPanel { update(panel) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? PinPanel else { return }
        previousLayout[panel.pinID] = nil
        if drag.id == panel.pinID { drag.cancel() }
        clearDock(panel.pinID)
        windows.removeValue(forKey: panel.pinID)
        removeMinimizedPreview(panel)
        panel.preview?.stop()
        guard let index = records.firstIndex(where: { $0.id == panel.pinID }) else { return }
        panel.canvas?.finishTextEditing()
        panel.closeMarkupOptions()
        records[index].stackSelection = nil
        records[index].dockEdge = nil
        records[index].closedAt = .now
        let removed = PinArchive.prune(&records)
        if persist() {
            for id in removed { try? FileManager.default.removeItem(at: archive.imageURL(id)) }
        }
    }

    private func update(_ panel: PinPanel) {
        guard let index = records.firstIndex(where: { $0.id == panel.pinID }) else { return }
        if peek?[panel.pinID] == nil {
            records[index].dockEdge = tabs[panel.pinID]?.edge
            if tabs[panel.pinID] == nil { records[index].stackSelection = nil }
            records[index].frame = panel.frame
        }
        records[index].locked = panel.locked
        records[index].passesMouse = panel.passesMouse
        if let document = panel.canvas?.document {
            records[index].marks = document.marks
            records[index].imageEffect = document.imageEffect.kind == .none ? nil : document.imageEffect
        }
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            try archive.write(records)
            return true
        } catch {
            report?(error)
            return false
        }
    }

    private static func defaultFrame(size: CGSize) -> CGRect {
        let point = NSEvent.mouseLocation
        return CGRect(x: point.x + 10, y: point.y - size.height - 10, width: size.width, height: size.height)
    }

    static func visibleFrame(_ frame: CGRect) -> CGRect {
        let point = CGPoint(x: frame.midX, y: frame.midY)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.visibleFrame.contains(point) }
            ?? NSScreen.screens.first { $0.visibleFrame.contains(mouse) } ?? NSScreen.main
        guard let available = screen?.visibleFrame else { return frame }
        let width = min(available.width, max(120, frame.width))
        let height = min(available.height, max(72, frame.height))
        return CGRect(x: min(max(available.minX, frame.minX), available.maxX - width),
                      y: min(max(available.minY, frame.minY), available.maxY - height),
                      width: width, height: height)
    }
}

@MainActor
private final class PinPanel: NSPanel, NSMenuDelegate {
    let pinID: UUID
    var locked: Bool
    private(set) var passesMouse: Bool
    let bodyView = PinBody()
    var canvas: CaptureCanvas?
    var onChange: (() -> Void)?
    var onReport: ((Error) -> Void)?
    var onCaptureCommand: ((CaptureCommand, CaptureCanvas) -> Void)?
    private var menuOpen = false
    var busy: Bool {
        inLiveResize || menuOpen || attachedSheet != nil || annotationTools != nil
            || canvas?.editingText == true || childWindows?.contains(where: \.isVisible) == true
    }

    var dockTitle: String {
        if let textView { return "文本贴图 · " + String(textView.string.prefix(32)) }
        if let file { return "文件贴图 · " + file.name }
        return "图片贴图"
    }

    private var annotationTools: CaptureToolbar?
    private var textView: NSTextView?
    private var file: FileReference?
    private var workspaceTheme: WorkspaceTheme = .native
    private weak var chrome: CaptureWebControls?

    override var canBecomeKey: Bool { true }

    private(set) var preview: WindowPinView?

    init(frame: CGRect, id: UUID = UUID(), locked: Bool = false, passesMouse: Bool = false,
         miniaturizable: Bool = false) {
        pinID = id
        self.locked = locked
        self.passesMouse = passesMouse
        var style: NSWindow.StyleMask = [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView]
        if miniaturizable { style.insert(.miniaturizable) }
        super.init(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        animationBehavior = .none
        title = "ZaFe 贴图"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        ignoresMouseEvents = passesMouse
        contentMinSize = CGSize(width: 120, height: 72)
        contentView = bodyView
        let menu = NSMenu()
        menu.delegate = self
        bodyView.menu = menu
        let chrome = CaptureWebControls(.pin, frame: bodyView.bounds, fallback: NSView())
        chrome.onAction = { [weak self] action, _ in
            guard let self else { return }
            switch action {
            case "controls": bodyView.menu?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            case "close": closePin()
            default: break
            }
        }
        bodyView.addSubview(chrome, positioned: .below, relativeTo: nil)
        bodyView.chrome = chrome
        self.chrome = chrome
        standardWindowButton(.zoomButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = !miniaturizable
        applyLock()
    }

    required init?(coder: NSCoder) { nil }

    func present(key: Bool) {
        bodyView.layoutSubtreeIfNeeded()
        guard bodyView.showsChrome, let chrome else {
            if key && !passesMouse { makeKeyAndOrderFront(nil) }
            else { orderFrontRegardless() }
            return
        }

        // WebKit needs an ordered window to paint the themed title bar.
        alphaValue = 0
        ignoresMouseEvents = true
        chrome.onFirstPaint = { [weak self] in
            guard let self else { return }
            ignoresMouseEvents = passesMouse
            alphaValue = 1
            if isVisible && key && !passesMouse { makeKeyAndOrderFront(nil) }
        }
        orderFrontRegardless()
    }

    func applyWorkspaceTheme(_ theme: WorkspaceTheme) {
        workspaceTheme = theme
        bodyView.theme = theme
        theme.apply(to: self, opaque: true)
        annotationTools?.workspaceTheme = theme
        textView?.backgroundColor = theme.palette?.canvas ?? .textBackgroundColor
        textView?.textColor = theme.palette?.ink ?? .labelColor
        if let scroll = textView?.enclosingScrollView { PanelScrollStyling.apply(to: scroll, theme: theme) }
        bodyView.needsDisplay = true
        updateChrome()
    }

    func showPreview(_ view: WindowPinView) {
        preview = view
        view.sourceChanged = { [weak self] in self?.updateSource() }
        updateSource()
        view.menu = bodyView.menu
        bodyView.addSubview(view)
        bodyView.body = view
    }

    private func updateSource() {
        guard let preview else { return }
        title = "窗口画中画 · " + preview.appName
        bodyView.imageSize = preview.size
        bodyView.needsLayout = true
        updateChrome()
    }

    func showImage(_ document: MarkupDocument) {
        let canvas = CaptureCanvas(document: document, directEditing: true)
        canvas.changed = { [weak self] in self?.onChange?() }
        acceptsMouseMovedEvents = true
        canvas.menu = bodyView.menu
        bodyView.addSubview(canvas)
        bodyView.imageSize = CGSize(width: document.image.width, height: document.image.height)
        bodyView.body = canvas
        self.canvas = canvas
    }

    func showText(_ text: String) {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        let view = NSTextView()
        view.backgroundColor = .textBackgroundColor
        view.isEditable = false
        view.isSelectable = true
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.textContainerInset = CGSize(width: 12, height: 14)
        view.textContainer?.widthTracksTextView = true
        view.font = .systemFont(ofSize: 14)
        view.string = text
        scroll.documentView = view
        bodyView.addSubview(scroll)
        bodyView.body = scroll
        textView = view
        applyWorkspaceTheme(workspaceTheme)
    }

    func showFile(_ file: FileReference) {
        self.file = file
        let view = PinFileView(file: file)
        view.report = { [weak self] in self?.onReport?($0) }
        view.menu = bodyView.menu
        bodyView.addSubview(view)
        bodyView.body = view
    }

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        preview?.addControls(to: menu)
        if canvas != nil || textView != nil { add("复制", #selector(copyPin)) }
        if canvas != nil {
            add(annotationTools == nil ? "显示标注工具" : "隐藏标注工具", #selector(toggleMarkup))
            add("识别文字", #selector(recognize))
            add("另存为 PNG…", #selector(savePNG))
            add("收藏图片", #selector(favorite))
        }
        if file != nil { add("打开文件", #selector(openFile)) }
        if !locked, let tab = (delegate as? PinShelf)?.tabs[pinID] {
            if tab.onStep != nil {
                add("上一张", #selector(previousPin))
                add("下一张", #selector(nextPin))
                add("解散堆叠", #selector(splitStack))
            }
            add("解除边缘停靠", #selector(undock))
        }
        menu.addItem(.separator())
        add(locked ? "解锁" : "锁定", #selector(toggleLock))
        add("开启鼠标穿透", #selector(passThrough))
        add("关闭贴图", #selector(closePin))
    }

    override func sendEvent(_ event: NSEvent) {
        // The drag path consumes mouse-down before AppKit can focus the preview.
        if event.type == .leftMouseDown, preview != nil, !isKeyWindow, !ignoresMouseEvents, attachedSheet == nil {
            makeKeyAndOrderFront(nil)
        }
        if event.type == .leftMouseDown, !locked,
           bodyView.canDragWindow(at: bodyView.convert(event.locationInWindow, from: nil)) {
            if NSEvent.pressedMouseButtons & 1 != 0 { (delegate as? PinShelf)?.beginDrag(self) }
            performDrag(with: event)
            return
        }
        if event.type == .keyDown, firstResponder is NSTextView {
            super.sendEvent(event)
            return
        }
        if let canvas, event.type == .keyDown {
            if event.keyCode == 49, event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty {
                toggleMarkup()
                return
            }
            if annotationTools != nil, canvas.annotationKey(event) { return }
            if event.keyCode == 53, annotationTools?.closeOptions() == true || canvas.deselectAnnotation() { return }
        }
        if event.type == .scrollWheel, annotationTools != nil, let canvas,
           canvas.bounds.contains(canvas.convert(event.locationInWindow, from: nil)), canvas.adjustWithScroll(event) { return }
        if event.type == .scrollWheel, !event.modifierFlags.contains(.command),
           (canvas != nil || preview != nil), !locked, abs(event.scrollingDeltaY) > 0.5 {
            let factor = event.scrollingDeltaY > 0 ? 1.10 : 1 / 1.10
            let rect = CGRect(x: frame.minX, y: frame.maxY - frame.height * factor,
                              width: frame.width * factor, height: frame.height * factor)
            setFrame(PinShelf.visibleFrame(rect), display: true)
        } else if event.type == .keyDown, event.modifierFlags.contains(.command), let canvas,
                  let letter = event.charactersIgnoringModifiers?.lowercased() {
            switch letter {
            case "c": onCaptureCommand?(.copy, canvas)
            case "z": canvas.editHistory(redo: event.modifierFlags.contains(.shift))
            default: super.sendEvent(event)
            }
        } else {
            super.sendEvent(event)
        }
    }

    @objc private func copyPin() {
        if let canvas { onCaptureCommand?(.copy, canvas) }
        else if let textView, textView.selectedRange().length > 0 { textView.copy(nil) }
        else if let textView {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(textView.string, forType: .string)
        }
    }

    @objc private func recognize() { if let canvas { onCaptureCommand?(.ocr, canvas) } }
    @objc private func savePNG() { if let canvas { onCaptureCommand?(.save, canvas) } }
    @objc private func favorite() { if let canvas { onCaptureCommand?(.favorite, canvas) } }
    @objc private func toggleLock() { locked.toggle(); applyLock(); onChange?() }
    @objc private func passThrough() { setPassThrough(true); onChange?() }
    @objc private func previousPin() { (delegate as? PinShelf)?.step(pinID, by: -1) }
    @objc private func nextPin() { (delegate as? PinShelf)?.step(pinID, by: 1) }
    @objc private func splitStack() { (delegate as? PinShelf)?.splitStack(pinID) }
    @objc private func undock() { (delegate as? PinShelf)?.undock(pinID) }
    @objc private func closePin() { close() }

    func setPassThrough(_ passes: Bool) {
        passesMouse = passes
        if alphaValue > 0 { ignoresMouseEvents = passes }
        updateChrome()
    }

    private func updateChrome() {
        var state: [String: Any] = ["theme": workspaceTheme.rawValue, "passesMouse": passesMouse]
        if let preview {
            state["live"] = true
            state["appName"] = preview.appName
            state["sourceTitle"] = preview.sourceTitle
            state["iconPNG"] = preview.iconPNG
        }
        chrome?.update(state)
    }

    @objc private func openFile() {
        guard let file else { return }
        do { NSWorkspace.shared.open(try file.resolved().url) }
        catch { onReport?(error) }
    }

    private func applyLock() {
        isMovable = !locked
        if locked { styleMask.remove(.resizable) } else { styleMask.insert(.resizable) }
    }

    func closeMarkupOptions() {
        annotationTools?.closeOptions()
        canvas?.cancelPrivacyRecognition()
    }

    @objc private func toggleMarkup() {
        guard let canvas else { return }
        if let tools = annotationTools {
            tools.closeOptions()
            tools.removeFromSuperview()
            annotationTools = nil
            bodyView.tools = nil
            canvas.tool = nil
            canvas.toolChanged = nil
            canvas.defaultSizeChanged = nil
        } else {
            let tools = CaptureToolbar(frame: .zero, embedded: true)
            tools.workspaceTheme = workspaceTheme
            tools.canvas = canvas
            tools.onCommand = { [weak self, weak canvas] command in
                guard let self, let canvas else { return }
                onCaptureCommand?(command, canvas)
            }
            tools.onHeightChange = { [weak self] in self?.bodyView.needsLayout = true }
            canvas.toolChanged = { [weak tools] in tools?.refreshTool() }
            canvas.defaultSizeChanged = { [weak tools] in tools?.setDefaultSize($0, for: $1) }
            bodyView.addSubview(tools)
            bodyView.tools = tools
            annotationTools = tools
            if CaptureAnnotationPreferences.current.rememberPinTool {
                canvas.tool = CaptureAnnotationPreferences.current.lastTool
            }
            let width = max(frame.width, tools.preferredWidth)
            let height = max(frame.height, 104 + tools.preferredHeight)
            if width != frame.width || height != frame.height {
                setFrame(PinShelf.visibleFrame(CGRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)), display: true)
            }
            makeFirstResponder(canvas)
        }
        bodyView.needsLayout = true
    }

}

@MainActor
final class PinBody: NSView {
    var theme: WorkspaceTheme = .native { didSet { needsLayout = true } }
    // Match the outer .pin stroke in app.css, outside the 49 pt title bar.
    private var border: CGFloat {
        guard showsChrome else { return 0 }
        switch theme {
        case .comic, .pixel, .geometry: return 2
        case .deco: return 3
        default: return 1
        }
    }

    private var header: CGFloat { showsChrome ? 49 + border : 0 }

    func canDragWindow(at point: CGPoint) -> Bool {
        // Keep the resize edges and native close button under AppKit's control.
        guard bounds.insetBy(dx: 8, dy: 8).contains(point) else { return false }
        if showsChrome && point.y >= bounds.maxY - header {
            return point.x > 58 && point.x < bounds.maxX - 108
        }
        if point.x < 45 && point.y > bounds.maxY - 40 { return false }
        return imageSize != nil && tools == nil
    }

    weak var body: NSView? { didSet { needsLayout = true } }
    weak var tools: CaptureToolbar?
    var imageSize: CGSize?
    weak var chrome: NSView?
    var showsChrome: Bool {
        bounds.width >= 305 && bounds.height >= 210 + (tools?.preferredHeight ?? 0)
    }

    override func layout() {
        super.layout()
        let toolbarHeight = tools?.preferredHeight ?? 0
        let content = bounds
        let showChrome = showsChrome
        chrome?.isHidden = !showChrome
        chrome?.frame = content
        let available = CGRect(x: border, y: toolbarHeight + border, width: content.width - 2 * border,
                               height: max(1, content.height - toolbarHeight - header - border))
        if let imageSize {
            let pixels = CGRect(origin: .zero, size: imageSize)
            let inset = (body as? CaptureCanvas)?.document.imageEffect.outset(in: pixels) ?? 0
            let scale = min(available.width / (imageSize.width + inset * 2), available.height / (imageSize.height + inset * 2))
            let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
            body?.frame = CGRect(x: available.midX - size.width / 2, y: available.midY - size.height / 2, width: size.width, height: size.height)
        } else { body?.frame = available.insetBy(dx: 0, dy: 7) }
        tools?.frame = CGRect(x: 6, y: 2, width: max(1, content.width - 12), height: max(1, toolbarHeight - 4))
    }
}

@MainActor
private final class PinFileView: NSView, NSDraggingSource {
    let file: FileReference
    var report: ((Error) -> Void)?
    private var dragging = false
    override var mouseDownCanMoveWindow: Bool { false }

    init(file: FileReference) {
        self.file = file
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(file.name)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let icon = NSWorkspace.shared.icon(for: file.isDirectory ? .folder : .item)
        icon.draw(in: CGRect(x: 12, y: bounds.midY - 18, width: 36, height: 36))
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        NSAttributedString(string: file.name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium),
                           .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
            .draw(in: CGRect(x: 58, y: bounds.midY - 9, width: max(0, bounds.width - 70), height: 20))
    }

    override func mouseDown(with event: NSEvent) {
        dragging = false
        if event.clickCount == 2 {
            do { NSWorkspace.shared.open(try file.resolved().url) }
            catch { report?(error) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging else { return }
        do {
            let url = try file.resolved().url
            try FileReference.checkReadable(url)
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(CGRect(x: 8, y: 8, width: 36, height: 36), contents: NSWorkspace.shared.icon(forFile: url.path))
            dragging = true
            beginDraggingSession(with: [item], event: event, source: self)
        } catch {
            dragging = true
            report?(error)
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}
