import SwiftUI

struct ReviewView: View {
    var model: ReviewModel
    @AppStorage(Preferences.theme) private var themeChoice = Theme.matchXcode
    @AppStorage(Preferences.changeColors) private var changeColors = ChangeColors.xcode
    @AppStorage(Preferences.fontSizeChange) private var fontSizeChange = 0.0
    @State private var theme = Theme.current(choice: Theme.matchXcode, appearance: NSApp.effectiveAppearance)
    @State private var columns = NavigationSplitViewVisibility.automatic
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar(model: model).navigationSplitViewColumnWidth(min: 200, ideal: 280, max: 500)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: theme.background))
        }
        .navigationTitle(model.name)
        .navigationSubtitle(model.branch)
        .toolbar { toolbar }
        .onChange(of: themeChoice, initial: true) { loadTheme() }
        .onChange(of: colorScheme) { loadTheme() }
        .onChange(of: model.search.allFieldRequests) { columns = .all }
        // Xcode's settings may have changed while the user was there.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in loadTheme() }
    }

    private func loadTheme() { theme = Theme.current(choice: themeChoice, appearance: NSApp.effectiveAppearance) }

    @ViewBuilder private var detail: some View {
        if !model.files.isEmpty {
            VStack(spacing: 0) {
                TabStrip(model: model)
                Divider()
                switch model.tab {
                case .all: allFiles
                case .file: file
                }
            }
        } else if model.isLoading {
            ProgressView()
        } else {
            noChanges
        }
    }

    private var noChanges: some View {
        ContentUnavailableView("No Changes", systemImage: "checkmark.circle", description: Text(model.scope.title))
    }

    @ViewBuilder private var allFiles: some View {
        let content = AllFilesView.Content(model, theme: theme.resized(by: fontSizeChange), changeColors: changeColors)
        if content.files.isEmpty {
            noChanges.frame(maxHeight: .infinity)
        } else {
            AllFilesView(model: model, content: content)
        }
    }

    @ViewBuilder private var file: some View {
        if let diff = model.diff {
            let path = diff.file.path
            HStack {
                Text(path)
                    .opensInEditor(model, path: path)
                if diff.file.oldPath != path { Text("was \(diff.file.oldPath)").foregroundStyle(.secondary) }
                Spacer()
                if model.isInChange(path) {
                    Picker("Show", selection: Binding { model.showsWholeFile(path) } set: { model.setShowsWholeFile($0, path) }) {
                        Text("Changes").tag(false)
                        Text("Whole File").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .help("Show only the changes, or the whole file (⇧⌘E)")
                }
                if diff.file.fingerprint != nil {
                    ViewedBox(model: model, file: diff.file)
                }
            }
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(.bar)
            Divider()
            if let notice = diff.notice {
                ContentUnavailableView(diff.file.name, systemImage: "doc", description: Text(notice))
                    .frame(maxHeight: .infinity)
            } else {
                if model.search.isFindingInFile {
                    FindBar(search: model.search)
                    Divider()
                }
                DiffView(model: model, diff: diff, foldsUnchangedLines: !model.showsWholeFile(path),
                         unfolded: model.unfolded[path] ?? [], theme: theme.resized(by: fontSizeChange), changeColors: changeColors,
                         searchTerm: model.search.highlightedTerm,
                         currentMatch: model.search.currentMatch(in: path))
                    .onChange(of: ColorRequest(id: diff.id, version: model.symbolsVersion), initial: true) { model.color([path]) }
            }
        } else {
            ProgressView().frame(maxHeight: .infinity)
        }
    }

    private struct ColorRequest: Equatable {
        var id: UUID
        var version: Int
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Menu(model.scope.title, systemImage: "arrow.triangle.branch") {
                Picker("Compare", selection: Binding { model.scope } set: { model.select($0) }) {
                    ForEach(model.scopes, id: \.self) { Text($0.title) }
                }
                .pickerStyle(.inline)
            }
            .labelStyle(.titleAndIcon)
            .help("What the working copy is compared with")
        }
        ToolbarItemGroup {
            Button("Previous Change", systemImage: "chevron.up") { model.moveToChange?(-1) }
            Button("Next Change", systemImage: "chevron.down") { model.moveToChange?(1) }
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            HStack(spacing: 6) {
                Circle().fill(model.connection.color).frame(width: 8, height: 8)
                Text(model.connection.title).font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .help(model.connection.explanation)
        }
        ToolbarItem(placement: .primaryAction) {
            let count = model.bankedComments.count
            Button { model.sendBanked() } label: {
                Text(count == 0 ? "Send to Claude Code" : "Send to Claude Code (\(count))")
                    .foregroundStyle(count == 0 || model.connection == .none ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.borderedProminent)
            // Not the accent color, which can be too light for the text.
            .tint(.blue)
            .disabled(count == 0 || model.connection == .none)
            .help(model.connection == .none ? model.connection.explanation : "Send every banked comment")
        }
    }
}

private struct Sidebar: View {
    var model: ReviewModel
    @State private var filter = ""

    private var folders: [(name: String, files: [ChangedFile])] {
        let files = model.files.filter { filter.isEmpty || $0.path.localizedCaseInsensitiveContains(filter) }
        return Dictionary(grouping: files, by: \.folder).map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
    }

    var body: some View {
        Group {
            if model.search.isSearchingAll { SearchResultsList(model: model) } else { fileList }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if model.reviewedCount > 0 { reviewProgress }
                if !model.review.comments.isEmpty { CommentList(model: model) }
            }
        }
    }

    private var reviewProgress: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Text("\(model.reviewedCount) of \(model.reviewableCount) viewed")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("Clear All") { model.clearReviewed() }
                    .buttonStyle(.link).font(.caption)
                    .help("Mark every file of this comparison as not viewed")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }

    private var fileList: some View {
        List(selection: Binding { model.selectedPath } set: { if let path = $0 { model.choose(path) } }) {
            ForEach(folders, id: \.name) { folder in
                Section(folder.name.isEmpty ? model.name : folder.name) {
                    ForEach(folder.files) { FileRow(model: model, file: $0, commentCount: model.comments(in: $0.path).count) }
                }
            }
        }
        .contextMenu(forSelectionType: String.self, menu: { _ in }, primaryAction: { $0.first.map(model.openTab) })
        .searchable(text: $filter, placement: .sidebar, prompt: "Filter files")
    }
}

