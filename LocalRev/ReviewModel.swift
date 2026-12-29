import AppKit
import Observation

/// A comment being written. Lives in the model so that switching files or refreshing keeps it.
@Observable
final class Draft: CodeReference, Identifiable {
    let id = UUID()
    let path: String
    let side: DiffSide
    var line: Int
    let code: String
    var text: String
    /// Set while editing a banked comment, which keeps its number.
    let number: Int?

    init(path: String, side: DiffSide, line: Int, code: String, text: String = "", number: Int? = nil) {
        self.path = path
        self.side = side
        self.line = line
        self.code = code
        self.text = text
        self.number = number
    }

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// What the window shows next to the file list.
enum ReviewTab: Hashable {
    /// Every changed file in one list.
    case all
    /// One file, by its path.
    case file(String)
}

/// Everything one review window shows, for one repository.
@Observable
final class ReviewModel {
    enum Connection {
        /// No Claude Code session: comments can be banked, and sent once one connects.
        case none
        /// Claude Code is waiting for comments.
        case listening
        /// Claude Code is busy. Comments sent now reach it when it finishes.
        case working
    }

    let root: String
    var name: String { (root as NSString).lastPathComponent }

    private(set) var branch = ""
    private(set) var scopes: [ReviewScope] = [.uncommitted]
    private(set) var scope = ReviewScope.uncommitted
    private(set) var files: [ChangedFile] = []
    private(set) var isLoading = true
    private(set) var tab = ReviewTab.all
    /// Paths of the files with a tab of their own, in the order of the tabs.
    private(set) var fileTabs: [String] = []
    /// The text of the listed files by path, as far as it is loaded.
    private(set) var diffs: [String: FileDiff] = [:]
    /// The current file: the one of the tab, or in the list of all files the one that the user is at.
    var diff: FileDiff? { selectedPath.flatMap { diffs[$0] } }
    private(set) var review: Review
    private(set) var drafts: [Draft] = []
    /// Replies to Claude being written, by the number of their comment. Here for the same reason as the drafts.
    var replies: [Int: String] = [:]
    private(set) var connection = Connection.none
    /// Numbers of the comments that show only their title.
    private(set) var collapsedComments: Set<Int> = []
    /// Fingerprints of the reviewed changes. A file that changes gets another one, and so loses its mark by itself.
    private var reviewed: Set<String>

    /// The path of the current file.
    private(set) var selectedPath: String? {
        didSet { if selectedPath != oldValue { search.openFileChanged() } }
    }

    /// Moves the diff to a line or a change. Set by the diff view while it is on screen.
    @ObservationIgnored var reveal: ((DiffSide, Int) -> Void)?
    /// Moves to some text and selects it.
    @ObservationIgnored var select: ((TextPlace) -> Void)?
    @ObservationIgnored var moveToChange: ((Int) -> Void)?

    @ObservationIgnored private(set) lazy var search = DiffSearch(model: self)
    @ObservationIgnored let git: Git
    @ObservationIgnored private let store: ReviewStore
    /// The commit that the working copy is compared with.
    @ObservationIgnored private(set) var base = ""
    @ObservationIgnored private var symbols = SymbolIndex()
    @ObservationIgnored private var scopeWasChosen = false
    @ObservationIgnored private var watchers: [FileWatcher] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// Grows when names in the code may need other colors.
    private(set) var symbolsVersion = 0
    /// Which text has its colors, and from which symbols.
    @ObservationIgnored private var colorings: [String: (id: UUID, version: Int)] = [:]
    @ObservationIgnored private var pathsBeingColored: Set<String> = []

    /// Tabs that show the whole file, and not only the changes.
    private var wholeFiles: Set<String> = []
    /// The ids of the folds that the user opened, by path.
    private(set) var unfolded: [String: Set<Int>] = [:]
    /// Files that the user collapsed or expanded, unlike their mark says. The others are collapsed while they are reviewed.
    private var collapseChoices: [String: Bool] = [:]
    @ObservationIgnored private var positions: [String: CGFloat] = [:]

