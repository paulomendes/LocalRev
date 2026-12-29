import AppKit
import Observation

/// A stretch of text within one line of a diff.
nonisolated struct TextPlace: Hashable, Sendable {
    var side: DiffSide
    /// 0-based.
    var line: Int
    /// In UTF-16 units.
    var range: NSRange
}

nonisolated enum TextSearch {
    /// Ignores upper and lower case.
    static func ranges(of term: String, in line: String) -> [NSRange] {
        guard !term.isEmpty else { return [] }
        let text = line as NSString
        var ranges: [NSRange] = []
        var start = 0
        while start < text.length {
            let found = text.range(of: term, options: .caseInsensitive, range: NSRange(location: start, length: text.length - start))
            guard found.location != NSNotFound, found.length > 0 else { break }
            ranges.append(found)
            start = NSMaxRange(found)
        }
        return ranges
    }

    /// Goes through the new text, and through the old one where it was changed, so that lines that are equal on both
    /// sides count once.
    static func matches(of term: String, in diff: FileDiff) -> [TextPlace] {
        diff.blocks.flatMap { block -> [TextPlace] in
            func matches(_ side: DiffSide, _ lines: Range<Int>) -> [TextPlace] {
                lines.flatMap { line in
                    ranges(of: term, in: diff.text(side).lines[line]).map { TextPlace(side: side, line: line, range: $0) }
                }
            }
            return matches(.new, block.new) + (block.isChange ? matches(.old, block.old) : [])
        }
    }
}

/// The matches in one file of the change.
nonisolated struct FileSearchResult: Identifiable, Sendable {
    struct Line: Identifiable, Sendable {
        struct ID: Hashable, Sendable {
            var path: String
            var side: DiffSide
            var line: Int
        }
        var id: ID
        var text: String
        var isChange: Bool
        var matches: [TextPlace]
    }

    var file: ChangedFile
    var lines: [Line]
    var id: String { file.path }

    init?(term: String, diff: FileDiff) {
        let matches = TextSearch.matches(of: term, in: diff)
        guard !matches.isEmpty else { return nil }
        file = diff.file
        let changed = IndexSet(diff.blocks.filter(\.isChange).flatMap(\.new))
        lines = []
        for match in matches {
            let id = Line.ID(path: diff.file.path, side: match.side, line: match.line)
            if lines.last?.id == id {
                lines[lines.count - 1].matches.append(match)
            } else {
                lines.append(Line(id: id, text: diff.text(match.side).lines[match.line],
                                  isChange: match.side == .old || changed.contains(match.line), matches: [match]))
            }
        }
    }
}

/// Finds text in the open file (⌘F) and in every file of the change (⇧⌘F). Both look for the same text.
@Observable
final class DiffSearch {
    private struct Location: Equatable {
        var path: String
        var match: TextPlace
    }

    private(set) var term = ""
    private(set) var isFindingInFile = false
    private(set) var isSearchingAll = false
    /// Counts the times the user asked for a search field, each of which puts the cursor in it.
    private(set) var fileFieldRequests = 0
    private(set) var allFieldRequests = 0

    /// In the open file.
    private(set) var matches: [TextPlace] = []
    private var current: Location?

    private(set) var results: [FileSearchResult] = []
    /// The line in the results that the user is at.
    private(set) var selectedResult: FileSearchResult.Line.ID?
    /// Set when there were more results than the list shows.
    private(set) var hasMoreResults = false
    private(set) var isSearching = false
    static let resultLimit = 2000

    @ObservationIgnored private unowned let model: ReviewModel
    @ObservationIgnored private var fileTask: Task<Void, Never>?
    @ObservationIgnored private var allTask: Task<Void, Never>?
    /// The text of every changed file, read once until something changes.
    @ObservationIgnored private var contents: Task<[FileDiff], Never>?

    init(model: ReviewModel) { self.model = model }

    var currentIndex: Int? { currentMatch(in: model.diff?.file.path).flatMap(matches.firstIndex) }

    /// What the diff view marks.
    var highlightedTerm: String { isFindingInFile || isSearchingAll ? term : "" }

    func currentMatch(in path: String?) -> TextPlace? {
        highlightedTerm.isEmpty || current?.path != path ? nil : current?.match
    }

    // MARK: In the open file

    /// The list of all files is searched as a whole.
    func openField() { if model.tab == .all { openAllField() } else { openFileField() } }

    func openFileField() {
        isFindingInFile = true
        fileFieldRequests += 1
        findInFile(jumps: true)
    }

    func closeFileField() {
        isFindingInFile = false
        if !isSearchingAll { matches = [] }
    }

    /// - Parameter jumps: whether to show the first match.
    func look(for term: String, jumps: Bool) {
        guard term != self.term else { return }
        self.term = term
        findInFile(jumps: jumps)
        searchAll()
    }

