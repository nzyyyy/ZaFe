import AppKit

struct CaptureStyleChoice {
    let title: String
    var preview: NSImage?
    var shortcut: String?
}

@MainActor
struct CaptureStylePreview {
    static let accent = NSColor(srgbRed: 0.47, green: 0.74, blue: 1, alpha: 1)
    let palette: WorkspaceTheme.Palette?
    var ink: NSColor { palette?.ink ?? .labelColor }
    var accent: NSColor { palette?.accent ?? Self.accent }

    init(_ theme: WorkspaceTheme) { palette = theme.palette }

    func choice(_ option: any CaptureStyleOption) -> CaptureStyleChoice {
        CaptureStyleChoice(title: option.title, preview: image(for: option))
    }

    func symbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        return image?.withSymbolConfiguration(.init(pointSize: 15, weight: .medium).applying(.init(paletteColors: [ink])))
    }

    private func image(for option: any CaptureStyleOption) -> NSImage? {
        switch option {
        case let line as CaptureLineStyle:
            return pathImage { _ in
                let path = segment(from: CGPoint(x: 2, y: 10), to: CGPoint(x: 50, y: 10))
                line.apply(to: path, width: 1.7)
                return [(path, false)]
            }
        case let arrow as CaptureArrowStyle:
            return pathImage { box in
                let layout = CaptureMarkLayout(CaptureMark(tool: .arrow, points: [CGPoint(x: 0.09, y: 0.5), CGPoint(x: 0.92, y: 0.5)],
                    relativeSize: 0.09, style: CaptureStyle(arrow: arrow)), in: box)
                let heads = layout.arrowParts()
                return [.filled, .outline].contains(arrow) ? heads : [(layout.linePath(), false)] + heads
            }
        case let mode as CaptureLineMode:
            return pathImage { box in
                let points = [CGPoint(x: 0.05, y: 0.70), CGPoint(x: 0.45, y: 0.20), CGPoint(x: 0.95, y: 0.57)]
                let layout = CaptureMarkLayout(CaptureMark(tool: .line, points: points, relativeSize: 0.08,
                    style: CaptureStyle(lineMode: mode)), in: box)
                return [(layout.linePath(), mode == .fill)]
            }
        case let endpoint as CaptureEndpoint:
            return pathImage { box in
                let origin = CGPoint(x: 6, y: 10), tip = CGPoint(x: 44, y: 10)
                let layout = CaptureMarkLayout(CaptureMark(tool: .line, points: []), in: box)
                return [(segment(from: origin, to: tip), false)] + layout.endpoint(endpoint, at: tip, from: origin, width: 2.3)
            }
        case let area as CaptureArea:
            return symbol(["rectangle", "paintbrush.pointed", "circle"][area.rawValue])
        case let effect as CaptureRedaction:
            return symbol(["square.grid.3x3.fill", "circle.lefthalf.filled.righthalf.striped.horizontal", "eraser.line.dashed"][effect.rawValue])
        case let badge as CaptureBadge:
            return label("1", badge: badge)
        case let format as CaptureNumberFormat:
            return label(format.label(2))
        case let link as CaptureMagnifierLink:
            return symbol(["line.diagonal", "dot.circle.and.hand.point.up.left.fill", "rectangle.on.rectangle", "minus"][link.rawValue])
        case let position as CaptureWatermarkPosition:
            return symbol(["square.grid.3x3", "align.horizontal.left", "align.vertical.top", "align.horizontal.right",
                           "align.horizontal.left", "align.vertical.bottom", "align.horizontal.right", "align.horizontal.center"][position.rawValue])
        case let effect as CaptureOutputEffect:
            return symbol(["minus", "square.on.square", "rectangle.inset.filled"][effect.rawValue])
        default: return nil
        }
    }

    private func label(_ title: String, badge: CaptureBadge = .text) -> NSImage {
        NSImage(size: CGSize(width: 52, height: 20), flipped: false) { _ in
            let box = CGRect(x: 16, y: 1, width: 20, height: 18)
            let shape = badge == .roundedSquare
                ? NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4) : NSBezierPath(ovalIn: box)
            if [.solid, .roundedSquare, .outlined].contains(badge) {
                (badge == .outlined ? accent.withAlphaComponent(0.32) : accent).setFill()
                shape.fill()
            }
            if badge == .hollow || badge == .outlined {
                accent.setStroke()
                shape.lineWidth = 1.4
                shape.stroke()
            }
            let color = [.solid, .roundedSquare].contains(badge) ? (palette?.onAccent ?? .black) : ink
            let text = NSAttributedString(string: title, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                                                                      .foregroundColor: color])
            let size = text.size()
            text.draw(at: CGPoint(x: (52 - size.width) / 2, y: (20 - size.height) / 2))
            return true
        }
    }

    private func pathImage(_ draw: @escaping (CGRect) -> [(path: NSBezierPath, fill: Bool)]) -> NSImage {
        NSImage(size: CGSize(width: 52, height: 20), flipped: false) { rect in
            ink.setStroke()
            ink.setFill()
            for (path, fill) in draw(rect) {
                path.lineWidth = 1.7
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                if fill { path.fill() } else { path.stroke() }
            }
            return true
        }
    }

    private func segment(from start: CGPoint, to end: CGPoint) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: start)
        path.line(to: end)
        return path
    }
}

