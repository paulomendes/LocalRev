import Foundation
import Testing
@testable import LocalRev

struct DiffTests {
    @Test func readsHunksWithAndWithoutCounts() {
        let changes = DiffBlock.parseHunks("""
        --- a/x
        +++ b/x
        @@ -1 +1,2 @@ func a()
        @@ -4,2 +5,0 @@
        @@ -9,0 +9,3 @@
        """)
        #expect(changes == [
            .init(old: 0..<1, new: 0..<2), .init(old: 3..<5, new: 5..<5), .init(old: 9..<9, new: 8..<11),
        ])
    }

    @Test func fillsEqualBlocksBetweenChanges() {
        let blocks = DiffBlock.blocks(changes: [.init(old: 1..<1, new: 1..<3)], oldCount: 4, newCount: 6)
        #expect(blocks == [
            DiffBlock(old: 0..<1, new: 0..<1, isChange: false),
            DiffBlock(old: 1..<1, new: 1..<3, isChange: true),
            DiffBlock(old: 1..<4, new: 3..<6, isChange: false),
        ])
    }

    @Test func refusesChangesThatDoNotFitTheText() {
        #expect(DiffBlock.blocks(changes: [], oldCount: 4, newCount: 6) == nil)
        #expect(DiffBlock.blocks(changes: [.init(old: 0..<9, new: 0..<1)], oldCount: 4, newCount: 1) == nil)
    }

    @Test func findsACommentedLineAgain() {
        #expect(ReviewModel.line(of: "b", near: 2, in: ["a", "b"]) == 2)
        #expect(ReviewModel.line(of: "b", near: 2, in: ["a", "x", "y", "b"]) == 4)
        #expect(ReviewModel.line(of: "gone", near: 9, in: ["a", "b"]) == 2)
        #expect(ReviewModel.line(of: "b", near: 1, in: []) == 1)
    }

    @Test func findsACommentedRangeAgain() {
        let code = "a\n\nb\nc"
        #expect(ReviewModel.line(of: code, near: 1, in: ["a", "", "b", "c"]) == 1)
        // Moved down, and not taken for the lone lines that look like a part of it.
        #expect(ReviewModel.line(of: code, near: 1, in: ["a", "x", "", "a", "", "b", "c"]) == 4)
        // Moved down and edited inside.
        #expect(ReviewModel.line(of: code, near: 1, in: ["x", "y", "a", "", "B", "c"]) == 3)
        // Gone. The range stays inside the text while it fits.
        #expect(ReviewModel.line(of: code, near: 4, in: ["1", "2", "3", "4", "5"]) == 2)
        #expect(ReviewModel.line(of: code, near: 4, in: ["1"]) == 1)
        #expect(ReviewModel.line(of: code, near: 4, in: []) == 1)
    }
}

struct SearchTests {
    @Test func findsEveryMatchInALine() {
        #expect(TextSearch.ranges(of: "ab", in: "👧 ab AB xabx") == [
            NSRange(location: 3, length: 2), NSRange(location: 6, length: 2), NSRange(location: 10, length: 2),
        ])
        #expect(TextSearch.ranges(of: "", in: "ab").isEmpty)
    }

    @Test func countsEqualLinesOnceAndRemovedLinesToo() throws {
        var diff = FileDiff(file: ChangedFile(path: "a", oldPath: "a", status: .modified))
        diff.old.lines = ["same x", "old x x", "end"]
        diff.new.lines = ["same x", "new x", "end"]
        diff.blocks = try #require(DiffBlock.blocks(changes: [.init(old: 1..<2, new: 1..<2)], oldCount: 3, newCount: 3))
        #expect(TextSearch.matches(of: "X", in: diff).map { "\($0.side) \($0.line)" } == ["new 0", "new 1", "old 1", "old 1"])
        let lines = try #require(FileSearchResult(term: "x", diff: diff)).lines
        #expect(lines.map(\.isChange) == [false, true, true])
        #expect(lines.map(\.matches.count) == [1, 1, 2])
    }
}

struct DefinitionTests {
    private let lines = """
    struct Shop {
        let price = 1
        func total(
            of items: [Item],
            tax rate: Double
        ) -> Double {
            if let price = items.first { print(price) }
            let sum = items.map { item in item.price }
            for one in items { print(one, rate) }
            guard let sum = sum else { return price }
            return sum
        }
    }
    """.components(separatedBy: "\n")

