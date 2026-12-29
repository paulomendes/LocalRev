import AppKit

/// The colors and fonts of the code, taken from Xcode.
struct Theme: Equatable {
    var name: String
    var isDark: Bool
    var background: NSColor
    var selection: NSColor
    var colors: [SyntaxToken: NSColor]
    var font: NSFont
    var boldFont: NSFont
    var docCommentFont: NSFont
    var lineHeight: CGFloat

    func color(_ token: SyntaxToken) -> NSColor { colors[token] ?? colors[.plain] ?? .textColor }

    func font(_ token: SyntaxToken) -> NSFont {
        switch token {
        case .keyword: boldFont
        case .docComment: docCommentFont
        default: font
        }
    }

    /// The same theme with its text larger or smaller by a number of points.
    func resized(by change: Double) -> Theme {
        guard change != 0 else { return self }
        func resized(_ font: NSFont) -> NSFont { font.withSize(max(font.pointSize + change, 6)) }
        var theme = self
        theme.setFonts(regular: resized(font), bold: resized(boldFont), doc: resized(docCommentFont))
        return theme
    }

    var lineNumber: NSColor { color(.plain).withAlphaComponent(0.4) }
}

extension Theme {
    private static let xcode = "com.apple.dt.Xcode"
    /// The setting's value for following Xcode, as opposed to the name of a theme file.
    static let matchXcode = ""

    static func current(choice: String, appearance: NSAppearance) -> Theme {
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let defaults = UserDefaults(suiteName: xcode)
        defaults?.synchronize()
        if choice != matchXcode, let file = files()[choice], let theme = Theme(file: file, name: choice) { return theme }

        // Xcode 27 keeps its fonts apart from its colors and no longer reads the theme files,
        // although it leaves the name of the last one in its settings.
        if let recipe = defaults?.data(forKey: "DVTWorkspaceGlobalFontRecipe") {
            let fonts = FontRecipe(recipe, isDark: isDark)
            if isDark { return xcode27Dark(fonts) }
            if let file = files()["Default (Light)"], var theme = Theme(file: file, name: "Xcode") {
                theme.setFonts(regular: fonts.font, bold: nil, doc: fonts.usesProse ? fonts.prose : nil)
                return theme
            }
        }
        let key = isDark ? "XCFontAndColorCurrentDarkTheme" : "XCFontAndColorCurrentTheme"
        let name = (defaults?.string(forKey: key) as NSString?)?.deletingPathExtension
        if let name, let file = files()[name], let theme = Theme(file: file, name: name) { return theme }
        return xcode27Dark(FontRecipe(Data(), isDark: true))
    }

    /// Theme files by name. The user's own come before the ones in Xcode.
    static func files() -> [String: URL] {
        let folders = [
            "/Applications/Xcode.app/Contents/SharedFrameworks/DVTUserInterfaceKit.framework/Versions/A/Resources/FontAndColorThemes",
            URL.libraryDirectory.appending(path: "Developer/Xcode/UserData/FontAndColorThemes").path,
        ]
        var result: [String: URL] = [:]
        for folder in folders {
            let urls = (try? FileManager.default.contentsOfDirectory(at: URL(filePath: folder), includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension == "xccolortheme" {
                result[url.deletingPathExtension().lastPathComponent] = url
            }
        }
        return result
    }

    init?(file: URL, name: String) {
        guard let data = try? Data(contentsOf: file),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let syntax = plist["DVTSourceTextSyntaxColors"] as? [String: String] else { return nil }

        func color(_ text: String?) -> NSColor? {
            let parts = (text ?? "").split(separator: " ").compactMap { Double($0) }
            guard parts.count >= 3 else { return nil }
            return NSColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: parts.count > 3 ? parts[3] : 1)
        }
        func font(_ token: SyntaxToken) -> NSFont? {
            let fonts = plist["DVTSourceTextSyntaxFonts"] as? [String: String]
            guard let parts = fonts?["xcode.syntax.\(token.rawValue)"]?.components(separatedBy: " - "),
                  parts.count == 2, let size = Double(parts[1]) else { return nil }
            return NSFont(name: parts[0], size: size)
        }

        self.name = name
        background = color(plist["DVTSourceTextBackground"] as? String) ?? .textBackgroundColor
        selection = color(plist["DVTSourceTextSelectionColor"] as? String) ?? .selectedTextBackgroundColor
        colors = [:]
        for token in SyntaxToken.allCases { colors[token] = color(syntax["xcode.syntax.\(token.rawValue)"]) }
        let rgb = background.usingColorSpace(.sRGB)
        isDark = (rgb?.brightnessComponent ?? 0) < 0.5
        self.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        boldFont = self.font
        docCommentFont = self.font
        lineHeight = 0
        setFonts(regular: font(.plain) ?? self.font, bold: font(.keyword), doc: font(.docComment))
    }

    fileprivate mutating func setFonts(regular: NSFont, bold: NSFont?, doc: NSFont?) {
        font = regular
        boldFont = bold ?? NSFontManager.shared.convert(regular, toHaveTrait: .boldFontMask)
        docCommentFont = doc ?? regular
        lineHeight = ((regular.ascender - regular.descender + regular.leading) * 1.15).rounded()
    }

    /// Xcode 27 computes its colors from a recipe that no file holds, so these were measured on screen.
    private static func xcode27Dark(_ fonts: FontRecipe) -> Theme {
        func rgb(_ hex: Int) -> NSColor {
            NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
        }
        var theme = Theme(
            name: "Xcode", isDark: true, background: rgb(0x272726), selection: rgb(0x4A5468),
            colors: [
                .plain: .white, .keyword: rgb(0xFC82B3), .string: rgb(0xFB8C7A), .character: rgb(0xEBA801),
                .number: rgb(0xEBA801), .comment: rgb(0xAAB3CD), .docComment: rgb(0xAAB3CD),
                .attribute: rgb(0xFC82B3), .preprocessor: rgb(0xFC82B3),
                .typeDeclaration: rgb(0x39CAFA), .otherDeclaration: rgb(0x2AA6C1),
                .projectType: rgb(0x2AD9B3), .systemType: rgb(0xD896FF),
                .projectFunction: rgb(0x22AC9C), .projectVariable: rgb(0x22AC9C), .systemFunction: rgb(0xD852E6),
            ],
            font: fonts.font, boldFont: fonts.font, docCommentFont: fonts.font, lineHeight: 0)
        theme.setFonts(regular: fonts.font, bold: nil, doc: fonts.usesProse ? fonts.prose : nil)
        return theme
    }
}

/// The part of Xcode 27's font settings that the code uses.
private struct FontRecipe {
    var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    var usesProse = true
    var prose: NSFont { .systemFont(ofSize: font.pointSize, weight: .medium) }

    init(_ data: Data, isDark: Bool) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        usesProse = json["usesProseFontForDocumentationComments"] as? Bool ?? true
        if let found = Self.search(json["fonts"], for: isDark ? "dark" : "light"),
           let size = found["size"] as? Double {
            let name = (found["variant"] as? [String: Any])?["identifier"] as? String
            font = name.flatMap { NSFont(name: $0, size: size) } ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        }
    }

    /// Finds the font for an appearance without depending on how deep Xcode nests it.
    private static func search(_ value: Any?, for key: String) -> [String: Any]? {
        if let object = value as? [String: Any] {
            if let match = object[key] as? [String: Any], match["size"] != nil { return match }
            return object.values.lazy.compactMap { search($0, for: key) }.first
        }
        return (value as? [Any])?.lazy.compactMap { search($0, for: key) }.first
    }
}
