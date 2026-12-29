import CryptoKit
import Foundation

/// Which text of a file a comment points at.
nonisolated enum DiffSide: String, Codable, Sendable {
    case new, old
}

/// One or more whole lines of a file, as a comment points at them.
nonisolated protocol CodeReference {
    var path: String { get }
    var side: DiffSide { get }
    /// The first line, 1-based.
    var line: Int { get }
    /// The text of all the lines, used to find them again after edits. It also says how many lines there are.
    var code: String { get }
}

extension CodeReference {
    nonisolated var codeLines: [Substring] { code.split(separator: "\n", omittingEmptySubsequences: false) }
    /// 1-based.
    nonisolated var lines: ClosedRange<Int> { line...(line + codeLines.count - 1) }
    /// The lines as written after a file name: "12", or "12-19".
    nonisolated var lineLabel: String { lines.count == 1 ? "\(line)" : "\(lines.lowerBound)-\(lines.upperBound)" }
    nonisolated var fileLabel: String { "\((path as NSString).lastPathComponent):\(lineLabel)" }
}

nonisolated struct ReviewComment: CodeReference, Codable, Identifiable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        /// Kept in the app until the user presses Send to Claude Code.
        case banked
        /// Written to the outbox, not picked up yet.
        case queued
        /// Handed to the Claude Code session.
        case delivered
        case answered
    }

    struct Message: Codable, Equatable, Sendable {
        enum Author: String, Codable, Sendable { case user, claude }
        var author: Author
        var text: String
        var date: Date
    }

    var number: Int
    var path: String
    var side: DiffSide
    var line: Int
    var code: String
    var status: Status
    var thread: [Message]

    var id: Int { number }
}

nonisolated struct Review: Codable, Equatable, Sendable {
    var root: String
    var nextNumber = 1
    var comments: [ReviewComment] = []
}

/// Comments sent together, as handed to Claude Code.
nonisolated struct Batch: Codable, Sendable {
    struct Item: CodeReference, Codable, Sendable {
        var number: Int
        var path: String
        var side: DiffSide
        var line: Int
        var code: String
        var text: String
        var isFollowUp: Bool
    }
    var items: [Item]
}

nonisolated struct Reply: Codable, Sendable {
    var number: Int
    var text: String
    var date: Date
}

/// The files through which the app and the command line tool talk.
///
/// Files, not a socket, so that nothing is lost while either side is not running: a comment waits in
/// the outbox until a session picks it up, and a reply waits until the window opens.
/// Every write is atomic, and a batch is claimed by renaming it, so it is delivered once.
nonisolated struct ReviewStore: Sendable {
    let root: String
    let directory: URL

    static var home: URL {
        if let override = ProcessInfo.processInfo.environment["LOCALREV_HOME"] {
            return URL(filePath: override, directoryHint: .isDirectory)
        }
        return URL.applicationSupportDirectory.appending(path: "LocalRev", directoryHint: .isDirectory)
    }

    static var openRequests: URL { home.appending(path: "open", directoryHint: .isDirectory) }

    init(root: String) {
        self.root = root
        let key = SHA256.hash(data: Data(root.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        directory = Self.home.appending(path: "reviews/\(key)", directoryHint: .isDirectory)
        Self.makeDirectory(outbox)
        Self.makeDirectory(delivered)
        Self.makeDirectory(replies)
    }

    private var outbox: URL { directory.appending(path: "outbox", directoryHint: .isDirectory) }
    private var delivered: URL { directory.appending(path: "delivered", directoryHint: .isDirectory) }
    private var replies: URL { directory.appending(path: "replies", directoryHint: .isDirectory) }

    // MARK: Review

    func loadReview() -> Review {
        Self.read(Review.self, directory.appending(path: "review.json")) ?? Review(root: root)
    }

    func save(_ review: Review) {
        Self.write(review, directory.appending(path: "review.json"))
    }

    // MARK: Reviewed files

    /// Fingerprints of the changes that the user marked as reviewed.
    func loadReviewed() -> Set<String> {
        Self.read(Set<String>.self, directory.appending(path: "reviewed.json")) ?? []
    }

    func save(reviewed: Set<String>) {
        Self.write(reviewed, directory.appending(path: "reviewed.json"))
    }

    // MARK: Comments going to Claude Code

    func enqueue(_ batch: Batch) {
        let stamp = String(format: "%017.0f", Date().timeIntervalSince1970 * 1_000_000)
        Self.write(batch, outbox.appending(path: "\(stamp).json"))
    }

    /// Takes every waiting batch. Only one caller can get each batch.
    func claimBatches() -> [Batch] {
        Self.files(in: outbox).compactMap { file in
            let target = delivered.appending(path: file.lastPathComponent)
            guard (try? FileManager.default.moveItem(at: file, to: target)) != nil else { return nil }
            return Self.read(Batch.self, target)
        }
    }

    /// Numbers picked up since the last call.
    func takeDeliveredNumbers() -> [Int] {
        Self.files(in: delivered).flatMap { file -> [Int] in
            defer { try? FileManager.default.removeItem(at: file) }
            return Self.read(Batch.self, file)?.items.map(\.number) ?? []
        }
    }

    // MARK: Replies coming back

    func add(_ reply: Reply) {
        Self.write(reply, replies.appending(path: "\(UUID().uuidString).json"))
    }

    func takeReplies() -> [Reply] {
        Self.files(in: replies).compactMap { file in
            defer { try? FileManager.default.removeItem(at: file) }
            return Self.read(Reply.self, file)
        }
        .sorted { $0.date < $1.date }
    }

    // MARK: Who is there

    nonisolated struct Process: Codable, Sendable {
        var pid: Int32
        var isAlive: Bool { pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) }
    }

    enum Role: String, Sendable {
        /// The app, while this repository's window is open.
        case window
        /// The Claude Code process the review belongs to.
        case claude
        /// The command that is waiting for comments on Claude Code's behalf.
        case waiter
    }

    func process(_ role: Role) -> Process? {
        Self.read(Process.self, directory.appending(path: "\(role.rawValue).json")).flatMap { $0.isAlive ? $0 : nil }
    }

    func setProcess(_ role: Role, pid: Int32?) {
        let url = directory.appending(path: "\(role.rawValue).json")
        if let pid {
            Self.write(Process(pid: pid), url)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Asking the app to open a repository

    static func requestOpen(root: String) {
        makeDirectory(openRequests)
        write(root, openRequests.appending(path: "\(UUID().uuidString).json"))
    }

    static func takeOpenRequests() -> [String] {
        files(in: openRequests).compactMap { file in
            defer { try? FileManager.default.removeItem(at: file) }
            return read(String.self, file)
        }
    }

    // MARK: Files

    static func makeDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private static func files(in directory: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func read<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func write(_ value: some Encodable, _ url: URL) {
        do {
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
        } catch {
            NSLog("LocalRev could not write %@: %@", url.path, error.localizedDescription)
        }
    }
}
