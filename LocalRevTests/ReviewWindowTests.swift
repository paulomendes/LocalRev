import AppKit
import SwiftUI
import Testing
@testable import LocalRev

/// Takes clicks and shortcuts like the window in front, which a test cannot make itself while the user works elsewhere.
final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

/// Drives a real window the way the user does, with this process standing in for Claude Code.
@MainActor @Suite(.serialized) struct ReviewWindowTests {
    private func canvas(in view: NSView) -> DiffCanvas? {
        view as? DiffCanvas ?? view.subviews.lazy.compactMap { canvas(in: $0) }.first
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Return with modifiers. Says whether a button took it.
    private func press(_ modifiers: NSEvent.ModifierFlags, in window: NSWindow) -> Bool {
        window.performKeyEquivalent(with: NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36)!)
    }

    /// Presses the plus button of a line, moves over other lines, and lets go on the last one. Lines are 1-based.
    private func drag(_ canvas: DiffCanvas, from start: Int, to lines: [Int]) throws {
        let window = try #require(canvas.window)
        func send(_ type: NSEvent.EventType, _ line: Int) throws {
            let y = canvas.diffLayout.new.top(of: line - 1) + 10 - canvas.scroll
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: canvas.convert(CGPoint(x: 45, y: y), to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        try send(.leftMouseDown, start)
        for line in lines { try send(.leftMouseDragged, line) }
        try send(.leftMouseUp, lines.last ?? start)
    }

    @Test func commentsGoOutAndAnswersComeBack() async throws {
        let folder = URL.temporaryDirectory.appending(path: "LocalRevWindow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let lines = (1...80).map { "let value\($0) = \($0)" }
        try lines.joined(separator: "\n").write(to: folder.appending(path: "a.swift"), atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["init", "-q", folder.path]
        try process.run()
        process.waitUntilExit()

        let root = try #require(Git.root(of: folder.path))
        let store = ReviewStore(root: root)
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let model = ReviewModel(root: root)
        let window = KeyWindow(contentViewController: NSHostingController(rootView: ReviewView(model: model)))
        window.isReleasedWhenClosed = false
        window.setFrame(CGRect(x: 50, y: 50, width: 1200, height: 700), display: true)
        window.orderFront(nil)
        model.start(byClaude: false)
        defer {
            model.stop()
            window.close()
        }
        await waitUntil { model.diff != nil && window.contentView.flatMap { canvas(in: $0) }?.diffLayout.new.lineCount == 80 }
        #expect(model.connection == .none)

        // Finding text shows the match, wherever it is.
        let canvas = try #require(window.contentView.flatMap { self.canvas(in: $0) })
        model.search.openFileField()
        model.search.look(for: "value7", jumps: true)
        await waitUntil { canvas.currentMatch != nil }
        #expect(model.search.matches.map(\.line) == [6] + Array(69...78))
        model.search.step(-1)
        await waitUntil { canvas.currentMatch?.line == 78 }
        #expect(canvas.currentMatch.map(canvas.isOnScreen) == true)
        model.search.closeFileField()
        model.search.openAllField()
        await waitUntil { !model.search.results.isEmpty }
        #expect(model.search.results.map(\.file.path) == ["a.swift"])
        model.search.show(try #require(model.search.results.first?.lines.first))
        await waitUntil { canvas.currentMatch?.line == 6 }
        #expect(canvas.currentMatch.map(canvas.isOnScreen) == true)
        model.search.closeAllField()
        model.reveal?(.new, 1)

        // ⌘-click goes to a definition in another file, and back.
        try "let a = 1\nfunc outside() {}\n".write(to: folder.appending(path: "b.swift"), atomically: true, encoding: .utf8)
        let use = try #require(SymbolUse(
            in: FileText(lines: ["outside()"]), side: .new, line: 0, character: 2, language: .forFile("a.swift")))
        await waitUntil { model.files.count == 2 }
        let definitions = await model.definitions(of: use)
        #expect(definitions.map(\.path) == ["b.swift"])
        model.go(to: try #require(definitions.first), from: use)
        await waitUntil { canvas.diff?.file.path == "b.swift" }
        #expect(canvas.diff?.file.path == "b.swift")
        model.goBack()
        await waitUntil { canvas.diff?.file.path == "a.swift" }
        #expect(canvas.diff?.file.path == "a.swift")
        #expect(model.canGoForward && !model.canGoBack)
        model.reveal?(.new, 1)

        // The plus button of line 3.
        try drag(canvas, from: 3, to: [3])
        let draft = try #require(model.drafts.first)

        let saved = UserDefaults.standard.double(forKey: Preferences.fontSizeChange)
        let lineHeight = canvas.lineHeight
        Preferences.changeFontSize(by: 4)
        await waitUntil { canvas.lineHeight > lineHeight }
        #expect(canvas.lineHeight > lineHeight)
        Preferences.changeFontSize(by: -4)
        await waitUntil { canvas.lineHeight == lineHeight }
        #expect(canvas.lineHeight == lineHeight)
        UserDefaults.standard.set(saved, forKey: Preferences.fontSizeChange)

        #expect(draft.line == 3)
        #expect(draft.code == "let value3 = 3")
        draft.text = "Why three?"
        await waitUntil { window.firstResponder is NSTextView }
        #expect(press(.command, in: window))
        await waitUntil { model.drafts.isEmpty }
        #expect(model.bankedComments.map(\.number) == [1])
        model.startDraft(side: .new, lines: 9...9)
        try #require(model.drafts.first).text = "Rename this"
        model.bank(try #require(model.drafts.first))
        #expect(model.bankedComments.map(\.number) == [1, 2])
        #expect(store.claimBatches().isEmpty)

        store.setProcess(.claude, pid: getpid())
        store.setProcess(.waiter, pid: getpid())
        await waitUntil { model.connection == .listening }
        #expect(model.connection == .listening)

        // An edit above the comments, right before they are sent.
        try (["// new"] + lines).joined(separator: "\n")
            .write(to: folder.appending(path: "a.swift"), atomically: true, encoding: .utf8)
        model.sendBanked()
        #expect(store.claimBatches().flatMap(\.items).map(\.line) == [4, 10])

        store.add(Reply(number: 2, text: "Renamed.", date: Date()))
        await waitUntil { model.review.comments.map(\.status) == [.delivered, .answered] }
        #expect(model.review.comments.map(\.status) == [.delivered, .answered])
        #expect(model.review.comments[1].thread.last?.text == "Renamed.")

        model.followUp(2, text: "Better name?")
        #expect(store.claimBatches().flatMap(\.items).first?.isFollowUp == true)

        // A banked reply can be taken back without losing the conversation.
        store.add(Reply(number: 2, text: "Yes.", date: Date()))
        await waitUntil { model.review.comments[1].status == .answered }
        model.bankFollowUp(2, text: "Thanks")
        #expect(model.bankedComments.map(\.number) == [2])
        model.deleteBanked(2)
        #expect(model.review.comments[1].thread.last?.text == "Yes.")
        #expect(model.review.comments[1].status == .answered)

        model.startDraft(side: .new, lines: 5...5)
        try #require(model.drafts.first).text = "And this?"
        await waitUntil { window.firstResponder is NSTextView }
        #expect(press([.command, .shift], in: window))
        await waitUntil { model.drafts.isEmpty }
        #expect(store.claimBatches().flatMap(\.items).map(\.text) == ["And this?"])

        // A range, dragged up from its last line, past its first one and back.
        for comment in model.review.comments { model.remove(comment.number) }
        await waitUntil { canvas.diffLayout.new.inserts.isEmpty }
        model.reveal?(.new, 1)
        try drag(canvas, from: 9, to: [7, 5, 6])
        let range = try #require(model.drafts.first)
        #expect(model.drafts.count == 1)
        #expect(range.lines == 6...9)
        #expect(range.codeLines.first == "let value5 = 5")
        // Its box is below the last line.
        await waitUntil { !canvas.diffLayout.new.inserts.isEmpty }
        #expect(canvas.diffLayout.new.inserts.map(\.line) == [8])
        range.text = "Use a loop"
        model.bank(range)
        #expect(model.bankedComments.map(\.fileLabel) == ["a.swift:6-9"])

        // Edits above the range and inside it, right before it is sent.
        var edited = ["// newer", "// new"] + lines
        edited[8] = "let seven = 7"
        try edited.joined(separator: "\n").write(to: folder.appending(path: "a.swift"), atomically: true, encoding: .utf8)
        model.sendBanked()
        #expect(store.claimBatches().flatMap(\.items).map(\.lines) == [7...10])
    }

    @Test func keepsAVisitedFileThroughRefreshesAndDrafts() async throws {
        let folder = URL.temporaryDirectory.appending(path: "LocalRevVisit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-ec", """
        cd '\(folder.path)'; git init -q -b main
        printf 'func stays() {}\\n' > Outside.swift; printf 'gone()\\n' > Use.swift
        printf 'func gone() {}\\nlet a = 1\\nlet b = 2\\nlet c = 3\\nlet d = 4\\n' > Before.swift
        git add .; git -c user.name=t -c user.email=t@example.com commit -qm one
        git mv Before.swift After.swift; sed -i '' 1d After.swift; echo 'stays()' > Use.swift
        """]
        try process.run()
        process.waitUntilExit()
        let root = try #require(Git.root(of: folder.path))
        let model = ReviewModel(root: root)
        defer { try? FileManager.default.removeItem(at: ReviewStore(root: root).directory) }
        func use(_ code: String, _ side: DiffSide) throws -> SymbolUse {
            try #require(SymbolUse(in: FileText(lines: [code]), side: side, line: 0, character: 2, language: .forFile("a.swift")))
        }
        model.refresh()
        await waitUntil { model.diff != nil }
        model.selectedPath = "Use.swift"
        await waitUntil { model.diff?.file.path == "Use.swift" }

        // The old commit has the definition under the file's old name.
        let gone = try use("gone()", .old), old = await model.definitions(of: gone)
        #expect(old.map(\.path) == ["After.swift"])
        #expect(old.map(\.place.side) == [.old])

        // A refresh that began before the visit must not end it, nor one that began during it bring the file back.
        let stays = try use("stays()", .new)
        let outside = try #require(await model.definitions(of: stays).first)
        for delay in [0, 20, 60] {
            model.refresh()
            try await Task.sleep(for: .milliseconds(delay))
            model.go(to: outside, from: stays)
            try await Task.sleep(for: .milliseconds(600))
            #expect(model.diff?.file.path == "Outside.swift")
            model.refresh()
            try await Task.sleep(for: .milliseconds(delay))
            model.goBack()
            try await Task.sleep(for: .milliseconds(600))
            #expect(model.files.map(\.path).sorted() == ["After.swift", "Use.swift"])
        }

        model.go(to: outside, from: stays)
        await waitUntil { model.diff?.file.path == "Outside.swift" }
        model.startDraft(side: .new, lines: 1...1)
        try #require(model.drafts.first).text = "Why?"
        model.goBack()
        #expect(model.files.contains { $0.path == "Outside.swift" })
        model.refresh()
        try await Task.sleep(for: .milliseconds(600))
        #expect(model.files.contains { $0.path == "Outside.swift" })
    }

    @Test func marksFilesAsReviewedUntilTheyChange() async throws {
        let folder = URL.temporaryDirectory.appending(path: "LocalRevReviewed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ text: String, _ name: String) throws {
            try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["init", "-q", folder.path]
        try process.run()
        process.waitUntilExit()
        try write("one\n", "a.txt")
        try write("one\n", "b.txt")
        let root = try #require(Git.root(of: folder.path))
        defer { try? FileManager.default.removeItem(at: ReviewStore(root: root).directory) }
        let model = ReviewModel(root: root)
        model.start(byClaude: false)
        defer { model.stop() }
        func reviewed(_ model: ReviewModel) -> [String] { model.files.filter(model.isReviewed).map(\.path) }

        await waitUntil { model.diff?.file.path == "a.txt" }
        #expect(model.reviewableCount == 2)
        model.toggleOpenFileReviewed()
        model.setReviewed(true, try #require(model.files.last))
        #expect(reviewed(model) == ["a.txt", "b.txt"])

        // The marks outlive the window.
        let reopened = ReviewModel(root: root)
        reopened.refresh()
        await waitUntil { !reopened.files.isEmpty }
        #expect(reviewed(reopened) == ["a.txt", "b.txt"])

        // A change takes the mark away, from that file only.
        try write("two\n", "a.txt")
        await waitUntil { reviewed(model) == ["b.txt"] && model.diff?.new.lines == ["two"] }
        #expect(reviewed(model) == ["b.txt"])
        #expect(model.reviewedCount == 1)

        model.toggleOpenFileReviewed()
        #expect(reviewed(model) == ["a.txt", "b.txt"])
        model.toggleOpenFileReviewed()
        #expect(reviewed(model) == ["b.txt"])
        model.clearReviewed()
        #expect(reviewed(model).isEmpty)
        // What is left is the mark of the text that a.txt had before.
        #expect(ReviewStore(root: root).loadReviewed().count == 1)
        model.clearReviewedInAllComparisons()
        #expect(ReviewStore(root: root).loadReviewed().isEmpty)
    }

    @Test func keepsMarksOfMovedFilesAndOfOtherComparisons() async throws {
        let folder = URL.temporaryDirectory.appending(path: "LocalRevMoved-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func shell(_ script: String) throws {
            let process = Process()
            process.executableURL = URL(filePath: "/bin/sh")
            process.arguments = ["-ec", "cd '\(folder.path)'; " + script]
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        let commit = "git add -A; git -c user.name=t -c user.email=t@example.com commit -qm x"
        try shell("git init -q -b main; printf '1\\n2\\n3\\n' > old.txt; echo a > a.txt; \(commit); echo b > a.txt; \(commit)")
        try shell("mv old.txt new.txt; echo c > a.txt")
        let root = try #require(Git.root(of: folder.path))
        defer { try? FileManager.default.removeItem(at: ReviewStore(root: root).directory) }
        let model = ReviewModel(root: root)
        func file(_ path: String) -> ChangedFile? { model.files.first { $0.path == path } }
        func isReviewed(_ path: String) -> Bool { file(path).map(model.isReviewed) ?? false }
        func select(_ scope: ReviewScope, until condition: () -> Bool) async {
            model.select(scope)
            await waitUntil { model.scope == scope && condition() }
        }

        await select(.uncommitted) { file("new.txt")?.status == .added }
        model.setReviewed(true, try #require(file("new.txt")))
        try shell("git add -A")
        await select(.uncommitted) { file("new.txt")?.status == .renamed }
        #expect(file("new.txt")?.status == .renamed)
        #expect(isReviewed("new.txt"))
        // The mark from before can be taken back.
        model.setReviewed(false, try #require(file("new.txt")))
        #expect(!isReviewed("new.txt"))

        // Clearing one comparison leaves the other alone.
        model.setReviewed(true, try #require(file("a.txt")))
        let uncommitted = file("a.txt")?.fingerprint
        await select(.lastCommit) { file("a.txt")?.fingerprint != uncommitted }
        #expect(!isReviewed("a.txt"))
        model.setReviewed(true, try #require(file("a.txt")))
        model.clearReviewed()
        #expect(model.reviewedCount == 0)
        await select(.uncommitted) { file("a.txt")?.fingerprint == uncommitted }
        #expect(isReviewed("a.txt"))
        model.clearReviewedInAllComparisons()
        #expect(!isReviewed("a.txt"))
    }
}
