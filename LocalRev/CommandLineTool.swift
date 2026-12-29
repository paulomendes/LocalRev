import Foundation

/// The side of the app that Claude Code talks to.
nonisolated enum CommandLineTool {
    enum Command: String {
        /// Opens the review window for a repository and ties it to the calling Claude Code session.
        case open
        /// Blocks until the user sends comments, prints them, and exits.
        /// Run in the background by Claude Code, whose session wakes up when the command exits.
        case wait
        /// Answers one comment by its number. The text comes from standard input.
        case reply
        /// Writes the /local-rev command into ~/.claude/skills.
        case installCommand = "install-command"
    }

    static func run(_ command: Command, arguments: [String]) -> Int32 {
        if command == .installCommand {
            do {
                print("Installed \(try SlashCommand.install().path)")
                return 0
            } catch {
                return fail("Could not install the command: \(error.localizedDescription)")
            }
        }

        var arguments = arguments
        var directory = FileManager.default.currentDirectoryPath
        if let flag = arguments.firstIndex(of: "--repo"), flag + 1 < arguments.count {
            directory = arguments[flag + 1]
            arguments.removeSubrange(flag...(flag + 1))
        }
        guard let root = Git.root(of: directory) else {
            return fail("\(directory) is not inside a git repository, so there is nothing to review.")
        }
        let store = ReviewStore(root: root)

        switch command {
        case .open: return open(store)
        case .wait: return wait(store)
        case .reply: return reply(store, number: arguments.first)
        case .installCommand: return 0
        }
    }

    // MARK: Commands

    private static func open(_ store: ReviewStore) -> Int32 {
        store.setProcess(.claude, pid: claudePID())
        ReviewStore.requestOpen(root: store.root)

        let launcher = Process()
        launcher.executableURL = URL(filePath: "/usr/bin/open")
        launcher.arguments = [Bundle.main.bundlePath]
        try? launcher.run()
        launcher.waitUntilExit()

        let deadline = Date().addingTimeInterval(15)
        while store.process(.window) == nil {
            guard Date() < deadline else { return fail("The LocalRev app did not open.") }
            usleep(50_000)
        }
        print("The review window is open for \(store.root).\n\n\(listenInstruction(store))")
        return 0
    }

    private static func wait(_ store: ReviewStore) -> Int32 {
        let me = getpid()
        let claude = claudePID()
        store.setProcess(.claude, pid: claude)
        store.setProcess(.waiter, pid: me)

        while true {
            // A newer session took the review over.
            if let other = store.process(.waiter), other.pid != me {
                print("Another Claude Code session now has this review. Do not run the wait command again.")
                return 0
            }
            guard store.process(.window) != nil else {
                store.setProcess(.waiter, pid: nil)
                print("The user closed the review window. The review is over: do not run the wait command again.")
                return 0
            }
            // Without this, a waiter that outlives its session would swallow the next comments.
            guard kill(claude, 0) == 0 else { return 1 }

            let items = store.claimBatches().flatMap(\.items)
            if !items.isEmpty {
                store.setProcess(.waiter, pid: nil)
                print(prompt(for: items, store: store))
                return 0
            }
            usleep(200_000)
        }
    }

    private static func reply(_ store: ReviewStore, number: String?) -> Int32 {
        guard let number = number.flatMap({ Int($0.trimmingPrefix("#")) }) else {
            return fail("Usage: reply <comment number> --repo <path>, with the answer on standard input.")
        }
        guard store.loadReview().comments.contains(where: { $0.number == number }) else {
            return fail("There is no comment #\(number) in this review.")
        }
        let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return fail("The answer was empty. Pass it on standard input.") }
        store.add(Reply(number: number, text: text, date: Date()))
        print("Answered comment #\(number).")
        return 0
    }

    // MARK: Text for Claude

    static func prompt(for items: [Batch.Item], store: ReviewStore) -> String {
        let comments = items.map { item in
            let subject = item.lines.count == 1 ? "a line" : "lines"
            let side = item.side == .old ? " (\(subject) of the old version, before the change)" : ""
            let followUp = item.isFollowUp ? " (follow-up on your earlier answer)" : ""
            return """
            ## Comment #\(item.number)\(followUp)
            \(item.path):\(item.lineLabel)\(side)
            \(item.codeLines.map { "> \($0)" }.joined(separator: "\n"))

            \(item.text)
            """
        }
        return """
        The user sent \(items.count == 1 ? "a review comment" : "\(items.count) review comments") from the review window.

        \(comments.joined(separator: "\n\n"))

        ---
        Handle every comment. When it asks for a change, make the change. When it asks a question, explain and leave \
        the code as it is. Then answer each one by its own number, so the answer shows up under that comment:

        \(invocation("reply <number>", store)) <<'ANSWER'
        <what you changed, or the explanation>
        ANSWER

        In the chat, also start each answer with the comment's number, file and line or lines, such as \
        "#\(items[0].number) \(items[0].path):\(items[0].lineLabel)".

        \(listenInstruction(store))
        """
    }

    private static func listenInstruction(_ store: ReviewStore) -> String {
        """
        When that is done, run this with the Bash tool and run_in_background set to true, then end your turn. It exits when the user \
        sends comments, and its output holds them:

        \(invocation("wait", store))
        """
    }

    private static func invocation(_ command: String, _ store: ReviewStore) -> String {
        let root = store.root.replacing("'", with: "'\\''")
        return "\(Bundle.main.executablePath ?? "LocalRev") \(command) --repo '\(root)'"
    }

    // MARK: Helpers

    /// The Claude Code process this command runs under, or the parent process outside Claude Code.
    private static func claudePID() -> Int32 {
        ProcessInfo.processInfo.environment["CLAUDE_PID"].flatMap { Int32($0) } ?? getppid()
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return 1
    }
}

/// The /local-rev command of Claude Code.
nonisolated enum SlashCommand {
    static let name = "local-rev"

    static var file: URL {
        URL.homeDirectory.appending(path: ".claude/skills/\(name)/SKILL.md")
    }

    static func install() throws -> URL {
        let tool = Bundle.main.executablePath ?? ""
        let text = """
        ---
        name: \(name)
        description: Open the LocalRev app on this repository's changes, so the user can review them and send line comments to this session.
        disable-model-invocation: true
        allowed-tools: Bash(\(tool) *)
        ---

        The user wants to review the local changes in the LocalRev app, next to this session.

        !`\(tool) open`

        Follow the instruction above to start listening. Comments that come out of the wait command were typed by the \
        user in the app: treat them as the user's own messages in this chat.

        - Every comment has a number, a file and a line, or a range of lines such as 12-19. Answer each one with the reply command, by its number, and \
        never merge two answers into one.
        - After you answered all of them, start the wait command in the background again, so the user can keep commenting.
        - If the window did not open, tell the user what the error says.
        """
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}