    struct ListPosition {
        var path: String
        /// From the top of that file.
        var offset: CGFloat = 0
    }
    /// Where the list of all files is scrolled to.
    @ObservationIgnored var listPosition: ListPosition?
    /// Grows when the list must scroll to `listPosition`.
    private(set) var listJumps = 0

    /// What to do once a file is on screen.
    @ObservationIgnored private var pendingReveal: (path: String, reveal: () -> Void)?

    private struct Location {
        var tab: ReviewTab
        var path: String
        var place: TextPlace
    }
    /// Where the user has been, the last place at the end.
    private var backLocations: [Location] = []
    private var forwardLocations: [Location] = []
    @ObservationIgnored private var location: Location?

    init(root: String) {
        self.root = root
        git = Git(root: root)
        store = ReviewStore(root: root)
        review = store.loadReview()
        reviewed = store.loadReviewed()
    }

    /// - Parameter byClaude: whether a Claude Code session asked for this window.
    func start(byClaude: Bool) {
        // A session left over from an earlier window no longer listens.
        if !byClaude, store.process(.waiter) == nil { store.setProcess(.claude, pid: nil) }
        store.setProcess(.window, pid: getpid())
        syncWithClaude()
        watchers = [
            FileWatcher(root, latency: 0.25) { [weak self] in self?.repositoryChanged($0) },
            FileWatcher(store.directory.path, latency: 0.05) { [weak self] _ in self?.syncWithClaude() },
        ]
        // Notices a session that quit, which leaves no trace in the files.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncWithClaude() }
        }
        refresh()
    }

    func stop() {
        watchers.forEach { $0.stop() }
        timer?.invalidate()
        store.setProcess(.window, pid: nil)
        store.setProcess(.claude, pid: nil)
    }

    // MARK: Changes

    func select(_ scope: ReviewScope) {
        self.scope = scope
        scopeWasChosen = true
        refresh()
    }

    func refresh() {
        guard refreshTask == nil else {
            needsRefresh = true
            return
        }
        refreshTask = Task {
            repeat {
                needsRefresh = false
                await reload()
            } while needsRefresh
            refreshTask = nil
        }
    }

    private func reload() async {
        let git = git, chosen = scopeWasChosen ? scope : nil
        let result = await Task.detached(priority: .userInitiated) {
            let bases = git.baseBranches()
            let scopes = [.uncommitted, .lastCommit] + bases.map { ReviewScope.branch(base: $0.name) }
            // The usual question before a pull request is what the whole branch changes.
            let scope = chosen ?? bases.first { $0.commitsAhead > 0 }.map { .branch(base: $0.name) } ?? .uncommitted
            let base = git.baseCommit(for: scope)
            return (git.branchName(), scopes, scope, base, git.changedFiles(since: base))
        }.value

        (branch, scopes, scope) = (result.0, result.1, result.2)
        base = result.3
        // Only now, because the user may have opened or left a file outside the change meanwhile.
        let others = Set(review.comments.map(\.path) + drafts.filter { !$0.isEmpty }.map(\.path) + fileTabs)
            .subtracting(result.4.map(\.path)).filter(isOnDisk)
        let listed = result.4 + others.sorted().map { ChangedFile(path: $0, oldPath: $0, status: .unchanged) }
        if files != listed { files = listed }
        isLoading = false
        search.changedFilesChanged()

        for path in fileTabs where !files.contains(where: { $0.path == path }) { closeTab(path) }
        if !files.contains(where: { $0.path == selectedPath }) { selectedPath = files.first?.path }
        loadDiffs()

        let paths = files.map(\.path)
        let symbols = await Task.detached(priority: .utility) { git.declaredSymbols(inFilesLike: paths) }.value
        if symbols.types != self.symbols.types || symbols.functions != self.symbols.functions
            || symbols.variables != self.symbols.variables {
            self.symbols = symbols
            symbolsVersion += 1
        }
    }

    private func repositoryChanged(_ paths: [String]) {
        // Inside .git, only a new commit, a checkout or staging matters. The rest is noise.
        let isRelevant = paths.contains { path in
            guard let range = path.range(of: "/.git/") else { return true }
            let inside = path[range.upperBound...]
            return inside == "HEAD" || inside == "index" || inside.hasPrefix("refs/")
        }
        if isRelevant { refresh() }
    }

