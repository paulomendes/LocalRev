import SwiftUI

/// The box for writing a comment.
struct DraftCard: View {
    var model: ReviewModel
    @Bindable var draft: Draft
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let number = draft.number { NumberBadge(number: number, status: .banked) }
                FileNameLabel(model: model, reference: draft)
            }
            GrowingEditor(text: $draft.text, prompt: "Ask for a change or an explanation",
                          onBank: bank, onSend: send)
                .focused($isFocused)
            HStack {
                Button("Cancel") { model.discard(draft) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Bank It", action: bank)
                    .help("Keep this comment and send it later with the others (⌘↩)")
                    .disabled(draft.isEmpty)
                Button("Send to Claude Code", action: send)
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(!canSend)
                    .help(model.connection == .none ? model.connection.explanation : "Send only this comment now (⇧⌘↩)")
            }
        }
        .cardStyle()
        .onAppear { isFocused = true }
    }

    private var canSend: Bool { !draft.isEmpty && model.connection != .none }
    private func bank() { model.bank(draft) }
    private func send() { if canSend { model.send(draft) } else { NSSound.beep() } }
}

/// A banked or sent comment, with Claude's answers.
struct CommentCard: View {
    var model: ReviewModel
    var comment: ReviewComment
    /// Only the button puts the cursor in the reply, not coming back to it from another tab.
    @State private var focusesReply = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(isCollapsed ? "Expand" : "Collapse", systemImage: isCollapsed ? "chevron.right" : "chevron.down") {
                    model.toggleCollapsed(comment.number)
                }
                .frame(width: 12)
                .help(isCollapsed ? "Show this comment" : "Show only the title of this comment")
                NumberBadge(number: comment.number, status: comment.status)
                FileNameLabel(model: model, reference: comment)
                Text(comment.status.title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                if comment.isAwaitingAnswer, model.connection != .none {
                    ProgressView().controlSize(.small).accessibilityLabel("Waiting for Claude's answer")
                }
                Spacer()
                if comment.status == .banked {
                    Button("Edit", systemImage: "pencil") { model.edit(comment) }
                }
                Button(comment.status == .banked ? "Delete" : "Resolve",
                       systemImage: comment.status == .banked ? "trash" : "checkmark") {
                    if comment.status == .banked { model.deleteBanked(comment.number) } else { model.remove(comment.number) }
                }
                .help(comment.status == .banked ? "Delete this comment" : "Resolve and remove this comment")
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)

            if !isCollapsed { conversation }
        }
        .cardStyle()
    }

    private var followUp: String? { model.replies[comment.number] }
    private var isCollapsed: Bool { model.collapsedComments.contains(comment.number) }

    @ViewBuilder private var conversation: some View {
        ConversationView(thread: comment.thread)

        if let text = followUp {
            GrowingEditor(text: Binding { text } set: { model.replies[comment.number] = $0 }, prompt: "Reply to Claude",
                          onBank: bankFollowUp, onSend: sendFollowUp)
                .focused($isFocused)
                .onAppear { if focusesReply { isFocused = true } }
            HStack {
                Spacer()
                Button("Cancel") { model.replies[comment.number] = nil }.keyboardShortcut(.cancelAction)
                Button("Bank It", action: bankFollowUp)
                    .help("Keep this reply and send it later with the others (⌘↩)")
                    .disabled(isFollowUpEmpty)
                Button("Send to Claude Code", action: sendFollowUp)
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(!canSendFollowUp)
                    .help(model.connection == .none ? model.connection.explanation : "Send only this reply now (⇧⌘↩)")
            }
        } else if comment.status == .answered {
            Button("Reply") {
                focusesReply = true
                model.replies[comment.number] = ""
            }
        }
    }

    private var isFollowUpEmpty: Bool { (followUp ?? "").allSatisfy(\.isWhitespace) }
    private var canSendFollowUp: Bool { !isFollowUpEmpty && model.connection != .none }

    private func bankFollowUp() {
        guard let text = followUp, !isFollowUpEmpty else { return }
        model.bankFollowUp(comment.number, text: text)
        model.replies[comment.number] = nil
    }

    private func sendFollowUp() {
        guard let text = followUp, canSendFollowUp else { return NSSound.beep() }
        model.followUp(comment.number, text: text)
        model.replies[comment.number] = nil
    }
}

/// The messages of a comment.
private struct ConversationView: View {
    var thread: [ReviewComment.Message]

    var body: some View {
        ForEach(Array(thread.enumerated()), id: \.offset) { _, message in
            VStack(alignment: .leading, spacing: 2) {
                Text(message.author == .user ? "You" : "Claude")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(message.author == .user ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                Text(message.text.inlineMarkdown).commentFont().textSelection(.enabled)
            }
        }
    }
}

/// The file and the lines a comment is about.
private struct FileNameLabel: View {
    var model: ReviewModel
    var reference: any CodeReference

