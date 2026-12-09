import AppKit
import SwiftUI

/// 把 SwiftUI 内部创建的滚动视图换成面板专用的滚动条。
@MainActor
enum PanelScrollStyling {
    static func apply(in root: NSView) {
        for view in root.subviews {
            guard let scrollView = view as? NSScrollView else {
                apply(in: view)
                continue
            }
            guard scrollView.hasVerticalScroller, !(scrollView.verticalScroller is PanelScroller) else { continue }
            // 固定为传统样式，才能接管滑轨与滑块的绘制和显隐；SwiftUI 默认可能按系统设置使用悬浮样式。
            scrollView.scrollerStyle = .legacy
            let scroller = PanelScroller()
            scroller.trackScrolling(in: scrollView)
            scrollView.verticalScroller = scroller
        }
    }
}

/// 使用面板滚动条样式的宿主视图，每次布局时校正 SwiftUI 可能重建的滚动视图。
final class PanelHostingView<Content: View>: NSHostingView<Content> {
    override func layout() {
        super.layout()
        PanelScrollStyling.apply(in: self)
    }
}

/// 面板滚动条：不画滑轨，用低对比度细滑块代替系统样式，滚动或悬停时出现，静止后淡出。
@MainActor
private final class PanelScroller: NSScroller {
    private var hovering = false
    private var trackingArea: NSTrackingArea?
    private var fadeTask: Task<Void, Never>?

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        alphaValue = 0
    }

    required init?(coder: NSCoder) { nil }

    func trackScrolling(in scrollView: NSScrollView) {
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipViewDidScroll),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    }

    @objc private func clipViewDidScroll(_ notification: Notification) {
        reveal()
        scheduleHide(after: .milliseconds(900))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        reveal()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        scheduleHide(after: .milliseconds(400))
        needsDisplay = true
    }

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        let width: CGFloat = hovering ? 8 : 6
        let rect = NSRect(x: bounds.maxX - 3 - width, y: knob.minY + 2,
                          width: width, height: max(0, knob.height - 4))
        guard rect.height > 0 else { return }
        NSColor.labelColor.withAlphaComponent(hovering ? 0.45 : 0.24).setFill()
        NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    private func reveal() {
        fadeTask?.cancel()
        fadeTask = nil
        guard alphaValue < 1 else { return }
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0.12
        animator().alphaValue = 1
        NSAnimationContext.endGrouping()
        needsDisplay = true
    }

    private func scheduleHide(after delay: Duration) {
        fadeTask?.cancel()
        fadeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !self.hovering else { return }
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0.22
            self.animator().alphaValue = 0
            NSAnimationContext.endGrouping()
        }
    }
}