    /// Reads the files that are not loaded yet or have changed, a few at a time, the current one first.
    private func loadDiffs() {
        let listed = Set(files.map(\.path))
        if diffs.keys.contains(where: { !listed.contains($0) }) { diffs = diffs.filter { listed.contains($0.key) } }
        search.openFileChanged()
        let stale = files.filter { file in
            guard let diff = diffs[file.path] else { return true }
            return file.fingerprint == nil || diff.file != file || diff.notice != nil
        }
        loadTask?.cancel()
        var waiting = stale.filter { $0.path == selectedPath } + stale.filter { $0.path != selectedPath }
        let base = base, git = git
        loadTask = Task {
            var count = 8
            while !waiting.isEmpty {
                let batch = Array(waiting.prefix(count)), symbols = symbols, version = symbolsVersion
                waiting.removeFirst(batch.count)
                count = 32
                // Text that had colors must not lose them for a moment.
                let colored = Set(batch.map(\.path).filter { $0 == selectedPath || diffs[$0]?.hasColors == true })
                let loaded = await Task.detached(priority: .userInitiated) {
                    await withTaskGroup(of: FileDiff.self) { group in
                        for file in batch {
                            group.addTask {
                                let diff = FileDiff.loadText(file, base: base, git: git)
                                return colored.contains(file.path) ? diff.colored(symbols: symbols) : diff
                            }
                        }
                        return await group.reduce(into: []) { $0.append($1) }
                    }
                }.value
                guard !Task.isCancelled else { return }
                show(loaded, version: version)
            }
        }
    }

    private func show(_ loaded: [FileDiff], version: Int) {
        var diffs = diffs
        for diff in loaded {
            let path = diff.file.path
            if var old = diffs[path], old.notice == diff.notice, old.blocks == diff.blocks, old.new.lines == diff.new.lines,
               old.old.lines == diff.old.lines {
                old.file = diff.file
                diffs[path] = old
                continue
            }
            moveComments(in: diff)
            diffs[path] = diff
            if diff.hasColors { colorings[path] = (diff.id, version) }
        }
        self.diffs = diffs
        if loaded.contains(where: { $0.file.path == selectedPath }) { search.openFileChanged() }
    }

    /// Colors the text of files that are on screen, unless it has its colors already.
    func color(_ paths: [String]) {
        for path in paths where !pathsBeingColored.contains(path) {
            guard let diff = diffs[path], diff.notice == nil else { continue }
            let version = symbolsVersion, symbols = symbols
            if let coloring = colorings[path], coloring == (diff.id, version) { continue }
            pathsBeingColored.insert(path)
            Task {
                let colored = await Task.detached(priority: .userInitiated) { diff.colored(symbols: symbols) }.value
                pathsBeingColored.remove(path)
                guard let current = diffs[path] else { return }
                // Newer text gets its colors now, because nothing else may ask for them again.
                guard current.id == diff.id else { return color([path]) }
                colorings[path] = (colored.id, version)
                var result = colored
                result.file = current.file
                diffs[path] = result
            }
        }
    }

    // MARK: Tabs

    func isInChange(_ path: String) -> Bool { files.contains { $0.path == path && $0.status != .unchanged } }

    /// Opens a file in a tab of its own, or goes to that tab.
    func openTab(_ path: String) { show(path, in: .file(path)) }

    func activate(_ tab: ReviewTab) {
        switch tab {
        case .file(let path): openTab(path)
        case .all:
            self.tab = .all
            // Back to where the list was.
            if let path = listPosition?.path, isInChange(path) {
                selectedPath = path
            } else if let first = files.first {
                selectedPath = first.path
            }
        }
    }

    func closeTab(_ path: String) {
        guard let index = fileTabs.firstIndex(of: path) else { return }
        fileTabs.remove(at: index)
        forget(path)
        guard tab == .file(path) else { return }
        activate(fileTabs.isEmpty ? .all : .file(fileTabs[min(index, fileTabs.count - 1)]))
    }