    /// Goes to the next or the previous match, in the list of all files also to one in another file.
    func step(_ step: Int) {
        if model.tab == .all { stepInResults(step) } else { stepInFile(step) }
    }

    private func stepInFile(_ step: Int) {
        guard let path = model.diff?.file.path, !matches.isEmpty else { return NSSound.beep() }
        let index = currentIndex.map { ($0 + step + matches.count) % matches.count } ?? (step > 0 ? 0 : matches.count - 1)
        current = Location(path: path, match: matches[index])
    }

    func openFileChanged() {
        if current?.path != model.diff?.file.path { current = nil }
        findInFile(jumps: false)
    }

    private func findInFile(jumps: Bool) {
        fileTask?.cancel()
        guard !highlightedTerm.isEmpty, let diff = model.diff else {
            matches = []
            return
        }
        let term = term
        fileTask = Task {
            let found = await Task.detached(priority: .userInitiated) { TextSearch.matches(of: term, in: diff) }.value
            guard !Task.isCancelled else { return }
            matches = found
            let path = diff.file.path
            if jumps {
                // Typing on keeps the place while the line still matches.
                let old = currentMatch(in: path)
                let match = found.first { $0.side == old?.side && $0.line == old?.line } ?? found.first
                current = match.map { Location(path: path, match: $0) }
            } else if let match = currentMatch(in: path), !found.contains(match) {
                current = nil
            }
        }
    }

    // MARK: In every file

    func openAllField() {
        isSearchingAll = true
        allFieldRequests += 1
        findInFile(jumps: false)
        searchAll()
    }

    func closeAllField() {
        isSearchingAll = false
        selectedResult = nil
        searchAll()
        if !isFindingInFile { matches = [] }
    }

    func stepInResults(_ step: Int) {
        // The text may come from a search in one file. This shows where else it is.
        if !isSearchingAll, !highlightedTerm.isEmpty { return openAllField() }
        let lines = results.flatMap(\.lines)
        guard !lines.isEmpty else { return NSSound.beep() }
        let index = lines.firstIndex { $0.id == selectedResult }.map { ($0 + step + lines.count) % lines.count }
        let line = lines[index ?? (step > 0 ? 0 : lines.count - 1)]
        // With a single result, the user may be there already.
        if line.id != selectedResult || current?.path != line.id.path { show(line) }
    }

    func showResult(_ id: FileSearchResult.Line.ID) {
        if let line = results.lazy.flatMap(\.lines).first(where: { $0.id == id }) { show(line) }
    }

    func show(_ line: FileSearchResult.Line) {
        guard let match = line.matches.first else { return }
        selectedResult = line.id
        current = Location(path: line.id.path, match: match)
        model.choose(line.id.path, expands: true)
    }

    func changedFilesChanged() {
        contents = nil
        searchAll()
    }

    private func searchAll() {
        allTask?.cancel()
        guard isSearchingAll, !term.isEmpty else {
            results = []
            hasMoreResults = false
            isSearching = false
            return
        }
        let term = term
        isSearching = true
        allTask = Task {
            // Not on every key while the user types.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let contents = contents ?? readContents()
            self.contents = contents
            let diffs = await contents.value
            guard !Task.isCancelled else { return }
            let (found, hasMore) = await Task.detached(priority: .userInitiated) { Self.results(for: term, in: diffs) }.value
            guard !Task.isCancelled else { return }
            (results, hasMoreResults, isSearching) = (found, hasMore, false)
        }
    }

    private nonisolated static func results(for term: String, in diffs: [FileDiff]) -> ([FileSearchResult], hasMore: Bool) {
        var results: [FileSearchResult] = [], left = resultLimit
        for diff in diffs {
            guard var result = FileSearchResult(term: term, diff: diff) else { continue }
            if left == 0 { return (results, true) }
            let isCut = result.lines.count > left
            result.lines = Array(result.lines.prefix(left))
            left -= result.lines.count
            results.append(result)
            if isCut { return (results, true) }
        }
        return (results, false)
    }

    private func readContents() -> Task<[FileDiff], Never> {
        let files = model.files.filter { $0.status != .unchanged }, base = model.base, git = model.git
        return Task.detached(priority: .userInitiated) {
            await withTaskGroup(of: (Int, FileDiff).self) { group in
                for (index, file) in files.enumerated() {
                    group.addTask { (index, FileDiff.loadText(file, base: base, git: git)) }
                }
                var diffs: [(Int, FileDiff)] = []
                for await diff in group { diffs.append(diff) }
                return diffs.sorted { $0.0 < $1.0 }.map(\.1)
            }
        }
    }
}
