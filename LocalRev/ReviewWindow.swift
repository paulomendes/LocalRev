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
        if let diff = model.diff {
            if let notice = diff.notice {
                ContentUnavailableView(diff.file.name, systemImage: "doc", description: Text(notice))
            } else {
                VStack(spacing: 0) {
                    HStack {
                        if model.canGoBack || model.canGoForward {
                            Group {
                                Button("Go Back", systemImage: "chevron.left") { model.goBack() }
                                    .disabled(!model.canGoBack)
                                    .help("Back to where you were (⌃⌘←)")
                                Button("Go Forward", systemImage: "chevron.right") { model.goForward() }
                                    .disabled(!model.canGoForward)
                                    .help("Forward (⌃⌘→)")
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                        }
                        Text(diff.file.path)
                            .opensInEditor(model, path: diff.file.path)
                        if diff.file.oldPath != diff.file.path { Text("was \(diff.file.oldPath)").foregroundStyle(.secondary) }
                        Spacer()
                        Text(model.scope.title).foregroundStyle(.secondary)
                        if diff.file.fingerprint != nil {
                            ReviewedButton(model: model, file: diff.file, shortcut: " (⇧⌘R)").labelStyle(.titleAndIcon)
                        }
                    }
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(.bar)
                    Divider()
                    if model.search.isFindingInFile {
                        FindBar(search: model.search)
                        Divider()
                    }
                    DiffView(model: model, diff: diff, theme: theme.resized(by: fontSizeChange), changeColors: changeColors,
                             searchTerm: model.search.highlightedTerm,
                             currentMatch: model.search.currentMatch(in: diff.file.path))
                }
            }
        } else if model.isLoading || !model.files.isEmpty {
            ProgressView()
        } else {
            ContentUnavailableView("No Changes", systemImage: "checkmark.circle", description: Text(model.scope.title))
        }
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
                Text("\(model.reviewedCount) of \(model.reviewableCount) reviewed")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("Clear All") { model.clearReviewed() }
                    .buttonStyle(.link).font(.caption)
                    .help("Mark every file as not reviewed")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }

    private var fileList: some View {
        List(selection: Binding { model.selectedPath } set: { if let path = $0 { model.selectedPath = path } }) {
            ForEach(folders, id: \.name) { folder in
                Section(folder.name.isEmpty ? model.name : folder.name) {
                    ForEach(folder.files) { FileRow(model: model, file: $0, commentCount: model.comments(in: $0.path).count) }
                }
            }
        }
        .searchable(text: $filter, placement: .sidebar, prompt: "Filter files")
    }
}

/// An eye that is filled once the file is reviewed.
private struct ReviewedButton: View {
    var model: ReviewModel
    var file: ChangedFile
    var shortcut = ""

    var body: some View {
        let isReviewed = model.isReviewed(file)
        Button(isReviewed ? "Reviewed" : "Mark as Reviewed", systemImage: isReviewed ? "eye.fill" : "eye") {
            model.setReviewed(!isReviewed, file)
        }
        .buttonStyle(.borderless)
        .help((isReviewed ? "Mark as not reviewed" : "Mark as reviewed") + shortcut)
    }
}

private struct FileRow: View {
    var model: ReviewModel
    var file: ChangedFile
    var commentCount: Int
    @Environment(\.backgroundProminence) private var prominence
    @State private var isHovered = false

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
            if file.additions > 0 { Text("+\(file.additions)").foregroundStyle(tint(.green)).font(.caption.monospacedDigit()) }
            if file.deletions > 0 { Text("−\(file.deletions)").foregroundStyle(tint(.red)).font(.caption.monospacedDigit()) }
            if file.fingerprint != nil {
                ReviewedButton(model: model, file: file)
                    .labelStyle(.iconOnly)
                    .font(.caption)
                    // Always takes its place, so that the numbers do not move under the pointer.
                    .opacity(isReviewed || isHovered ? 1 : 0)
            }
        }
        .opensInEditor(model, path: file.path) {
            if file.fingerprint != nil {
                Button(isReviewed ? "Mark as Not Reviewed" : "Mark as Reviewed") { model.setReviewed(!isReviewed, file) }
            }
        }
        .onHover { isHovered = $0 }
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
                                    Text("\((comment.path as NSString).lastPathComponent):\(comment.line)")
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
