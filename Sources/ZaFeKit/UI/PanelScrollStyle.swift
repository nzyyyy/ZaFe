import AppKit
import SwiftUI

/// 从滚动容器外框计算内容宽度，让右边距容纳滚动条，短列表也保留同一边界。
struct PanelScrollView<Content: View>: View {
    var margin: CGFloat = PanelScrollStyling.columnInset
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                content().panelColumn(width: viewport.size.width, margin: margin)
            }
        }
    }
}

extension View {
    func panelColumn(width: CGFloat, margin: CGFloat = PanelScrollStyling.columnInset) -> some View {
        frame(width: max(0, width - 2 * margin))
            .padding(.leading, margin)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 把 SwiftUI 内部创建的滚动视图换成面板专用的滚动条。
@MainActor
enum PanelScrollStyling {
    static let columnInset: CGFloat = 17
    static let rowLeadingInset: CGFloat = 8

    static func apply(in root: NSView, theme: WorkspaceTheme = .native) {
        for view in root.subviews {
            guard let scrollView = view as? NSScrollView else {
                apply(in: view, theme: theme)
                continue
            }
            apply(to: scrollView, theme: theme)
        }
    }

    static func apply(to scrollView: NSScrollView, theme: WorkspaceTheme) {
        guard scrollView.hasVerticalScroller || scrollView.hasHorizontalScroller else { return }
        // 传统样式允许接管滑轨与滑块的绘制，同时保留滚动视图的键盘和拖拽行为。
        if scrollView.scrollerStyle != .legacy { scrollView.scrollerStyle = .legacy }
        if scrollView.hasVerticalScroller {
            if let scroller = scrollView.verticalScroller as? PanelScroller { scroller.theme = theme }
            else { scrollView.verticalScroller = PanelScroller(scrollView: scrollView, theme: theme, horizontal: false) }
        }
        if scrollView.hasHorizontalScroller {
            if let scroller = scrollView.horizontalScroller as? PanelScroller { scroller.theme = theme }
            else { scrollView.horizontalScroller = PanelScroller(scrollView: scrollView, theme: theme, horizontal: true) }
        }
    }
}

/// 使用面板滚动条样式的宿主视图，每次布局时校正 SwiftUI 可能重建的滚动视图。
class PanelHostingView<Content: View>: NSHostingView<Content> {
    var themeProvider: () -> WorkspaceTheme = { .native }

    override func layout() {
        super.layout()
        PanelScrollStyling.apply(in: self, theme: themeProvider())
    }
}

/// 面板滚动条：不画滑轨，用低对比度细滑块代替系统样式，滚动或悬停时出现，静止后淡出。
@MainActor
private final class PanelScroller: NSScroller {
    var theme: WorkspaceTheme = .native {
        didSet { if theme != oldValue { needsDisplay = true } }
    }
    private let horizontal: Bool
    private var hovering = false
    private var trackingArea: NSTrackingArea?
    private var fadeTask: Task<Void, Never>?

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    init(scrollView: NSScrollView, theme: WorkspaceTheme, horizontal: Bool) {
        self.horizontal = horizontal
        self.theme = theme
        super.init(frame: .zero)
        alphaValue = 0
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipViewDidScroll),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    }

    required init?(coder: NSCoder) { nil }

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
        let rect = horizontal
            ? NSRect(x: knob.minX + 2, y: bounds.midY - width / 2, width: knob.width - 4, height: width)
            : NSRect(x: bounds.maxX - 3 - width, y: knob.minY + 2, width: width, height: knob.height - 4)
        guard rect.width > 0, rect.height > 0 else { return }
        let palette = theme.palette
        (palette.map { hovering ? $0.thumbHover : $0.thumb }
            ?? NSColor.labelColor.withAlphaComponent(hovering ? 0.45 : 0.24)).setFill()
        let radius = min(width / 2, theme.scrollRadius)
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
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
