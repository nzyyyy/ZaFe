import AppKit

enum PinDockEdge: String, Codable, CaseIterable {
    case left, right, bottom, top

    private var vertical: Bool { self == .left || self == .right }

    func distance(_ frame: CGRect, in area: CGRect) -> CGFloat {
        switch self {
        case .left: frame.minX - area.minX
        case .right: area.maxX - frame.maxX
        case .bottom: frame.minY - area.minY
        case .top: area.maxY - frame.maxY
        }
    }

    // Use the usable area for placement, but the physical display boundary for shared edges.
    static func candidate(_ frame: CGRect, in area: CGRect, display: CGRect, neighbors: [CGRect],
                          current: Self? = nil) -> Self? {
        guard area.intersects(frame) else { return nil }
        return allCases.filter { edge in
            let gap = edge.distance(frame, in: area)
            return gap <= (edge == current ? 32 : 16)
                && edge.isOutside(frame, display: display, neighbors: neighbors)
        }.min { $0.distance(frame, in: area) < $1.distance(frame, in: area) }
    }

    func isOutside(_ frame: CGRect, display: CGRect, neighbors: [CGRect]) -> Bool {
        let probe: CGRect
        switch self {
        case .left: probe = CGRect(x: display.minX - 1, y: frame.minY, width: 1, height: frame.height)
        case .right: probe = CGRect(x: display.maxX, y: frame.minY, width: 1, height: frame.height)
        case .bottom: probe = CGRect(x: frame.minX, y: display.minY - 1, width: frame.width, height: 1)
        case .top: probe = CGRect(x: frame.minX, y: display.maxY, width: frame.width, height: 1)
        }
        return !neighbors.contains { $0.intersects(probe) }
    }

    func snapped(_ frame: CGRect, in area: CGRect) -> CGRect {
        let w = min(frame.width, area.width), h = min(frame.height, area.height)
        var x = max(area.minX, min(frame.minX, area.maxX - w))
        var y = max(area.minY, min(frame.minY, area.maxY - h))
        switch self {
        case .left: x = area.minX
        case .right: x = area.maxX - w
        case .bottom: y = area.minY
        case .top: y = area.maxY - h
        }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    func tabFrame(for frame: CGRect, in area: CGRect, avoiding occupied: [CGRect]) -> CGRect? {
        let length: CGFloat = 64, thickness: CGFloat = 16
        let center = vertical ? frame.midY : frame.midX
        let low = (vertical ? area.minY : area.minX) + 20
        let high = (vertical ? area.maxY : area.maxX) - length - 20
        guard high >= low else { return nil }
        let start = min(high, max(low, (center - length / 2).rounded()))
        var positions = [start]
        for rect in occupied {
            positions += [(vertical ? rect.minY : rect.minX) - length - 4,
                          (vertical ? rect.maxY : rect.maxX) + 4]
        }
        for offset in positions.sorted(by: { abs($0 - start) < abs($1 - start) }) where low...high ~= offset {
            let tab = vertical
                ? CGRect(x: area.minX, y: offset, width: thickness, height: length)
                : CGRect(x: offset, y: area.minY, width: length, height: thickness)
            let result = snapped(tab, in: area)
            if !occupied.contains(where: { $0.insetBy(dx: -3, dy: -3).intersects(result) }) { return result }
        }
        return nil
    }

    @MainActor func placement(_ original: CGRect, on screen: NSScreen, excluding own: PinDockTab?) -> (window: CGRect, tab: CGRect)? {
        let area = screen.visibleFrame
        let neighbors = NSScreen.screens.filter { $0 != screen }.map(\.frame)
        let occupied = NSApp.windows.compactMap { window -> CGRect? in
            if let tab = window as? PinDockTab, tab !== own && tab.reserved { return tab.frame }
            return window is DesktopFloatingBall && window.isVisible ? window.frame : nil
        }
        var frame = snapped(original, in: area)
        guard let tab = tabFrame(for: frame, in: area, avoiding: occupied) else { return nil }
        // A displaced tab must still lead directly into its window.
        if !frame.contains(tab) {
            switch self {
            case .left, .right: frame.origin.y = tab.midY - frame.height / 2
            case .top, .bottom: frame.origin.x = tab.midX - frame.width / 2
            }
            frame = snapped(frame, in: area)
        }
        guard isOutside(frame, display: screen.frame, neighbors: neighbors) else { return nil }
        return (frame, tab)
    }

    var arrow: String {
        switch self {
        case .left: "chevron.right"
        case .right: "chevron.left"
        case .bottom: "chevron.up"
        case .top: "chevron.down"
        }
    }
}

@MainActor
final class PinDockTab: NSPanel {
    let edge: PinDockEdge
    var onExpand: (() -> Void)?
    var onDrag: ((CGPoint, Bool) -> Void)?
    private(set) var reserved = false
    private var retraction: Task<Void, Never>?
    var selected: UUID?
    var onStep: ((Int) -> Void)?
    private var lastScroll: TimeInterval = -.infinity
    private var accumulated: CGFloat = 0
    private var hover: Task<Void, Never>?
    private let button = TabButton(frame: .zero)

