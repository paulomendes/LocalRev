import AppKit

/// The app that opens a file for editing.
struct Editor: Identifiable, Hashable {
    /// Stored settings that are not the path of an app.
    static let automatic = "", systemDefault = "default", command = "command"

    var url: URL
    var id: String { url.path }
    var name: String { FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }

    private static let known = [
        "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "dev.zed.Zed", "dev.zed.Zed-Preview",
        "com.jetbrains.intellij", "com.jetbrains.intellij.ce", "com.jetbrains.WebStorm", "com.jetbrains.PhpStorm",
        "com.jetbrains.pycharm", "com.jetbrains.pycharm.ce", "com.jetbrains.goland", "com.jetbrains.CLion",
        "com.jetbrains.rubymine", "com.jetbrains.rider", "com.jetbrains.rustrover", "com.google.android.studio",
        "com.sublimetext.4", "com.sublimetext.3", "com.panic.Nova", "com.barebones.bbedit", "com.macromates.TextMate",
    ]

    /// The editors on this Mac, the one used unless the user picks another first.
    static func installed() -> [Editor] {
        known.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.map(Editor.init)
    }

    private static func chosen(_ choice: String) -> Editor? {
        if choice == systemDefault || choice == command { return nil }
        if choice != automatic, FileManager.default.fileExists(atPath: choice) { return Editor(url: URL(filePath: choice)) }
        return installed().first
    }

    static func title(for choice: String) -> String { chosen(choice).map { "Open in \($0.name)" } ?? "Open in Editor" }

    /// Opens a file with the editor from the settings, at a 1-based line where the editor can do that.
    static func open(_ path: String, line: Int?, in folder: String) {
        let choice = UserDefaults.standard.string(forKey: Preferences.editor) ?? automatic
        if choice == command {
            let template = UserDefaults.standard.string(forKey: Preferences.editorCommand) ?? ""
            // Through a login shell, so that commands are found where the user's own terminal finds them.
            run(URL(filePath: "/bin/zsh"), ["-lc", shellCommand(template, line: line), "zsh", path], in: folder)
        } else if let editor = chosen(choice) {
            editor.open(path, line: line)
        } else if !NSWorkspace.shared.open(URL(filePath: path)) {
            NSSound.beep()
        }
    }

    /// Turns the user's command into one for a shell that gets the path as its first argument.
    /// The path stays out of the command itself, because a file name can hold anything, even other commands.
    static func shellCommand(_ template: String, line: Int?) -> String {
        var result = "", quote: Character?
        var rest = template.replacingOccurrences(of: "{line}", with: String(line ?? 1))[...]
        while let character = rest.first {
            if rest.hasPrefix("{file}") {
                result += quote == "\"" ? "${1}" : quote == "'" ? "'\"${1}\"'" : "\"${1}\""
                rest = rest.dropFirst(6)
                continue
            }
            if character == "\\", quote != "'" {
                result += rest.prefix(2)
                rest = rest.dropFirst(2)
                continue
            }
            if character == quote { quote = nil } else if quote == nil, character == "\"" || character == "'" { quote = character }
            result.append(character)
            rest = rest.dropFirst()
        }
        return result
    }

    /// The kind of editor is told by what is inside the app, so that forks and other editions work too.
    private func open(_ path: String, line: Int?) {
        let contents = url.appending(path: "Contents"), place = line.map { "\(path):\($0)" } ?? path
        let bundleID = Bundle(url: url)?.bundleIdentifier ?? ""
        func has(_ file: String) -> Bool { FileManager.default.fileExists(atPath: contents.appending(path: file).path) }

        if bundleID == "com.apple.dt.Xcode" {
            Self.run(URL(filePath: "/usr/bin/xed"), (line.map { ["--line", String($0)] } ?? []) + [path])
        } else if let scheme = Self.urlScheme(ofProduct: contents.appending(path: "Resources/app/product.json")),
                  let link = Self.link(scheme: scheme, place: place) {
            // Visual Studio Code and the editors made from it.
            open([link])
        } else if has("SharedSupport/bin/subl") {
            Self.run(contents.appending(path: "SharedSupport/bin/subl"), [place])
        } else if bundleID.hasPrefix("dev.zed."), has("MacOS/cli") {
            Self.run(contents.appending(path: "MacOS/cli"), [place])
        } else if has("Resources/product-info.json") {
            // JetBrains: a second launch hands its arguments to the app that is already running.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.arguments = (line.map { ["--line", String($0)] } ?? []) + [path]
            NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: Self.beepOnError)
        } else {
            open([URL(filePath: path)])
        }
    }

    private func open(_ urls: [URL]) {
        NSWorkspace.shared.open(urls, withApplicationAt: url, configuration: .init(), completionHandler: Self.beepOnError)
    }

    nonisolated private static func beepOnError(_: NSRunningApplication?, error: Error?) { if error != nil { NSSound.beep() } }

    static func link(scheme: String, place: String) -> URL? {
        var characters = CharacterSet.urlPathAllowed
        characters.remove(charactersIn: ";?#%")
        return place.addingPercentEncoding(withAllowedCharacters: characters).flatMap { URL(string: "\(scheme)://file\($0)") }
    }

    private static func urlScheme(ofProduct file: URL) -> String? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["urlProtocol"] as? String
    }

    private static func run(_ executable: URL, _ arguments: [String], in folder: String? = nil) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let folder { process.currentDirectoryURL = URL(filePath: folder) }
        process.terminationHandler = { if $0.terminationStatus != 0 { NSSound.beep() } }
        do { try process.run() } catch { NSSound.beep() }
    }
}
