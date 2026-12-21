import AppKit
import UniformTypeIdentifiers

@MainActor
final class DesktopFloatingBall: NSPanel {
    private static let diameter: CGFloat = 42
    private static let toolbarWidth: CGFloat = 186
    private static let edgeSliver: CGFloat = 8
    private static let slideDuration: TimeInterval = 0.18
    /// 空闲时的最低不透明度：既能弱化存在感，又不至于让可点击控件淡到看不清。
    private static let idleAlpha: CGFloat = 0.75
    private static let positionKey = "desktopFloatingBallPosition"

    var onAction: ((HotKeyAction) -> Void)?
    var canDelayCapture: (() -> Bool)?
    var onDrop: ((NSPasteboard) -> Bool)?

    private let defaults: UserDefaults
    private let surface = Surface()
    private let handle = BallButton(frame: .zero)
    private let countdown = Button()
    private let dropLabel = NSTextField(labelWithString: "松手贴到桌面")
    private let toolbarGlass = NSGlassEffectView()
    private var useGlass = true
    private var toolbarColor: NSColor?
    private var tools: [Button] = []
    private var center: CGPoint?
    private var expanded = false
    private var dropTargeted = false
    private var idle = false
    private var revealTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var secondsRemaining = 0
    private var press: (pointer: CGPoint, center: CGPoint)?
    private var moved = false

