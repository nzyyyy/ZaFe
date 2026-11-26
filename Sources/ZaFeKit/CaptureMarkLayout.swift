import AppKit

enum CaptureMarkDrag {
    case move, resize(x: Int, y: Int), rotate, endpoint(Int), bend
}

@MainActor
struct CaptureMarkLayout {
    let mark: CaptureMark
    let bounds: CGRect
    let points: [CGPoint]
    let frame: CGRect
    let stroke: CGFloat
    let font: NSFont?
    let labelSize: CGSize

    init(_ mark: CaptureMark, in bounds: CGRect) {
        self.mark = mark
        self.bounds = bounds
        points = mark.points.map {
            CGPoint(x: bounds.minX + $0.x * bounds.width, y: bounds.minY + $0.y * bounds.height)
        }
        let first = points.first ?? .zero
        let baseStroke = max(1, min(bounds.width, bounds.height) * 0.007)
        let configured = mark.configuredSize(in: bounds)
        stroke = configured ?? (mark.tool == .highlight ? baseStroke * 4 : baseStroke)
        if mark.tool == .text || mark.tool == .number {
            let labelFont = NSFont.systemFont(ofSize: configured ?? max(10, baseStroke * 4), weight: .semibold)
            font = labelFont
            labelSize = (mark.text as NSString).size(withAttributes: [.font: labelFont])
            let diameter = max(labelSize.width, labelSize.height) + (configured.map { $0 * 0.75 } ?? baseStroke * 3)
            let size = mark.tool == .number ? CGSize(width: diameter, height: diameter) : labelSize
            frame = CGRect(origin: first, size: size)
        } else {
            font = nil
            labelSize = .zero
            var left = first.x, right = first.x, top = first.y, bottom = first.y
            for point in points.dropFirst() {
                left = min(left, point.x)
                right = max(right, point.x)
                top = min(top, point.y)
                bottom = max(bottom, point.y)
            }
            frame = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }
    }

    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    var transform: CGAffineTransform {
        CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: mark.rotation ?? 0)
            .translatedBy(x: -center.x, y: -center.y)
    }

    var isLine: Bool { mark.tool == .arrow || (mark.tool == .highlight && mark.highlightShape != .rectangle) }

    private var midpoint: CGPoint {
        CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)
    }

    private var middle: CGPoint { points.count > 2 ? points[2] : midpoint }

    private var arrowControl: CGPoint {
        CGPoint(x: middle.x * 2 - midpoint.x, y: middle.y * 2 - midpoint.y)
    }

    func linePath() -> NSBezierPath {
        let path = NSBezierPath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if mark.tool == .arrow, points.count > 2 {
            let end = points[1]
            let control = arrowControl
            path.curve(to: end, controlPoint1: CGPoint(x: (first.x + 2 * control.x) / 3, y: (first.y + 2 * control.y) / 3),
                       controlPoint2: CGPoint(x: (end.x + 2 * control.x) / 3, y: (end.y + 2 * control.y) / 3))
        } else {
            for point in points.dropFirst() { path.line(to: point) }
        }
        if mark.tool == .arrow, points.count >= 2 {
            let end = points[1], control = arrowControl
            let angle = atan2(end.y - control.y, end.x - control.x)
            for delta in [-CGFloat.pi / 6, CGFloat.pi / 6] {
                path.move(to: end)
                path.line(to: CGPoint(x: end.x - cos(angle + delta) * stroke * 4,
                                      y: end.y - sin(angle + delta) * stroke * 4))
            }
        }
        return path
    }

    func contains(_ position: CGPoint) -> Bool {
        let local = position.applying(transform.inverted())
        if isLine {
            return linePath().cgPath.copy(strokingWithWidth: stroke + 12, lineCap: .round, lineJoin: .round, miterLimit: 1)
                .contains(local)
        }
        let tolerance = [.rectangle, .ellipse].contains(mark.tool) ? max(6, stroke / 2 + 4) : 6
        let target = frame.insetBy(dx: -tolerance, dy: -tolerance)
        return mark.tool == .ellipse ? NSBezierPath(ovalIn: target).contains(local) : target.contains(local)
    }

    var handles: [(CaptureMarkDrag, CGPoint)] {
        if mark.tool == .pencil || (mark.tool == .highlight && mark.highlightShape == nil) { return [] }
        if isLine, points.count >= 2 {
            var result: [(CaptureMarkDrag, CGPoint)] = [(.endpoint(0), points[0]), (.endpoint(1), points[1])]
            if mark.tool == .arrow { result.append((.bend, middle)) }
            return result
        }
        let corners = [(0, 0), (1, 0), (2, 0), (0, 1), (2, 1), (0, 2), (1, 2), (2, 2)]
        let anchors = mark.tool == .text || mark.tool == .number ? [(2, 2)] : corners
        var result = anchors.map { x, y in (CaptureMarkDrag.resize(x: x, y: y), anchor(x: x, y: y).applying(transform)) }
        if [.rectangle, .ellipse, .text].contains(mark.tool) {
            let top = CGPoint(x: frame.midX, y: frame.minY - 20).applying(transform)
            let bottom = CGPoint(x: frame.midX, y: frame.maxY + 20).applying(transform)
            let visible = bounds.insetBy(dx: 5, dy: 5)
            let point = visible.contains(top) ? top : bottom
            let x = min(visible.maxX, max(visible.minX, point.x))
            let y = min(visible.maxY, max(visible.minY, point.y))
            result.append((.rotate, CGPoint(x: x, y: y)))
        }
        return result
    }

    func changed(by drag: CaptureMarkDrag, from start: CGPoint, to end: CGPoint, constrained: Bool) -> CaptureMark {
        var updated = mark
        switch drag {
        case .move:
            var dx = end.x - start.x, dy = end.y - start.y
            if constrained {
                if abs(dx) >= abs(dy) { dy = 0 } else { dx = 0 }
            }
            updated.points = points.map { normalized(CGPoint(x: $0.x + dx, y: $0.y + dy)) }
        case .endpoint(let index):
            guard updated.points.indices.contains(index) else { return updated }
            let target = constrained ? aligned(end, from: points[index == 0 ? 1 : 0]) : end
            updated.points[index] = normalized(target)
        case .bend:
            if updated.points.count > 2 { updated.points[2] = normalized(end) }
            else { updated.points.append(normalized(end)) }
        case .rotate:
            let delta = atan2(end.y - center.y, end.x - center.x) - atan2(start.y - center.y, start.x - center.x)
            let angle = (mark.rotation ?? 0) + delta
            let step = CGFloat.pi / 12
            let value = constrained ? (angle / step).rounded() * step : angle
            updated.rotation = atan2(sin(value), cos(value))
        case .resize(let x, let y):
            let fixed = anchor(x: 2 - x, y: 2 - y)
            let corner = anchor(x: x, y: y)
            let local = end.applying(transform.inverted())
            if let font {
                let dx = corner.x - fixed.x, dy = corner.y - fixed.y
                let scale = ((local.x - fixed.x) * dx + (local.y - fixed.y) * dy) / max(1, dx * dx + dy * dy)
                let size = min(120, max(1, font.pointSize * scale))
                updated.relativeSize = size / max(1, min(bounds.width, bounds.height))
                let resized = Self(updated, in: bounds)
                let oldAnchor = fixed.applying(transform)
                let newAnchor = resized.frame.origin.applying(resized.transform)
                updated.points[0] = normalized(CGPoint(x: frame.minX + oldAnchor.x - newAnchor.x,
                                                       y: frame.minY + oldAnchor.y - newAnchor.y))
            } else {
                var width = x == 1 ? frame.width : max(3, (local.x - fixed.x) * CGFloat(x - 1))
                var height = y == 1 ? frame.height : max(3, (local.y - fixed.y) * CGFloat(y - 1))
                if constrained, x != 1, y != 1 {
                    width = max(width, height)
                    height = width
                }
                let midpoint = CGPoint(x: fixed.x + CGFloat(x - 1) * width / 2, y: fixed.y + CGFloat(y - 1) * height / 2)
                    .applying(transform)
                updated.points = [normalized(CGPoint(x: midpoint.x - width / 2, y: midpoint.y - height / 2)),
                                  normalized(CGPoint(x: midpoint.x + width / 2, y: midpoint.y + height / 2))]
            }
        }
        return updated
    }

    func aligned(_ position: CGPoint, from origin: CGPoint) -> CGPoint {
        let dx = position.x - origin.x, dy = position.y - origin.y
        let step = CGFloat.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        let length = hypot(dx, dy)
        return CGPoint(x: origin.x + cos(angle) * length, y: origin.y + sin(angle) * length)
    }

    private func anchor(x: Int, y: Int) -> CGPoint {
        CGPoint(x: frame.minX + frame.width * CGFloat(x) / 2, y: frame.minY + frame.height * CGFloat(y) / 2)
    }

    private func normalized(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - bounds.minX) / max(1, bounds.width), y: (point.y - bounds.minY) / max(1, bounds.height))
    }
}