    /// Forgets how the tab of a file looked, and the file too if only the tab kept it in the list.
    private func forget(_ path: String) {
        wholeFiles.remove(path)
        positions[path] = nil
        let hasDraft = drafts.contains { $0.path == path && !$0.isEmpty }
        if comments(in: path).isEmpty, !hasDraft { files.removeAll { $0.path == path && $0.status == .unchanged } }
    }

    func moveToTab(_ step: Int) {
        let tabs = [ReviewTab.all] + fileTabs.map(ReviewTab.file)
        guard let index = tabs.firstIndex(of: tab) else { return }
        activate(tabs[(index + step + tabs.count) % tabs.count])
    }

    /// Goes to a file that the user picked by its name: in its tab if it has one and the user is not in the list of all
    /// files, and in that list otherwise. Files outside the change are not in that list, and so always get a tab.
    /// - Parameter expands: whether to show its code, although the file is collapsed.
    func choose(_ path: String, expands: Bool = false) {
        let tab = tabForBrowsing(to: path)
        if tab == .all {
            if expands { expand(path) }
            listPosition = ListPosition(path: path)
            listJumps += 1
        }
        show(path, in: tab)
    }

    private func tabForBrowsing(to path: String) -> ReviewTab {
        isInChange(path) && (tab == .all || !fileTabs.contains(path)) ? .all : .file(path)
    }

    private func show(_ path: String, in tab: ReviewTab) {
        if tab != .all, !fileTabs.contains(path) { fileTabs.append(path) }
        self.tab = tab
        selectedPath = path
    }

    /// Goes to the next or the previous file. A file tab shows that file from then on, unless it has a tab already.
    func moveToFile(_ step: Int) {
        let files = tab == .all ? files.filter { $0.status != .unchanged } : files
        guard let index = files.firstIndex(where: { $0.path == selectedPath }), files.indices.contains(index + step) else { return }
        let path = files[index + step].path
        if case .file(let old) = tab, !fileTabs.contains(path), let position = fileTabs.firstIndex(of: old) {
            fileTabs[position] = path
            forget(old)
        }
        if tab == .all { choose(path) } else { openTab(path) }
    }

    /// Called when the user scrolls or clicks in the list of all files.
    func focus(_ path: String) {
        if tab == .all, selectedPath != path { selectedPath = path }
    }

    // MARK: What is left out

    /// Whether the tab of a file shows all of it. A file outside the change has nothing else to show.
    func showsWholeFile(_ path: String) -> Bool { wholeFiles.contains(path) || !isInChange(path) }

    func setShowsWholeFile(_ showsWholeFile: Bool, _ path: String) {
        if showsWholeFile { wholeFiles.insert(path) } else { wholeFiles.remove(path) }
    }

    func toggleWholeFile() {
        guard case .file(let path) = tab, isInChange(path) else { return NSSound.beep() }
        setShowsWholeFile(!showsWholeFile(path), path)
    }

    func unfold(_ fold: Int, in path: String) { unfolded[path, default: []].insert(fold) }

    /// Whether only the name of a file shows in the list of all files.
    func isCollapsed(_ file: ChangedFile) -> Bool { collapseChoices[file.path] ?? isReviewed(file) }

    func setCollapsed(_ isCollapsed: Bool, _ file: ChangedFile) {
        // A choice that only repeats the mark must not outlive it.
        collapseChoices[file.path] = isCollapsed == isReviewed(file) ? nil : isCollapsed
    }

    func setAllCollapsed(_ isCollapsed: Bool) {
        for file in files { setCollapsed(isCollapsed, file) }
    }

    private func expand(_ path: String) {
        if let file = files.first(where: { $0.path == path }), isCollapsed(file) { setCollapsed(false, file) }
    }

    func savePosition(_ position: CGFloat, of path: String) {
        if fileTabs.contains(path) { positions[path] = position }
    }

    func position(of path: String) -> CGFloat? { positions[path] }

    // MARK: Reviewed files

    var reviewedCount: Int { files.count(where: isReviewed) }
    var reviewableCount: Int { files.count { $0.fingerprint != nil } }

