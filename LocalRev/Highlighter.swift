import Foundation

/// Raw values are the names Xcode's theme files use, without the "xcode.syntax." prefix.
nonisolated enum SyntaxToken: String, CaseIterable, Sendable {
    case plain, keyword, string, character, number, comment, attribute, preprocessor
    case docComment = "comment.doc"
    case typeDeclaration = "declaration.type"
    case otherDeclaration = "declaration.other"
    case projectType = "identifier.class"
    case systemType = "identifier.class.system"
    case projectFunction = "identifier.function"
    case systemFunction = "identifier.function.system"
    case projectVariable = "identifier.variable"
}

nonisolated struct SyntaxRun: Equatable, Sendable {
    /// UTF-16 units within the line.
    var range: NSRange
    var token: SyntaxToken
}

/// Names declared anywhere in the repository.
nonisolated struct SymbolIndex: Sendable {
    private(set) var types: Set<String> = []
    private(set) var functions: Set<String> = []
    private(set) var variables: Set<String> = []

    private static let typeKeywords: Set = ["class", "struct", "enum", "protocol", "actor", "typealias", "interface", "trait", "type",
                                            "union", "record", "object", "module", "mod", "namespace", "mixin", "class_name", "defmodule"]
    private static let functionKeywords: Set = ["func", "def", "defp", "function", "fn", "fun", "sub"]
    private static let variableKeywords: Set = ["var", "let", "case", "val", "const", "static"]
    /// What a line may start with that looks like "type name(", but calls the function.
    private static let statementKeywords: Set = ["return", "else", "new", "throw", "await", "yield", "delete", "case", "in", "not", "and", "or", "if", "while",
                                                 "try", "guard", "defer", "assert", "raise", "go", "del", "for", "switch", "do", "echo", "print", "using"]
    static let keywords = (typeKeywords.union(functionKeywords).union(variableKeywords)).sorted()

    init() {}

    /// Reads lines that end in "<keyword> <name>" or in "<type> <name>(".
    init(declarations: String) {
        for line in declarations.split(separator: "\n") {
            if line.last == "(" {
                let words = line.dropLast().split { !$0.isLetter && !$0.isNumber && $0 != "_" }
                if words.count >= 2, !words.contains(where: { Self.statementKeywords.contains(String($0)) }) {
                    functions.insert(String(words[words.count - 1]))
                }
                continue
            }
            let words = line.split(separator: " ")
            guard words.count >= 2 else { continue }
            let keyword = String(words[words.count - 2].drop { !$0.isLetter }), name = String(words[words.count - 1])
            if Self.typeKeywords.contains(keyword) {
                types.insert(name)
            } else if Self.functionKeywords.contains(keyword) {
                functions.insert(name)
            } else {
                variables.insert(name)
            }
        }
    }
}

