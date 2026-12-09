import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class MarkupDocument {
    private(set) var image: CGImage
    private(set) var marks: [CaptureMark]
    private var preview: NSImage
    private var effects = CaptureImageFilters()
    var imageEffect: CaptureImageEffect
    private var undoStack: [[CaptureMark]] = []
    private var redoStack: [[CaptureMark]] = []
    private var changeStart: [CaptureMark]?

    init(image: CGImage, marks: [CaptureMark] = [], imageEffect: CaptureImageEffect = .init()) {
        self.image = image
        self.marks = marks
        preview = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
        self.imageEffect = imageEffect
    }

    func recrop(_ image: CGImage, from old: CGRect, to new: CGRect) {
        endChange()
        let scale = min(old.width, old.height) / min(new.width, new.height)
        func convertPoint(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x * old.width + old.minX - new.minX) / new.width,
                    y: (point.y * old.height + old.minY - new.minY) / new.height)
        }
        func convertMarks(_ list: [CaptureMark]) -> [CaptureMark] {
            list.map { original in
                if original.tool == .watermark { return original }
                var mark = original
                mark.points = mark.points.map(convertPoint)
                mark.relativeSize = mark.relativeSize.map { $0 * scale }
                if let tip = mark.appearance.pointer { mark.appearance.pointer = convertPoint(tip) }
                if let note = mark.appearance.notePoint { mark.appearance.notePoint = convertPoint(note) }
                mark.appearance.radius = mark.appearance.radius.map { $0 * scale }
                mark.appearance.noteSize = mark.appearance.noteSize.map { $0 * scale }
                var text = mark.appearance.textStyle
                text.padding = text.padding.map { $0 * scale }
                text.backgroundRadius = text.backgroundRadius.map { $0 * scale }
                text.outline = text.outline.map { $0 * scale }
                if mark.appearance.text != nil { mark.appearance.text = text }
                return mark
            }
        }
        marks = convertMarks(marks)
        undoStack = undoStack.map(convertMarks)
        redoStack = redoStack.map(convertMarks)
        self.image = image
        preview = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
        effects = CaptureImageFilters()
    }

    func clear() {
        marks.removeAll()
        changeStart = nil
        undoStack.removeAll()
        redoStack.removeAll()
    }

    func replaceMarks(_ newValue: [CaptureMark]) {
        guard marks != newValue else { return }
        if changeStart == nil {
            undoStack.append(marks)
            redoStack.removeAll()
        }
        marks = newValue
    }

    func beginChange() { changeStart = changeStart ?? marks }

    func endChange() {
        guard let start = changeStart else { return }
        changeStart = nil
        if marks != start {
            undoStack.append(start)
            redoStack.removeAll()
        }
    }

    func undo() {
        endChange()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(marks)
        marks = previous
    }

    func redo() {
        endChange()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(marks)
        marks = next
    }

    func png() throws -> Data { try Self.png(renderedImage()) }

    func renderedImage() throws -> CGImage {
        guard !marks.isEmpty || imageEffect.kind != .none else { return image }
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let outset = ceil(imageEffect.outset(in: imageBounds))
        let size = imageBounds.insetBy(dx: -outset, dy: -outset).size
        guard let context = Self.bitmap(width: Int(size.width), height: Int(size.height)) else { throw LibraryError.invalidImage }
        context.translateBy(x: outset, y: size.height - outset)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw(in: imageBounds, marks: marks)
        guard let rendered = context.makeImage() else { throw LibraryError.invalidImage }
        return rendered
    }

    static func bitmap(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, width <= 32_768, height <= 32_768, width * height <= 100_000_000 else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw LibraryError.invalidImage
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw LibraryError.invalidImage }
        return data as Data
    }

    static func decode(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0,
              width <= 16_384, height <= 16_384, width * height <= 64_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height)
              ] as CFDictionary) else { throw LibraryError.invalidImage }
        return image
    }

    static let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .white, .black]

    func draw(in bounds: CGRect, marks: [CaptureMark]) {
        guard let graphics = NSGraphicsContext.current, !bounds.isEmpty else { return }
        if imageEffect.kind == .shadow {
            graphics.cgContext.saveGState()
            let blur = imageEffect.outset(in: bounds) / 2
            graphics.cgContext.setShadow(offset: CGSize(width: 0, height: -blur / 3), blur: blur, color: imageEffect.color.appKit.cgColor)
            preview.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            graphics.cgContext.restoreGState()
        }

        let privacy = marks.filter { $0.tool == .autoMosaic }
        let redactions = marks.filter { [.autoMosaic, .mosaic].contains($0.tool) }
        let needsSnapshot = marks.contains { $0.tool == .magnifier && $0.appearance.sampleMarks == true }
        let backing = hypot(graphics.cgContext.ctm.a, graphics.cgContext.ctm.b)
        let scale = min(max(1, backing), sqrt(64_000_000 / max(1, bounds.width * bounds.height)))
        let layer = needsSnapshot ? Self.bitmap(width: Int(ceil(bounds.width * scale)), height: Int(ceil(bounds.height * scale))) : nil
        if let layer {
            NSGraphicsContext.saveGraphicsState()
            layer.translateBy(x: 0, y: CGFloat(layer.height))
            layer.scaleBy(x: CGFloat(layer.width) / bounds.width, y: -CGFloat(layer.height) / bounds.height)
            layer.translateBy(x: -bounds.minX, y: -bounds.minY)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: layer, flipped: true)
        }
        let baseOperation: NSCompositingOperation = imageEffect.kind == .shadow && layer == nil ? .sourceOver : .copy
        preview.draw(in: bounds, from: .zero, operation: baseOperation, fraction: 1, respectFlipped: true, hints: nil)
        for mark in marks where !mark.points.isEmpty && mark.tool != .autoMosaic {
            var sample = preview
            if mark.tool == .magnifier, mark.appearance.sampleMarks == true, let pixels = layer?.makeImage() {
                sample = NSImage(cgImage: pixels, size: bounds.size)
            }
            draw(mark, in: bounds, sample: sample, redactions: redactions)
        }
        for mark in privacy { draw(mark, in: bounds, sample: preview, redactions: []) }
        if let layer {
            let rendered = layer.makeImage()
            NSGraphicsContext.restoreGraphicsState()
            if let rendered {
                NSImage(cgImage: rendered, size: bounds.size).draw(in: bounds, from: .zero, operation: .sourceOver,
                    fraction: 1, respectFlipped: true, hints: nil)
            }
        }
        if imageEffect.kind == .border {
            let stroke = max(1, min(100, imageEffect.strength) * min(bounds.width, bounds.height) / 300)
            let path = NSBezierPath(rect: bounds.insetBy(dx: stroke / 2, dy: stroke / 2))
            path.lineWidth = stroke
            imageEffect.color.appKit.setStroke()
            path.stroke()
        }
    }

    private func draw(_ mark: CaptureMark, in bounds: CGRect, sample: NSImage, redactions: [CaptureMark]) {
        let layout = CaptureMarkLayout(mark, in: bounds)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let context = NSGraphicsContext.current?.cgContext
        context?.clip(to: bounds)
        context?.concatenate(layout.transform)
        let style = mark.appearance
        let alpha = style.alpha == nil && mark.tool == .highlight ? 0.35 : style.inkAlpha
        let color = mark.ink.withAlphaComponent(mark.ink.alphaComponent * alpha)
        color.setStroke()
        color.setFill()

        func stroke(_ path: NSBezierPath, dashed: Bool = true) {
            path.lineWidth = layout.stroke
            path.lineCapStyle = style.squareCap == true ? .square : .round
            path.lineJoinStyle = style.sharpJoin == true ? .miter : .round
            if dashed { style.line?.apply(to: path, width: layout.stroke) }
            path.stroke()
        }

        switch mark.tool {
        case .rectangle, .ellipse:
            let path = layout.shapePath()
            if layout.fill { path.fill() } else { stroke(path) }
        case .line, .arrow, .pencil:
            let path = layout.linePath()
            if mark.tool == .pencil, layout.points.allSatisfy({ $0 == layout.points.first }), let p = layout.points.first {
                NSBezierPath(ovalIn: CGRect(x: p.x - layout.stroke / 2, y: p.y - layout.stroke / 2,
                                           width: layout.stroke, height: layout.stroke)).fill()
            } else if layout.fill { path.fill() }
            else if mark.tool != .arrow || ![.outline, .filled].contains(style.arrow) { stroke(path) }
            for part in layout.arrowParts() {
                if part.fill { part.path.fill() }
                else { stroke(part.path, dashed: style.arrow == .outline) }
            }
        case .highlight:
            if style.multiply == true { context?.setBlendMode(.multiply) }
            if mark.highlightShape == .rectangle { layout.shapePath().fill() }
            else { stroke(layout.linePath(), dashed: false) }
        case .text, .number:
            Self.drawLabel(layout, color: color)
        case .mosaic, .autoMosaic:
            drawRedaction(layout)
        case .eraser:
            mask(for: layout).addClip()
            context?.concatenate(layout.transform.inverted())
            preview.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        case .spotlight:
            let path = NSBezierPath(rect: bounds.insetBy(dx: -max(bounds.width, bounds.height), dy: -max(bounds.width, bounds.height)))
            path.append(layout.shapePath())
            path.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(style.alpha ?? 0.70).setFill()
            path.fill()
            if style.fill == true { stroke(layout.shapePath(), dashed: false) }
        case .magnifier:
            drawMagnifier(layout, sample: sample, redactions: redactions)
        case .watermark:
            drawWatermark(layout, color: color)
        }

        if let tip = layout.pointerPosition {
            let start = CGPoint(x: min(layout.frame.maxX, max(layout.frame.minX, tip.x)),
                                y: min(layout.frame.maxY, max(layout.frame.minY, tip.y)))
            let shaft = NSBezierPath()
            shaft.move(to: start)
            shaft.line(to: tip)
            let width = max(1, (layout.font?.pointSize ?? layout.stroke) / 9 * (style.arrowScale ?? 1))
            shaft.lineWidth = width
            shaft.stroke()
            for part in layout.endpoint(style.lastEndpoint ?? .triangle, at: tip, from: start, width: width) {
                part.path.lineWidth = width
                if part.fill { part.path.fill() } else { part.path.stroke() }
            }
        }
        if [.arrow, .number].contains(mark.tool), let note = style.note, !note.isEmpty {
            drawNote(note, layout: layout, color: color)
        }
    }

    static func labelAttributes(font: NSFont, color: NSColor, style: CaptureTextStyle,
                                paragraph: NSParagraphStyle, unit: CGFloat) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        if let outline = style.outline, outline > 0 {
            attributes[.strokeColor] = style.outlineColor?.appKit ?? .black
            attributes[.strokeWidth] = -100 * outline * unit / font.pointSize
        }
        return attributes
    }

    private static func drawLabel(_ layout: CaptureMarkLayout, color: NSColor) {
        guard let font = layout.font else { return }
        let style = layout.mark.appearance
        let textStyle = style.textStyle
        let isNumber = layout.mark.tool == .number
        var foreground = color
        var textRect = layout.frame
        if isNumber {
            let badge = style.badge ?? .solid
            let r = layout.frame.width / 5
            let shape = badge == .roundedSquare ? NSBezierPath(roundedRect: layout.frame, xRadius: r, yRadius: r)
                                                : NSBezierPath(ovalIn: layout.frame)
            if badge != .text, badge != .hollow {
                shape.fill()
                foreground = style.foreground?.appKit ?? .white
            }
            if badge == .outlined || badge == .hollow {
                (badge == .outlined ? foreground : color).setStroke()
                shape.lineWidth = max(1, layout.frame.width / 12)
                shape.stroke()
            }
            textRect = CGRect(x: layout.frame.midX - layout.labelSize.width / 2, y: layout.frame.midY - layout.labelSize.height / 2,
                              width: layout.labelSize.width, height: layout.labelSize.height)
        } else {
            drawTextBackground(style: textStyle, rect: textRect, unit: layout.unit)
        }
        let attributes = labelAttributes(font: font, color: foreground, style: textStyle, paragraph: layout.paragraph, unit: layout.unit)
        (layout.mark.text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
    }

    static func drawTextBackground(style: CaptureTextStyle, rect: CGRect, unit: CGFloat) {
        guard let background = style.background else { return }
        let padding = (style.padding ?? 1) * unit
        let radius = (style.backgroundRadius ?? 0) * unit
        background.appKit.withAlphaComponent(style.backgroundAlpha ?? background.alpha).setFill()
        NSBezierPath(roundedRect: rect.insetBy(dx: -padding, dy: -padding), xRadius: radius, yRadius: radius).fill()
    }

    private func drawNote(_ note: String, layout: CaptureMarkLayout, color: NSColor) {
        let style = layout.mark.appearance
        let size = style.noteSize.map { $0 * layout.unit } ?? max(10, layout.stroke * 3)
        let font = CaptureMarkLayout.font(for: style.textStyle, size: size)
        let point = layout.notePosition
        let attributes = Self.labelAttributes(font: font, color: style.foreground?.appKit ?? color,
            style: style.textStyle, paragraph: layout.paragraph, unit: layout.unit)
        let wrap = style.textStyle.wrap ?? CaptureTextWrap.none
        let limit = wrap == .none ? CGFloat.greatestFiniteMagnitude : max(font.pointSize, layout.bounds.maxX - point.x)
        let measured = (note as NSString).boundingRect(with: CGSize(width: limit, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
        if layout.mark.tool == .number, style.noteGuide == true {
            let line = NSBezierPath()
            line.move(to: CGPoint(x: layout.frame.maxX, y: layout.frame.midY))
            line.line(to: point)
            color.setStroke()
            line.stroke()
        }
        let context = NSGraphicsContext.current?.cgContext
        context?.translateBy(x: point.x, y: point.y)
        if layout.mark.tool == .arrow, style.noteHorizontal != true, layout.points.count > 1 {
            let a = layout.points[0], b = layout.points[1]
            let angle = atan2(b.y - a.y, b.x - a.x)
            context?.rotate(by: cos(angle) < 0 ? angle + .pi : angle)
        }
        let offset = layout.mark.tool == .arrow ? -measured.width / 2 : 0
        let rect = CGRect(x: offset, y: layout.mark.tool == .arrow ? -measured.height : 0,
                          width: ceil(measured.width) + 1, height: ceil(measured.height) + 1)
        Self.drawTextBackground(style: style.textStyle, rect: rect, unit: layout.unit)
        (note as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
    }

    private func mask(for layout: CaptureMarkLayout) -> NSBezierPath {
        guard layout.mark.appearance.area == .brush else { return layout.shapePath() }
        return NSBezierPath(cgPath: layout.linePath().cgPath.copy(strokingWithWidth: layout.stroke,
            lineCap: .round, lineJoin: .round, miterLimit: 1))
    }

    private func drawRedaction(_ layout: CaptureMarkLayout) {
        let style = layout.mark.appearance
        let mode = style.redaction ?? .pixelate
        let path = mask(for: layout)
        let transform = layout.transform
        let region = path.bounds.applying(transform).intersection(layout.bounds)
        guard !region.isNull, region.width > 0, region.height > 0 else { return }
        path.addClip()
        NSGraphicsContext.current?.cgContext.concatenate(transform.inverted())
        let strength = mode == .blur ? style.blurStrength ?? 12 : style.pixelStrength ?? 14
        if mode == .repair, let repair = effects.repair(image, region: region, in: layout.bounds) {
            repair.draw(in: region, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        } else if let filtered = effects.filtered(image, mode: mode, strength: strength) {
            NSGraphicsContext.current?.imageInterpolation = mode == .blur ? .high : .none
            filtered.draw(in: layout.bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            NSColor.black.setFill()
            region.fill()
        }
    }

    private func drawMagnifier(_ layout: CaptureMarkLayout, sample: NSImage, redactions: [CaptureMark]) {
        let style = layout.mark.appearance
        let target = layout.magnifiedRect
        let source = layout.frame
        guard source.width > 0, source.height > 0 else { return }
        let link = style.link ?? .line
        let context = NSGraphicsContext.current?.cgContext
        if link != .none {
            let connector = NSBezierPath()
            connector.move(to: layout.center)
            connector.line(to: CGPoint(x: target.midX, y: target.midY))
            connector.lineWidth = layout.stroke
            connector.stroke()
            if link == .outline {
                let outline = layout.shapePath()
                outline.lineWidth = layout.stroke
                outline.stroke()
            } else if link == .dot {
                let p = layout.center, r = layout.stroke
                NSBezierPath(ovalIn: CGRect(x: p.x-r, y: p.y-r, width: r*2, height: r*2)).fill()
            }
        }
        let mask = layout.shapePath(in: target)
        let sourceBounds = layout.bounds
        let srcX = (source.minX - sourceBounds.minX) / sourceBounds.width * sample.size.width
        let srcY = (sourceBounds.maxY - source.maxY) / sourceBounds.height * sample.size.height
        let crop = CGRect(x: srcX, y: srcY, width: source.width / sourceBounds.width * sample.size.width,
                          height: source.height / sourceBounds.height * sample.size.height)
        if style.shadow == true {
            context?.saveGState()
            context?.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: NSColor.black.withAlphaComponent(0.5).cgColor)
            mask.fill()
            context?.restoreGState()
        }
        context?.saveGState()
        mask.addClip()
        NSGraphicsContext.current?.imageInterpolation = style.pixelated == true ? .none : .high
        sample.draw(in: target, from: crop, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let sx = target.width / source.width, sy = target.height / source.height
        let map = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: target.minX - source.minX * sx, ty: target.minY - source.minY * sy)
        for mark in redactions {
            let redaction = CaptureMarkLayout(mark, in: sourceBounds)
            let covered = self.mask(for: redaction)
            guard covered.bounds.applying(redaction.transform).intersects(source) else { continue }
            var transform = redaction.transform.concatenating(map)
            guard let path = covered.cgPath.copy(using: &transform) else { continue }
            context?.saveGState()
            context?.addPath(path)
            context?.clip()
            let mode = mark.appearance.redaction == .blur ? CaptureRedaction.blur : .pixelate
            let strength = mode == .blur ? mark.appearance.blurStrength ?? 12 : mark.appearance.pixelStrength ?? 14
            if let filtered = effects.filtered(image, mode: mode, strength: strength) {
                let rect = CGRect(x: (source.minX - sourceBounds.minX) / sourceBounds.width * filtered.size.width,
                    y: (sourceBounds.maxY - source.maxY) / sourceBounds.height * filtered.size.height,
                    width: source.width / sourceBounds.width * filtered.size.width,
                    height: source.height / sourceBounds.height * filtered.size.height)
                NSGraphicsContext.current?.imageInterpolation = mode == .blur ? .high : .none
                filtered.draw(in: target, from: rect, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                NSColor.black.setFill()
                target.fill()
            }
            context?.restoreGState()
        }
        context?.restoreGState()
        mask.lineWidth = layout.stroke
        mask.stroke()
    }

    private func drawWatermark(_ layout: CaptureMarkLayout, color: NSColor) {
        let mark = layout.mark, style = mark.appearance
        let text = Self.expandedWatermark(mark.text, at: style.timestamp)
        guard !text.isEmpty else { return }
        let font = CaptureMarkLayout.font(for: style.textStyle, size: mark.configuredSize(in: layout.bounds) ?? 18)
        let attributes = Self.labelAttributes(font: font, color: color, style: style.textStyle,
                                               paragraph: layout.paragraph, unit: layout.unit)
        let label = NSAttributedString(string: text, attributes: attributes)
        let size = label.size()
        let bounds = layout.bounds
        let margin = max(4, layout.unit * 2)
        let position = style.watermarkPosition ?? .tiled
        if position == .tiled {
            let context = NSGraphicsContext.current?.cgContext
            context?.translateBy(x: bounds.midX, y: bounds.midY)
            context?.rotate(by: (style.watermarkAngle ?? -30) * .pi / 180)
            let span = hypot(bounds.width, bounds.height) / 2
            let gap = (style.gap ?? 20) * layout.unit / 5
            let stepX = max(12, span / 40, size.width + gap)
            let stepY = max(12, span / 40, size.height + gap)
            for y in stride(from: -span, to: span, by: stepY) {
                for x in stride(from: -span, to: span, by: stepX) { label.draw(at: CGPoint(x: x, y: y)) }
            }
        } else {
            let x = [.topLeft, .bottomLeft].contains(position) ? bounds.minX + margin
                : [.topRight, .bottomRight].contains(position) ? bounds.maxX - margin - size.width : bounds.midX - size.width / 2
            let y = [.topLeft, .top, .topRight].contains(position) ? bounds.minY + margin
                : position == .center ? bounds.midY - size.height / 2 : bounds.maxY - margin - size.height
            label.draw(at: CGPoint(x: x, y: y))
        }
    }

    static func expandedWatermark(_ text: String, at date: Date?) -> String {
        guard let date, let expression = try? NSRegularExpression(pattern: #"\$([^$\n]{1,60})\$"#) else { return text }
        let result = NSMutableString(string: text)
        for match in expression.matches(in: text, range: NSRange(location: 0, length: result.length)).reversed() {
            let pattern = (text as NSString).substring(with: match.range(at: 1))
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = pattern
            result.replaceCharacters(in: match.range, with: formatter.string(from: date))
        }
        return result as String
    }

}
