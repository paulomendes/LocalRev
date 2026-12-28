import SwiftUI

/// The bar above the diff that finds text in the open file.
struct FindBar: View {
    var search: DiffSearch
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            SearchField(prompt: "Find in this file", search: search, jumps: true, step: search.step,
                        close: search.closeFileField)
                .focused($isFocused)
                .frame(maxWidth: 360)
            if !search.term.isEmpty {
                Text(count).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            Group {
                Button("Previous Match", systemImage: "chevron.up") { search.step(-1) }.help("Previous match (⇧⌘G)")
                Button("Next Match", systemImage: "chevron.down") { search.step(1) }.help("Next match (⌘G)")
            }
            .labelStyle(.iconOnly)
            .disabled(search.matches.isEmpty)
            Button("Done") { search.closeFileField() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .onChange(of: search.fileFieldRequests, initial: true) { isFocused = true }
    }

    private var count: String {
        if search.matches.isEmpty { return "No matches" }
        guard let index = search.currentIndex else { return "\(search.matches.count) matches" }
        return "\(index + 1) of \(search.matches.count)"
    }
}

/// Takes the place of the file list while the user searches every file of the change.
struct SearchResultsList: View {
    var model: ReviewModel
    @State private var selection: FileSearchResult.Line.ID?
    @FocusState private var isFocused: Bool
    private var search: DiffSearch { model.search }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SearchField(prompt: "Search all changed files", search: search, jumps: false, step: selectResult,
                            close: search.closeAllField)
                    .focused($isFocused)
                Button("Close Search", systemImage: "xmark") { search.closeAllField() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Back to the file list")
            }
            .padding(.horizontal, 12)
            HStack(spacing: 6) {
                Text(summary).font(.caption).foregroundStyle(.secondary)
                if search.isSearching { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 12)

            List(selection: $selection) {
                ForEach(search.results) { result in
                    Section {
                        ForEach(result.lines) { ResultRow(line: $0) }
                    } header: {
                        Text(result.file.name)
                            .opensInXcode(model, path: result.file.path)
                            .help("\(result.file.path)\n⌘-click to open in Xcode")
                    }
                }
            }
        }
        .padding(.top, 8)
        .onChange(of: search.allFieldRequests, initial: true) { isFocused = true }
        .onChange(of: selection) {
            if let line = search.results.lazy.flatMap(\.lines).first(where: { $0.id == selection }) { search.show(line) }
        }
    }

    private func selectResult(_ step: Int) {
        let ids = search.results.flatMap { $0.lines.map(\.id) }
        guard !ids.isEmpty else { return NSSound.beep() }
        let index = selection.flatMap(ids.firstIndex).map { ($0 + step + ids.count) % ids.count }
        selection = ids[index ?? (step > 0 ? 0 : ids.count - 1)]
    }

    private var summary: String {
        if search.term.isEmpty { return "Looks in new and removed text" }
        if search.results.isEmpty { return search.isSearching ? "Searching" : "No matches" }
        if search.hasMoreResults { return "The first \(DiffSearch.resultLimit) lines" }
        let lines = search.results.reduce(0) { $0 + $1.lines.count }, files = search.results.count
        return "\(lines) \(lines == 1 ? "line" : "lines") in \(files) \(files == 1 ? "file" : "files")"
    }
}

private struct ResultRow: View {
    var line: FileSearchResult.Line

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(line.id.line + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Text(line.isChange ? (line.id.side == .new ? "+" : "−") : " ")
                .font(.callout.monospaced())
                .foregroundStyle(line.id.side == .new ? .green : .red)
            Text(excerpt).font(.callout.monospaced()).lineLimit(1).truncationMode(.tail)
        }
        .help(line.text.trimmingCharacters(in: .whitespaces))
    }

    /// The line from shortly before its first match, with the matches in bold.
    private var excerpt: AttributedString {
        let text = line.text as NSString
        let indent = line.text.prefix { $0.isWhitespace }.utf16.count
        let first = line.matches.first?.range.location ?? 0
        var position = min(indent, first)
        var result = AttributedString()
        if first - position > 24 {
            position = text.rangeOfComposedCharacterSequence(at: first - 16).location
            result += AttributedString("…")
        }
        // Enough for any sidebar, whatever the length of the line.
        let end = text.length > position + 300 ? text.rangeOfComposedCharacterSequence(at: position + 300).location : text.length
        for range in line.matches.map(\.range) where NSMaxRange(range) <= end {
            result += AttributedString(text.substring(with: NSRange(location: position, length: range.location - position)))
            var match = AttributedString(text.substring(with: range))
            match.inlinePresentationIntent = .stronglyEmphasized
            match.backgroundColor = .yellow.opacity(0.35)
            result += match
            position = NSMaxRange(range)
        }
        return result + AttributedString(text.substring(with: NSRange(location: position, length: max(end - position, 0))))
    }
}

/// Return goes to the next match and ⇧Return to the previous one. Escape closes the search.
private struct SearchField: View {
    var prompt: String
    var search: DiffSearch
    /// Whether typing moves the diff to the first match.
    var jumps: Bool
    var step: (Int) -> Void
    var close: () -> Void

    var body: some View {
        TextField(prompt, text: Binding { search.term } set: { search.look(for: $0, jumps: jumps) })
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .onSubmit { step(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
            .onExitCommand(perform: close)
    }
}