nonisolated struct Language: Sendable {
    var keywords: Set<String> = []
    var lineComments: [String] = []
    var docComments: [String] = []
    var blockComment: (open: String, close: String)?
    var quotes: Set<Character> = ["\"", "'"]
    var multilineQuotes: [String] = []
    /// Whether "#name" is a compiler directive, and not a comment or a plain word.
    var hasDirectives = false
    var typeKeywords: Set<String> = ["class", "struct", "enum", "protocol", "actor", "typealias", "interface", "trait", "extension",
                                      "union", "record", "module", "namespace", "mixin", "class_name", "defmodule", "impl", "object"]
    var declarationKeywords: Set<String> = ["func", "var", "let", "case", "def", "defp", "function", "fn", "fun", "sub", "val", "const"]

    /// What starts code inside a string, like "${".
    var interpolations: [String] = []
    /// Whether "$name" in a string is a variable.
    var interpolatesNames = false
    var interpolatingQuotes: Set<Character> = ["\""]
    /// What must come before the quote, like the f of Python.
    var interpolationPrefixes = ""

    /// Words that are only keywords in some places, and names in others.
    static let contextualKeywords = words("abstract actor any async base boolean borrowing consuming convenience data declare dynamic event export extension factory final from get given global hide implicit indirect infix init inner isolated lazy library macro match module namespace number object of on open operator optional out override package params part partial postfix prefix proc readonly record ref require required sealed sending set show signal some string symbol sync test type using value weak when")

    /// Whether a name in a string is code.
    /// - Parameters:
    ///   - word: the range of the name.
    ///   - string: the part of the string in this line, with its quotes.
    func isInterpolated(_ word: NSRange, inString string: NSRange, of line: String) -> Bool {
        guard word.location > string.location else { return false }
        let line = line as NSString
        // Without a quote at the start, the string began in an earlier line.
        if let first = line.substring(with: string).first, quotes.contains(first) || multilineQuotes.contains(where: { $0.first == first }) {
            guard interpolatingQuotes.contains(first) else { return false }
            if !interpolationPrefixes.isEmpty {
                let before = line.substring(to: string.location).suffix(2)
                guard before.contains(where: interpolationPrefixes.contains) else { return false }
            }
        }
        let before = line.substring(with: NSRange(location: string.location, length: word.location - string.location))
        if interpolatesNames, before.hasSuffix("$"), !before.hasSuffix("\\$") { return true }
        return interpolations.contains { opening in
            guard let start = before.range(of: opening, options: .backwards), let open = opening.last(where: "({".contains) else { return false }
            let close: Character = open == "(" ? ")" : "}"
            return before[start.upperBound...].reduce(1) { $0 + ($1 == open ? 1 : $1 == close ? -1 : 0) } > 0
        }
    }

    private static func words(_ text: String) -> Set<String> { Set(text.split(separator: " ").map(String.init)) }

    static func forFile(_ name: String) -> Language {
        let file = (name as NSString).lastPathComponent.lowercased()
        let ext = ["dockerfile", "makefile", ".gitignore", ".env"].contains(file) ? "sh"
            : ["gemfile", "rakefile", "podfile", "fastfile"].contains(file) ? "rb" : (file as NSString).pathExtension
        return switch ext {
        case "swift":
            Language(
                keywords: words("actor any as associatedtype async await borrowing break case catch class consuming continue convenience default defer deinit didSet do dynamic else enum extension fallthrough false fileprivate final for func get guard if import in indirect infix init inout internal is isolated lazy let mutating nil nonisolated nonmutating open operator optional override package postfix precedencegroup prefix private protocol public repeat required rethrows return self Self sending set some static struct subscript super switch throw throws true try typealias unowned var weak where while willSet"),
                lineComments: ["//"], docComments: ["///"], blockComment: ("/*", "*/"), quotes: ["\""],
                multilineQuotes: ["\"\"\""], hasDirectives: true, interpolations: ["\\("])
        case "c":
            Language(
                keywords: words("auto bool break case char const continue default do double else enum extern false float for goto if inline int long NULL register restrict return short signed sizeof static struct switch true typedef union unsigned void volatile while"),
                lineComments: ["//"], docComments: ["///"], blockComment: ("/*", "*/"), hasDirectives: true)
        case "m", "mm", "h", "hh", "cc", "cpp", "cxx", "hpp", "metal", "ino", "glsl", "hlsl":
            Language(
                keywords: words("auto bool break case catch char class const constexpr continue default delete do double else enum extern false float for goto if inline int long namespace new nil NO nullptr operator private protected public register return self short signed sizeof static struct super switch template this throw true try typedef typename union unsigned using virtual void volatile while YES"),
                lineComments: ["//"], docComments: ["///"], blockComment: ("/*", "*/"), hasDirectives: true)
        case "js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts", "vue", "svelte":
            Language(
                keywords: words("abstract any as async await boolean break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface keyof let namespace new null number of private protected public readonly return set static string super switch this throw true try type typeof undefined var void while yield"),
                lineComments: ["//"], blockComment: ("/*", "*/"), multilineQuotes: ["`"],
                interpolations: ["${"], interpolatingQuotes: ["`"])
        case "java":
            Language(
                keywords: words("abstract assert boolean break byte case catch char class const continue default do double else enum extends false final finally float for goto if implements import instanceof int interface long native new null package private protected public return short static super switch synchronized this throw throws transient true try var void volatile while record sealed yield"),
                lineComments: ["//"], docComments: ["///"], blockComment: ("/*", "*/"), multilineQuotes: ["\"\"\""])
        case "groovy", "gradle":
            Language(
                keywords: words("abstract assert boolean break byte case catch char class const continue default do double else enum extends false final finally float for goto if implements import instanceof int interface long native new null package private protected public return short static super switch synchronized this throw throws transient true try var void volatile while as def in trait"),
                lineComments: ["//"], docComments: ["///"], blockComment: ("/*", "*/"), multilineQuotes: ["\"\"\""],
                interpolations: ["${"], interpolatesNames: true)
        case "kt", "kts":
            Language(
                keywords: words("abstract as break by catch class companion const constructor continue data do else enum false final finally for fun get if import in infix init inline inner interface internal is lateinit null object open operator out override package private protected public reified return sealed set super suspend this throw true try typealias val var vararg when where while"),
                lineComments: ["//"], docComments: ["///"], blockComment: ("/*", "*/"), multilineQuotes: ["\"\"\""],
                interpolations: ["${"], interpolatesNames: true)
        case "scala":
            Language(
                keywords: words("abstract case catch class def do else enum extends extension false final finally for given if implicit import lazy match new null object override package private protected return sealed super this throw trait true try type using val var while with yield"),
                lineComments: ["//"], docComments: ["///"], blockComment: ("/*", "*/"), multilineQuotes: ["\"\"\""],
                interpolations: ["${"], interpolatesNames: true)
        case "cs":
            Language(
                keywords: words("abstract as async await base bool break byte case catch char class const continue decimal default delegate do double else enum event explicit extern false finally fixed float for foreach get goto if implicit in init int interface internal is lock long namespace new null object operator out override params partial private protected public readonly record ref required return sealed set short sizeof static string struct switch this throw true try typeof uint ulong unsafe using var virtual void volatile when where while with yield"),
                lineComments: ["//"], docComments: ["///"], blockComment: ("/*", "*/"), hasDirectives: true,
                interpolations: ["{"], interpolationPrefixes: "$")
        case "dart":
            Language(
                keywords: words("abstract as assert async await base bool break case catch class const continue default do double dynamic else enum export extends extension external factory false final finally for get hide if implements import in int interface is late library mixin new null on operator part required rethrow return sealed set show static super switch sync this throw true try typedef var void when while with yield"),
                lineComments: ["//"], docComments: ["///"], blockComment: ("/*", "*/"), multilineQuotes: ["\"\"\"", "'''"],
                interpolations: ["${"], interpolatesNames: true, interpolatingQuotes: ["\"", "'"])
        case "go":
            Language(
                keywords: words("break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var"),
                lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\""], multilineQuotes: ["`"])
        case "rs":
            Language(
                keywords: words("as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while"),
                lineComments: ["//"], docComments: ["///"], blockComment: ("/*", "*/"), quotes: ["\""],
                interpolations: ["{"])
        case "zig":
            Language(
                keywords: words("and break catch comptime const continue defer else enum errdefer error export extern false fn for if inline null or orelse packed pub return struct switch test true try undefined union unreachable var void while"),
                lineComments: ["//"], docComments: ["///"], quotes: ["\""])
        case "py", "pyi":
            Language(
                keywords: words("False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return self try type while with yield"),
                lineComments: ["#"], docComments: ["##"], multilineQuotes: ["\"\"\"", "'''"],
                interpolations: ["{"], interpolatingQuotes: ["\"", "'"], interpolationPrefixes: "fF")
        case "gd":
            Language(
                keywords: words("and as assert await break class class_name const continue elif else enum extends false for func if in is match not null or pass preload return self signal static super true var void when while"),
                lineComments: ["#"], docComments: ["##"], multilineQuotes: ["\"\"\"", "'''"])
        case "rb", "rake", "podspec":
            Language(
                keywords: words("alias and begin break case class def do else elsif end ensure false for if in module next nil not or raise redo require rescue retry return self super then true undef unless until when while yield"),
                lineComments: ["#"],
                interpolations: ["#{"])
        case "ex", "exs":
            Language(
                keywords: words("after and case catch cond def defimpl defmacro defmodule defp defprotocol defstruct do else end false fn for if import in nil not or quote raise receive require rescue true try unless unquote use when with"),
                lineComments: ["#"], multilineQuotes: ["\"\"\""],
                interpolations: ["#{"])
        case "jl":
            Language(
                keywords: words("abstract begin break catch const continue do else elseif end export false finally for function global if import in let local macro module mutable nothing quote return struct true try type using where while"),
                lineComments: ["#"], blockComment: ("#=", "=#"), multilineQuotes: ["\"\"\""],
                interpolations: ["$("], interpolatesNames: true)
        case "nim":
            Language(
                keywords: words("and as block break case const continue converter defer discard distinct do elif else end enum except export false finally for from func if import in include is iterator let macro method mixin nil not object of or proc ptr raise ref return static template true try tuple type using var when while yield"),
                lineComments: ["#"], docComments: ["##"], multilineQuotes: ["\"\"\"", "'''"])
        case "r":
            Language(
                keywords: words("FALSE NA NULL TRUE break else for function if in next repeat return while"),
                lineComments: ["#"])
        case "sh", "zsh", "bash", "yml", "yaml", "toml", "xcconfig", "fish", "mk", "ini", "env", "conf", "tf", "hcl", "properties":
            Language(
                keywords: words("case do done elif else esac exit export false fi for function if in local return then true while"),
                lineComments: ["#", "//"], declarationKeywords: ["function"],
                interpolations: ["${", "$("], interpolatesNames: true)
        case "php":
            Language(
                keywords: words("abstract and array as bool break callable case catch class clone const continue declare default do echo else elseif enum extends false final finally float fn for foreach function global if implements include include_once instanceof int interface match namespace new null or print private protected public readonly require require_once return static string switch throw trait true try use var void while yield"),
                lineComments: ["//", "#"], blockComment: ("/*", "*/"),
                interpolations: ["{$", "${"], interpolatesNames: true)
        case "lua":
            Language(
                keywords: words("and break do else elseif end false for function goto if in local nil not or repeat return then true until while"),
                lineComments: ["--"], blockComment: ("--[[", "]]"))
        case "sql":
            Language(
                keywords: words("and as begin by case create default delete distinct drop else end exists from function group having if in index inner insert into is join key left like limit not null on or order primary references returns select set table then union unique update values view when where with AND AS BEGIN BY CASE CREATE DEFAULT DELETE DISTINCT DROP ELSE END EXISTS FROM FUNCTION GROUP HAVING IF IN INDEX INNER INSERT INTO IS JOIN KEY LEFT LIKE LIMIT NOT NULL ON OR ORDER PRIMARY REFERENCES RETURNS SELECT SET TABLE THEN UNION UNIQUE UPDATE VALUES VIEW WHEN WHERE WITH"),
                lineComments: ["--"], blockComment: ("/*", "*/"))
        case "hs", "elm":
            Language(
                keywords: words("case class data deriving do else if import in infix infixl infixr instance let module newtype of then type where"),
                lineComments: ["--"], blockComment: ("{-", "-}"))
        case "css", "scss", "less":
            Language(lineComments: ext == "css" ? [] : ["//"], blockComment: ("/*", "*/"))
        case "html", "xml", "plist", "storyboard", "xib", "svg", "entitlements":
            Language(blockComment: ("<!--", "-->"), quotes: ["\""])
        case "json", "strings", "xcstrings", "resolved":
            Language(keywords: ["true", "false", "null"], blockComment: ("/*", "*/"), quotes: ["\""])
        case "", "md", "markdown", "txt", "rst", "adoc", "log", "csv", "tsv", "lock", "patch", "diff":
            Language(quotes: [])
        default:
            // A language it does not know, with what most of them share.
            Language(
                keywords: words("abstract and as async await begin bool break case catch class const continue def default do else elseif elsif end enum export extends extern false final finally float fn for from fun func function if implements import in include inline int interface is let match mod module mut namespace new nil none not null object or override package private protected proc pub public require return self static string struct super switch then this throw trait true try type union unless until use using val var virtual void when where while with yield"),
                lineComments: ["//"], docComments: ["///"], blockComment: ("/*", "*/"), quotes: ["\""],
                interpolations: ["${", "#{", "\\("], interpolatesNames: true)
        }
    }
}