@MainActor
final class CaptureStyleMenuRow: NSButton {
    var workspaceTheme: WorkspaceTheme = .native
    private let choice: CaptureStyleChoice
    private let chosen: Bool
    private let disclosure: Bool
    private var tracking: NSTrackingArea?
    private var hovering = false

    init(_ choice: CaptureStyleChoice, chosen: Bool = false, disclosure: Bool = false, width: CGFloat = 238) {
        self.choice = choice
        self.chosen = chosen
        self.disclosure = disclosure
        super.init(frame: .zero)
        setAccessibilityLabel(choice.title)
        if chosen { setAccessibilityValue("已选择") }
        toolTip = choice.title
        isBordered = false
        focusRingType = .none
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: 32).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        let event = NSApp?.currentEvent?.type
        focusRingType = event == .keyDown || event == .keyUp ? .exterior : .none
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 2, dy: 2) }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: workspaceTheme.buttonRadius, yRadius: workspaceTheme.buttonRadius).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let previewStyle = CaptureStylePreview(workspaceTheme)
        let palette = previewStyle.palette
        let accent = previewStyle.accent
        if hovering || isHighlighted || chosen {
            let fill = chosen ? palette?.selection ?? accent.withAlphaComponent(hovering ? 0.28 : 0.19)
                : palette?.control ?? NSColor.white.withAlphaComponent(0.09)
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: workspaceTheme.buttonRadius, yRadius: workspaceTheme.buttonRadius).fill()
        }
        if chosen {
            accent.setFill()
            NSBezierPath(roundedRect: CGRect(x: 3, y: bounds.midY - 7, width: 2, height: 14), xRadius: 1, yRadius: 1).fill()
        }
        let previewWidth: CGFloat = choice.preview == nil ? 0 : choice.preview?.size.width == 52 ? 61 : 28
        if let preview = choice.preview {
            let dest = CGRect(x: 11, y: bounds.midY - preview.size.height / 2, width: preview.size.width, height: preview.size.height)
            preview.draw(in: dest, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let title = choice.title as NSString
        let font = NSFont.systemFont(ofSize: 12, weight: chosen ? .semibold : .medium)
        let titleX = 12 + previewWidth
        let textHeight: CGFloat = 16
        title.draw(in: CGRect(x: titleX, y: bounds.midY - textHeight / 2, width: max(0, bounds.width - titleX - 32), height: textHeight),
                   withAttributes: [.font: font, .paragraphStyle: paragraph, .foregroundColor: previewStyle.ink])
        if let shortcut = choice.shortcut {
            let key = NSAttributedString(string: shortcut, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium),
                                                                        .foregroundColor: palette?.muted ?? NSColor.secondaryLabelColor])
            let size = key.size()
            key.draw(at: CGPoint(x: bounds.maxX - 11 - size.width, y: bounds.midY - size.height / 2))
        } else if chosen || disclosure {
            previewStyle.symbol(chosen ? "checkmark" : "chevron.right")?.draw(
                in: CGRect(x: bounds.maxX - 24, y: bounds.midY - 6, width: 12, height: 12),
                from: .zero, operation: .sourceOver, fraction: 0.85, respectFlipped: true, hints: nil)
        }
    }
}