/// The checkbox with its title and a frame, for the bars above the code.
struct ViewedBox: View {
    var model: ReviewModel
    var file: ChangedFile

    var body: some View {
        ViewedCheckbox(model: model, file: file, shortcut: " (⇧⌘R)")
            .foregroundStyle(model.isReviewed(file) ? AnyShapeStyle(.blue) : AnyShapeStyle(.primary))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
    }
}

/// Like the one on GitHub. A file that changes loses its check mark.
private struct ViewedCheckbox: View {
    var model: ReviewModel
    var file: ChangedFile
    var shortcut = ""

    var body: some View {
        let isViewed = model.isReviewed(file)
        Toggle("Viewed", isOn: Binding { model.isReviewed(file) } set: { model.setReviewed($0, file) })
            .toggleStyle(.checkbox)
            .tint(.blue)
            .help((isViewed ? "Mark as not viewed" : "Mark as viewed") + shortcut)
    }
}

private struct FileRow: View {
    var model: ReviewModel
    var file: ChangedFile
    var commentCount: Int
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let isReviewed = model.isReviewed(file)
        HStack(spacing: 6) {
            Text(file.status.rawValue)
                .font(.callout.weight(.bold).monospaced())
                .foregroundStyle(tint(color))
                .frame(width: 14)
            Text(file.name)
                .strikethrough(isReviewed)
                .foregroundStyle(isReviewed ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if commentCount > 0 {
                Label("\(commentCount)", systemImage: "text.bubble").font(.caption).foregroundStyle(.secondary)
            }
            ChangeCounts(file: file, tint: tint)
            if file.fingerprint != nil {
                ViewedCheckbox(model: model, file: file).labelsHidden().controlSize(.small)
            }
        }
        .opensInEditor(model, path: file.path) {
            Button("Open in Tab") { model.openTab(file.path) }
            if file.fingerprint != nil {
                Button(isReviewed ? "Mark as Not Viewed" : "Mark as Viewed") { model.setReviewed(!isReviewed, file) }
            }
        }
    }

    /// On the selected row, colors would not stand out from the accent color behind them.
    private func tint(_ color: Color) -> Color { prominence == .increased ? .primary : color }

    private var color: Color {
        switch file.status {
        case .added: .green
        case .modified: .blue
        case .deleted: .red
        case .renamed: .purple
        case .unchanged: .secondary
        }
    }
}

/// Every comment of the review by number, whatever file it is in.
private struct CommentList: View {
    var model: ReviewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack {
                Text("Comments").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if model.review.comments.contains(where: { $0.status == .answered }) {
                    Button("Clear Answered") { model.removeAnswered() }.buttonStyle(.link).font(.caption)
                }
            }
            .padding(.horizontal, 12)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.review.comments) { comment in
                        Button { model.show(comment) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                NumberBadge(number: comment.number, status: comment.status)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(comment.thread.first?.text ?? "").lineLimit(1)
                                    Text(comment.fileLabel)
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 4)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .opensInEditor(model, path: comment.path, line: comment.side == .new ? comment.line : nil)
                        .help(comment.status.title)
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 8)
        .background(.bar)
    }
}
