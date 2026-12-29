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
    private(set) var diff: FileDiff?
    private(set) var review: Review
    private(set) var drafts: [Draft] = []
    private(set) var connection = Connection.none
    /// Numbers of the comments that show only their title.
    private(set) var collapsedComments: Set<Int> = []
    /// Fingerprints of the reviewed changes. A file that changes gets another one, and so loses its mark by itself.
    private var reviewed: Set<String>

    var selectedPath: String? {
        didSet {
            guard selectedPath != oldValue else { return }
            if visitedPath != selectedPath { leaveVisitedFile() }
            loadDiff()
        }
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
    @ObservationIgnored private var diffTask: Task<Void, Never>?
    /// What to do once a file is on screen.
    @ObservationIgnored private var pendingReveal: (path: String, reveal: () -> Void)?

    private struct Location {
        var path: String
        var place: TextPlace
    }
    /// Where the user has been, the last place at the end.
    private var backLocations: [Location] = []
    private var forwardLocations: [Location] = []
    @ObservationIgnored private var location: Location?
    /// A file outside the change that is listed only while it is open.
    @ObservationIgnored private var visitedPath: String?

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
        let others = Set(review.comments.map(\.path) + drafts.filter { !$0.isEmpty }.map(\.path) + [visitedPath].compactMap(\.self))
            .subtracting(result.4.map(\.path)).filter(isOnDisk)
        let listed = result.4 + others.sorted().map { ChangedFile(path: $0, oldPath: $0, status: .unchanged) }
        if files != listed { files = listed }
        isLoading = false
        search.changedFilesChanged()

        if let selectedPath, files.contains(where: { $0.path == selectedPath }) {
            loadDiff()
        } else {
            selectedPath = files.first?.path
        }

        let paths = files.map(\.path)
        let symbols = await Task.detached(priority: .utility) { git.declaredSymbols(inFilesLike: paths) }.value
        if symbols.types != self.symbols.types || symbols.functions != self.symbols.functions
            || symbols.variables != self.symbols.variables {
            self.symbols = symbols
            loadDiff()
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

    private func loadDiff() {
        diffTask?.cancel()
        guard let file = files.first(where: { $0.path == selectedPath }) else {
            diff = nil
            search.openFileChanged()
            return
        }
        let base = base, git = git, symbols = symbols
        diffTask = Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                FileDiff.load(file, base: base, git: git, symbols: symbols)
            }.value
            guard !Task.isCancelled else { return }
            moveComments(in: loaded)
            diff = loaded
            search.openFileChanged()
            if let target = pendingReveal, target.path == file.path {
                pendingReveal = nil
                // After the diff view has laid out the new file.
                DispatchQueue.main.async(execute: target.reveal)
            }
        }
    }

    // MARK: Reviewed files

    var reviewedCount: Int { files.count(where: isReviewed) }
    var reviewableCount: Int { files.count { $0.fingerprint != nil } }

    /// A file that was reviewed as added stays reviewed once git sees that it was moved, because all of its text was on screen.
    func isReviewed(_ file: ChangedFile) -> Bool { !reviewed.isDisjoint(with: marks(of: file)) }

    private func marks(of file: ChangedFile) -> [String] { [file.fingerprint, file.fingerprintAsAdded].compactMap(\.self) }

    func setReviewed(_ isReviewed: Bool, _ file: ChangedFile) {
        // Of the open file, the user has reviewed what is on screen, which can be older than what is on disk.
        let file = diff.flatMap { $0.file.path == file.path ? $0.file : nil } ?? file
        guard let fingerprint = file.fingerprint else { return }
        if isReviewed { reviewed.insert(fingerprint) } else { reviewed.subtract(marks(of: file)) }
        store.save(reviewed: reviewed)
    }

    func toggleOpenFileReviewed() {
        guard let file = diff?.file, file.path == selectedPath, file.fingerprint != nil else { return NSSound.beep() }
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
        open(comment.path) { [weak self] in self?.reveal?(comment.side, comment.lines.upperBound) }
    }

    /// Opens a file, and then moves to a place in it.
    private func open(_ path: String, then reveal: @escaping () -> Void) {
        if selectedPath == path, diff?.file.path == path {
            reveal()
        } else {
            pendingReveal = (path, reveal)
            selectedPath = path
        }
    }

    /// - Parameter lines: 1-based. The part outside the text is left out.
    func startDraft(side: DiffSide, lines: ClosedRange<Int>) {
        guard let diff else { return }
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

    func definitions(of symbol: SymbolUse) async -> [Definition] {
        guard let diff else { return [] }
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

    func go(to definition: Definition, from symbol: SymbolUse) {
        guard let path = diff?.file.path else { return }
        backLocations.append(Location(path: path, place: symbol.place))
        forwardLocations = []
        go(to: Location(path: definition.path, place: definition.place))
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
            leaveVisitedFile()
            visitedPath = target.path
            files.append(ChangedFile(path: target.path, oldPath: target.path, status: .unchanged))
        }
        open(target.path) { [weak self] in self?.select?(target.place) }
    }

    private func leaveVisitedFile() {
        guard let path = visitedPath else { return }
        visitedPath = nil
        let hasDraft = drafts.contains { $0.path == path && !$0.isEmpty }
        if comments(in: path).isEmpty, !hasDraft { files.removeAll { $0.path == path && $0.status == .unchanged } }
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
