import Foundation

/// Unchanged lines that are left out, with one row in their place.
nonisolated struct DiffFold: Equatable, Sendable {
    /// The first old line of the unchanged block around it. Editing the working copy keeps it.
    var id: Int
    /// 0-based line ranges of the same length.
    var old: Range<Int>
    var new: Range<Int>

    func lines(_ side: DiffSide) -> Range<Int> { side == .new ? new : old }

    /// How many unchanged lines stay around a change or a comment.
    static let context = 3
    /// Leaving out fewer lines than this would save no room.
    static let minimum = 4

    /// - Parameters:
    ///   - new: 0-based lines that must stay on screen, such as those with comments.
    ///   - unfolded: the ids of the folds that the user opened.
    static func folds(
        in blocks: [DiffBlock], keepingNew new: Set<Int> = [], old: Set<Int> = [], unfolded: Set<Int> = []
    ) -> [DiffFold] {
        var folds: [DiffFold] = []
        for (index, block) in blocks.enumerated() where !block.isChange && !unfolded.contains(block.old.lowerBound) {
            let count = block.new.count
            // Counted from the start of the block.
            let kept = new.filter(block.new.contains).map { $0 - block.new.lowerBound }
                + old.filter(block.old.contains).map { $0 - block.old.lowerBound }
            var start = index == 0 ? 0 : context
            func fold(upTo end: Int) {
                guard end - start >= minimum else { return }
                folds.append(DiffFold(
                    id: block.old.lowerBound,
                    old: (block.old.lowerBound + start)..<(block.old.lowerBound + end),
                    new: (block.new.lowerBound + start)..<(block.new.lowerBound + end)))
            }
            for line in kept.sorted() {
                fold(upTo: line - context)
                start = max(start, line + context + 1)
            }
            fold(upTo: index == blocks.count - 1 ? count : count - context)
        }
        return folds
    }
}

/// Where every line of both sides goes, and how the two sides scroll together.
///
/// The sides have different heights. Either one scroll position stands for a point in each, so that inside equal code
/// both move together, and inside a change the shorter side waits for the longer one. Or the shorter side gets empty
/// room, so that equal code is always side by side.
struct DiffLayout {
    /// Room below a line, for the comments on it.
    struct Insert: Equatable {
        /// 0-based.
        var line: Int
        var height: CGFloat
    }

    struct Side {
        /// Lines without anything between them, or the row that stands for a fold.
        private struct Run {
            var line: Int
            var y: CGFloat
            var isFold = false
        }

        let lineCount: Int
        let lineHeight: CGFloat
        /// Sorted by line, one per line.
        let inserts: [Insert]
        let folds: [Range<Int>]
        private let foldHeight: CGFloat
        private var runs: [Run] = []

        /// - Parameters:
        ///   - folds: lines that are left out, sorted.
        ///   - padding: empty room above lines, or at the end for `lineCount`.
        init(lineCount: Int, lineHeight: CGFloat, inserts: [Insert], folds: [Range<Int>] = [], foldHeight: CGFloat = 0,
             padding: [Int: CGFloat] = [:]) {
            self.lineCount = lineCount
            self.lineHeight = lineHeight
            self.inserts = inserts
            self.folds = folds
            self.foldHeight = foldHeight

            var gaps = padding
            for insert in inserts { gaps[insert.line + 1, default: 0] += insert.height }
            let foldEnds = Dictionary(uniqueKeysWithValues: folds.map { ($0.lowerBound, $0.upperBound) })
            var line = 0, y: CGFloat = 0
            runs = [Run(line: 0, y: 0)]
            for stop in Set(gaps.keys).union(foldEnds.keys).sorted() {
                y += CGFloat(stop - line) * lineHeight + (gaps[stop] ?? 0)
                line = stop
                if let end = foldEnds[stop] {
                    runs.append(Run(line: stop, y: y, isFold: true))
                    y += foldHeight
                    line = end
                }
                runs.append(Run(line: line, y: y))
            }
        }

        func padded(_ padding: [Int: CGFloat]) -> Side {
            Side(lineCount: lineCount, lineHeight: lineHeight, inserts: inserts, folds: folds, foldHeight: foldHeight, padding: padding)
        }

        var height: CGFloat { top(of: lineCount) }

        /// The last run that meets a condition which holds up to some run and for none after it.
        private func lastRun(where isBefore: (Run) -> Bool) -> Int {
            var low = 0, high = runs.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if isBefore(runs[middle]) { low = middle } else { high = middle - 1 }
            }
            return low
        }

        /// Top of a line, or the bottom of the text for `lineCount`. A line that is left out is at the row of its fold.
        func top(of line: Int) -> CGFloat {
            let run = runs[lastRun { $0.line <= line }]
            return run.isFold ? run.y : run.y + CGFloat(line - run.line) * lineHeight
        }

        /// The line at a height. Nil in the room below a line, on a fold and outside the text.
        func line(at y: CGFloat) -> Int? {
            guard y >= 0 else { return nil }
            let index = lastRun { $0.y <= y }, run = runs[index]
            guard !run.isFold, y >= run.y else { return nil }
            let line = run.line + Int((y - run.y) / lineHeight)
            return line < (index + 1 < runs.count ? runs[index + 1].line : lineCount) ? line : nil
        }