    /// The 1-based line of the definition of the last such name in a line.
    private func local(_ name: String, line: Int) throws -> Int? {
        let text = lines[line - 1] as NSString
        let end = NSMaxRange(text.range(of: name, options: .backwards))
        let use = try #require(SymbolUse(
            in: FileText(lines: lines), side: .new, line: line - 1, character: end, language: .forFile("a.swift")))
        #expect(use.name == name)
        return DefinitionFinder.localDefinition(of: use, in: lines, path: "a.swift").map { $0.line + 1 }
    }

    @Test func findsVariablesInScope() throws {
        #expect(try local("price", line: 7) == 7)
        #expect(try local("items", line: 8) == 4)
        #expect(try local("rate", line: 9) == 5)
        #expect(try local("one", line: 9) == 9)
        // Not the ones that the lines before keep inside their blocks, nor the one being declared.
        #expect(try local("price", line: 10) == 2)
        #expect(try local("sum", line: 11) == 10)
        #expect(try local("sum", line: 10) == 8)
        #expect(try local("Item", line: 4) == nil)
    }
}

struct DiffLayoutTests {
    /// 100 equal lines, 50 added ones, 100 equal lines. A comment sits below new line 10.
    private let layout = DiffLayout(
        blocks: [
            DiffBlock(old: 0..<100, new: 0..<100, isChange: false),
            DiffBlock(old: 100..<100, new: 100..<150, isChange: true),
            DiffBlock(old: 100..<200, new: 150..<250, isChange: false),
        ],
        new: .init(lineCount: 250, lineHeight: 10, inserts: [.init(line: 10, height: 80)]),
        old: .init(lineCount: 200, lineHeight: 10, inserts: []))

    @Test func reachesBothEnds() {
        #expect(layout.height == 2580)
        #expect(layout.offsets(scroll: 0, viewHeight: 500) == (0, 0))
        let end = layout.offsets(scroll: 2080, viewHeight: 500)
        #expect(abs(end.new - 2080) < 0.01)
        #expect(abs(end.old - 1500) < 0.01)
    }

    @Test func showsALineWithTheTextAboveIt() {
        for (side, line) in [(DiffSide.new, 200), (.old, 150), (.new, 120)] {
            let y = layout.side(side).top(of: line)
            let offsets = layout.offsets(scroll: layout.scroll(toShow: y, on: side, viewHeight: 500), viewHeight: 500)
            #expect(abs(y - (side == .new ? offsets.new : offsets.old) - 150) < 2)
        }
        #expect(layout.scroll(toShow: 20, on: .new, viewHeight: 500) == 0)
    }

    @Test func linesUpEqualCodeAroundTheAlignedPoint() {
        // Three quarters down, the aligned point is three quarters down the view, inside the last equal block.
        let offsets = layout.offsets(scroll: 2080 * 0.75, viewHeight: 500)
        let y = offsets.new + 375
        #expect(abs((y - layout.new.top(of: 150)) - (offsets.old + 375 - layout.old.top(of: 100))) < 0.01)
    }

    @Test func leavesRoomBelowACommentedLine() {
        #expect(layout.new.top(of: 10) == 100)
        #expect(layout.new.top(of: 11) == 190)
        #expect(layout.new.line(at: 105) == 10)
        #expect(layout.new.line(at: 150) == nil)
        #expect(layout.new.line(at: 191) == 11)
        #expect(layout.new.firstLine(below: 195) == 11)
    }

