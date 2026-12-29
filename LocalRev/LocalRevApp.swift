import SwiftUI
import UniformTypeIdentifiers

enum Preferences {
    static let theme = "theme"
    static let changeColors = "changeColors"
    /// The path of an app, or one of the constants in `Editor`.
    static let editor = "editor"
    static let editorCommand = "editorCommand"
    static let recents = "recentRepositories"
    /// Points added to the font size of the theme.
    static let fontSizeChange = "fontSizeChange"

    static func changeFontSize(by step: Double) {
        let change = UserDefaults.standard.double(forKey: fontSizeChange) + step
        UserDefaults.standard.set(min(max(change, -6), 30), forKey: fontSizeChange)
    }
}

struct LocalRevApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        // The windows belong to the delegate, because Claude Code opens them from outside any view.
        Settings { SettingsView() }
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("Open Repository…") { delegate.chooseRepository() }.keyboardShortcut("o")
                }
                CommandGroup(replacing: .saveItem) {
                    Button("Close Tab") { delegate.closeTabOrWindow() }.keyboardShortcut("w")
                    Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                        .keyboardShortcut("w", modifiers: [.command, .shift])
                }
                CommandGroup(after: .pasteboard) {
                    Divider()
                    Button("Find") { delegate.activeModel?.search.openField() }.keyboardShortcut("f")
                    Button("Find in All Changed Files") { delegate.activeModel?.search.openAllField() }
                        .keyboardShortcut("f", modifiers: [.command, .shift])
                    Button("Find Next") { delegate.activeModel?.search.step(1) }.keyboardShortcut("g")
                    Button("Find Previous") { delegate.activeModel?.search.step(-1) }
                        .keyboardShortcut("g", modifiers: [.command, .shift])
                }
                CommandGroup(before: .toolbar) {
                    Button("Increase Font Size") { Preferences.changeFontSize(by: 1) }.keyboardShortcut("+")
                    Button("Decrease Font Size") { Preferences.changeFontSize(by: -1) }.keyboardShortcut("-")
                    Button("Reset Font Size") { UserDefaults.standard.set(0.0, forKey: Preferences.fontSizeChange) }
                        .keyboardShortcut("0")
                    Divider()
                    Button("All Files") { delegate.activeModel?.activate(.all) }.keyboardShortcut("1")
                    Button("Next Tab") { delegate.activeModel?.moveToTab(1) }
                        .keyboardShortcut("]", modifiers: [.command, .shift])
                    Button("Previous Tab") { delegate.activeModel?.moveToTab(-1) }
                        .keyboardShortcut("[", modifiers: [.command, .shift])
                    Button("Show Whole File or Only Its Changes") { delegate.activeModel?.toggleWholeFile() }
                        .keyboardShortcut("e", modifiers: [.command, .shift])
                    Divider()
                    Button("Expand All Files") { delegate.activeModel?.setAllCollapsed(false) }
                    Button("Collapse All Files") { delegate.activeModel?.setAllCollapsed(true) }
                    Divider()
                }
                CommandMenu("Review") {
                    Button("Next Change") { delegate.activeModel?.moveToChange?(1) }
                        .keyboardShortcut(.downArrow, modifiers: [.control, .command])
                    Button("Previous Change") { delegate.activeModel?.moveToChange?(-1) }
                        .keyboardShortcut(.upArrow, modifiers: [.control, .command])
                    Button("Next File") { delegate.activeModel?.moveToFile(1) }
                        .keyboardShortcut(.downArrow, modifiers: [.option, .command])
                    Button("Previous File") { delegate.activeModel?.moveToFile(-1) }
                        .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                    Divider()
                    Button("Mark File as Viewed or Not Viewed") { delegate.activeModel?.toggleOpenFileReviewed() }
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                    Button("Clear Viewed Marks of All Comparisons") { delegate.activeModel?.clearReviewedInAllComparisons() }
                    Divider()
                    Button("Go Back") { delegate.activeModel?.goBack() }
                        .keyboardShortcut(.leftArrow, modifiers: [.control, .command])
                    Button("Go Forward") { delegate.activeModel?.goForward() }
                        .keyboardShortcut(.rightArrow, modifiers: [.control, .command])
                    Divider()
                    Button("Refresh") { delegate.activeModel?.refresh() }.keyboardShortcut("r")
                    Button("Send Banked Comments") { delegate.sendBanked() }
                        .keyboardShortcut("s", modifiers: [.command, .shift])
                }
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var models: [NSWindow: ReviewModel] = [:]
    private var welcomeWindow: NSWindow?
    private var requestWatcher: FileWatcher?

    var activeModel: ReviewModel? { (NSApp.keyWindow ?? NSApp.mainWindow).flatMap { models[$0] } }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ReviewStore.makeDirectory(ReviewStore.openRequests)
        requestWatcher = FileWatcher(ReviewStore.openRequests.path, latency: 0.02) { [weak self] _ in self?.openRequested() }
        // On many keyboards plus is Shift and =, and people press ⌘= for it.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard modifiers == .command, event.charactersIgnoringModifiers == "=" else { return event }
            Preferences.changeFontSize(by: 1)
            return nil
        }
        if !openRequested() { showWelcome() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) { models.values.forEach { $0.stop() } }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !openRequested(), !hasVisibleWindows { showWelcome() }
        return true
    }

    /// A folder dropped on the app's icon.
    func application(_ application: NSApplication, open urls: [URL]) { urls.forEach { open($0.path) } }

    @discardableResult private func openRequested() -> Bool {
        let roots = ReviewStore.takeOpenRequests()
        roots.forEach { openWindow(root: $0, byClaude: true) }
        return !roots.isEmpty
    }

    // MARK: Windows

    func chooseRepository() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose a git repository to review"
        if panel.runModal() == .OK, let url = panel.url { open(url.path) }
    }

    func open(_ directory: String) {
        if let root = Git.root(of: directory) {
            openWindow(root: root, byClaude: false)
        } else {
            let alert = NSAlert()
            alert.messageText = "“\((directory as NSString).lastPathComponent)” is not in a git repository."
            alert.runModal()
        }
    }

    private func openWindow(root: String, byClaude: Bool) {
        welcomeWindow?.close()
        NSApp.activate()
        if let window = models.first(where: { $0.value.root == root })?.key {
            window.makeKeyAndOrderFront(nil)
            return
        }

        let recents = UserDefaults.standard.stringArray(forKey: Preferences.recents) ?? []
        UserDefaults.standard.set(Array(([root] + recents.filter { $0 != root }).prefix(10)), forKey: Preferences.recents)

        let model = ReviewModel(root: root)
        let window = makeWindow(ReviewView(model: model), style: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        window.toolbarStyle = .unified
        let screen = window.screen ?? NSScreen.main
        if !window.setFrameUsingName("Review") {
            let size = screen?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
            window.setContentSize(CGSize(width: min(size.width * 0.85, 1900), height: size.height * 0.85))
            window.center()
        }
        window.setFrameAutosaveName("Review")
        models[window] = model
        model.start(byClaude: byClaude)
        window.makeKeyAndOrderFront(nil)
    }

    private func showWelcome() {
        let window = welcomeWindow ?? makeWindow(
            WelcomeView(open: { [weak self] in self?.open($0) }, choose: { [weak self] in self?.chooseRepository() }),
            style: [.titled, .closable])
        window.title = "LocalRev"
        welcomeWindow = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func makeWindow(_ view: some View, style: NSWindow.StyleMask) -> NSWindow {
        let controller = NSHostingController(rootView: view)
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentViewController: controller)
        window.styleMask = style
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        models.removeValue(forKey: window)?.stop()
        if window == welcomeWindow { welcomeWindow = nil }
    }

    // MARK: Menu commands

    /// ⌘W closes the tab of a file, and the window when there is none in front.
    func closeTabOrWindow() {
        if let model = activeModel, case .file(let path) = model.tab {
            model.closeTab(path)
        } else {
            NSApp.keyWindow?.performClose(nil)
        }
    }

    func sendBanked() {
        guard let model = activeModel, model.connection != .none else { return NSSound.beep() }
        model.sendBanked()
    }
}