    /// A file that was reviewed as added stays reviewed once git sees that it was moved, because all of its text was on screen.
    func isReviewed(_ file: ChangedFile) -> Bool { !reviewed.isDisjoint(with: marks(of: file)) }

    private func marks(of file: ChangedFile) -> [String] { [file.fingerprint, file.fingerprintAsAdded].compactMap(\.self) }

    func setReviewed(_ isReviewed: Bool, _ file: ChangedFile) {
        // Of a file on screen, the user has reviewed that text, which can be older than what is on disk.
        let file = tab == .all || file.path == selectedPath ? diffs[file.path]?.file ?? file : file
        collapseChoices[file.path] = nil
        guard let fingerprint = file.fingerprint else { return }
        if isReviewed { reviewed.insert(fingerprint) } else { reviewed.subtract(marks(of: file)) }
        store.save(reviewed: reviewed)
    }

    func toggleOpenFileReviewed() {
        guard let file = diff?.file, file.fingerprint != nil else { return NSSound.beep() }
        setReviewed(!isReviewed(file), file)
    }

    /// Clears the marks of the files in the list.
    func clearReviewed() {
        reviewed.subtract(files.flatMap(marks))
        store.save(reviewed: reviewed)
    }

    /// Clears the marks of every comparison, not only of the one on screen.
    func clearReviewedInAllComparisons() {
        reviewed = []
        store.save(reviewed: reviewed)
    }

    // MARK: Comments

    var bankedComments: [ReviewComment] { review.comments.filter { $0.status == .banked } }

    func comments(in path: String) -> [ReviewComment] { review.comments.filter { $0.path == path } }

    func toggleCollapsed(_ number: Int) { collapsedComments.formSymmetricDifference([number]) }

    func show(_ comment: ReviewComment) {
        collapsedComments.remove(comment.number)
        open(comment.path, in: tabForBrowsing(to: comment.path)) { [weak self] in self?.reveal?(comment.side, comment.lines.upperBound) }
    }

    /// Goes to a file, and then to a place in it.
    private func open(_ path: String, in tab: ReviewTab, then reveal: @escaping () -> Void) {
        let isCollapsed = tab == .all && files.contains { $0.path == path && self.isCollapsed($0) }
        if self.tab == tab, selectedPath == path, diffs[path] != nil, !isCollapsed { return reveal() }
        pendingReveal = (path, reveal)
        if tab == .all { expand(path) }
        show(path, in: tab)
    }

    /// Called by the views once a file is laid out.
    func didShow(_ diff: FileDiff, in tab: ReviewTab) {
        guard let target = pendingReveal, target.path == diff.file.path, tab == self.tab else { return }
        pendingReveal = nil
        // Not in the middle of an update of the views.
        DispatchQueue.main.async(execute: target.reveal)
    }

    /// - Parameters:
    ///   - lines: 1-based. The part outside the text is left out.
    ///   - diff: the text that the lines are in, or nil for the current file.
    func startDraft(side: DiffSide, lines: ClosedRange<Int>, in diff: FileDiff? = nil) {
        guard let diff = diff ?? self.diff else { return }
        let path = diff.file.path, text = diff.text(side).lines
        let first = max(lines.lowerBound, 1), last = min(lines.upperBound, text.count)
        guard first <= last,
              !drafts.contains(where: { $0.path == path && $0.side == side && $0.lines == first...last }) else { return }
        drafts.removeAll { $0.isEmpty }
        drafts.append(Draft(path: path, side: side, line: first, code: text[(first - 1)..<last].joined(separator: "\n")))
    }

    func edit(_ comment: ReviewComment) {
        guard comment.status == .banked, !drafts.contains(where: { $0.number == comment.number }) else { return }
        drafts.append(Draft(
            path: comment.path, side: comment.side, line: comment.line, code: comment.code,
            text: comment.thread.last?.text ?? "", number: comment.number))
    }

    func discard(_ draft: Draft) { drafts.removeAll { $0.id == draft.id } }

    func bank(_ draft: Draft) { _ = store(draft) }