    var body: some View {
        Text(reference.fileLabel)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .opensInEditor(model, path: reference.path, line: reference.side == .new ? reference.line : nil)
    }
}

extension View {
    /// Opens a file of the repository in the user's editor on ⌘-click and from a context menu.
    /// - Parameter menu: more items for that context menu.
    func opensInEditor<Items: View>(
        _ model: ReviewModel, path: String, line: Int? = nil, @ViewBuilder menu: () -> Items = { EmptyView() }
    ) -> some View {
        modifier(OpensInEditor(model: model, path: path, line: line, menu: menu()))
    }
}

private struct OpensInEditor<Items: View>: ViewModifier {
    @AppStorage(Preferences.editor) private var editor = Editor.automatic
    var model: ReviewModel
    var path: String
    var line: Int?
    var menu: Items

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .simultaneousGesture(TapGesture().modifiers(.command).onEnded { model.openInEditor(path, line: line) })
            .contextMenu {
                Button(Editor.title(for: editor)) { model.openInEditor(path, line: line) }.disabled(!model.isOnDisk(path))
                menu
            }
            .help("\(path)\n⌘-click: \(Editor.title(for: editor))")
    }
}

struct NumberBadge: View {
    var number: Int
    var status: ReviewComment.Status

    var body: some View {
        Text("#\(number)")
            .font(.callout.weight(.bold).monospacedDigit())
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .foregroundStyle(.white)
            .background(status.color, in: .capsule)
    }
}

private extension ReviewComment {
    var isAwaitingAnswer: Bool { status == .queued || status == .delivered }
}

extension ReviewComment.Status {
    var title: String {
        switch self {
        case .banked: "Banked"
        case .queued: "Sent, waiting for Claude Code"
        case .delivered: "Claude is on it"
        case .answered: "Answered"
        }
    }

    var color: Color {
        switch self {
        case .banked: .gray
        case .queued, .delivered: .orange
        case .answered: .green
        }
    }
}

extension ReviewModel.Connection {
    var title: String {
        switch self {
        case .none: "Not connected"
        case .listening: "Claude Code is listening"
        case .working: "Claude Code is busy"
        }
    }

    var explanation: String {
        switch self {
        case .none: "Run /\(SlashCommand.name) in Claude Code to connect this review. Banked comments stay here until then."
        case .listening: "Comments go straight to your Claude Code session."
        case .working: "Comments you send now reach Claude Code when it finishes. If it stays like this, run /\(SlashCommand.name) again."
        }
    }

    var color: Color {
        switch self {
        case .none: .gray
        case .listening: .green
        case .working: .orange
        }
    }
}

/// A text box that grows with its text.
private struct GrowingEditor: View {
    @Binding var text: String
    var prompt: String
    /// ⌘↩ and ⇧⌘↩ while typing here.
    var onBank: () -> Void
    var onSend: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Gives the box its height. The editor itself would take any height it is offered.
            Text(text + " ").padding(.horizontal, 5).frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading).hidden()
            if text.isEmpty { Text(prompt).foregroundStyle(.tertiary).padding(.horizontal, 5) }
            TextEditor(text: $text).scrollContentBackground(.hidden).scrollDisabled(true)
        }
        .background { ReturnKeys(onBank: onBank, onSend: onSend) }
        .commentFont()
        .padding(8)
        .background(.background, in: .rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
    }
}

/// Takes ⌘↩ and ⇧⌘↩ for the editor in front of it.
///
/// SwiftUI's keyboard shortcuts do not fit here: they take ⌘↩ for ⇧⌘↩, and go to the first of several open editors.
private struct ReturnKeys: NSViewRepresentable {
    var onBank: () -> Void
    var onSend: () -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onBank = onBank
        view.onSend = onSend
    }

    final class KeyView: NSView {
        var onBank = {}
        var onSend = {}

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.charactersIgnoringModifiers == "\r",
                  let editor = window?.firstResponder as? NSTextView,
                  convert(editor.visibleRect, from: editor).intersects(bounds) else { return false }
            switch event.modifierFlags.intersection([.command, .shift, .option, .control]) {
            case .command: onBank()
            case [.command, .shift]: onSend()
            default: return false
            }
            return true
        }
    }
}

/// Comments grow and shrink with the code around them.
private struct CommentFont: ViewModifier {
    @AppStorage(Preferences.fontSizeChange) private var change = 0.0
    func body(content: Content) -> some View { content.font(.system(size: max(13 + change, 9))) }
}

private extension View {
    func commentFont() -> some View { modifier(CommentFont()) }

    func cardStyle() -> some View {
        padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
            .padding(.vertical, 6)
    }
}

private extension String {
    var inlineMarkdown: AttributedString {
        (try? AttributedString(markdown: self, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(self)
    }
}