    init(edge: PinDockEdge, frame: CGRect, title: String, hint: Bool = false) {
        self.edge = edge
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        reserved = !hint
        ignoresMouseEvents = hint
        button.isBordered = false
        button.title = ""
        button.image = FoldIcon.image(edge.arrow, size: 15)
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(title)
        button.toolTip = title
        button.target = self
        button.action = #selector(expand)
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
        button.contentTintColor = .white
        button.layer?.backgroundColor = (hint ? NSColor.systemBlue : NSColor(white: 0.15, alpha: 0.9)).cgColor
        contentView = button
        if !hint {
            button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
                                                  owner: self, userInfo: nil))
        }
    }

    func updateHint(stacking: Bool) {
        button.image = FoldIcon.image(stacking ? "square.stack.3d.up" : edge.arrow, size: 15)
        let label = stacking ? "松开堆叠" : "松开停靠"
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.layer?.backgroundColor = (stacking ? NSColor.systemGreen : NSColor.systemBlue).cgColor
    }

    func cancelRetraction() {
        retraction?.cancel()
        retraction = nil
    }

    func retire() {
        cancelRetraction()
        hover?.cancel()
        reserved = false
        orderOut(nil)
    }

    func watchExit(of window: NSWindow, busy: @escaping @MainActor () -> Bool,
                   retract: @escaping @MainActor () -> Void) {
        cancelRetraction()
        retraction = Task { [weak self, weak window] in
            var leftAt: ContinuousClock.Instant?
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                guard let self, let window, window.isVisible else { return }
                let point = NSEvent.mouseLocation
                if window.frame.contains(point) || (isVisible && frame.contains(point)) || window.inLiveResize
                    || window.attachedSheet != nil || window.childWindows?.contains(where: \.isVisible) == true
                    || NSEvent.pressedMouseButtons != 0 || busy() {
                    leftAt = nil
                } else if let leftAt {
                    if leftAt.duration(to: .now) >= .milliseconds(400) {
                        retract()
                        return
                    }
                } else { leftAt = .now }
            }
        }
    }

    func setStack(index: Int, count: Int, title: String) {
        let label = count > 1 ? "第 \(index + 1) 张，共 \(count) 张。滚动或点击箭头切换" : title
        button.toolTip = label
        button.setAccessibilityLabel(label)
        guard count > 1 else {
            button.image = FoldIcon.image(edge.arrow, size: 15)
            return
        }
        let vertical = edge == .left || edge == .right
        let text = "‹  \(index + 1)/\(count)  ›" as NSString
        button.image = NSImage(size: frame.size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: rect.midX, y: rect.midY)
            if vertical { context.rotate(by: -.pi / 2) }
            let style: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
                                                       .foregroundColor: NSColor.white]
            let size = text.size(withAttributes: style)
            text.draw(at: CGPoint(x: -size.width / 2, y: -size.height / 2), withAttributes: style)
            return true
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if let onStep, event.type == .scrollWheel {
            guard event.momentumPhase.isEmpty, event.timestamp - lastScroll >= 0.24 else { return }
            if event.phase.contains(.began) { accumulated = 0 }
            accumulated += event.scrollingDeltaY
            if abs(accumulated) >= (event.hasPreciseScrollingDeltas ? 10 : 1) {
                lastScroll = event.timestamp
                onStep(accumulated > 0 ? -1 : 1)
                accumulated = 0
            }
            return
        }
        super.sendEvent(event)
    }

    private final class TabButton: NSButton {
        var pressedPoint: CGPoint?
        private var dragging = false

        override func mouseDown(with event: NSEvent) {
            guard let tab = window as? PinDockTab, tab.onDrag != nil else {
                super.mouseDown(with: event)
                return
            }
            tab.hover?.cancel()
            pressedPoint = event.locationInWindow
            dragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let tab = window as? PinDockTab, let start = pressedPoint else { return }
            let point = event.locationInWindow
            guard dragging || hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
            dragging = true
            tab.onDrag?(tab.convertPoint(toScreen: point), false)
        }

        override func mouseUp(with event: NSEvent) {
            guard let tab = window as? PinDockTab, pressedPoint != nil else { return }
            defer { pressedPoint = nil; dragging = false }
            if dragging {
                tab.onDrag?(tab.convertPoint(toScreen: event.locationInWindow), true)
            } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
                tab.expand()
            }
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    override func mouseEntered(with event: NSEvent) {
        hover?.cancel()
        hover = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self, isVisible, NSEvent.pressedMouseButtons == 0, frame.contains(NSEvent.mouseLocation) else { return }
            onExpand?()
        }
    }

    override func mouseExited(with event: NSEvent) { hover?.cancel() }

    @objc private func expand() {
        hover?.cancel()
        if let onStep, let point = button.pressedPoint {
            let offset = frame.width > frame.height ? point.x : frame.height - point.y
            if offset < 18 || offset > 46 { onStep(offset < 18 ? -1 : 1); return }
        }
        onExpand?()
    }
}

