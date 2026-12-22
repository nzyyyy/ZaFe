import AppKit

enum PinLayout {
    static func shouldDock(_ frame: CGRect, displays: [CGRect]) -> Bool {
        guard !frame.isEmpty, !displays.isEmpty else { return false }
        let visible = displays.reduce(CGFloat.zero) { sum, display in
            let part = frame.intersection(display)
            return sum + part.width * part.height
        }
        return visible <= frame.width * frame.height * 0.2
    }

    // Align nearby sides or leave a narrow gutter between adjacent windows.
    static func aligned(_ frame: CGRect, to others: [CGRect], in area: CGRect) -> CGRect {
        func nearest(_ offsets: [CGFloat]) -> CGFloat {
            offsets.filter { abs($0) <= 8 }.min { abs($0) < abs($1) } ?? 0
        }
        var xs = [CGFloat](), ys = [CGFloat]()
        for other in others where other.insetBy(dx: -16, dy: -16).intersects(frame) {
            xs += [other.minX - frame.minX, other.maxX - frame.maxX,
                   other.maxX + 8 - frame.minX, other.minX - 8 - frame.maxX]
            ys += [other.minY - frame.minY, other.maxY - frame.maxY,
                   other.maxY + 8 - frame.minY, other.minY - 8 - frame.maxY]
        }
        let result = frame.offsetBy(dx: nearest(xs), dy: nearest(ys))
        return area.contains(result) ? result : frame
    }

    static func grid(count: Int, in area: CGRect) -> [CGRect] {
        guard count > 0 else { return [] }
        let gap: CGFloat = 8
        let columns = (1...count).filter { columns in
            area.width >= CGFloat(columns) * (120 + gap) + gap &&
            area.height >= CGFloat((count + columns - 1) / columns) * (72 + gap) + gap
        }.min { a, b in
            func cost(_ cols: Int) -> CGFloat {
                let rows = (count + cols - 1) / cols
                let aspect = area.width * CGFloat(rows) / (area.height * CGFloat(cols))
                return abs(log(aspect / 1.5)) + CGFloat(rows * cols - count) / CGFloat(count)
            }
            return cost(a) < cost(b)
        }
        guard let columns else { return [] }
        let rows = (count + columns - 1) / columns
        let width = floor((area.width - gap) / CGFloat(columns))
        let height = floor((area.height - gap) / CGFloat(rows))
        return (0..<count).map { index in
            CGRect(x: area.minX + gap + CGFloat(index % columns) * width,
                   y: area.maxY - CGFloat(index / columns + 1) * height,
                   width: width - gap, height: height - gap)
        }
    }
}