    @Test func leavesOutLinesAwayFromChangesAndComments() {
        let blocks = [
            DiffBlock(old: 0..<100, new: 0..<100, isChange: false),
            DiffBlock(old: 100..<100, new: 100..<150, isChange: true),
            DiffBlock(old: 100..<200, new: 150..<250, isChange: false),
        ]
        #expect(DiffFold.folds(in: blocks) == [
            DiffFold(id: 0, old: 0..<97, new: 0..<97), DiffFold(id: 100, old: 103..<200, new: 153..<250),
        ])
        // The second comment is too close to the end of the block to leave anything out there.
        #expect(DiffFold.folds(in: blocks, keepingNew: [10], old: [90], unfolded: [100]) == [
            DiffFold(id: 0, old: 0..<7, new: 0..<7), DiffFold(id: 0, old: 14..<87, new: 14..<87),
        ])
        #expect(DiffFold.folds(in: [DiffBlock(old: 0..<9, new: 0..<9, isChange: false)]).map(\.new) == [0..<9])
        #expect(DiffFold.folds(in: [DiffBlock(old: 0..<3, new: 0..<3, isChange: false)]).isEmpty)
    }

    @Test func putsOneRowInPlaceOfAFold() {
        let side = DiffLayout.Side(lineCount: 50, lineHeight: 10, inserts: [.init(line: 5, height: 80)],
                                   folds: [10..<30, 40..<50], foldHeight: 14)
        #expect(side.height == 308)
        #expect(side.top(of: 10) == 180 && side.top(of: 20) == 180 && side.top(of: 30) == 194)
        #expect(side.line(at: 175) == 9 && side.line(at: 185) == nil && side.line(at: 195) == 30)
        #expect(side.foldIndex(at: 185) == 0 && side.foldIndex(at: 195) == nil && side.foldIndex(at: 300) == 1)
        #expect(side.firstLine(below: 185) == 30 && side.firstLine(below: 300) == 50 && side.firstLine(below: -5) == 0)
        #expect(side.visibleLine(from: 10) == 30 && side.visibleLine(from: 9) == 9)
        #expect(side.isHidden(29) && !side.isHidden(30))
    }

    @Test func endsAPickedRangeBeforeLeftOutLines() {
        // Lines 0-9 and 20-29 are left out, and line 12 has a comment.
        let side = DiffLayout.Side(
            lineCount: 30, lineHeight: 10, inserts: [.init(line: 12, height: 50)], folds: [0..<10, 20..<30], foldHeight: 14)
        #expect(side.line(nearest: side.top(of: 15) + 5, from: 11) == 15)
        #expect(side.line(nearest: side.top(of: 13) - 20, from: 11) == 12)
        #expect(side.line(nearest: side.top(of: 20) + 5, from: 15) == 19)
        #expect(side.line(nearest: side.height + 100, from: 15) == 19)
        #expect(side.line(nearest: 5, from: 15) == 10)
        #expect(side.line(nearest: -100, from: 15) == 10)
        // Past a fold, from the first line above the last one.
        let inner = DiffLayout.Side(lineCount: 30, lineHeight: 10, inserts: [], folds: [10..<20], foldHeight: 14)
        #expect(inner.line(nearest: inner.top(of: 25) + 5, from: 5) == 25)
    }

    @Test func keepsEqualCodeSideBySide() {
        let layout = DiffLayout(
            blocks: [
                DiffBlock(old: 0..<0, new: 0..<5, isChange: true),
                DiffBlock(old: 0..<20, new: 5..<25, isChange: false),
                DiffBlock(old: 20..<24, new: 25..<26, isChange: true),
                DiffBlock(old: 24..<30, new: 26..<32, isChange: false),
            ],
            new: .init(lineCount: 32, lineHeight: 10, inserts: [.init(line: 9, height: 80)]),
            old: .init(lineCount: 30, lineHeight: 10, inserts: [.init(line: 21, height: 50)]),
            isAligned: true)
        #expect(layout.height == 480)
        #expect(layout.new.height == layout.height && layout.old.height == layout.height)
        for line in [0, 4, 5, 19, 24, 29] {
            #expect(layout.old.top(of: line) == layout.new.top(of: line + (line < 20 ? 5 : 2)))
        }
        #expect(layout.frames[0].new == 0...50 && layout.frames[0].old == 0...0)
        #expect(layout.frames[2].new == 330...340 && layout.frames[2].old == 330...420)
        #expect(layout.offsets(scroll: 70, viewHeight: 100) == (70, 70))
    }

    @Test func fillsTheSideOfAFileThatIsNotThere() {
        let layout = DiffLayout(
            blocks: [DiffBlock(old: 0..<0, new: 0..<8, isChange: true)],
            new: .init(lineCount: 8, lineHeight: 10, inserts: []), old: .init(lineCount: 0, lineHeight: 10, inserts: []),
            isAligned: true)
        #expect(layout.height == 80 && layout.old.height == 80)
        #expect(layout.old.line(at: 20) == nil)
    }
}

