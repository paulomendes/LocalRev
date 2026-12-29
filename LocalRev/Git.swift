import CryptoKit
import Foundation

nonisolated struct ChangedFile: Identifiable, Hashable, Sendable {
    enum Status: String, Sendable {
        case added = "A", modified = "M", deleted = "D", renamed = "R"
        /// Not part of the change. Listed because it has comments, or because the user went to a definition in it.
        case unchanged = "–"
    }

    var path: String
    var oldPath: String
    var status: Status
    var additions = 0
    var deletions = 0
    /// Stands for the whole change to this file: it differs as soon as either side does. Committing or staging
    /// the same text keeps it. Nil for unchanged files.
    var fingerprint: String?
    /// The fingerprint that a renamed file had while git listed it as added, which it does until the new path is staged.
    var fingerprintAsAdded: String?

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

/// What the working copy is compared with.
nonisolated enum ReviewScope: Hashable, Sendable {
    case uncommitted
    case lastCommit
    case branch(base: String)

    var title: String {
        switch self {
        case .uncommitted: "Uncommitted changes"
        case .lastCommit: "Last commit"
        case .branch(let base): "Branch vs \(base)"
        }
    }
}

/// Reads a repository with the git command line tool. Never writes to it.
nonisolated struct Git: Sendable {
    let root: String

    /// The hash git gives to an empty tree, the base of a repository without commits.
    private static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    static func root(of directory: String) -> String? {
        guard let path = run(["rev-parse", "--show-toplevel"], in: directory)?.trimmedText, !path.isEmpty else { return nil }
        return path
    }

    func branchName() -> String {
        text("symbolic-ref", "--short", "-q", "HEAD") ?? text("rev-parse", "--short", "HEAD") ?? "no commits"
    }

    /// Branches this one may have started from, closest first.
    func baseBranches() -> [(name: String, commitsAhead: Int)] {
        let current = branchName()
        var names = [text("symbolic-ref", "--short", "-q", "refs/remotes/origin/HEAD")].compactMap(\.self)
        for name in ["main", "master", "develop", "staging"] { names += ["origin/\(name)", name] }
        var seen = Set<String>()
        return names
            .filter { $0 != current && seen.insert($0).inserted }
            .compactMap { name in
                text("rev-list", "--count", "\(name)..HEAD", "--").flatMap { Int($0) }.map { (name, $0) }
            }
            .enumerated()
            .sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }
            .map { (name: $0.element.0, commitsAhead: $0.element.1) }
    }

    func baseCommit(for scope: ReviewScope) -> String {
        let commit = switch scope {
        case .uncommitted: text("rev-parse", "-q", "--verify", "HEAD")
        case .lastCommit: text("rev-parse", "-q", "--verify", "HEAD~1")
        case .branch(let base): text("merge-base", base, "HEAD")
        }
        return commit ?? Self.emptyTree
    }

    /// Every changed file, each path once.
    func changedFiles(since base: String) -> [ChangedFile] {
        var files: [ChangedFile] = []
        // The object that each path has in the base.
        var oldObjects: [String: String] = [:]
        var fields = fields("diff", "--raw", "--no-abbrev", "-z", "-M", base, "--")[...]
        while let entry = fields.popFirst(), let first = fields.popFirst() {
            // ":100644 100644 <old object> <new object> M"
            let parts = entry.split(separator: " ")
            guard parts.count == 5 else { break }
            let status = parts[4]
            if status.first != "A" { oldObjects[first] = String(parts[2]) }
            switch status.first {
            case "R", "C":
                guard let new = fields.popFirst() else { break }
                files.append(ChangedFile(path: new, oldPath: first, status: status.first == "R" ? .renamed : .added))
            case "A": files.append(ChangedFile(path: first, oldPath: first, status: .added))
            case "D": files.append(ChangedFile(path: first, oldPath: first, status: .deleted))
            default: files.append(ChangedFile(path: first, oldPath: first, status: .modified))
            }
        }

        var counts: [String: (Int, Int)] = [:]
        fields = self.fields("diff", "--numstat", "-z", "-M", base, "--")[...]
        while let entry = fields.popFirst() {
            let parts = entry.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            var path = String(parts[2])
            if path.isEmpty {
                _ = fields.popFirst()
                path = fields.popFirst() ?? ""
            }
            counts[path] = (Int(parts[0]) ?? 0, Int(parts[1]) ?? 0)
        }
        for index in files.indices {
            (files[index].additions, files[index].deletions) = counts[files[index].path] ?? (0, 0)
        }

        for path in self.fields("ls-files", "--others", "--exclude-standard", "-z") {
            guard oldObjects[path] != nil else {
                files.append(ChangedFile(path: path, oldPath: path, status: .added, additions: workingText(path)?.count ?? 0))
                continue
            }
            // The base has this file too. Git calls it deleted, or moved, because it is gone from the index.
            var file = ChangedFile(path: path, oldPath: path, status: .modified)
            let changes = self.changes(in: file, since: base)
            file.additions = changes.reduce(0) { $0 + $1.new.count }
            file.deletions = changes.reduce(0) { $0 + $1.old.count }
            files.removeAll { $0.path == path }
            files.append(file)
        }
        for index in files.indices {
            let file = files[index], state = workingState(file.path)
            files[index].fingerprint = Self.fingerprint(
                path: file.path, oldPath: file.oldPath, oldObject: oldObjects[file.oldPath], workingState: state)
            if file.status == .renamed {
                files[index].fingerprintAsAdded = Self.fingerprint(
                    path: file.path, oldPath: file.path, oldObject: nil, workingState: state)
            }
        }
        return files.sorted { ($0.folder, $0.name) < ($1.folder, $1.name) }
    }

    private static func fingerprint(path: String, oldPath: String, oldObject: String?, workingState: String) -> String {
        hash(Data([oldPath, path, oldObject ?? "none", workingState].joined(separator: "\0").utf8))
    }

    /// Changes whenever the file on disk does.
    private func workingState(_ path: String) -> String {
        let fullPath = root + "/" + path, manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: fullPath) else { return "missing" }
        switch attributes[.type] as? FileAttributeType {
        case .typeSymbolicLink:
            return "link " + ((try? manager.destinationOfSymbolicLink(atPath: fullPath)) ?? "")
        case .typeDirectory:
            // A submodule, or another repository inside this one.
            return "repository " + (Git(root: fullPath).text("rev-parse", "HEAD") ?? "")
        default:
            break
        }
        let isExecutable = (attributes[.posixPermissions] as? Int ?? 0) & 0o100 != 0
        let kind = isExecutable ? "executable" : "file"
        let size = attributes[.size] as? Int ?? 0
        if size <= Self.sizeLimit, let data = manager.contents(atPath: fullPath) { return "\(kind) \(Self.hash(data))" }
        // Too large to read on every refresh.
        let date = attributes[.modificationDate] as? Date ?? .distantPast
        return "\(kind) \(size) \(date.timeIntervalSince1970)"
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The lines of a file on disk. Nil when it is missing, binary or too large to review.
    func workingText(_ path: String) -> [String]? {
        let url = URL(filePath: root).appending(path: path)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              size.isRegularFile == true, (size.fileSize ?? 0) <= Self.sizeLimit,
              let data = try? Data(contentsOf: url) else { return nil }
        return Self.lines(data)
    }

    func text(of path: String, at commit: String) -> [String]? {
        Self.run(["show", "\(commit):\(path)"], in: root).flatMap(Self.lines)
    }

    /// Compares with the file on disk, whether or not it is in the index.
    func changes(in file: ChangedFile, since base: String) -> [DiffBlock.Change] {
        guard let data = Self.run(
            ["diff", "-U0", "--no-color", "--no-ext-diff", "--no-textconv", "\(base):\(file.oldPath)", "--", file.path], in: root)
        else { return [] }
        return DiffBlock.parseHunks(String(decoding: data, as: UTF8.self))
    }

    /// Names declared in the repository, to color its own symbols apart from the system's.
    func declaredSymbols(inFilesLike paths: [String]) -> SymbolIndex {
        let extensions = Set(paths.map { ($0 as NSString).pathExtension }).filter { !$0.isEmpty }
        guard !extensions.isEmpty else { return SymbolIndex() }
        let pattern = "(^|[^A-Za-z0-9_])(\(SymbolIndex.keywords.joined(separator: "|"))) +[A-Za-z_][A-Za-z0-9_]*"
        var output = Self.run(
            ["grep", "-hoIE", "--untracked", pattern, "--"] + extensions.sorted().map { "*.\($0)" }, in: root) ?? Data()
        // Functions of languages that have no keyword for them.
        let typed = extensions.filter(DeclarationRules.writesTypeFirst)
        if !typed.isEmpty {
            let pattern = "^[A-Za-z_ \t][A-Za-z0-9_<>,:*&? \t]*[ *&:][A-Za-z_][A-Za-z0-9_]*\\("
            output += Self.run(["grep", "-hoIE", "--untracked", pattern, "--"] + typed.sorted().map { "*.\($0)" }, in: root) ?? Data()
        }
        return SymbolIndex(declarations: String(decoding: output, as: UTF8.self))
    }

    /// Finds the lines with a word, in the working copy or in a commit. Line numbers are 0-based.
    /// Looks in files whose code can use the names of the code in `path`.
    func lines(withWord word: String, inFilesLike path: String, commit: String?) -> [(path: String, line: Int, text: String)] {
        let extensions = DeclarationRules.relatedExtensions(to: path)
        let files = extensions.isEmpty ? [":(glob)**/" + (path as NSString).lastPathComponent] : extensions.map { "*.\($0)" }
        let data = Self.run(
            ["grep", "-nIzwF"] + (commit == nil ? ["--untracked"] : []) + ["-e", word] + (commit.map { [$0] } ?? []) + ["--"] + files,
            in: root)
        return (data ?? Data()).split(separator: UInt8(ascii: "\n")).compactMap { line in
            let fields = line.split(separator: 0, maxSplits: 2, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            guard fields.count == 3, let number = Int(fields[1]) else { return nil }
            return (String(fields[0].dropFirst(commit.map { $0.count + 1 } ?? 0)), number - 1, fields[2])
        }
    }

    // MARK: Running git

    private static let sizeLimit = 4_000_000

    private static func lines(_ data: Data) -> [String]? {
        guard data.count <= sizeLimit, !data.prefix(8000).contains(0) else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        if text.contains("\r\n") { text = text.replacingOccurrences(of: "\r\n", with: "\n") }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    private func text(_ arguments: String...) -> String? {
        Self.run(arguments, in: root)?.trimmedText
    }

    private func fields(_ arguments: String...) -> [String] {
        guard let data = Self.run(arguments, in: root) else { return [] }
        return data.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) }
    }

    /// /usr/bin/git only looks up the git of the developer tools, which costs more than most of the calls here.
    private static let executable: String = {
        let direct = "/Applications/Xcode.app/Contents/Developer/usr/bin/git"
        return FileManager.default.isExecutableFile(atPath: direct) ? direct : "/usr/bin/git"
    }()

    /// Runs git and returns what it printed, or nil when it failed.
    ///
    /// Not with Foundation's Process, which takes about 75 ms for each call. git itself needs 5.
    private static func run(_ arguments: [String], in directory: String) -> Data? {
        // fsmonitor off: a repository's own configuration must not start programs from here.
        var full = ["git", "-C", directory, "-c", "core.fsmonitor=false", "-c", "core.quotepath=false"]
        if arguments.first != "grep" { full.append("--literal-pathspecs") }
        full += arguments
        // Keeps git from taking the index lock, which could make Claude Code's own git commands fail.
        let environment = ProcessInfo.processInfo.environment.merging(["GIT_OPTIONAL_LOCKS": "0"]) { $1 }

        var pipe: [Int32] = [0, 0]
        guard Darwin.pipe(&pipe) == 0 else { return nil }
        let output = FileHandle(fileDescriptor: pipe[0], closeOnDealloc: true)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, pipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Calls run side by side, and none may hold on to another's pipe.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

        var argv = full.map { strdup($0) } + [nil]
        var envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &actions, &attributes, &argv, &envp)
        close(pipe[1])
        guard result == 0 else { return nil }

        let data = try? output.readToEnd()
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}
        return status == 0 ? data ?? Data() : nil
    }
}

private extension Data {
    nonisolated var trimmedText: String {
        String(decoding: self, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