/// Native window drags may consume mouseUp. Watch only for the duration of a drag.
@MainActor
final class DockDrag {
    private(set) var id: UUID?
    private(set) var origin: CGPoint = .zero
    private var timer: Timer?
    private var hint: PinDockTab?

    func begin(_ id: UUID, frame: CGRect, finish: @escaping @MainActor () -> Void) {
        guard self.id != id else { return }
        cancel()
        self.id = id
        origin = frame.origin
        let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] timer in
            guard self != nil else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                if NSEvent.pressedMouseButtons & 1 == 0 { finish() }
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func candidate(_ window: NSWindow, current: PinDockTab?) -> (PinDockEdge, NSScreen, CGRect)? {
        guard window.frame.origin != origin,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? window.screen,
              let edge = PinDockEdge.candidate(window.frame, in: screen.visibleFrame, display: screen.frame,
                  neighbors: NSScreen.screens.filter { $0 != screen }.map(\.frame), current: current?.edge),
              let position = edge.placement(window.frame, on: screen, excluding: current) else { return nil }
        return (edge, screen, position.tab)
    }

    func showHint(_ candidate: (PinDockEdge, NSScreen, CGRect)?, stack: PinDockTab? = nil) {
        let target = stack.map { ($0.edge, $0.frame) } ?? candidate.map { ($0.0, $0.2) }
        guard let (edge, frame) = target else {
            hint?.orderOut(nil)
            return
        }
        if hint?.edge != edge {
            hint?.orderOut(nil)
            hint = PinDockTab(edge: edge, frame: frame, title: "松开停靠", hint: true)
        }
        hint?.updateHint(stacking: stack != nil)
        hint?.setFrame(frame, display: true)
        if hint?.isVisible != true { hint?.orderFrontRegardless() }
    }

    func cancel() {
        id = nil
        timer?.invalidate()
        timer = nil
        hint?.orderOut(nil)
        hint = nil
    }
}