        /// The first line that ends below a height. Never one that is left out.
        func firstLine(below y: CGFloat) -> Int {
            let index = lastRun { $0.y <= y }, run = runs[index]
            let end = index + 1 < runs.count ? runs[index + 1].line : lineCount
            let line = run.isFold ? end : min(run.line + max(Int((y - run.y) / lineHeight), 0), end)
            return visibleLine(from: line)
        }

        /// The line at a height for a range that starts at `anchor`: the one above in the room for comments, and the first
        /// or the last one outside the text. On a fold, the range ends before the lines that are left out.
        func line(nearest y: CGFloat, from anchor: Int) -> Int {
            let index = lastRun { $0.y <= y }, run = runs[index]
            let end = index + 1 < runs.count ? runs[index + 1].line : lineCount
            let line = run.isFold ? run.line : min(run.line + max(Int((y - run.y) / lineHeight), 0), max(end - 1, 0))
            guard let fold = fold(around: line) else { return line }
            return fold.lowerBound > anchor ? fold.lowerBound - 1 : fold.upperBound
        }

        private func fold(around line: Int) -> Range<Int>? {
            var low = 0, high = folds.count
            while low < high {
                let middle = (low + high) / 2
                if folds[middle].upperBound > line { high = middle } else { low = middle + 1 }
            }
            return low < folds.count && folds[low].contains(line) ? folds[low] : nil
        }

        func isHidden(_ line: Int) -> Bool { fold(around: line) != nil }

        /// The line itself, or the first one after the fold that it is in.
        func visibleLine(from line: Int) -> Int { fold(around: line)?.upperBound ?? line }

        /// The index of the fold whose row is at a height.
        func foldIndex(at y: CGFloat) -> Int? {
            let run = runs[lastRun { $0.y <= y }]
            guard run.isFold, y >= run.y, y < run.y + foldHeight else { return nil }
            return folds.firstIndex { $0.lowerBound == run.line }
        }
    }

    /// The height of a block on each side, without the empty room below it.
    struct Frame {
        var new: ClosedRange<CGFloat>
        var old: ClosedRange<CGFloat>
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
    /// Whether equal code is always side by side.
    let isAligned: Bool
    /// One for each block.
    private(set) var frames: [Frame] = []
    private var segments: [Segment] = []

    init(blocks: [DiffBlock], new: Side, old: Side, isAligned: Bool = false) {
        self.new = new
        self.old = old
        self.isAligned = isAligned
        /// Empty room above a line of each side.
        var newPadding: [Int: CGFloat] = [:], oldPadding: [Int: CGFloat] = [:]
        func append(_ newHeight: CGFloat, _ oldHeight: CGFloat, newEnd: Int, oldEnd: Int) {
            addSegment(newHeight, oldHeight)
            if newHeight < oldHeight { newPadding[newEnd, default: 0] += oldHeight - newHeight }
            if oldHeight < newHeight { oldPadding[oldEnd, default: 0] += newHeight - oldHeight }
        }
        for block in blocks {
            let start = height, last = segments.last
            let newStart = isAligned ? start : last.map { $0.newStart + $0.newHeight } ?? 0
            let oldStart = isAligned ? start : last.map { $0.oldStart + $0.oldHeight } ?? 0
            guard !block.isChange else {
                let newHeight = new.top(of: block.new.upperBound) - new.top(of: block.new.lowerBound)
                let oldHeight = old.top(of: block.old.upperBound) - old.top(of: block.old.lowerBound)
                append(newHeight, oldHeight, newEnd: block.new.upperBound, oldEnd: block.old.upperBound)
                frames.append(Frame(new: newStart...newStart + newHeight, old: oldStart...oldStart + oldHeight))
                continue
            }
            // Equal lines pair up one to one, except where one side has room for a comment.
            let shift = block.old.lowerBound - block.new.lowerBound
            let newInserts = new.inserts.filter { block.new.contains($0.line) }
            let oldInserts = old.inserts.filter { block.old.contains($0.line) }
            var line = block.new.lowerBound
            for stop in Set(newInserts.map(\.line) + oldInserts.map { $0.line - shift }).sorted() {
                let text = new.top(of: stop) + new.lineHeight - new.top(of: line)
                append(text, text, newEnd: stop + 1, oldEnd: stop + 1 + shift)
                append(newInserts.first { $0.line == stop }?.height ?? 0,
                       oldInserts.first { $0.line - shift == stop }?.height ?? 0,
                       newEnd: stop + 1, oldEnd: stop + 1 + shift)
                line = stop + 1
            }
            let rest = new.top(of: block.new.upperBound) - new.top(of: line)
            append(rest, rest, newEnd: block.new.upperBound, oldEnd: block.old.upperBound)
            let end = segments.last
            frames.append(Frame(
                new: newStart...max(newStart, isAligned ? height : end.map { $0.newStart + $0.newHeight } ?? 0),
                old: oldStart...max(oldStart, isAligned ? height : end.map { $0.oldStart + $0.oldHeight } ?? 0)))
        }
        if isAligned {
            self.new = new.padded(newPadding)
            self.old = old.padded(oldPadding)
        }
    }

    private mutating func addSegment(_ newHeight: CGFloat, _ oldHeight: CGFloat) {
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
        if isAligned { return (scroll, scroll) }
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
