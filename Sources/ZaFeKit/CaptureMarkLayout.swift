import AppKit

enum CaptureMarkDrag {
    case move, resize(x: Int, y: Int), rotate, endpoint(Int), bend, radius, arcStart, arcEnd, innerRadius, pointer, note, sample, magnified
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
    let labelWidth: CGFloat
    let paragraph: NSParagraphStyle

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
        let paragraph = NSMutableParagraphStyle()
        paragraph.baseWritingDirection = .natural
        let wrap = mark.appearance.textStyle.wrap ?? .none
        paragraph.lineBreakMode = wrap == .character ? .byCharWrapping : .byWordWrapping
        self.paragraph = paragraph
        if mark.tool == .text || mark.tool == .number {
            let labelFont = Self.font(for: mark.appearance.textStyle, size: configured ?? max(10, baseStroke * 4))
            let font = mark.tool == .number && mark.appearance.numberScale != nil
                ? NSFont(descriptor: labelFont.fontDescriptor, size: labelFont.pointSize * (mark.appearance.numberScale ?? 1)) ?? labelFont
                : labelFont
            self.font = font
            labelWidth = mark.tool == .text && wrap != .none ? max(font.pointSize, bounds.maxX - first.x - padding(for: mark, bounds: bounds)) : .greatestFiniteMagnitude
            let measured = (mark.text as NSString).boundingRect(with: CGSize(width: labelWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font, .paragraphStyle: paragraph])
            labelSize = CGSize(width: ceil(max(1, measured.width)), height: ceil(max(font.ascender - font.descender + font.leading, measured.height)))
            let diameter = max(labelSize.width, labelSize.height) + (configured.map { $0 * 0.75 } ?? baseStroke * 3)
            let size = mark.tool == .number ? CGSize(width: diameter, height: diameter) : labelSize
            frame = CGRect(origin: first, size: size)
        } else {
            font = nil
            labelSize = .zero
            labelWidth = .greatestFiniteMagnitude
            var left = first.x, right = first.x, top = first.y, bottom = first.y
            for point in (mark.tool == .magnifier ? Array(points.prefix(2)) : points).dropFirst() {
                left = min(left, point.x)
                right = max(right, point.x)
                top = min(top, point.y)
                bottom = max(bottom, point.y)
            }
            frame = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }
    }

    static func font(for style: CaptureTextStyle, size: CGFloat) -> NSFont {
        let size = min(1000, max(1, size))
        let system = NSFont.systemFont(ofSize: size, weight: style.bold == nil ? .semibold : style.bold == true ? .bold : .regular)
        var font = style.family.flatMap { NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: size) } ?? system
        if style.family != nil, style.bold == true { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if style.italic == true { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return font
    }

    var unit: CGFloat { min(bounds.width, bounds.height) / 100 }
    var radius: CGFloat { min(frame.width / 2, frame.height / 2, (mark.appearance.corner / 100) * min(bounds.width, bounds.height)) }
    var isEllipse: Bool { mark.tool == .ellipse || mark.appearance.area == .ellipse }
    var fill: Bool { mark.appearance.fill == true || mark.appearance.lineMode == .fill }
    var notePosition: CGPoint { point(mark.appearance.notePoint) ?? (mark.tool == .arrow ? middle : CGPoint(x: frame.maxX + stroke, y: frame.minY)) }
    var pointerPosition: CGPoint? { point(mark.appearance.pointer) }

    func point(_ value: CGPoint?) -> CGPoint? {
        value.map { CGPoint(x: bounds.minX + $0.x * bounds.width, y: bounds.minY + $0.y * bounds.height) }
    }

    var magnifiedRect: CGRect {
        let factor = min(8, max(1, mark.appearance.magnification ?? 2))
        let w = frame.width * factor, h = frame.height * factor
        let margin = stroke * 3
        let nextX = frame.maxX + w + margin <= bounds.maxX ? frame.maxX + margin : frame.minX - margin - w
        let x = min(max(bounds.minX, nextX), max(bounds.minX, bounds.maxX - w))
        let y = min(max(bounds.minY, frame.midY - h / 2), max(bounds.minY, bounds.maxY - h))
        let center = points.count > 2 ? points[2] : CGPoint(x: x + w / 2, y: y + h / 2)
        return CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
    }

    func shapePath(in rect: CGRect? = nil) -> NSBezierPath {
        let box = rect ?? frame
        guard isEllipse else {
            return radius > 0 ? NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius) : NSBezierPath(rect: box)
        }
        let sweep = min(360, max(1, mark.appearance.arcSweep ?? 360))
        let inner = min(0.98, max(0, mark.appearance.innerRadius ?? 0))
        guard mark.tool == .ellipse, sweep < 360 || inner > 0 else { return NSBezierPath(ovalIn: box) }
        let angle = mark.appearance.arcStart ?? 0
        let path = NSBezierPath()
        let steps = max(2, Int(ceil(sweep / 4)))
        path.move(to: ellipsePoint(angle, in: box))
        for index in 1...steps { path.line(to: ellipsePoint(angle + sweep * CGFloat(index) / CGFloat(steps), in: box)) }
        if inner > 0 {
            if sweep == 360 { path.close(); path.move(to: ellipsePoint(angle + sweep, in: box, scale: inner)) }
            for index in (0...steps).reversed() {
                path.line(to: ellipsePoint(angle + sweep * CGFloat(index) / CGFloat(steps), in: box, scale: inner))
            }
        } else if sweep < 360 {
            path.line(to: CGPoint(x: box.midX, y: box.midY))
        }
        path.close()
        return path
    }

    private func ellipsePoint(_ degrees: CGFloat, in box: CGRect, scale: CGFloat = 1) -> CGPoint {
        let angle = degrees * .pi / 180
        return CGPoint(x: box.midX + cos(angle) * box.width / 2 * scale, y: box.midY + sin(angle) * box.height / 2 * scale)
    }

    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    var transform: CGAffineTransform {
        CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: mark.rotation ?? 0)
            .translatedBy(x: -center.x, y: -center.y)
    }

    var isLine: Bool { [.arrow, .line].contains(mark.tool) || (mark.tool == .highlight && mark.highlightShape != .rectangle) }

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
        if mark.tool == .line, (mark.appearance.lineMode ?? .straight) == .straight, let last = points.last {
            path.line(to: last)
            return path
        }
        if mark.tool == .arrow, points.count > 2 {
            let end = points[1]
            let control = arrowControl
            path.curve(to: end, controlPoint1: CGPoint(x: (first.x + 2 * control.x) / 3, y: (first.y + 2 * control.y) / 3),
                       controlPoint2: CGPoint(x: (end.x + 2 * control.x) / 3, y: (end.y + 2 * control.y) / 3))
        } else if (mark.tool == .pencil && mark.appearance.smooth == true)
                    || (mark.tool == .line && mark.appearance.lineMode == .curve) {
            for i in 1..<points.count {
                let a = points[max(0, i - 2)], b = points[i - 1], c = points[i], d = points[min(points.count - 1, i + 1)]
                path.curve(to: c, controlPoint1: CGPoint(x: b.x + (c.x - a.x) / 6, y: b.y + (c.y - a.y) / 6),
                           controlPoint2: CGPoint(x: c.x - (d.x - b.x) / 6, y: c.y - (d.y - b.y) / 6))
            }
        } else if mark.tool == .line, mark.appearance.lineMode == .wave {
            for (a, b) in zip(points, points.dropFirst()) {
                let dx = b.x - a.x, dy = b.y - a.y, length = hypot(dx, dy)
                guard length > 0 else { continue }
                let cycles = min(500, max(1, Int((length / max(12, 8 * stroke)).rounded())))
                for i in 1...cycles * 12 {
                    let t = CGFloat(i) / CGFloat(cycles * 12)
                    let wave = sin(t * CGFloat(cycles) * 2 * .pi) * min(stroke * 1.5, length / 6)
                    path.line(to: CGPoint(x: a.x + dx * t - dy * wave / length, y: a.y + dy * t + dx * wave / length))
                }
            }
        } else {
            for point in points.dropFirst() { path.line(to: point) }
            if points.count == 1 { path.line(to: first) }
        }
        if mark.tool == .line, mark.appearance.lineMode == .fill { path.close() }
        return path
    }

    func arrowParts() -> [(path: NSBezierPath, fill: Bool)] {
        guard points.count >= 2 else { return [] }
        if mark.tool == .line {
            guard mark.appearance.lineMode != .fill else { return [] }
            let straight = (mark.appearance.lineMode ?? .straight) == .straight
            let next = points[straight ? points.count - 1 : 1]
            let prior = points[straight ? 0 : points.count - 2]
            return endpoint(mark.appearance.firstEndpoint ?? .none, at: points[0], from: next, width: stroke)
                + endpoint(mark.appearance.lastEndpoint ?? .none, at: points[points.count - 1], from: prior, width: stroke)
        }
        guard mark.tool == .arrow else { return [] }
        let first = points[0], last = points[1]
        let control = arrowControl
        let kind = mark.appearance.arrow ?? .open
        let head: CaptureEndpoint = [.solid, .solidDouble].contains(kind) ? .triangle : .arrow
        if kind == .outline || kind == .filled { return [(taperedArrow(), kind == .filled)] }
        if kind == .dimensionLine || kind == .dimensionArrow {
            let bars = endpoint(.slash, at: first, from: control, width: stroke, square: true)
                + endpoint(.slash, at: last, from: control, width: stroke, square: true)
            return kind == .dimensionLine ? bars : bars + endpoint(.triangle, at: first, from: control, width: stroke)
                + endpoint(.triangle, at: last, from: control, width: stroke)
        }
        let notch = kind == .classic || kind == .classicDouble
        let end = endpoint(head, at: last, from: control, width: stroke, notch: notch)
        if [.openDouble, .classicDouble, .solidDouble].contains(kind) {
            return end + endpoint(head, at: first, from: control, width: stroke, notch: notch)
        }
        return end
    }

    private func taperedArrow() -> NSBezierPath {
        let path = NSBezierPath()
        let first = points[0], last = points[1], control = arrowControl
        let distance = hypot(last.x - first.x, last.y - first.y)
        let width = min(stroke, distance / 10)
        func edge(_ t: CGFloat, offset: CGFloat) -> CGPoint {
            let u = 1 - t
            let x = u*u*first.x + 2*u*t*control.x + t*t*last.x
            let y = u*u*first.y + 2*u*t*control.y + t*t*last.y
            let dx = u*(control.x - first.x) + t*(last.x - control.x)
            let dy = u*(control.y - first.y) + t*(last.y - control.y)
            let length = max(0.001, hypot(dx, dy))
            return CGPoint(x: x - dy / length * offset, y: y + dx / length * offset)
        }
        let shoulder = max(0.5, 1 - 5 * width / max(1, distance))
        path.move(to: first)
        for i in 1...16 { path.line(to: edge(shoulder * CGFloat(i) / 16, offset: width * CGFloat(i) / 16)) }
        path.line(to: edge(shoulder, offset: width * 2.5))
        path.line(to: last)
        path.line(to: edge(shoulder, offset: -width * 2.5))
        for i in (0...16).reversed() { path.line(to: edge(shoulder * CGFloat(i) / 16, offset: -width * CGFloat(i) / 16)) }
        path.close()
        return path
    }

    func endpoint(_ type: CaptureEndpoint, at tip: CGPoint, from origin: CGPoint, width: CGFloat,
                  notch: Bool = false, square: Bool = false) -> [(path: NSBezierPath, fill: Bool)] {
        guard type != .none else { return [] }
        let angle = atan2(tip.y - origin.y, tip.x - origin.x)
        let length = min(width * 4, max(width * 2, hypot(tip.x - origin.x, tip.y - origin.y) * 0.8))
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: tip.x + cos(angle) * x - sin(angle) * y, y: tip.y + sin(angle) * x + cos(angle) * y)
        }
        let path = NSBezierPath()
        switch type {
        case .none: return []
        case .arrow, .triangle:
            path.move(to: at(-length, length / 2))
            path.line(to: tip)
            path.line(to: at(-length, -length / 2))
            if notch { path.line(to: at(-length * 0.7, 0)) }
            if type == .triangle || notch { path.close() }
            return [(path, type == .triangle || notch)]
        case .dot:
            let r = width * 1.2
            return [(NSBezierPath(ovalIn: CGRect(x: tip.x - r, y: tip.y - r, width: 2*r, height: 2*r)), true)]
        case .diamond:
            path.move(to: at(length / 2, 0))
            path.line(to: at(0, length / 3))
            path.line(to: at(-length / 2, 0))
            path.line(to: at(0, -length / 3))
            path.close()
            return [(path, true)]
        case .slash, .cross:
            let offset = square ? 0 : length / 4
            path.move(to: at(-offset, -length / 2))
            path.line(to: at(offset, length / 2))
            if type == .cross {
                path.move(to: at(-length / 2, length / 4))
                path.line(to: at(length / 2, -length / 4))
            }
            return [(path, false)]
        }
    }

    func contains(_ position: CGPoint) -> Bool {
        let local = position.applying(transform.inverted())
        if isLine {
            let path = linePath()
            if fill && path.contains(local) { return true }
            if path.cgPath.copy(strokingWithWidth: stroke + 12, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(local) { return true }
            return arrowParts().contains { part in
                (part.fill && part.path.contains(local)) || part.path.cgPath.copy(strokingWithWidth: stroke + 12,
                    lineCap: .round, lineJoin: .round, miterLimit: 1).contains(local)
            }
        }
        if mark.tool == .magnifier, magnifiedRect.contains(local) { return true }
        let tolerance = [.rectangle, .ellipse].contains(mark.tool) ? max(6, stroke / 2 + 4) : 6
        if mark.tool == .ellipse, (mark.appearance.arcSweep ?? 360) < 360 || (mark.appearance.innerRadius ?? 0) > 0 {
            let shape = shapePath()
            return shape.contains(local) || shape.cgPath.copy(strokingWithWidth: tolerance * 2, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(local)
        }
        let target = frame.insetBy(dx: -tolerance, dy: -tolerance)
        return isEllipse ? NSBezierPath(ovalIn: target).contains(local) : target.contains(local)
    }

    var handles: [(CaptureMarkDrag, CGPoint)] {
        if mark.freehand || mark.tool == .watermark { return [] }
        if isLine, points.count >= 2 {
            if mark.tool == .line {
                let endpoints = points.enumerated().map { (CaptureMarkDrag.endpoint($0.offset), $0.element) }
                return (mark.appearance.lineMode ?? .straight) == .straight
                    ? [endpoints[0], endpoints[endpoints.count - 1]] : endpoints
            }
            var result: [(CaptureMarkDrag, CGPoint)] = [(.endpoint(0), points[0]), (.endpoint(1), points[1])]
            if mark.tool == .arrow, CaptureAnnotationPreferences.current.showBend { result.append((.bend, middle)) }
            return result
        }
        let corners = [(0, 0), (1, 0), (2, 0), (0, 1), (2, 1), (0, 2), (1, 2), (2, 2)]
        let anchors = mark.tool == .text || mark.tool == .number ? [(2, 2)] : corners
        var result = anchors.map { x, y in (CaptureMarkDrag.resize(x: x, y: y), anchor(x: x, y: y).applying(transform)) }
        if [.rectangle, .ellipse, .text, .mosaic, .highlight, .spotlight].contains(mark.tool) {
            let top = CGPoint(x: frame.midX, y: frame.minY - 20).applying(transform)
            let bottom = CGPoint(x: frame.midX, y: frame.maxY + 20).applying(transform)
            let visible = bounds.insetBy(dx: 5, dy: 5)
            let point = visible.contains(top) ? top : bottom
            let x = min(visible.maxX, max(visible.minX, point.x))
            let y = min(visible.maxY, max(visible.minY, point.y))
            result.append((.rotate, CGPoint(x: x, y: y)))
        }
        if CaptureAnnotationPreferences.current.showShapeControls, frame.width > 20, frame.height > 20 {
            if mark.tool == .ellipse {
                let start = mark.appearance.arcStart ?? 0
                let sweep = mark.appearance.arcSweep ?? 360
                if sweep < 360 { result.append((.arcStart, ellipsePoint(start, in: frame, scale: 0.8).applying(transform))) }
                result.append((.arcEnd, ellipsePoint(start + sweep, in: frame, scale: 0.8).applying(transform)))
                let middle = start + sweep / 2
                result.append((.innerRadius, ellipsePoint(middle, in: frame, scale: mark.appearance.innerRadius ?? 0).applying(transform)))
            } else if [.rectangle, .mosaic, .highlight, .spotlight, .eraser].contains(mark.tool), !isEllipse {
                let inset = min(min(frame.width, frame.height) / 2, max(12, radius))
                for x in [frame.minX + inset, frame.maxX - inset] {
                    for y in [frame.minY + inset, frame.maxY - inset] {
                        result.append((.radius, CGPoint(x: x, y: y).applying(transform)))
                    }
                }
            }
        }
        if let pointerPosition { result.append((.pointer, pointerPosition.applying(transform))) }
        if mark.tool == .number, mark.appearance.note?.isEmpty == false { result.append((.note, notePosition.applying(transform))) }
        if mark.tool == .magnifier {
            result.append((.sample, center))
            result.append((.magnified, CGPoint(x: magnifiedRect.midX, y: magnifiedRect.midY)))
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
            for key in [\CaptureStyle.pointer, \CaptureStyle.notePoint] {
                if let point = mark.appearance[keyPath: key], let position = self.point(point) {
                    updated.appearance[keyPath: key] = normalized(CGPoint(x: position.x + dx, y: position.y + dy))
                }
            }
        case .endpoint(let index):
            guard updated.points.indices.contains(index) else { return updated }
            let straight = mark.tool == .line && (mark.appearance.lineMode ?? .straight) == .straight
            let reference = straight ? (index == 0 ? points.count - 1 : 0) : (index == 0 ? 1 : index - 1)
            let target = constrained ? aligned(end, from: points[reference]) : end
            updated.points[index] = normalized(target)
        case .radius:
            let local = end.applying(transform.inverted())
            let distance = min(local.x - frame.minX, frame.maxX - local.x, local.y - frame.minY, frame.maxY - local.y)
            updated.appearance.radius = max(0, distance) / max(1, unit)
        case .arcStart, .arcEnd:
            let local = end.applying(transform.inverted())
            let start = mark.appearance.arcStart ?? 0
            let last = start + (mark.appearance.arcSweep ?? 360)
            let angle = atan2((local.y - center.y) / max(1, frame.height), (local.x - center.x) / max(1, frame.width)) * 180 / .pi
            func sweep(_ difference: CGFloat) -> CGFloat {
                let value = (difference + 720).truncatingRemainder(dividingBy: 360)
                return value < 2 || value > 358 ? 360 : value
            }
            if case .arcStart = drag {
                updated.appearance.arcStart = angle
                updated.appearance.arcSweep = sweep(last - angle)
            } else { updated.appearance.arcSweep = sweep(angle - start) }
        case .innerRadius:
            let local = end.applying(transform.inverted())
            updated.appearance.innerRadius = min(0.98, hypot(2 * (local.x - center.x) / max(1, frame.width),
                                                            2 * (local.y - center.y) / max(1, frame.height)))
        case .pointer:
            let local = end.applying(transform.inverted())
            updated.appearance.pointer = frame.contains(local) ? nil : normalized(local)
        case .note:
            updated.appearance.notePoint = normalized(end.applying(transform.inverted()))
        case .sample:
            let delta = CGPoint(x: end.x - start.x, y: end.y - start.y)
            updated.points = points.prefix(2).map { normalized(CGPoint(x: $0.x + delta.x, y: $0.y + delta.y)) }
            updated.points.append(normalized(CGPoint(x: magnifiedRect.midX, y: magnifiedRect.midY)))
        case .magnified:
            let center = CGPoint(x: magnifiedRect.midX + end.x - start.x, y: magnifiedRect.midY + end.y - start.y)
            updated.points = Array(mark.points.prefix(2)) + [normalized(center)]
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
                if mark.tool == .magnifier { updated.points.append(normalized(CGPoint(x: magnifiedRect.midX, y: magnifiedRect.midY))) }
            }
        }
        return updated
    }

    func aligned(_ position: CGPoint, from origin: CGPoint, degrees: CGFloat = 45) -> CGPoint {
        let dx = position.x - origin.x, dy = position.y - origin.y
        let step = CGFloat.pi * degrees / 180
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

private func padding(for mark: CaptureMark, bounds: CGRect) -> CGFloat {
    (mark.appearance.textStyle.padding ?? 0) * min(bounds.width, bounds.height) / 100
}
