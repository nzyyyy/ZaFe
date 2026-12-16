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
        ignoresMouseEvents = hint
        button.isBordered = false
        button.title = ""
        button.image = NSImage(systemSymbolName: edge.arrow, accessibilityDescription: nil)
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

    private final class TabButton: NSButton {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    override func mouseEntered(with event: NSEvent) {
        hover?.cancel()
        hover = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self, isVisible, frame.contains(NSEvent.mouseLocation) else { return }
            expand()
        }
    }

    override func mouseExited(with event: NSEvent) { hover?.cancel() }

    @objc private func expand() {
        hover?.cancel()
        onExpand?()
    }
}