    func send(_ draft: Draft) {
        if let number = store(draft) { send(numbers: [number]) }
    }

    func sendBanked() { send(numbers: bankedComments.map(\.number)) }

    func bankFollowUp(_ number: Int, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let index = index(of: number) else { return }
        review.comments[index].thread.append(.init(author: .user, text: text, date: Date()))
        review.comments[index].status = .banked
        store.save(review)
    }

    func followUp(_ number: Int, text: String) {
        bankFollowUp(number, text: text)
        if bankedComments.contains(where: { $0.number == number }) { send(numbers: [number]) }
    }

    /// Deletes what was banked. A banked follow-up leaves the conversation before it in place.
    func deleteBanked(_ number: Int) {
        guard let index = index(of: number), review.comments[index].thread.count > 1 else { return remove(number) }
        review.comments[index].thread.removeLast()
        review.comments[index].status = .answered
        store.save(review)
    }

    func remove(_ number: Int) {
        review.comments.removeAll { $0.number == number }
        drafts.removeAll { $0.number == number }
        collapsedComments.remove(number)
        replies[number] = nil
        if review.comments.isEmpty { review.nextNumber = 1 }
        store.save(review)
    }

    func removeAnswered() {
        for comment in review.comments where comment.status == .answered { remove(comment.number) }
    }

    /// Turns a draft into a banked comment and returns its number.
    private func store(_ draft: Draft) -> Int? {
        guard !draft.isEmpty else { return nil }
        let message = ReviewComment.Message(
            author: .user, text: draft.text.trimmingCharacters(in: .whitespacesAndNewlines), date: Date())
        let number: Int
        if let existing = draft.number, let index = index(of: existing) {
            number = existing
            review.comments[index].thread[review.comments[index].thread.count - 1] = message
        } else {
            number = review.nextNumber
            review.nextNumber += 1
            review.comments.append(ReviewComment(
                number: number, path: draft.path, side: draft.side, line: draft.line, code: draft.code,
                status: .banked, thread: [message]))
        }
        discard(draft)
        store.save(review)
        return number
    }

    private func send(numbers: [Int]) {
        var items: [Batch.Item] = []
        for number in numbers {
            guard let index = index(of: number) else { continue }
            // Its file may have changed since it was written, and may not be the one on screen.
            if review.comments[index].side == .new, let lines = git.workingText(review.comments[index].path) {
                review.comments[index].line = Self.line(of: review.comments[index].code, near: review.comments[index].line, in: lines)
            }
            let comment = review.comments[index]
            review.comments[index].status = .queued
            items.append(Batch.Item(
                number: number, path: comment.path, side: comment.side, line: comment.line, code: comment.code,
                text: comment.thread.last { $0.author == .user }?.text ?? "", isFollowUp: comment.thread.count > 1))
        }
        guard !items.isEmpty else { return }
        // Saved first: Claude Code can only answer numbers that the saved review holds.
        store.save(review)
        store.enqueue(Batch(items: items))
    }

    private func index(of number: Int) -> Int? { review.comments.firstIndex { $0.number == number } }

    /// Keeps comments on their code when lines above it come or go.
    private func moveComments(in diff: FileDiff) {
        for draft in drafts where draft.path == diff.file.path {
            draft.line = Self.line(of: draft.code, near: draft.line, in: diff.text(draft.side).lines)
        }
        var review = review
        for index in review.comments.indices where review.comments[index].path == diff.file.path {
            let comment = review.comments[index]
            review.comments[index].line = Self.line(of: comment.code, near: comment.line, in: diff.text(comment.side).lines)
        }
        if review != self.review {
            self.review = review
            store.save(review)
        }
    }

