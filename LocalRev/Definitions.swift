import Foundation

/// A name in a line of code that the user asks about.
nonisolated struct SymbolUse: Sendable {
    var name: String
    var place: TextPlace
    /// Whether it belongs to something else, like after a dot.
    var isMember: Bool
    /// The name before the dot, if there is just a name.
    var qualifier: String?
    var isCall: Bool

    /// - Parameter character: where the pointer is, in UTF-16 units. The name may also end there.
    init?(in text: FileText, side: DiffSide, line: Int, character: Int, language: Language) {
        guard text.lines.indices.contains(line),
              let word = Self.words.matches(in: text.lines[line], range: text.lines[line].fullRange)
                  .first(where: { $0.range.location <= character && character <= NSMaxRange($0.range) })?.range
        else { return nil }
        let string = text.lines[line] as NSString
        name = string.substring(with: word)
        let token = text.tokens.indices.contains(line)
            ? text.tokens[line].first { NSIntersectionRange($0.range, word).length > 0 } : nil
        switch token?.token {
        case .character, .number, .comment, .docComment, .preprocessor: return nil
        case .string:
            guard language.isInterpolated(word, inString: token!.range, of: text.lines[line]) else { return nil }
        case .keyword:
            // "open(" and "data.count" use a name. "open class" and "get {" do not.
            guard Language.contextualKeywords.contains(name),
                  string.substring(from: NSMaxRange(word)).firstRange(#"^\s+[\p{L}_"'{]"#) == nil else { return nil }
        default: break
        }
        place = TextPlace(side: side, line: line, range: word)
        let before = string.substring(to: word.location), after = string.substring(from: NSMaxRange(word))
        isMember = before.firstRange(#"(?:(?<!\.)\.|->|::)$"#) != nil
        qualifier = before.firstGroup(#"([\p{L}_][\p{L}\p{N}_]*)[?!]?(?:\.|->|::)$"#)
        isCall = after.firstRange(#"^(?:<[^()]*>|!|\?\.)?\("#) != nil
    }

    private static let words = try! NSRegularExpression(pattern: #"[\p{L}_][\p{L}\p{N}_]*"#)
}

nonisolated struct Definition: Hashable, Sendable {
    var path: String
    var place: TextPlace
    /// The type it belongs to.
    var typeName: String?
}

/// Finds where names are declared.
///
/// It has no compiler behind it. It goes by the way each language writes declarations, by indentation, and by how the
/// name is used, and returns more than one definition when those cannot tell which is meant.
nonisolated enum DefinitionFinder {
    /// - Parameters:
    ///   - lines: the text that the name is in, which is the file at `path` on that side of the diff.
    ///   - base: the commit of the old side.
    static func definitions(of use: SymbolUse, in lines: [String], path: String, git: Git, base: String) -> [Definition] {
        if !use.isMember, let place = localDefinition(of: use, in: lines, path: path) { return [Definition(path: path, place: place)] }

        // Old code uses the definitions of its time, which the change may have removed.
        var found = use.place.side == .old ? members(named: use.name, like: path, git: git, commit: base) : []
        if found.isEmpty { found = members(named: use.name, like: path, git: git, commit: nil) }

        let expected: [DeclarationRules.Kind] = if use.name.first?.isUppercase == true { [.type] }
            else if use.isCall { [.function, .enumCase] } else { [.variable, .enumCase] }
        prefer(&found) { expected.contains($0.kind) }
        if use.isMember, let qualifier = use.qualifier, !["self", "Self", "this", "super"].contains(qualifier) {
            prefer(&found) { $0.definition.typeName == qualifier || moduleNames(of: $0.definition.path).contains(qualifier) }
        } else if !use.isMember || use.qualifier != nil {
            let type = typeName(around: use.place.line, in: lines)
            prefer(&found) { $0.definition.typeName == type }
        }
        prefer(&found) { !$0.isPrototype }
        return found.map(\.definition).sorted {
            ($0.path == path ? 0 : 1, $0.path, $0.place.line) < ($1.path == path ? 0 : 1, $1.path, $1.place.line)
        }
    }

    /// What other code may call a file: by its own name or by its folder's.
    private static func moduleNames(of path: String) -> [String] {
        path.split(separator: "/").suffix(2).map { String($0.prefix { $0 != "." }) }
    }

    // MARK: Declarations that other code can use

    private struct Member {
        var definition: Definition
        var kind: DeclarationRules.Kind
        /// Whether the body is somewhere else, as in a C header.
        var isPrototype: Bool
    }

    /// Narrows the list down, unless nothing would be left.
    private static func prefer(_ members: inout [Member], _ isPreferred: (Member) -> Bool) {
        let preferred = members.filter(isPreferred)
        if !preferred.isEmpty { members = preferred }
    }

    private static func members(named name: String, like path: String, git: Git, commit: String?) -> [Member] {
        var texts: [String: FileText] = [:], rules: [String: DeclarationRules] = [:]
        var assigned: Set<[String]> = []
        // Every other file is the same in the working copy, which is much faster to read than a commit.
        let changed = commit.map { Set(git.changedFiles(since: $0).map(\.oldPath)) } ?? []
        return git.lines(withWord: name, inFilesLike: path, commit: commit).prefix(5000).compactMap { hit in
            // Generated files can have lines of megabytes.
            guard hit.text.utf8.count < 1000 else { return nil }
            let ext = (hit.path as NSString).pathExtension
            let fileRules = rules[ext] ?? DeclarationRules(fileName: hit.path, name: name)
            rules[ext] = fileRules
            let candidates = fileRules.members.compactMap { rule in hit.text.firstRange(rule.pattern).map { (rule, $0) } }
            guard !candidates.isEmpty else { return nil }

            var text = texts[hit.path]
                ?? FileText(lines: (changed.contains(hit.path) ? git.text(of: hit.path, at: commit ?? "") : git.workingText(hit.path)) ?? [])
            // The whole file, because a comment or a string may start on an earlier line.
            if text.tokens.isEmpty {
                text.tokens = Highlighter.highlight(text.lines, language: .forFile(hit.path), symbols: SymbolIndex())
            }
            texts[hit.path] = text
            let lines = text.lines
            guard lines.indices.contains(hit.line) else { return nil }
            let tokens = text.tokens[hit.line]
            let header = header(around: hit.line, in: lines).map { lines[$0] }
            guard let (rule, range) = candidates.first(where: { rule, range in
                !tokens.contains {
                    NSIntersectionRange($0.range, range).length > 0 && [.comment, .docComment, .string].contains($0.token)
                } && isInside(rule.container, header: header, line: hit.line, lines: lines, rules: fileRules)
            }) else { return nil }

            let type = owner(of: name, in: hit.text) ?? typeName(around: hit.line, in: lines)
            // Only the first assignment declares it.
            if fileRules.declaresByAssignment, rule.kind == .variable, !assigned.insert([hit.path, type ?? ""]).inserted { return nil }
            let place = TextPlace(side: commit == nil ? .new : .old, line: hit.line, range: range)
            return Member(
                definition: Definition(path: hit.path, place: place, typeName: type), kind: rule.kind,
                isPrototype: [.function, .type].contains(rule.kind) && hit.text.trimmingCharacters(in: .whitespaces).hasSuffix(";"))
        }
    }

    private static func isInside(
        _ container: DeclarationRules.Container, header: String?, line: Int, lines: [String], rules: DeclarationRules
    ) -> Bool {
        let isGroup = header?.firstRange(#"^\s*(?:const|var|type)\s*\(\s*$"#) != nil
        switch container {
        case .anywhere: return true
        case .group: return isGroup
        case .enumeration: return header?.firstRange(#"\benum\b"#) != nil
        case .type: return header.map(isTypeHeader) ?? false
        case .shared:
            // There, an "if" at the top of a file is no scope of its own.
            if rules.declaresByAssignment { return functionHeader(around: line, in: lines) == nil }
            return header.map { isTypeHeader($0) || $0.firstRange(#"\b(?:namespace|extern)\b"#) != nil } ?? true
        }
    }

    private static let typeHeader = #"(?<![\w.])@?(?:class|struct|enum|union|protocol|actor|extension|interface|implementation|"#
        + #"trait|impl(?:<[^>]*>)?|object|record|mixin|module|mod|namespace|type|defmodule)\s+([\p{L}_][\w.]*)"#

    private static func isTypeHeader(_ line: String) -> Bool {
        if line.firstRange(#"^\s*(?:typedef\s+)?(?:struct|union|enum)\s*\{?\s*$"#) != nil { return true }
        return line.firstRange(typeHeader) != nil
            && line.firstRange(#"\b(?:func|init|var|let|def|defp|fn|fun|function)\b.*[({=]"#) == nil
            // A C function that returns a struct.
            && line.firstRange(#"\b(?:struct|enum|union)\s+\w+[\s*&]+\w+\s*[(=]"#) == nil
    }

    /// The line that opens the block around a line, going by indentation.
    private static func header(around line: Int, in lines: [String]) -> Int? {
        var indent = lines[line].indentation
        for index in stride(from: line - 1, through: 0, by: -1) where indent > 0 {
            let own = lines[index].indentation
            guard own < indent else { continue }
            let text = lines[index].trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, !["#", "//", "*", "/*"].contains(where: text.hasPrefix),
                  text.firstRange(#"^(?:public|private|protected|signals|slots)\b[\w\s]*:$"#) == nil else { continue }
            // The end of a header that takes more than one line.
            if endsSignature(text) || text.hasPrefix("{") { indent = own + 1; continue }
            return index
        }
        return nil
    }

    /// Whether a line closes parameters that began on an earlier line: ")", or "}: Props)" after a destructured one.
    private static func endsSignature(_ text: String) -> Bool {
        text.hasPrefix(")") || text.firstRange(#"^[}\]]\s*(?::[^=]*)?\)"#) != nil
    }

    private static func functionHeader(around line: Int, in lines: [String]) -> Int? {
        var line = line
        while let header = header(around: line, in: lines) {
            if lines[header].firstRange(DeclarationRules.functionKeyword) != nil { return header }
            line = header
        }
        return nil
    }

    private static func typeName(around line: Int, in lines: [String]) -> String? {
        var line = line
        while let header = header(around: line, in: lines) {
            let text = lines[header]
            if let name = text.firstGroup(#"^\s*(?:unsafe\s+)?impl\b.*\bfor\s+(\w+)"#) ?? receiver(in: text) { return name }
            if isTypeHeader(text), let name = text.firstGroup(typeHeader) { return name.split(separator: ".").last.map(String.init) }
            line = header
        }
        return nil
    }

    /// The type of a Go method.
    private static func receiver(in line: String) -> String? { line.firstGroup(#"^func\s*\(\s*(?:\w+\s+)?\*?(\w+)"#) }

    /// The type that a declaration names itself, as in "Shop::open".
    private static func owner(of name: String, in line: String) -> String? {
        receiver(in: line) ?? line.firstGroup(#"^[^(=]*?(\w+)(?:::|\.)~?\#(name)\b"#)
    }

    // MARK: Variables and parameters of the code around

    static func localDefinition(of use: SymbolUse, in lines: [String], path: String) -> TextPlace? {
        let rules = DeclarationRules(fileName: path, name: use.name)
        if rules.declaresByAssignment, let place = firstAssignment(of: use, in: lines) { return place }

        var indent = Int.max
        /// Set while going up through the parameters of a declaration that takes more than one line.
        var signatureIndent: Int?
        /// The lines of a type written out in a signature, which declares no variables.
        var skipped = 0..<0
        for index in stride(from: use.place.line, through: 0, by: -1) where !skipped.contains(index) {
            let line = lines[index], text = line.trimmingCharacters(in: .whitespaces), own = line.indentation
            guard !text.isEmpty, !text.hasPrefix("//"), line.utf8.count < 1000 else { continue }
            var patterns: [String] = []
            if let end = signatureIndent, own > end {
                patterns = rules.parameterLines + rules.variables
            } else {
                let isAround = own < indent
                signatureIndent = nil
                guard own <= indent else { continue }
                if isAround {
                    patterns = rules.variables + rules.blocks
                        + (line.firstRange(DeclarationRules.functionKeyword) != nil ? rules.parameters : [])
                } else if text.firstRange(#"^\}?\s*(?:if|else|while|for|switch|case|catch|func|try|do|with|using)\b"#) == nil {
                    // What a neighboring block declares stays inside it.
                    patterns = rules.variables
                }
                indent = own
                if index != use.place.line, isAround, endsSignature(text) || text.hasPrefix("{") {
                    if endsSignature(text) {
                        signatureIndent = own
                        // "}: {", between the destructured names and their types.
                        if let start = lines[..<index].lastIndex(where: { !$0.isEmpty && $0.indentation <= own }),
                           lines[start].firstRange(#"^\s*[}\]]\s*:\s*\{\s*$"#) != nil {
                            skipped = start..<index
                        }
                    }
                    // Its first line has the same indentation, and is around the name too.
                    indent = own + 1
                }
            }
            if !patterns.isEmpty, signatureIndent == nil || own <= signatureIndent!,
               let place = continuation(of: index, declares: use, in: lines, rules: rules) { return place }
            for range in patterns.compactMap(line.firstRange) {
                if index == use.place.line, range != use.place.range, !isInScope(use.place.range, after: range, in: line) { continue }
                return TextPlace(side: use.place.side, line: index, range: range)
            }
        }
        return nil
    }

    /// Looks for a name in the later lines of a declaration that takes more than one line, up to the use.
    private static func continuation(
        of start: Int, declares use: SymbolUse, in lines: [String], rules: DeclarationRules
    ) -> TextPlace? {
        let first = lines[start], indent = first.indentation
        // "const {", with one name per line up to "} = props".
        if first.firstRange(#"\b(?:let|var|val|const)\s*(?:mut\s+)?[\w.:]*\s*[({\[]\s*$"#) != nil {
            guard let end = (start + 1..<max(use.place.line + 1, start + 1)).first(where: { lines[$0].indentation <= indent }),
                  lines[end].firstRange(#"^\s*[)}\]].*=(?!=)"#) != nil else { return nil }
            let name = #"(?:^|,)\s*(?:\.\.\.)?(?:\w+\s*:\s*)?[({\[]?\s*(\#(use.name))\s*(?:[,=})\]]|$)"#
            return place(of: [name], in: (start + 1..<end).reversed(), lines: lines, side: use.place.side)
        }

        // "guard let a = b," or "let a = 1,", with another declaration in the next line.
        guard first.firstRange(#"^\s*(?:\}?\s*else\s+)?(?:guard|if|while|let|var|val|const)\b"#) != nil else { return nil }
        var depth = 0, continued: [Int] = []
        for index in start..<use.place.line {
            let text = lines[index].trimmingCharacters(in: .whitespaces)
            if index > start, depth == 0 { continued.append(index) }
            depth += text.reduce(0) { $0 + ("([{".contains($1) ? 1 : ")]}".contains($1) ? -1 : 0) }
            // After "} else if".
            if index == start { depth = max(depth, 0) }
            guard depth > 0 || text.hasSuffix(",") || ["guard", "if", "while", "let", "var", "const"].contains(text) else { break }
        }
        let isList = first.firstRange(#"^\s*(?:let|var|val|const)\b"#) != nil
        let patterns = rules.variables + (isList ? [#"^\s*(\#(use.name))\s*(?::[^=]*)?(?:=(?!=)|[,;]|$)"#] : [])
        return place(of: patterns, in: continued.reversed(), lines: lines, side: use.place.side)
    }

    private static func place(of patterns: [String], in indices: [Int], lines: [String], side: DiffSide) -> TextPlace? {
        for index in indices where lines[index].utf8.count < 1000 {
            if let range = patterns.lazy.compactMap(lines[index].firstRange).first {
                return TextPlace(side: side, line: index, range: range)
            }
        }
        return nil
    }

    /// Whether a name later in the line is the one declared before. In "let x = x" the second one is another x.
    private static func isInScope(_ use: NSRange, after declaration: NSRange, in line: String) -> Bool {
        guard declaration.location < use.location else { return false }
        let line = line as NSString, start = NSMaxRange(declaration)
        let between = line.substring(with: NSRange(location: start, length: use.location - start))
        return between.firstRange(#"[,{;)]|=>|->|(?<!\|)\|(?!\|)"#) != nil
            // The parameters of a Swift closure.
            || (between.firstRange(#"\sin\s"#) != nil && line.substring(to: declaration.location).contains("{"))
    }

    /// For languages without a word for declaring variables.
    private static func firstAssignment(of use: SymbolUse, in lines: [String]) -> TextPlace? {
        let line = use.place.line, name = use.name
        let isSignature = lines[line].firstRange(DeclarationRules.functionKeyword) != nil
        guard let start = isSignature ? line : functionHeader(around: line, in: lines) else { return nil }
        let parameters = [
            #"[(,]\s*(?:[\w?|\\]+\s+)?(?:\*{1,2}|&|\.\.\.)?\$?(\#(name))\b\s*(?:[,)=:]|$)"#,
            #"^\s*(?:[\w?|\\]+\s+)?(?:\*{1,2}|&|\.\.\.)?\$?(\#(name))\b\s*(?:[,)=:]|$)"#,
        ]
        let variables = [
            #"^\s*(?:(?:local|my|var|let|const)\s+)?(?:[\w$]+\s*,\s*)*\$?(\#(name))\s*(?:,[^=()]*)?(?::[^=]+)?=(?![=~>])"#,
            #"\b(?:local|my|var|let|const)\s+\$?(\#(name))\b"#,
            #"\bfor\s+[^:]*?\b(\#(name))\b[^:]*?\s+in\b"#,
            #"\bas\s+(?:[^)]*[\s$])?\$?(\#(name))\b"#,
            #"\|[^|]*?\b(\#(name))\b[^|]*\|"#,
            #"(?<![\w.])(\#(name))\s*:="#,
        ]
        var depth = 0, isInSignature = true
        for index in start...line {
            let text = lines[index]
            guard text.utf8.count < 1000, !text.trimmingCharacters(in: .whitespaces).hasPrefix("#") else { continue }
            let patterns = isInSignature ? parameters + variables : variables
            if isInSignature {
                depth += text.reduce(0) { $0 + ($1 == "(" ? 1 : $1 == ")" ? -1 : 0) }
                isInSignature = depth > 0
            }
            if let range = patterns.lazy.compactMap(text.firstRange).first {
                return TextPlace(side: use.place.side, line: index, range: range)
            }
        }
        return nil
    }
}

private nonisolated enum Patterns {
    /// Compiling a pattern costs far more than matching it. NSCache can be used from any thread.
    nonisolated(unsafe) private static let compiled: NSCache<NSString, NSRegularExpression> = {
        let cache = NSCache<NSString, NSRegularExpression>()
        cache.countLimit = 500
        return cache
    }()

    static func expression(_ pattern: String) -> NSRegularExpression? {
        if let expression = compiled.object(forKey: pattern as NSString) { return expression }
        guard let expression = try? NSRegularExpression(pattern: pattern) else {
            assertionFailure("Not a regular expression: \(pattern)")
            return nil
        }
        compiled.setObject(expression, forKey: pattern as NSString)
        return expression
    }
}

nonisolated extension String {
    var fullRange: NSRange { NSRange(location: 0, length: utf16.count) }

    var indentation: Int { prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }

    /// The range of the first group of the first match, or of the match itself for a pattern without groups.
    func firstRange(_ pattern: String) -> NSRange? {
        guard let match = Patterns.expression(pattern)?.firstMatch(in: self, range: fullRange) else { return nil }
        return match.numberOfRanges > 1 ? match.range(at: 1) : match.range
    }

    func firstGroup(_ pattern: String) -> String? { firstRange(pattern).map { (self as NSString).substring(with: $0) } }
}
