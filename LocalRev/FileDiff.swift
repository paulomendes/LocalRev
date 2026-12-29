import Foundation

/// A stretch of a file that is either the same on both sides or changed.
nonisolated struct DiffBlock: Equatable, Sendable {
    /// 0-based line ranges.
    var old: Range<Int>
    var new: Range<Int>
    var isChange: Bool

    nonisolated struct Change: Equatable, Sendable {
        var old: Range<Int>
        var new: Range<Int>
    }

    static func parseHunks(_ patch: String) -> [Change] {
        patch.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("@@ -") else { return nil }
            let parts = line.split(separator: " ")
            guard parts.count >= 3, let old = range(parts[1]), let new = range(parts[2]) else { return nil }
            return Change(old: old, new: new)
        }
    }

    /// Reads "-12,3" or "+12". With a count of 0, git names the line before the gap.
    private static func range(_ text: Substring) -> Range<Int>? {
        let numbers = text.dropFirst().split(separator: ",").compactMap { Int($0) }
        guard let start = numbers.first else { return nil }
        let count = numbers.count > 1 ? numbers[1] : 1
        let first = count == 0 ? start : start - 1
        return first < 0 ? nil : first..<(first + count)
    }

    /// Fills the gaps between changes with equal blocks. Nil when the changes do not fit the two texts,
    /// which happens when the file was edited between reading it and running git.
    static func blocks(changes: [Change], oldCount: Int, newCount: Int) -> [DiffBlock]? {
        var blocks: [DiffBlock] = []
        var old = 0, new = 0
        for change in changes + [Change(old: oldCount..<oldCount, new: newCount..<newCount)] {
            guard change.old.lowerBound >= old, change.old.lowerBound - old == change.new.lowerBound - new,
                  change.old.upperBound <= oldCount, change.new.upperBound <= newCount else { return nil }
            if change.old.lowerBound > old {
                blocks.append(DiffBlock(old: old..<change.old.lowerBound, new: new..<change.new.lowerBound, isChange: false))
            }
            if !change.old.isEmpty || !change.new.isEmpty {
                blocks.append(DiffBlock(old: change.old, new: change.new, isChange: true))
            }
            (old, new) = (change.old.upperBound, change.new.upperBound)
        }
        return blocks
    }
}

nonisolated struct FileText: Sendable {
    var lines: [String] = []
    var tokens: [[SyntaxRun]] = []
    /// The part of a changed line that differs from its counterpart, in UTF-16 units.
    var emphasis: [Int: NSRange] = [:]
}

nonisolated struct FileDiff: Sendable {
    /// Another one whenever the text or its colors are not the same.
    private(set) var id = UUID()
    var file: ChangedFile
    var old = FileText()
    var new = FileText()
    var blocks: [DiffBlock] = []
    /// Shown instead of the text, such as for binary files.
    var notice: String?
    private(set) var hasColors = false

    func text(_ side: DiffSide) -> FileText { side == .new ? new : old }

    /// The same text with colors, and with marks on the changed part of each line.
    func colored(symbols: SymbolIndex) -> FileDiff {
        var diff = self
        let language = Language.forFile(file.name)
        diff.id = UUID()
        diff.old.tokens = Highlighter.highlight(old.lines, language: language, symbols: symbols)
        diff.new.tokens = Highlighter.highlight(new.lines, language: language, symbols: symbols)
        diff.old.emphasis = [:]
        diff.new.emphasis = [:]
        diff.markEmphasis()
        diff.hasColors = true
        return diff
    }

    /// The diff without colors, which take most of the time.
    static func loadText(_ file: ChangedFile, base: String, git: Git) -> FileDiff {
        var diff = FileDiff(file: file)
        for attempt in 0..<4 {
            if attempt > 0 { usleep(60_000) }
            let old = file.status == .added ? [] : git.text(of: file.oldPath, at: base)
            let new = file.status == .deleted ? [] : git.workingText(file.path)
            guard let old, let new else {
                diff.notice = "This file is binary or too large to show."
                return diff
            }
            let changes: [DiffBlock.Change] = switch file.status {
            case .added: new.isEmpty ? [] : [.init(old: 0..<0, new: new.indices)]
            case .deleted: old.isEmpty ? [] : [.init(old: old.indices, new: 0..<0)]
            default: git.changes(in: file, since: base)
            }
            guard let blocks = DiffBlock.blocks(changes: changes, oldCount: old.count, newCount: new.count) else { continue }

            diff.old = FileText(lines: old)
            diff.new = FileText(lines: new)
            diff.blocks = blocks
            return diff
        }
        diff.notice = "This file is changing right now."
        return diff
    }

    private mutating func markEmphasis() {
        for block in blocks where block.isChange && block.old.count == block.new.count {
            for (oldLine, newLine) in zip(block.old, block.new) {
                let a = Array(old.lines[oldLine].utf16), b = Array(new.lines[newLine].utf16)
                let limit = min(a.count, b.count)
                var prefix = 0
                while prefix < limit, a[prefix] == b[prefix] { prefix += 1 }
                var suffix = 0
                while suffix < limit - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
                // With little in common, the line was rewritten and marking a part of it says nothing.
                guard Double(prefix + suffix) >= 0.35 * Double(max(a.count, b.count)) else { continue }
                old.emphasis[oldLine] = NSRange(location: prefix, length: a.count - prefix - suffix)
                new.emphasis[newLine] = NSRange(location: prefix, length: b.count - prefix - suffix)
            }
        }
    }
}