private struct WelcomeView: View {
    var open: (String) -> Void
    var choose: () -> Void

    private var recents: [String] {
        (UserDefaults.standard.stringArray(forKey: Preferences.recents) ?? []).filter { FileManager.default.fileExists(atPath: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Review local changes").font(.title2.weight(.semibold))
                Text("Open a repository here, or run /\(SlashCommand.name) in Claude Code.").foregroundStyle(.secondary)
            }
            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(recents, id: \.self) { path in
                        Button { open(path) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text((path as NSString).lastPathComponent)
                                Text((path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 5)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Button("Open Repository…", action: choose).buttonStyle(.borderedProminent).controlSize(.large)
        }
        .padding(24)
        .frame(width: 420, alignment: .leading)
        .dropDestination(for: URL.self) { urls, _ in
            urls.forEach { open($0.path) }
            return !urls.isEmpty
        }
    }
}

private struct SettingsView: View {
    @AppStorage(Preferences.theme) private var theme = Theme.matchXcode
    @AppStorage(Preferences.changeColors) private var changeColors = ChangeColors.xcode
    @AppStorage(Preferences.editor) private var editor = Editor.automatic
    @AppStorage(Preferences.editorCommand) private var editorCommand = ""
    @State private var installResult: String?

    var body: some View {
        Form {
            Picker("Theme", selection: $theme) {
                Text("Same as Xcode").tag(Theme.matchXcode)
                Divider()
                ForEach(Theme.files().keys.sorted(), id: \.self) { Text($0) }
            }
            Picker("Changes", selection: $changeColors) {
                ForEach(ChangeColors.allCases, id: \.self) { Text($0.title) }
            }
            Picker("Open files in", selection: $editor) {
                let installed = Editor.installed()
                if let first = installed.first { Text(first.name).tag(Editor.automatic) }
                ForEach(installed.dropFirst()) { Text($0.name).tag($0.id) }
                if editor.hasPrefix("/"), !installed.contains(where: { $0.id == editor }) {
                    Text(Editor(url: URL(filePath: editor)).name).tag(editor)
                }
                Divider()
                Text("The default app for each file").tag(installed.isEmpty ? Editor.automatic : Editor.systemDefault)
                Text("A command").tag(Editor.command)
            }
            if editor == Editor.command {
                TextField("Command", text: $editorCommand, prompt: Text("emacsclient -n +{line} {file}"))
            }
            Button("Choose Another App…", action: chooseEditor)
            LabeledContent("Claude Code") {
                VStack(alignment: .leading) {
                    Button("Install /\(SlashCommand.name)") {
                        do {
                            installResult = "Installed in \((try SlashCommand.install().path as NSString).abbreviatingWithTildeInPath)"
                        } catch {
                            installResult = error.localizedDescription
                        }
                    }
                    if let installResult { Text(installResult).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseEditor() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { editor = url.path }
    }
}