struct HighlighterTests {
    private func tokens(_ line: String, file: String = "a.swift", symbols: SymbolIndex = SymbolIndex()) -> [String: SyntaxToken] {
        let runs = Highlighter.highlight([line], language: .forFile(file), symbols: symbols)[0]
        return Dictionary(runs.map { ((line as NSString).substring(with: $0.range), $0.token) }) { first, _ in first }
    }

    @Test func tellsProjectNamesFromSystemNames() {
        let symbols = SymbolIndex(declarations: "struct Mine\n func helper\n(var total")
        let found = tokens("let x = Mine(a: URL.self).helper().total", symbols: symbols)
        #expect(found["let"] == .keyword)
        #expect(found["x"] == .otherDeclaration)
        #expect(found["Mine"] == .projectType)
        #expect(found["URL"] == .systemType)
        #expect(found["helper"] == .projectFunction)
        #expect(found["total"] == .projectVariable)
    }

    @Test func keepsRangesRightAfterEmoji() {
        #expect(tokens("let s = \"👩‍👩‍👧 é\" // done")["// done"] == .comment)
    }

    @Test func colorsParametersWrittenOnePerLine() {
        let runs = Highlighter.highlight(["init(", "  item: Int,", "  other: Int)"], language: .forFile("a.swift"), symbols: SymbolIndex())
        #expect(runs[1].first?.token == .otherDeclaration)
        #expect(runs[2].first?.token == .otherDeclaration)
    }

    @Test func carriesBlockCommentsOverLines() {
        let runs = Highlighter.highlight(["/* a", "b */ let c"], language: .forFile("a.swift"), symbols: SymbolIndex())
        #expect(runs[1].first == SyntaxRun(range: NSRange(location: 0, length: 4), token: .comment))
        #expect(runs[1].contains { $0.token == .keyword })
    }
}

@Suite(.serialized) struct RepositoryTests {
    private let folder: URL

    init() throws {
        folder = URL.temporaryDirectory.appending(path: "LocalRevTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func shell(_ script: String) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-ec", "cd '\(folder.path)'; git() { command git -c user.name=t -c user.email=t@example.com \"$@\"; }; " + script]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test func listsEveryKindOfChangeOnABranch() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try shell("""
        git init -q -b main
        printf '1\\n2\\n3\\n' > "edited file.txt"; printf 'x\\n' > gone.txt; printf 'a\\nb\\nc\\nd\\n' > before.txt
        git add .; git commit -qm one
        git checkout -qb feature
        printf '1\\nTWO\\n3\\n4\\n' > "edited file.txt"; git rm -q gone.txt; git mv before.txt after.txt
        git add .; git commit -qm two
        printf 'new\\nfile\\n' > untracked.txt
        """)
        let git = Git(root: folder.path)
        #expect(git.branchName() == "feature")
        #expect(git.baseBranches().map(\.name) == ["main"])
        #expect(git.changedFiles(since: git.baseCommit(for: .uncommitted)).map(\.path) == ["untracked.txt"])

        let base = git.baseCommit(for: .branch(base: "main"))
        let files = git.changedFiles(since: base)
        #expect(files.map(\.path) == ["after.txt", "edited file.txt", "gone.txt", "untracked.txt"])
        #expect(files.map(\.status) == [.renamed, .modified, .deleted, .added])
        #expect(files.map(\.additions) == [0, 2, 0, 2])

        for file in files {
            let diff = FileDiff.loadText(file, base: base, git: git).colored(symbols: SymbolIndex())
            #expect(diff.notice == nil)
            #expect(diff.blocks.last?.new.upperBound == diff.new.lines.count)
            #expect(diff.blocks.last?.old.upperBound == diff.old.lines.count)
        }
    }