    func applyWorkspaceTheme(_ theme: WorkspaceTheme, glass: Bool = true) {
        theme.apply(to: self)
        let palette = theme.palette
        useGlass = glass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        toolbarColor = palette?.rail
        surface.layer?.borderColor = palette?.line.cgColor
        countdown.contentTintColor = palette?.ink
        dropLabel.textColor = palette?.ink ?? .labelColor
        for button in tools { button.contentTintColor = palette?.ink }
        if let screen = anchorScreen, isVisible { updateLayout(on: screen) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if let value = defaults.string(forKey: Self.positionKey) {
            let point = NSPointFromString(value)
            if point.x.isFinite, point.y.isFinite { center = point }
        }
        super.init(contentRect: CGRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        surface.frame = contentView?.bounds ?? .zero
        surface.wantsLayer = true
        surface.layer?.cornerRadius = Self.diameter / 2
        surface.layer?.masksToBounds = true
        contentView = surface
        toolbarGlass.frame = surface.bounds
        toolbarGlass.autoresizingMask = [.width, .height]
        toolbarGlass.cornerRadius = Self.diameter / 2
        surface.addSubview(toolbarGlass)
        configure(handle, symbol: nil, label: "展开桌面工具", action: #selector(toggleTools))
        handle.toolTip = "ZaFe · 单击展开，双击截图"
        configure(countdown, symbol: "xmark", label: "取消延时截图", action: #selector(toggleCountdown))
        countdown.imagePosition = .imageLeading
        let actions: [(String, String, Selector)] = [
            ("viewfinder", "开始截图", #selector(screenshot)),
            ("pin", "贴剪贴板", #selector(pinClipboard)),
            ("timer", "延时截图", #selector(toggleCountdown)),
            ("list.bullet.rectangle", "快捷面板", #selector(quickPanel))
        ]
        for (symbol, label, action) in actions {
            let button = Button()
            configure(button, symbol: symbol, label: label, action: action)
            tools.append(button)
        }
        dropLabel.alignment = .center
        dropLabel.font = .systemFont(ofSize: 13, weight: .medium)
        dropLabel.textColor = .controlAccentColor
        surface.addSubview(dropLabel)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private func configure(_ button: Button, symbol: String?, label: String, action: Selector) {
        button.title = ""
        if let symbol, let image = FoldIcon.image(symbol).copy() as? NSImage {
            image.size = NSSize(width: 18, height: 18)
            button.image = image
        }
        button.imageScaling = .scaleProportionallyDown
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = button !== handle
        button.target = self
        button.action = action
        button.toolTip = label
        button.setAccessibilityLabel(label)
        surface.addSubview(button)
    }

    func show() {
        guard !isVisible, let screen = anchorScreen else { return }
        let visible = screen.visibleFrame
        if center.map({ !screen.frame.contains($0) }) ?? true {
            center = CGPoint(x: visible.maxX - Self.diameter / 2, y: visible.midY)
        }
        updateLayout(on: screen)
        orderFrontRegardless()
        scheduleIdle()
    }

    func hide() {
        orderOut(nil)
        endReveal()
        idleTask?.cancel()
        cancelCountdown()
        idle = false
        alphaValue = 1
        expanded = false
        dropTargeted = false
        press = nil
        moved = false
        handle.highlight(false)
        handle.isHovered = false
    }

    private var anchorScreen: NSScreen? {
        let anchor = center ?? NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
    }

    @objc private func screensChanged() {
        guard isVisible, let screen = anchorScreen else { return }
        wake(on: screen)
        scheduleIdle()
    }

    static func fittedCenter(_ point: CGPoint, in visible: CGRect, snapping: Bool = false) -> CGPoint {
        let bounds = visible.insetBy(dx: diameter / 2, dy: diameter / 2)
        func fit(_ value: CGFloat, between low: CGFloat, and high: CGFloat) -> CGFloat {
            if snapping {
                if value - low <= 14 { return low }
                if high - value <= 14 { return high }
            }
            return min(max(value, low), high)
        }
        return CGPoint(x: fit(point.x, between: bounds.minX, and: bounds.maxX),
                       y: fit(point.y, between: bounds.minY, and: bounds.maxY))
    }

    static func edgeFrame(_ ball: CGRect, on display: CGRect, avoiding neighbors: [CGRect],
                          visible sliver: CGFloat) -> CGRect {
        let depth = max(0, ball.width - sliver)
        let edges = [(ball.minX == display.minX, CGPoint(x: -depth, y: 0)),
                     (ball.maxX == display.maxX, CGPoint(x: depth, y: 0)),
                     (ball.minY == display.minY, CGPoint(x: 0, y: -depth)),
                     (ball.maxY == display.maxY, CGPoint(x: 0, y: depth))]
        for (touchesEdge, offset) in edges where touchesEdge {
            let shifted = ball.offsetBy(dx: offset.x, dy: offset.y)
            if !neighbors.contains(where: { $0.intersects(shifted) }) { return shifted }
        }
        return ball
    }

    private func updateLayout(on screen: NSScreen, animated: Bool = false) {
        guard let center else { return }
        endReveal()
        let visible = screen.visibleFrame
        let anchor = Self.fittedCenter(center, in: visible)
        self.center = anchor
        let diameter = Self.diameter
        let showingTools = expanded && secondsRemaining == 0 && !dropTargeted
        let wide = expanded || secondsRemaining > 0 || dropTargeted
        let width = wide ? Self.toolbarWidth : diameter
        toolbarGlass.isHidden = !wide || !useGlass
        surface.layer?.backgroundColor = wide && !useGlass ? toolbarColor?.cgColor : nil
        surface.layer?.borderWidth = wide && !useGlass ? 1 : 0
        handle.dropTargeted = dropTargeted
        let opensLeft = anchor.x > visible.midX
        let handleOrigin = opensLeft ? width - diameter : 0
        var frame = CGRect(x: anchor.x - diameter / 2 - handleOrigin, y: anchor.y - diameter / 2,
                           width: width, height: diameter)
        if idle && !wide {
            let neighbors = NSScreen.screens.map(\.frame).filter { $0 != screen.frame }
            frame = Self.edgeFrame(frame, on: screen.frame, avoiding: neighbors, visible: Self.edgeSliver)
        }
        if self.frame != frame {
            if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Self.slideDuration
                    animator().setFrame(frame, display: true)
                }
            } else {
                setFrame(frame, display: true)
            }
        }
        handle.frame = CGRect(x: handleOrigin, y: 0, width: diameter, height: diameter)
        let label = secondsRemaining > 0 ? "取消延时截图" : expanded ? "收起桌面工具" : "展开桌面工具"
        handle.setAccessibilityLabel(label)
        handle.toolTip = secondsRemaining > 0 ? label : "\(label) · 双击截图"
        let toolOrigin = opensLeft ? 4.0 : diameter + 4
        for (index, button) in tools.enumerated() {
            button.frame = CGRect(x: toolOrigin + CGFloat(index) * 34, y: 4, width: 34, height: 34)
            button.isHidden = !showingTools
        }
        countdown.frame = CGRect(x: toolOrigin, y: 4, width: 136, height: 34)
        countdown.title = "\(secondsRemaining) 秒 · 取消"
        countdown.setAccessibilityLabel("\(secondsRemaining) 秒，取消延时截图")
        countdown.isHidden = secondsRemaining == 0
        dropLabel.frame = CGRect(x: toolOrigin, y: 12, width: 136, height: 18)
        dropLabel.isHidden = !dropTargeted
    }

    private func wake(on screen: NSScreen) {
        idleTask?.cancel()
        let wasIdle = idle
        idle = false
        if wasIdle || revealTask == nil || secondsRemaining > 0 || dropTargeted {
            updateLayout(on: screen, animated: wasIdle)
        }
        if wasIdle { fade(to: 1) }
    }

    private func scheduleIdle() {
        idleTask?.cancel()
        guard isVisible, press == nil, !dropTargeted, secondsRemaining == 0 else { return }
        idleTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) }
            catch { return }
            guard let self, isVisible, !frame.contains(NSEvent.mouseLocation), let screen = anchorScreen else { return }
            if expanded {
                expanded = false
                revealTools(on: screen)
                if let revealTask { await revealTask.value }
                guard !Task.isCancelled, isVisible, !expanded, press == nil, !dropTargeted, secondsRemaining == 0,
                      !frame.contains(NSEvent.mouseLocation) else { return }
            }
            idle = true
            updateLayout(on: screen, animated: true)
            fade(to: Self.idleAlpha)
        }
    }

    private func fade(to opacity: CGFloat) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            alphaValue = opacity
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            animator().alphaValue = opacity
        }
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown where handle.frame.contains(surface.convert(event.locationInWindow, from: nil)):
            guard let center, let screen = anchorScreen else { break }
            press = (NSEvent.mouseLocation, center)
            moved = false
            wake(on: screen)
            handle.highlight(true)
            return
        case .leftMouseDragged:
            guard let press else { break }
            let pointer = NSEvent.mouseLocation
            let dx = pointer.x - press.pointer.x, dy = pointer.y - press.pointer.y
            if moved || max(abs(dx), abs(dy)) >= 4 {
                if !moved {
                    cancelCountdown()
                    expanded = false
                    moved = true
                    handle.highlight(false)
                }
                if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? anchorScreen {
                    center = CGPoint(x: press.center.x + dx, y: press.center.y + dy)
                    updateLayout(on: screen)
                }
            }
            return
        case .leftMouseUp where press != nil:
            press = nil
            handle.highlight(false)
            if moved, let center, let screen = anchorScreen {
                let position = Self.fittedCenter(center, in: screen.visibleFrame, snapping: true)
                self.center = position
                defaults.set(NSStringFromPoint(position), forKey: Self.positionKey)
                updateLayout(on: screen)
            } else if event.clickCount == 2, secondsRemaining == 0 {
                screenshot()
            } else {
                toggleTools()
            }
            scheduleIdle()
            return
        default: break
        }
        super.sendEvent(event)
    }

    private func endReveal() {
        revealTask?.cancel()
        revealTask = nil
        surface.layer?.mask = nil
        for button in tools { button.isEnabled = true }
    }

    // Only reveal the toolbar. The handle stays at its screen position on either edge.
    private func revealTools(on screen: NSScreen) {
        let previous = (surface.layer?.mask as? CAShapeLayer)?.presentation()?.path
        endReveal()
        if expanded { updateLayout(on: screen) }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = surface.layer else {
            updateLayout(on: screen)
            return
        }
        func outline(_ rect: CGRect) -> CGPath {
            CGPath(roundedRect: rect, cornerWidth: Self.diameter / 2, cornerHeight: Self.diameter / 2, transform: nil)
        }
        let mask = CAShapeLayer()
        mask.frame = layer.bounds
        mask.path = outline(expanded ? surface.bounds : handle.frame)
        layer.mask = mask
        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = previous ?? outline(expanded ? handle.frame : surface.bounds)
        animation.toValue = mask.path
        animation.duration = Self.slideDuration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        mask.add(animation, forKey: "reveal")
        if !expanded {
            handle.setAccessibilityLabel("展开桌面工具")
            for button in tools { button.isEnabled = false }
        }
        revealTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.slideDuration)) } catch { return }
            guard let self else { return }
            endReveal()
            if !expanded { updateLayout(on: screen) }
        }
    }

    @objc private func toggleTools() {
        guard let screen = anchorScreen else { return }
        if secondsRemaining > 0 {
            cancelCountdown()
            updateLayout(on: screen)
        } else {
            expanded.toggle()
            revealTools(on: screen)
        }
        scheduleIdle()
    }

    @objc private func toggleCountdown() {
        if secondsRemaining > 0 {
            cancelCountdown()
            if let screen = anchorScreen { wake(on: screen) }
            scheduleIdle()
            return
        }
        guard canDelayCapture?() == true else { return }
        expanded = false
        secondsRemaining = 3
        if let screen = anchorScreen { wake(on: screen) }
        countdownTask = Task { [weak self] in
            for seconds in (0..<3).reversed() {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                guard let self else { return }
                secondsRemaining = seconds
                if let screen = anchorScreen { updateLayout(on: screen) }
            }
            guard let self else { return }
            countdownTask = nil
            if canDelayCapture?() == true { screenshot() }
            else { scheduleIdle() }
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        secondsRemaining = 0
    }

    @objc private func screenshot() { perform(.screenshot) }
    @objc private func quickPanel() { perform(.quickPanel) }
    @objc private func pinClipboard() { perform(.pinClipboard) }

    private func perform(_ action: HotKeyAction) {
        expanded = false
        endReveal()
        if let screen = anchorScreen { wake(on: screen) }
        scheduleIdle()
        onAction?(action)
    }

    private func setDropTargeted(_ targeted: Bool) {
        guard dropTargeted != targeted else { return }
        dropTargeted = targeted
        if targeted { cancelCountdown() }
        if let screen = anchorScreen, isVisible { wake(on: screen) }
        if !targeted { scheduleIdle() }
    }

    private class Button: NSButton {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private final class BallButton: Button {
        var dropTargeted = false { didSet { if oldValue != dropTargeted { needsDisplay = true } } }
        var isHovered = false { didSet { needsDisplay = true } }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            isBordered = false
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                           owner: self, userInfo: nil))
        }

        required init?(coder: NSCoder) { nil }

        override func mouseEntered(with event: NSEvent) { isHovered = true }
        override func mouseExited(with event: NSEvent) { isHovered = false }

        override func draw(_ dirtyRect: NSRect) {
            let color = WorkspaceTheme.Palette.color
            let lime = color(0xe6f779)
            let disk = NSBezierPath(ovalIn: bounds)
            NSGradient(colors: [color(0x55454b), color(0x2b212d), color(0x19141c)])?
                .draw(in: disk, angle: isFlipped ? 72 : -72)
            if isHovered && !isHighlighted {
                NSColor.white.withAlphaComponent(0.08).setFill()
                disk.fill()
            }
            let width: CGFloat = dropTargeted ? 2 : 0.5
            let rim = NSBezierPath(ovalIn: bounds.insetBy(dx: width / 2, dy: width / 2))
            rim.lineWidth = width
            (dropTargeted ? lime : NSColor.white.withAlphaComponent(isHovered ? 0.32 : 0.16)).setStroke()
            rim.stroke()

            // Draw the folded ribbon independently of the square app icon.
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            let transform = NSAffineTransform()
            transform.translateX(by: bounds.midX, yBy: bounds.midY)
            let scale: CGFloat = isHighlighted ? 0.92 : 1
            transform.scaleX(by: scale, yBy: isFlipped ? scale : -scale)
            transform.concat()
            let diagonal = NSBezierPath()
            diagonal.move(to: CGPoint(x: 2, y: -5))
            diagonal.line(to: CGPoint(x: 10.5, y: -5))
            diagonal.line(to: CGPoint(x: -2, y: 5))
            diagonal.line(to: CGPoint(x: -10.5, y: 5))
            diagonal.close()
            NSGradient(starting: color(0x91a238), ending: lime)?.draw(in: diagonal, angle: 135)
            lime.setFill()
            for y: CGFloat in [-10, 4.5] {
                NSBezierPath(roundedRect: CGRect(x: -10.5, y: y, width: 21, height: 5.5),
                             xRadius: 1.3, yRadius: 1.3).fill()
            }
        }
    }

    private final class Surface: NSView {
        private static let dropTypes: [NSPasteboard.PasteboardType] = [.fileURL, .string, .URL, .png, .tiff]
            + [UTType.jpeg, .heic, .gif, .webP, .bmp].map { .init($0.identifier) }
        private var tracking: NSTrackingArea?
        private var ball: DesktopFloatingBall? { window as? DesktopFloatingBall }

        init() {
            super.init(frame: .zero)
            registerForDraggedTypes(Self.dropTypes)
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            if let ball, let screen = ball.anchorScreen { ball.wake(on: screen) }
        }

        override func mouseExited(with event: NSEvent) { ball?.scheduleIdle() }

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            guard sender.draggingSourceOperationMask.contains(.copy),
                  sender.draggingPasteboard.availableType(from: Self.dropTypes) != nil else { return [] }
            ball?.setDropTargeted(true)
            return .copy
        }

        override func draggingExited(_ sender: (any NSDraggingInfo)?) { ball?.setDropTargeted(false) }

        override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { ball?.dropTargeted == true }

        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            ball?.expanded = false
            ball?.setDropTargeted(false)
            return ball?.onDrop?(sender.draggingPasteboard) == true
        }

        override func draggingEnded(_ sender: any NSDraggingInfo) { ball?.setDropTargeted(false) }
    }
}