    /// The 1-based line closest to `line` where `code` starts, or `line` itself when the code is gone.
    ///
    /// Code of several lines counts as found while at least half of it is in place, because an edit inside it is what
    /// a comment often leads to.
    static func line(of code: String, near line: Int, in lines: [String]) -> Int {
        let start = line - 1, code = code.components(separatedBy: "\n")
        if start >= 0, start + code.count <= lines.count, lines[start...].starts(with: code) { return line }
        // Blank lines are everywhere, and so say nothing about the place.
        let marks = code.enumerated().filter { !$0.element.allSatisfy(\.isWhitespace) }
        var best: (start: Int, count: Int)?
        if !marks.isEmpty {
            for candidate in lines.indices {
                let count = marks.count { lines.indices.contains(candidate + $0.offset) && lines[candidate + $0.offset] == $0.element }
                guard count * 2 >= marks.count else { continue }
                if let best, (best.count, -abs(best.start - start)) >= (count, -abs(candidate - start)) { continue }
                best = (candidate, count)
            }
        }
        if let best { return best.start + 1 }
        return min(max(line, 1), max(lines.count - code.count + 1, 1))
    }

    // MARK: Definitions

    var canGoBack: Bool { !backLocations.isEmpty }
    var canGoForward: Bool { !forwardLocations.isEmpty }

    /// - Parameter diff: the text that the symbol is in, or nil for the current file.
    func definitions(of symbol: SymbolUse, in diff: FileDiff? = nil) async -> [Definition] {
        guard let diff = diff ?? self.diff else { return [] }
        let lines = diff.text(symbol.place.side).lines, git = git, base = base
        // The old text of a renamed file is still the same file here.
        let path = diff.file.path
        let found = await Task.detached(priority: .userInitiated) {
            DefinitionFinder.definitions(of: symbol, in: lines, path: path, git: git, base: base)
        }.value
        // The old commit knows renamed files by their old names.
        return found.map { definition in
            guard definition.place.side == .old,
                  let file = files.first(where: { $0.oldPath == definition.path && $0.status != .added }) else { return definition }
            var definition = definition
            definition.path = file.path
            return definition
        }
    }

    /// - Parameter path: the file that the symbol is in, or nil for the current file.
    func go(to definition: Definition, from symbol: SymbolUse, in path: String? = nil) {
        guard let path = path ?? selectedPath else { return }
        backLocations.append(Location(tab: tab, path: path, place: symbol.place))
        forwardLocations = []
        let isInList = tab == .all && isInChange(definition.path)
        go(to: Location(tab: isInList ? .all : .file(definition.path), path: definition.path, place: definition.place))
    }

    func goBack() {
        guard let target = backLocations.popLast() else { return NSSound.beep() }
        if let location { forwardLocations.append(location) }
        go(to: target)
    }

    func goForward() {
        guard let target = forwardLocations.popLast() else { return NSSound.beep() }
        if let location { backLocations.append(location) }
        go(to: target)
    }

    private func go(to target: Location) {
        location = target
        if !files.contains(where: { $0.path == target.path }) {
            files.append(ChangedFile(path: target.path, oldPath: target.path, status: .unchanged))
            // Before anything reloads, so that the tab keeps the file in the list.
            openTab(target.path)
            loadDiffs()
        }
        let tab = isInChange(target.path) ? target.tab : .file(target.path)
        open(target.path, in: tab) { [weak self] in self?.select?(target.place) }
    }

    // MARK: Editing

    func isOnDisk(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root + "/" + path) }

    func openInEditor(_ path: String, line: Int? = nil) {
        guard isOnDisk(path) else { return NSSound.beep() }
        Editor.open(root + "/" + path, line: line, in: root)
    }

    // MARK: Claude Code

    private func syncWithClaude() {
        var review = review
        for number in store.takeDeliveredNumbers() {
            guard let index = review.comments.firstIndex(where: { $0.number == number }),
                  review.comments[index].status == .queued else { continue }
            review.comments[index].status = .delivered
        }
        for reply in store.takeReplies() {
            guard let index = review.comments.firstIndex(where: { $0.number == reply.number }) else { continue }
            review.comments[index].thread.append(.init(author: .claude, text: reply.text, date: reply.date))
            review.comments[index].status = .answered
        }
        if review != self.review {
            self.review = review
            store.save(review)
        }

        let connection: Connection = store.process(.waiter) != nil ? .listening
            : store.process(.claude) != nil ? .working : .none
        if connection != self.connection { self.connection = connection }
    }
}