/// Colors source text by its words. It has no compiler behind it, so where Xcode knows what a name
/// means, this goes by how the name is written and by whether the repository declares it.
nonisolated enum Highlighter {
    static func highlight(_ lines: [String], language: Language, symbols: SymbolIndex) -> [[SyntaxRun]] {
        var scanner = Scanner(language: language, symbols: symbols)
        return lines.map { scanner.scan($0) }
    }

    private struct Scanner {
        let language: Language
        let symbols: SymbolIndex
        /// What ends the comment or string that the previous line left open.
        var open: (end: String, token: SyntaxToken)?
        /// The color of the name before each open parenthesis: argument labels share it.
        var calls: [SyntaxToken] = []
        /// The last character that is not a space, where "a" stands for any word.
        /// Kept between lines, because arguments are often written one per line.
        var previousSymbol: Character = " "

        private func matches(_ text: String, _ characters: [Character], _ index: Int) -> Bool {
            var index = index
            for character in text {
                guard index < characters.count, characters[index] == character else { return false }
                index += 1
            }
            return true
        }

        mutating func scan(_ line: String) -> [SyntaxRun] {
            // Generated files can have lines of megabytes, and nobody reviews those by color.
            guard line.utf8.count < 5000 else { return [] }
            let characters = Array(line)
            var offsets = [0]
            offsets.reserveCapacity(characters.count + 1)
            for character in characters { offsets.append(offsets.last! + character.utf16.count) }

            var runs: [SyntaxRun] = []
            func add(_ from: Int, _ to: Int, _ token: SyntaxToken) {
                guard to > from, token != .plain else { return }
                runs.append(SyntaxRun(range: NSRange(location: offsets[from], length: offsets[to] - offsets[from]), token: token))
            }

            var index = 0
            var previousWord = ""
            var lastToken = SyntaxToken.plain

            /// Moves to the end of an open comment or string, which may be on a later line.
            func finish(_ end: String, _ token: SyntaxToken, from start: Int, searchFrom: Int) {
                var position = searchFrom
                while position < characters.count {
                    if token == .string, characters[position] == "\\" { position += 2; continue }
                    if matches(end, characters, position) {
                        add(start, position + end.count, token)
                        index = position + end.count
                        open = nil
                        return
                    }
                    position += 1
                }
                add(start, characters.count, token)
                index = characters.count
                open = (end, token)
            }

            if let open { finish(open.end, open.token, from: 0, searchFrom: 0) }

            while index < characters.count {
                let character = characters[index]
                if character == " " || character == "\t" { index += 1; continue }

                if let block = language.blockComment, matches(block.open, characters, index),
                   language.lineComments.contains(where: block.open.hasPrefix) {
                    finish(block.close, .comment, from: index, searchFrom: index + block.open.count)
                    continue
                }
                if language.docComments.contains(where: { matches($0, characters, index) }) {
                    add(index, characters.count, .docComment)
                    break
                }
                if language.lineComments.contains(where: { matches($0, characters, index) }) {
                    add(index, characters.count, .comment)
                    break
                }
                if let block = language.blockComment, matches(block.open, characters, index) {
                    let isDoc = matches("/**", characters, index)
                    finish(block.close, isDoc ? .docComment : .comment, from: index, searchFrom: index + block.open.count)
                    continue
                }
                if let quote = language.multilineQuotes.first(where: { matches($0, characters, index) }) {
                    finish(quote, .string, from: index, searchFrom: index + quote.count)
                    continue
                }
                if language.quotes.contains(character) {
                    var end = index + 1
                    while end < characters.count, characters[end] != character { end += characters[end] == "\\" ? 2 : 1 }
                    end = min(end + 1, characters.count)
                    add(index, end, .string)
                    index = end
                    previousSymbol = character
                    continue
                }
                if character.isASCII, character.isNumber {
                    var end = index
                    while end < characters.count, characters[end].isLetter || characters[end].isNumber || characters[end] == "_"
                        || (characters[end] == "." && end + 1 < characters.count && characters[end + 1].isNumber) { end += 1 }
                    add(index, end, .number)
                    index = end
                    previousWord = ""
                    previousSymbol = "0"
                    continue
                }

                let isMarker = character == "@" || (character == "#" && language.hasDirectives)
                if character.isLetter || character == "_" || character == "$" || isMarker {
                    var end = index + 1
                    while end < characters.count, characters[end].isLetter || characters[end].isNumber || characters[end] == "_" { end += 1 }
                    let word = String(characters[index..<end])
                    var next = end
                    while next < characters.count, characters[next] == " " { next += 1 }
                    let following: Character = next < characters.count ? characters[next] : "\n"
                    let token = character == "@" ? .attribute : isMarker ? .preprocessor
                        : classify(word, previousWord: previousWord, previousSymbol: previousSymbol, following: following)
                    add(index, end, token)
                    lastToken = word == "init" ? .otherDeclaration : token
                    index = end
                    previousWord = word
                    previousSymbol = "a"
                    continue
                }

                if character == "(" { calls.append(previousSymbol == "a" ? lastToken : .plain) }
                if character == ")" { _ = calls.popLast() }
                previousSymbol = character
                previousWord = ""
                index += 1
            }
            return runs
        }

        private func classify(
            _ word: String, previousWord: String, previousSymbol: Character, following: Character
        ) -> SyntaxToken {
            let afterDot = previousSymbol == "."
            let isLabel = following == ":" && (previousSymbol == "(" || previousSymbol == ",")
            if isLabel, let call = calls.last, call != .plain, call != .keyword { return call }
            if language.keywords.contains(word), !afterDot || word == "self" || word == "init" { return .keyword }
            if language.typeKeywords.contains(previousWord) { return .typeDeclaration }
            if language.declarationKeywords.contains(previousWord) { return .otherDeclaration }
            if calls.last == .otherDeclaration, previousSymbol == "(" || previousSymbol == "," { return .otherDeclaration }

            if word.first?.isUppercase == true {
                if symbols.types.contains(word) { return .projectType }
                return language.keywords.count > 5 ? .systemType : .plain
            }
            if following == "(" { return symbols.functions.contains(word) ? .projectFunction : .systemFunction }
            if afterDot {
                if symbols.variables.contains(word) || symbols.functions.contains(word) { return .projectVariable }
                return language.keywords.count > 5 ? .systemFunction : .plain
            }
            return .plain
        }
    }
}
