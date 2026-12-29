import SwiftUI

/// The tab with all files, and one for every file that the user opened.
struct TabStrip: View {
    var model: ReviewModel

    var body: some View {
        HStack(spacing: 0) {
            if model.canGoBack || model.canGoForward {
                HStack(spacing: 8) {
                    Button("Go Back", systemImage: "chevron.left") { model.goBack() }
                        .disabled(!model.canGoBack)
                        .help("Back to where you were (⌃⌘←)")
                    Button("Go Forward", systemImage: "chevron.right") { model.goForward() }
                        .disabled(!model.canGoForward)
                        .help("Forward (⌃⌘→)")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .padding(.horizontal, 10)
            }
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        TabButton(title: "All Files", help: "Every changed file (⌘1)", isActive: model.tab == .all) {
                            model.activate(.all)
                        }
                        .id(ReviewTab.all)
                        ForEach(model.fileTabs, id: \.self) { path in
                            TabButton(title: title(of: path), help: path, isActive: model.tab == .file(path)) {
                                model.activate(.file(path))
                            } close: {
                                model.closeTab(path)
                            }
                            .id(ReviewTab.file(path))
                        }
                    }
                }
                .scrollIndicators(.never)
                .onChange(of: model.tab) { reader.scrollTo(model.tab) }
            }
            if model.tab == .all {
                Text(model.scope.title).font(.callout).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 12)
            }
        }
        .frame(height: 30)
        .background(.bar)
    }

    /// The name of the file, with its folder when another tab has a file of the same name.
    private func title(of path: String) -> String {
        let name = (path as NSString).lastPathComponent
        guard model.fileTabs.contains(where: { $0 != path && ($0 as NSString).lastPathComponent == name }) else { return name }
        let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return folder.isEmpty ? name : "\(folder)/\(name)"
    }
}

private struct TabButton: View {
    var title: String
    var help: String
    var isActive: Bool
    var activate: () -> Void
    var close: (() -> Void)?
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: activate) {
                Text(title)
                    .font(.callout)
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .lineLimit(1)
                    .padding(.leading, 12)
                    .padding(.trailing, close == nil ? 12 : 0)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            if let close {
                Button("Close Tab", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.caption2.weight(.bold))
                    // Always takes its place, so that the tabs do not move under the pointer.
                    .opacity(isActive || isHovered ? 1 : 0)
                    .help("Close this tab (⌘W)")
                    .padding(.trailing, 8)
            }
        }
        .frame(maxHeight: .infinity)
        .background(isActive ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
        .overlay(alignment: .bottom) { if isActive { Color.accentColor.frame(height: 2) } }
        .overlay(alignment: .trailing) { Divider() }
        .onHover { isHovered = $0 }
        .help(help)
    }
}