    @Test func listsAFileOnceThatIsOnDiskButNotInTheIndex() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try shell("""
        git init -q -b main
        printf '1\\n2\\n3\\n' > edited.txt; echo same > same.txt; printf 'a\\nb\\nc\\nd\\n' > moved.txt
        git add .; git commit -qm one; git checkout -qb feature
        git rm -q --cached edited.txt same.txt; printf '1\\nTWO\\n3\\n4\\n' > edited.txt
        git mv moved.txt new.txt; printf 'a\\nb\\nc\\n' > moved.txt
        """)
        let git = Git(root: folder.path)
        for scope in [ReviewScope.uncommitted, .branch(base: "main")] {
            let base = git.baseCommit(for: scope), files = git.changedFiles(since: base)
            #expect(files.map(\.path) == ["edited.txt", "moved.txt", "new.txt", "same.txt"])
            #expect(files.map(\.status) == [.modified, .modified, .renamed, .modified])
            #expect(files.map(\.additions) == [2, 0, 0, 0])
            #expect(files.map(\.deletions) == [1, 1, 0, 0])
            let diffs = files.map { FileDiff.loadText($0, base: base, git: git) }
            #expect(diffs.map(\.notice) == [nil, nil, nil, nil])
            #expect(diffs.map { $0.blocks.count(where: \.isChange) } == [2, 1, 0, 0])
            // The same once the deletion is in a commit.
            try shell("git commit -q --allow-empty -m two")
        }
    }

    @Test func fingerprintsFollowTheChangeOfEachFile() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try shell("""
        git init -q -b main
        echo one > a.txt; echo one > b.txt; echo one > gone.txt
        git add .; git commit -qm one; git checkout -qb feature
        echo two > a.txt; echo two > b.txt; rm gone.txt; echo new > new.txt; ln -s a.txt link
        """)
        let git = Git(root: folder.path)
        func fingerprints(_ scope: ReviewScope = .branch(base: "main")) -> [String: String] {
            Dictionary(uniqueKeysWithValues: git.changedFiles(since: git.baseCommit(for: scope)).map { ($0.path, $0.fingerprint ?? "") })
        }
        let before = fingerprints()
        #expect(before.keys.sorted() == ["a.txt", "b.txt", "gone.txt", "link", "new.txt"])
        #expect(Set(before.values).count == 5 && !before.values.contains(""))

        // The same text in a commit is nothing new to review.
        try shell("git add .")
        #expect(fingerprints() == before)
        try shell("git commit -qm two; touch a.txt")
        #expect(fingerprints() == before)

        func changed(by script: String) throws -> [String] {
            let old = fingerprints()
            try shell(script)
            return fingerprints().filter { old[$0.key] != $0.value }.keys.sorted()
        }
        // As long as before, so that only the text tells.
        #expect(try changed(by: "echo TWO > a.txt") == ["a.txt"])
        #expect(try changed(by: "chmod +x b.txt") == ["b.txt"])
        #expect(try changed(by: "ln -sf b.txt link") == ["link"])
        #expect(try changed(by: "echo back > gone.txt") == ["gone.txt"])
        // Against another base, it is another change.
        #expect(fingerprints(.uncommitted)["a.txt"] != fingerprints()["a.txt"])
    }

    @Test func findsDefinitionsInTheWholeRepository() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try shell("""
        git init -q -b main
        printf 'struct Shop {\\n    func open() {}\\n    func removed() {}\\n}\\n// func open\\n' > Shop.swift
        printf 'enum State {\\n    case idle, busy(Int)\\n}\\nstruct Door {\\n    func open() { let busy = 1 }\\n}\\n' > Other.swift
        git add .; git commit -qm one
        printf 'struct Shop {\\n    func open() {}\\n}\\n' > Shop.swift
        """)
        let git = Git(root: folder.path)
        func find(_ code: String, _ name: String, side: DiffSide = .new) throws -> [String] {
            let end = NSMaxRange((code as NSString).range(of: name))
            let use = try #require(SymbolUse(in: FileText(lines: [code]), side: side, line: 0, character: end, language: .forFile("a.swift")))
            return DefinitionFinder.definitions(of: use, in: [code], path: "Use.swift", git: git, base: git.baseCommit(for: .uncommitted))
                .map { "\($0.path):\($0.place.line + 1) \($0.place.side)" }
        }
        #expect(try find("Shop()", "Shop") == ["Shop.swift:1 new"])
        #expect(try find("x.open()", "open") == ["Other.swift:5 new", "Shop.swift:2 new"])
        #expect(try find("Door.open()", "open") == ["Other.swift:5 new"])
        #expect(try find("state = .busy(1)", "busy") == ["Other.swift:2 new"])
        #expect(try find("x.removed()", "removed") == [])
        #expect(try find("x.removed()", "removed", side: .old) == ["Shop.swift:3 old"])
        #expect(try find("URL(a)", "URL") == [])
        // Old code means what the change removed, and not what else has that name.
        try shell("printf 'struct Gate {\\n    func removed() {}\\n}\\n' > Gate.swift")
        #expect(try find("x.removed()", "removed") == ["Gate.swift:2 new"])
        #expect(try find("x.removed()", "removed", side: .old) == ["Shop.swift:3 old"])
    }

    @Test func leavesCallsOutOfTheDeclaredFunctions() throws {
        let symbols = SymbolIndex(declarations: "    try close(\n  assert isinstance(\n int total(\n  return scale(")
        #expect(symbols.functions == ["total"])
    }

    /// For each language: the files, then uses in the form "code|name" with the expected "file:line".
    /// Use "<file>:<line>|name" to look from inside a file.
    @Test(arguments: LanguageSample.all) func findsDefinitionsInEveryLanguage(_ sample: LanguageSample) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try shell("git init -q -b main")
        for (name, text) in sample.files {
            try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
        let git = Git(root: folder.path)
        for (use, expected) in sample.uses {
            let parts = use.components(separatedBy: "|"), place = parts[0].components(separatedBy: ":")
            let lines = try #require(sample.files[place[0]]).components(separatedBy: "\n"), line = try #require(Int(place[1])) - 1
            let end = NSMaxRange((lines[line] as NSString).range(of: "\\b\(parts[1])\\b(?!.*\\b\(parts[1])\\b)", options: .regularExpression))
            let text = FileText(lines: lines, tokens: Highlighter.highlight(lines, language: .forFile(place[0]), symbols: SymbolIndex()))
            let symbol = try #require(SymbolUse(in: text, side: .new, line: line, character: end, language: .forFile(place[0])), "\(use)")
            #expect(symbol.name == parts[1])
            let found = DefinitionFinder.definitions(of: symbol, in: lines, path: place[0], git: git, base: "")
            #expect(found.map { "\($0.path):\($0.place.line + 1)" } == [expected], "\(use)")
        }
    }

    @Test func handsEachBatchOverOnce() {
        let store = ReviewStore(root: "/test/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = Batch.Item(number: 3, path: "a.swift", side: .new, line: 7, code: "x", text: "Why?", isFollowUp: false)
        store.enqueue(Batch(items: [item]))
        #expect(store.claimBatches().flatMap(\.items).map(\.number) == [3])
        #expect(store.claimBatches().isEmpty)
        #expect(store.takeDeliveredNumbers() == [3])
        #expect(store.takeDeliveredNumbers().isEmpty)

        let prompt = CommandLineTool.prompt(for: [item], store: store)
        #expect(prompt.contains("## Comment #3\na.swift:7\n> x\n\nWhy?"))

        let range = Batch.Item(number: 4, path: "b/a.swift", side: .old, line: 12, code: "x\n\n  y", text: "Why?", isFollowUp: false)
        let rangePrompt = CommandLineTool.prompt(for: [range], store: store)
        #expect(rangePrompt.contains(
            "## Comment #4\nb/a.swift:12-14 (lines of the old version, before the change)\n> x\n> \n>   y\n\nWhy?"))
        #expect(rangePrompt.contains("\"#4 b/a.swift:12-14\""))
    }

    /// Comments saved before there were ranges are on one line.
    @Test func readsCommentsOfOneLine() throws {
        let json = #"{"number":1,"path":"a","side":"new","line":7,"code":"","status":"banked","thread":[]}"#
        let comment = try JSONDecoder().decode(ReviewComment.self, from: Data(json.utf8))
        #expect(comment.lines == 7...7)
        #expect(comment.fileLabel == "a:7")
    }
}

struct EditorTests {
    /// What a command gets as its arguments, one per line.
    private func arguments(_ command: String, path: String) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: "/bin/zsh")
        process.arguments = ["-c", Editor.shellCommand("printf '%s\\n' " + command, line: 7), "zsh", path]
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    @Test func handsAnyPathToACommand() throws {
        for path in ["/a b/it's.py", "/a/$(echo no)`echo no`.py", "/a/\"{line}\".py"] {
            #expect(try arguments("+{line} {file}", path: path) == "+7\n\(path)\n")
            #expect(try arguments("-g \"{file}:{line}\"", path: path) == "-g\n\(path):7\n")
            #expect(try arguments("-g '{file}:{line}'", path: path) == "-g\n\(path):7\n")
        }
    }

    @Test func quotesPathsForLinks() {
        #expect(Editor.link(scheme: "vscode", place: "/a b/c#d.py:7")?.absoluteString == "vscode://file/a%20b/c%23d.py:7")
    }
}
