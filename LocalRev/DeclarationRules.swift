import Foundation

/// How the languages of a file write their declarations, as regular expressions whose first group is the name.
///
/// A file of an unknown language gets the rules of all of them.
nonisolated struct DeclarationRules {
    enum Kind { case type, function, variable, enumCase }

    /// Where a declaration must be to count.
    enum Container {
        case anywhere
        /// Not inside a function, where other code cannot use it.
        case shared
        /// Directly inside a type.
        case type
        /// Directly inside an enum.
        case enumeration
        /// In a group like Go's "const (".
        case group
    }

    struct Member {
        var kind: Kind
        var pattern: String
        var container = Container.anywhere
    }

    /// Declarations that other code can use. The first one that fits a line wins.
    private(set) var members: [Member] = []
    /// Declarations of variables in a function, for the lines before their use.
    private(set) var variables: [String] = []
    /// Names that a line gives to the block it opens, like the parameters of a closure.
    private(set) var blocks: [String] = []
    /// Parameters on a line that declares a function.
    private(set) var parameters: [String] = []
    /// Parameters written one per line.
    private(set) var parameterLines: [String] = []
    /// Whether the first assignment declares a variable, for the whole function.
    let declaresByAssignment: Bool

    /// Extensions of files that can use each other's names.
    private static let families = [
        ["swift", "h", "m", "mm"], ["h", "hpp", "hh", "m", "mm", "c", "cc", "cpp", "cxx", "metal", "ino"],
        ["js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts", "vue", "svelte"], ["kt", "kts", "java", "scala", "groovy"],
        ["py", "pyi"], ["ex", "exs"], ["rb", "rake"], ["sh", "bash", "zsh"],
    ]

    static func relatedExtensions(to name: String) -> [String] {
        let own = (name as NSString).pathExtension.lowercased()
        guard !own.isEmpty else { return [] }
        let related = families.filter { $0.contains(own) }.flatMap(\.self)
        return related.isEmpty ? [own] : Set(related).sorted()
    }

    static let functionKeyword = #"\b(?:func|init|subscript|def|defp|function|fn|fun|sub|constructor)\b"#

    private static let c: Set = ["c", "cc", "cpp", "cxx", "h", "hh", "hpp", "m", "mm", "metal", "ino"]
    private static let script: Set = ["js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts", "vue", "svelte"]
    /// Languages that write a type before a name.
    private static let typed: Set = c.union(["java", "groovy", "cs", "dart", "php", "glsl", "hlsl", "proto"])
    static func writesTypeFirst(_ fileExtension: String) -> Bool { typed.contains(fileExtension.lowercased()) }

    private static let assigned: Set = [
        "py", "pyi", "gd", "rb", "rake", "lua", "php", "sh", "bash", "zsh", "r", "jl", "ex", "exs", "pl", "nim", "mk", "tf", "toml",
    ]
    private static let other: Set = ["go", "rs", "kt", "kts", "scala", "zig"]

    init(fileName: String, name: String) {
        let ext = (fileName as NSString).pathExtension.lowercased(), n = NSRegularExpression.escapedPattern(for: name)
        guard ext != "swift" else {
            declaresByAssignment = false
            addSwift(n)
            return
        }
        let isKnown = Self.typed.union(Self.script).union(Self.assigned).union(Self.other).contains(ext)
        let isC = !isKnown || Self.c.contains(ext), isTyped = !isKnown || Self.typed.contains(ext)
        let isScript = !isKnown || Self.script.contains(ext), isGo = !isKnown || ext == "go"
        declaresByAssignment = !isKnown || Self.assigned.contains(ext)

        // Types and functions
        let typeWords = "class|struct|enum|union|interface|trait|record|mixin|namespace"
            + (isTyped && isKnown ? "" : "|object|type|module|mod|protocol|typealias|newtype|class_name|defmodule|defprotocol")
        // In C, "struct name" is also how a type is used.
        let typeEnd = isTyped && isKnown ? #"(?=\s*(?:$|[{:;<(]|(?:extends|implements|final|with|where|on)\b))"# : ""
        add(.type, #"(?<![\w.])@?(?:\#(typeWords))\s+(?:class\s+|struct\s+)?(?:\w+(?:\.|::))*(\#(n))\b\#(typeEnd)"#)
        if isC {
            add(.type, #"^\s*typedef\b.*?\b(\#(n))\s*(?:\)\s*\(.*)?;"#)
            add(.type, #"^\}\s*\*?(\#(n))\s*;"#)
            add(.type, #"^\s*@protocol\s+(\#(n))\b(?!\s*[,;])"#)
            add(.variable, #"^\s*#\s*define\s+(\#(n))\b"#)
            add(.function, #"^\s*[-+]\s*\([^)]*\)\s*(\#(n))\b"#)
        }
        add(.function, #"\b(?:func|def|defp|defmacro|function|fn|fun|sub|macro_rules!)(?:\s*\*\s*|\s+)(?:<[^>]*>\s*)?(?:\([^)]*\)\s*)?"#
            + #"(?:[\w<>?]+[.:])?(\#(n))\b"#)
        if isScript {
            let words = #"(?:(?:export|default|async|static|get|set|public|private|protected|override|abstract|readonly|declare)\s+)*"#
            add(.function, #"\b(?:const|let|var)\s+(\#(n))\s*(?::[^=]+)?=\s*(?:async\s*)?"#
                + #"(?:function\b|\([^()]*(?:\([^()]*\)[^()]*)*\)\s*(?::[^=]+)?=>|\w+\s*=>|\(\s*$)"#, in: .shared)
            add(.function, #"^\s*\#(words)[*#]?\s*(\#(n))\s*(?:<[^()]*>)?\((?:[^()]|\([^()]*\))*\)\s*(?::[^{]*)?\{"#)
            add(.function, #"^\s*\#(words)[*#]?\s*(\#(n))\s*\??(?:<[^()]*>)?\("#, in: .type)
        }
        if !isKnown || ["sh", "bash", "zsh"].contains(ext) { add(.function, #"^\s*(\#(n))\s*\(\)"#) }
        if isGo { add(.function, #"^\s+(\#(n))\("#, in: .type) }

        let notATypeWords = "return|else|new|throw|throws|delete|goto|case|await|yield|using|import|package|typedef|in|is|as|not|and|or|"
            + "if|while|for|switch|do|try|break|continue|echo|print|include|require|use|from|export|extends|implements|class|"
            + "interface|namespace|trait|def|end|let|var|val|function|func|fn|fun"
        let type = #"(?!(?:\#(notATypeWords))\b)(?:@?[A-Za-z_]\w*\s+)*?[A-Za-z_]\w*(?:(?:::|\.)\w+)*(?:<[^;()=]*>)?"#
            + #"(?:\[[\],\s]*\])*\??(?:\s+[*&]+|[*&]+\s+|\s+)"#
        let typedVariable = [
            #"^\s*(?:@property\s*(?:\([^)]*\)\s*)?)?\#(type)\$?(\#(n))\s*(?:\[[^\]]*\]\s*)*(?:=(?!=)|[;,{])"#,
            #"^\s*\#(type)\w+(?:\s*=[^,;(]*)?\s*,(?:[^;(]*,)?\s*\*?(\#(n))\s*(?:=(?!=)|[;,])"#,
        ]
        if isTyped {
            add(.function, #"^\s*\#(type)(?:\w+::)*~?(\#(n))\s*(?:<[^()]*>)?\("#)
            add(.function, #"^\s*(?:(?:public|private|protected|internal|explicit|inline)\s+)*(\#(n))\s*\("#, in: .type)
            add(.function, #"^(?:\w+::)+~?(\#(n))\s*\(.*[^;\s]\s*$"#)
        }

        // Variables
        let variableWords = isTyped && isKnown ? "let|var|val" : "let|var|val|const|static|signal"
        add(.variable, #"\b(?:\#(variableWords))\s+(?:mut\s+)?(\#(n))\b"#, in: .shared)
        if isTyped { typedVariable.forEach { add(.variable, $0, in: .shared) } }
        if isGo {
            add(.variable, #"^\s+(\#(n))\s+[\w*\[\].]"#, in: .type)
            add(.variable, #"^\s+(\#(n))\b\s*(?:[\w*\[\].]+\s*)?(?:=|$)"#, in: .group)
            add(.type, #"^\s+(\#(n))\s+(?:struct|interface)\b"#, in: .group)
        }
        if ["rb", "rake"].contains(ext) || !isKnown { add(.variable, #"\battr_\w+\b.*:(\#(n))\b"#) }
        add(.enumCase, #"^\s*(?:case\s+)?(\#(n))\b\s*(?:[,=({:]|$)"#, in: .enumeration)
        add(.enumCase, #"\benum\b[^{]*\{[^}]*?\b(\#(n))\b"#)
        if !isTyped || !isKnown {
            add(.variable, #"^\s*(?:(?:pub(?:\([^)]*\))?|public|private|protected|readonly|static|declare|override|abstract)\s+)*"#
                + #"#?(\#(n))\s*[?!]?\s*(?::(?!:)|=(?!=)|[;,]|$)"#, in: .type)
        }
        if declaresByAssignment {
            add(.variable, #"^\s*(?:self\.|@{1,2}|\$this->)(\#(n))\s*(?::[^=]+)?=(?![=~>])"#)
            add(.variable, #"^\s*(?:(?:export|local|readonly|our|my|declare)\s+(?:-\w+\s+)*)?\$?(\#(n))\s*(?::[^=]+)?[:?+]?=(?![=~>])"#,
                in: ["sh", "bash", "zsh"].contains(ext) ? .anywhere : .shared)
        }

        variables = [
            #"\b(?:let|var|val|const|auto)\s+(?:mut\s+)?(\#(n))\b"#,
            #"\b(?:let|var|val|const|auto)\s*(?:mut\s+)?[({\[][^=]*?\b(\#(n))\b[^=]*[)}\]]\s*(?::[^=]*)?=(?!=)"#,
            #"\b(?:let|var|val|const)\s[^(]*,\s*(\#(n))\s*(?::[^=]*)?=(?!=)"#,
        ]
        if ext == "rs" { variables.append(#"\blet\s+[^=:]*?\b(\#(n))\b[^=]*=(?!=)"#) }
        if isGo { variables.append(#"^\s*(?:(?:if|for|switch|case)\s+)?(?:\w+\s*,\s*)*(\#(n))\s*(?:,\s*\w+\s*)*:="#) }
        if isTyped { variables += typedVariable }

        blocks = [
            #"\bfor\s*\(?[^{]*?\b(\#(n))\b[^{]*?\s(?:in|of)\s"#,
            #"[(,{\[]\s*(?:\.\.\.)?(\#(n))\b[^()]*\)\s*(?::[^=]*)?=>"#,
            #"(?<![\w.])(\#(n))\s*=>"#,
        ]
        if ext == "rs" { blocks.append(#"\|[^|]*?\b(\#(n))\b[^|]*\|"#) }
        if ["kt", "kts", "java", "groovy"].contains(ext) { blocks.append(#"(?:^|[{(,=])\s*(\#(n))\s*(?:,[^-{}]*)?\)?\s*->"#) }
        // These languages declare functions without a keyword, so any line that opens a block may have parameters.
        if isTyped { blocks.append(#"[(,]\s*\#(type)\$?(\#(n))\s*(?:\[[^\]]*\]\s*)?(?:=(?!=)|[,):;]|$)"#) }
        if isScript {
            blocks.append(#"^\s*(?!\s|(?:if|while|for|switch|else|return)\b)[\w\s#*]+\([^()]*?(?<![\w.:])(\#(n))\b[^()]*\)\s*(?::[^{]*)?\{\s*$"#)
            blocks.append(#"[(,]\s*(?:\w+\s+)*(\#(n))\s*\??\s*:.*(?:=>|\{\s*$)"#)
        }

        let end = #"\s*(?:[,)=:?}\]]|$|\s[\w*\[.])"#
        parameters = [#"\#(Self.functionKeyword).*?[(,{\[]\s*(?:mut\s+|&|\.\.\.|\*{1,2})*(\#(n))\b\#(end)"#]
        if isTyped { parameters.append(#"[(,]\s*(?:[\w?|\\]+\s+)?&?(?:\.\.\.)?\$(\#(n))\b"#) }
        parameterLines = [#"^\s*(?:(?:mut|val|var|public|private|protected|readonly)\s+)*(?:\.\.\.|\*{1,2}|\$)?(\#(n))\b\#(end)"#]
        // Destructured names, like the second one in "size, color: tint,".
        if isScript { parameterLines.append(#"(?:^|,)\s*(?:\.\.\.)?(?:\w+\s*:\s*)?(\#(n))\s*(?:[,=]|$)"#) }
        if isTyped { parameterLines.append(#"^\s*\#(type)\$?(\#(n))\s*(?:\[[^\]]*\]\s*)?(?:[=,)]|$)"#) }
    }

    private mutating func addSwift(_ n: String) {
        add(.type, #"\b(?:class|struct|enum|protocol|actor|typealias|associatedtype|macro)\s+(\#(n))\b"#)
        add(.function, #"\bfunc\s+(\#(n))\b"#)
        add(.variable, #"\b(?:var|let)\s+(\#(n))\b"#, in: .shared)
        add(.enumCase, #"\bcase\s+[^:]*?(?<![.\w])(\#(n))\b"#, in: .enumeration)
        // For what a bridging header declares.
        add(.type, #"^\s*@(?:interface|protocol)\s+(\#(n))\b(?!\s*[,;])"#)
        add(.function, #"^\s*[-+]\s*\([^)]*\)\s*(\#(n))\b"#)
        variables = [
            #"\b(?:let|var)\s+(\#(n))\b"#,
            // Also "let .busy(count, total)".
            #"\b(?:let|var)\s*(?:\s[\w.]+)?\([^)=]*\b(\#(n))\b[^)=]*\)"#,
            #"\b(?:let|var)\s[^(]*,\s*(\#(n))\s*(?::[^=]*)?=(?!=)"#,
        ]
        blocks = [
            #"\bfor\s+[^{]*?\b(\#(n))\b[^{]*?\sin\s"#,
            #"\{\s*(?:\[[^\]]*\]\s*)?\(?(?:[^{}()=]*[,\s(])?(\#(n))\b[^{}=]*\sin(?:\s|$)"#,
        ]
        parameters = [#"(?:^|[(,])\s*(?:[A-Za-z_]\w*\s+)?(\#(n))\s*:"#]
        parameterLines = parameters
    }

    private mutating func add(_ kind: Kind, _ pattern: String, in container: Container = .anywhere) {
        members.append(Member(kind: kind, pattern: pattern, container: container))
    }
}
