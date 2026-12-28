import Foundation

/// Where every line of both sides goes, and how the two sides scroll together.
///
/// The sides have different heights, so one scroll position stands for a point in each: inside equal
/// code both move together, and inside a change the shorter side waits for the longer one.
struct DiffLayout {
    /// Room below a line, for the comments on it.
    struct Insert: Equatable {
        /// 0-based.
        var line: Int
        var height: CGFloat
    }

    struct Side {
        var lineCount: Int
        var lineHeight: CGFloat
        /// Sorted by line, one per line.
        var inserts: [Insert]

        var height: CGFloat { top(of: lineCount) }

        /// Top of a line, or the bottom of the text for `lineCount`.
        func top(of line: Int) -> CGFloat {
            var y = CGFloat(line) * lineHeight
            for insert in inserts where insert.line < line { y += insert.height }
            return y
        }

        /// The line at a height. Nil in the room below a line and outside the text.
        func line(at y: CGFloat) -> Int? {
            var y = y
            guard y >= 0 else { return nil }
            for insert in inserts {
                let bottom = CGFloat(insert.line + 1) * lineHeight
                if y < bottom { break }
                if y < bottom + insert.height { return nil }
                y -= insert.height
            }
            let line = Int(y / lineHeight)
            return line < lineCount ? line : nil
        }

        /// The first line that ends below a height.
        func firstLine(below y: CGFloat) -> Int {
            var low = 0, high = lineCount
            while low < high {
                let middle = (low + high) / 2
                if top(of: middle) + lineHeight > y { high = middle } else { low = middle + 1 }
            }
            return low
        }
    }

    private struct Segment {
        var start: CGFloat
        var newStart: CGFloat
        var oldStart: CGFloat
        var newHeight: CGFloat
        var oldHeight: CGFloat
        var height: CGFloat { max(newHeight, oldHeight) }
    }

    private(set) var new: Side
    private(set) var old: Side
    private(set) var height: CGFloat = 0
    private var segments: [Segment] = []

    init(blocks: [DiffBlock], new: Side, old: Side) {
        self.new = new
        self.old = old
        for block in blocks {
            guard !block.isChange else {
                append(new.top(of: block.new.upperBound) - new.top(of: block.new.lowerBound),
                       old.top(of: block.old.upperBound) - old.top(of: block.old.lowerBound))
                continue
            }
            // Equal lines pair up one to one, except where one side has room for a comment.
            let shift = block.old.lowerBound - block.new.lowerBound
            let newInserts = new.inserts.filter { block.new.contains($0.line) }
            let oldInserts = old.inserts.filter { block.old.contains($0.line) }
            var line = block.new.lowerBound
            for stop in Set(newInserts.map(\.line) + oldInserts.map { $0.line - shift }).sorted() {
                let text = CGFloat(stop + 1 - line) * new.lineHeight
                append(text, text)
                append(newInserts.first { $0.line == stop }?.height ?? 0,
                       oldInserts.first { $0.line - shift == stop }?.height ?? 0)
                line = stop + 1
            }
            let rest = CGFloat(block.new.upperBound - line) * new.lineHeight
            append(rest, rest)
        }
    }

    private mutating func append(_ newHeight: CGFloat, _ oldHeight: CGFloat) {
        let segment = Segment(
            start: height,
            newStart: segments.last.map { $0.newStart + $0.newHeight } ?? 0,
            oldStart: segments.last.map { $0.oldStart + $0.oldHeight } ?? 0,
            newHeight: newHeight, oldHeight: oldHeight)
        guard segment.height > 0 else { return }
        segments.append(segment)
        height += segment.height
    }

    func side(_ side: DiffSide) -> Side { side == .new ? new : old }

    /// How far each side is scrolled when the scroll view is at `scroll`.
    ///
    /// The point where the sides line up moves from the top of the view to its bottom over the length
    /// of the file, so both the first and the last lines can be reached.
    func offsets(scroll: CGFloat, viewHeight: CGFloat) -> (new: CGFloat, old: CGFloat) {
        guard height > viewHeight else { return (0, 0) }
        let progress = min(max(scroll / (height - viewHeight), 0), 1)
        let point = positions(at: progress * height)
        return (point.new - progress * viewHeight, point.old - progress * viewHeight)
    }

    /// The scroll position that shows a height of one side with some of the text above it.
    func scroll(toShow y: CGFloat, on side: DiffSide, viewHeight: CGFloat) -> CGFloat {
        guard height > viewHeight else { return 0 }
        let wanted = y - viewHeight * 0.3
        // An offset only grows with the scroll position, so halving finds it.
        var low: CGFloat = 0, high = height - viewHeight
        while high - low > 0.25 {
            let middle = (low + high) / 2
            let offsets = offsets(scroll: middle, viewHeight: viewHeight)
            if (side == .new ? offsets.new : offsets.old) < wanted { low = middle } else { high = middle }
        }
        return low < 0.5 ? 0 : low
    }

    private func positions(at y: CGFloat) -> (new: CGFloat, old: CGFloat) {
        var low = 0, high = segments.count - 1
        guard high >= 0 else { return (0, 0) }
        while low < high {
            let middle = (low + high + 1) / 2
            if segments[middle].start <= y { low = middle } else { high = middle - 1 }
        }
        let segment = segments[low]
        let part = min(max((y - segment.start) / segment.height, 0), 1)
        return (segment.newStart + part * segment.newHeight, segment.oldStart + part * segment.oldHeight)
    }
}
