import AppKit
import SwiftUI

/// Every changed file below each other, each with a header that stays in view while its code scrolls by.
struct AllFilesView: NSViewRepresentable {
    /// What the list shows. Gathered by the view around it, so that a change to any of it updates the list.
    struct Content {
        var files: [ChangedFile]
        var collapsed: Set<String>
        var diffs: [String: FileDiff]
        var unfolded: [String: Set<Int>]
        var comments: [ReviewComment]
        var drafts: [Draft]
        var selectedPath: String?
        var searchTerm: String
        var currentMatch: TextPlace?
        /// Only here to update the list when they change: `placeSections` and `color` look at the model.
        var jumps: Int
        var symbolsVersion: Int
        var theme: Theme
        var changeColors: ChangeColors

        init(_ model: ReviewModel, theme: Theme, changeColors: ChangeColors) {
            files = model.files.filter { $0.status != .unchanged }
            collapsed = Set(files.filter(model.isCollapsed).map(\.path))
            diffs = model.diffs
            unfolded = model.unfolded
            comments = model.review.comments
            drafts = model.drafts
            selectedPath = model.selectedPath
            searchTerm = model.search.highlightedTerm
            currentMatch = model.search.currentMatch(in: model.selectedPath)
            jumps = model.listJumps
            symbolsVersion = model.symbolsVersion
            self.theme = theme
            self.changeColors = changeColors
        }
    }

    var model: ReviewModel
    var content: Content

    func makeNSView(context: Context) -> AllFilesContainerView { AllFilesContainerView(model: model) }
    func updateNSView(_ view: AllFilesContainerView, context: Context) { view.update(content) }
}

/// Holds the scroller, and the headers and canvases of the files that are on screen.
///
/// A canvas is never taller than the view, however long its file is: it covers the part of the file that is on screen.
final class AllFilesContainerView: NSView {
    private final class Section {
        var file: ChangedFile
        var diff: FileDiff?
        var layout: DiffLayout?
        /// What the layout was made from, unless a canvas made it.
        var layoutKey: LayoutKey?
        var isCollapsed = false
        var top: CGFloat = 0
        var header: NSHostingView<FileSectionHeader>?
        var canvas: DiffCanvas?

        init(file: ChangedFile) { self.file = file }

        var bodyHeight: CGFloat { isCollapsed || diff?.notice != nil ? 0 : layout?.height ?? 0 }
        var height: CGFloat { AllFilesContainerView.headerHeight + bodyHeight }
        var bottom: CGFloat { top + height }
    }

    private struct LayoutKey: Equatable {
        var id: UUID
        var unfolded: Set<Int>
        var lineHeight: CGFloat
    }

    fileprivate static let headerHeight: CGFloat = 34
    private static let spacing: CGFloat = 10

    private let model: ReviewModel
    private let scrollView = NSScrollView()
    private let documentView = FlippedView()
    private var content: AllFilesView.Content?
    private var sections: [Section] = []
    private var isUpdating = false
    private var shownMatch: (path: String, match: TextPlace)?

    init(model: ReviewModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .legacy
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = documentView
        scrollView.contentView.postsBoundsChangedNotifications = true
        addSubview(scrollView)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        center.addObserver(self, selector: #selector(userScrolled), name: NSScrollView.didLiveScrollNotification, object: scrollView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override func scrollWheel(with event: NSEvent) { scrollView.scrollWheel(with: event) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        model.reveal = { [weak self] side, line in self?.reveal(side, line: line) }
        model.select = { [weak self] in self?.select($0) }
        model.moveToChange = { [weak self] step in self?.moveToChange(step) }
    }

    // MARK: Content

    func update(_ content: AllFilesView.Content) {
        let oldLineHeight = self.content?.theme.lineHeight
        self.content = content
        layer?.backgroundColor = content.theme.background.cgColor
        scrollView.verticalScroller?.knobStyle = content.theme.isDark ? .light : .dark

        isUpdating = true
        var old = Dictionary(uniqueKeysWithValues: sections.map { ($0.file.path, $0) })
        sections = content.files.map { file in
            let section = old.removeValue(forKey: file.path) ?? Section(file: file)
            if section.file != file {
                section.file = file
                section.header?.rootView = FileSectionHeader(model: model, file: file)
            }
            section.diff = content.diffs[file.path]
            section.isCollapsed = content.collapsed.contains(file.path)
            return section
        }
        for section in old.values {
            section.header?.removeFromSuperview()
            section.canvas?.removeFromSuperview()
        }
        // These always have a canvas, because only a canvas can tell how much room the comments need.
        let commented = Set(content.comments.map(\.path) + content.drafts.map(\.path))
        for section in sections {
            if section.canvas == nil, commented.contains(section.file.path), hasBody(section) { addCanvas(to: section) }
            if section.canvas != nil { updateCanvas(of: section) } else { measure(section) }
        }
        isUpdating = false

        if let oldLineHeight, let offset = model.listPosition?.offset, offset > Self.headerHeight {
            model.listPosition?.offset = Self.headerHeight + (offset - Self.headerHeight) * content.theme.lineHeight / oldLineHeight
        }
        placeSections()
        showWhatIsAsked()
    }

    private func hasBody(_ section: Section) -> Bool { !section.isCollapsed && section.diff != nil && section.diff?.notice == nil }

    private func measure(_ section: Section) {
        guard let content, let diff = section.diff else { return section.layout = nil }
        let key = LayoutKey(id: diff.id, unfolded: content.unfolded[section.file.path] ?? [], lineHeight: content.theme.lineHeight)
        guard section.layoutKey != key else { return }
        section.layoutKey = key
        section.layout = DiffCanvas.alignedLayout(of: diff, unfolded: key.unfolded, lineHeight: key.lineHeight)
    }

    private func addCanvas(to section: Section) {
        let canvas = DiffCanvas(model: model, isAligned: true)
        canvas.scrollView = scrollView
        canvas.setAccessibilityLabel("Changes in \(section.file.path)")
        canvas.frame = CGRect(x: 0, y: 0, width: contentWidth, height: 0)
        canvas.isHidden = true
        canvas.layoutChanged = { [weak self, weak section, weak canvas] in
            guard let self, let section, let canvas else { return }
            section.layout = canvas.diffLayout
            section.layoutKey = nil
            if !isUpdating { placeSections() }
        }
        section.canvas = canvas
        addSubview(canvas, positioned: .above, relativeTo: scrollView)
    }

    private func updateCanvas(of section: Section) {
        guard let content, let canvas = section.canvas, let diff = section.diff, diff.notice == nil else { return }
        let path = section.file.path, isSelected = content.selectedPath == path
        canvas.update(
            diff: diff, folding: .init(unfolded: content.unfolded[path] ?? []), theme: content.theme, changeColors: content.changeColors,
            comments: content.comments.filter { $0.path == path }, drafts: content.drafts.filter { $0.path == path })
        canvas.searchTerm = content.searchTerm
        canvas.currentMatch = isSelected ? content.currentMatch : nil
    }

    // MARK: Layout

    private var contentWidth: CGFloat { max(bounds.width - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy), 0) }
    private var position: CGFloat { scrollView.contentView.bounds.minY }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        placeSections()
        showWhatIsAsked()
    }

    /// Puts the files below each other. The file at the top of the view stays there, whatever changes above it.
    private func placeSections() {
        guard bounds.height > 0 else { return }
        var y: CGFloat = 0
        for section in sections {
            section.top = y
            y = section.bottom + Self.spacing
        }
        let size = CGSize(width: max(scrollView.contentSize.width, 1), height: max(y, bounds.height))
        isUpdating = true
        if documentView.frame.size != size { documentView.setFrameSize(size) }
        if let place = model.listPosition, let section = sections.first(where: { $0.file.path == place.path }) {
            // Collapsing a file while its middle is on screen leaves its header at the top.
            scroll(to: section.top + (place.offset < section.height + Self.spacing ? place.offset : 0))
        }
        isUpdating = false
        showSections()
    }

    private func scroll(to y: CGFloat) {
        let limit = max(documentView.frame.height - bounds.height, 0)
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: min(max(y, 0), limit)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Scrolls because of a command, as opposed to keeping the place while the content changes.
    private func move(to y: CGFloat) {
        scroll(to: y)
        savePosition()
        showSections()
    }

    @objc private func scrolled() {
        guard !isUpdating else { return }
        savePosition()
        showSections()
    }

    /// The file at the top is the current one, but only while the user scrolls: the last files of the list never get there.
    @objc private func userScrolled() {
        if let path = model.listPosition?.path { model.focus(path) }
    }

    private func savePosition() {
        guard let section = sections.last(where: { $0.top <= position }) ?? sections.first else { return }
        model.listPosition = .init(path: section.file.path, offset: position - section.top)
    }

    /// Gives the files on screen their views, and takes them from the others.
    private func showSections() {
        guard !isUpdating, bounds.height > 0 else { return }
        isUpdating = true
        var needsLayout = false
        let top = position, bottom = position + bounds.height, width = contentWidth
        var shown: [String] = []
        for section in sections {
            guard section.bottom > top, section.top < bottom else {
                section.header?.removeFromSuperview()
                section.header = nil
                hideCanvas(of: section)
                continue
            }
            let header = section.header ?? {
                let view = NSHostingView(rootView: FileSectionHeader(model: model, file: section.file))
                view.sizingOptions = []
                section.header = view
                addSubview(view)
                return view
            }()
            let headerTop = min(max(section.top, top), section.bottom - Self.headerHeight) - top
            setFrame(CGRect(x: 0, y: headerTop, width: width, height: Self.headerHeight), of: header)

            guard hasBody(section) else {
                hideCanvas(of: section)
                continue
            }
            shown.append(section.file.path)
            if section.canvas == nil {
                let height = section.height
                addCanvas(to: section)
                updateCanvas(of: section)
                needsLayout = needsLayout || abs(section.height - height) > 0.5
            }
            guard let canvas = section.canvas else { continue }
            let bodyTop = section.top + Self.headerHeight - top, frameTop = max(bodyTop, headerTop + Self.headerHeight)
            let frame = CGRect(x: 0, y: frameTop, width: width, height: max(min(section.bottom - top, bounds.height) - frameTop, 0))
            canvas.scroll = frameTop - bodyTop
            setFrame(frame, of: canvas)
            canvas.isHidden = frame.height <= 0
        }
        isUpdating = false
        model.color(shown)
        if needsLayout { placeSections() }
    }

    private func setFrame(_ frame: CGRect, of view: NSView) { if view.frame != frame { view.frame = frame } }

    /// A canvas with comments stays, because the text of a reply that is being written lives in it.
    private func hideCanvas(of section: Section) {
        guard let canvas = section.canvas else { return }
        if canvas.hasCards || canvas == window?.firstResponder {
            canvas.isHidden = true
        } else {
            canvas.removeFromSuperview()
            section.canvas = nil
        }
    }

    // MARK: Moving

    /// Scrolls to what the user picked elsewhere, once it is loaded.
    private func showWhatIsAsked() {
        guard let content, bounds.height > 0 else { return }
        guard let section = currentSection, let diff = section.diff, hasBody(section) else { return }
        if let match = content.currentMatch {
            if shownMatch?.path != section.file.path || shownMatch?.match != match {
                shownMatch = (section.file.path, match)
                show(match, in: section)
            }
        } else {
            shownMatch = nil
        }
        model.didShow(diff, in: .all)
    }

    private var currentSection: Section? { sections.first { $0.file.path == content?.selectedPath } }

    /// The height of a line in the list, after showing it if it was left out.
    private func height(of line: Int, _ side: DiffSide, in section: Section) -> CGFloat? {
        if section.canvas == nil, hasBody(section) {
            isUpdating = true
            addCanvas(to: section)
            updateCanvas(of: section)
            isUpdating = false
        }
        section.canvas?.unfold(line, side)
        placeSections()
        return section.layout.map { section.top + Self.headerHeight + $0.side(side).top(of: line) }
    }

    private func reveal(_ side: DiffSide, line: Int) {
        guard let section = currentSection, let y = height(of: line - 1, side, in: section) else { return }
        move(to: y - bounds.height * 0.3)
    }

    private func show(_ place: TextPlace, in section: Section) {
        guard let y = height(of: place.line, place.side, in: section), let lineHeight = content?.theme.lineHeight else { return }
        if y < position + Self.headerHeight || y + lineHeight > position + bounds.height { move(to: y - bounds.height * 0.3) }
        section.canvas?.scrollSideways(to: place)
    }

    private func select(_ place: TextPlace) {
        guard let section = currentSection else { return }
        show(place, in: section)
        section.canvas?.select(place)
    }

    /// Goes to the next or the previous change, also in another file.
    private func moveToChange(_ step: Int) {
        var changes: [(path: String, y: CGFloat)] = []
        for section in sections where hasBody(section) {
            guard let diff = section.diff, let layout = section.layout else { continue }
            let start = section.top + Self.headerHeight - bounds.height * 0.3
            for (block, frame) in zip(diff.blocks, layout.frames) where block.isChange {
                changes.append((section.file.path, start + min(frame.new.lowerBound, frame.old.lowerBound)))
            }
        }
        let limit = max(documentView.frame.height - bounds.height, 0), position = position
        let target = step > 0 ? changes.first { min($0.y, limit) > position + 1 } : changes.last { max($0.y, 0) < position - 1 }
        guard let target else { return }
        move(to: target.y)
        model.focus(target.path)
    }
}

/// The name of a file above its changes, like on GitHub.
struct FileSectionHeader: View {
    var model: ReviewModel
    var file: ChangedFile

    var body: some View {
        let isCollapsed = model.isCollapsed(file), diff = model.diffs[file.path]
        HStack(spacing: 8) {
            Button(isCollapsed ? "Expand" : "Collapse", systemImage: isCollapsed ? "chevron.right" : "chevron.down") {
                model.focus(file.path)
                model.setCollapsed(!isCollapsed, file)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .frame(width: 16)
            .help(isCollapsed ? "Show the changes" : "Hide the changes")
            Text(file.path).font(.callout.monospaced())
            if file.oldPath != file.path { Text("was \(file.oldPath)").font(.callout).foregroundStyle(.secondary) }
            if let notice = diff?.notice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            } else if diff == nil {
                ProgressView().controlSize(.mini)
            }
            Spacer(minLength: 8)
            let comments = model.comments(in: file.path).count
            if comments > 0 { Label("\(comments)", systemImage: "text.bubble").font(.caption).foregroundStyle(.secondary) }
            ChangeCounts(file: file)
            Button("Open in Tab", systemImage: "arrow.up.forward.square") { model.openTab(file.path) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Open in a tab of its own (or double-click the header)")
            if file.fingerprint != nil { ViewedBox(model: model, file: file).font(.callout) }
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary)
        .background(.background)
        .overlay(alignment: .bottom) { Divider() }
        .overlay(alignment: .top) { Divider() }
        .contentShape(.rect)
        .onTapGesture(count: 2) { model.openTab(file.path) }
        .opensInEditor(model, path: file.path) {
            Button("Open in Tab") { model.openTab(file.path) }
        }
    }
}

/// How many lines a file gained and lost.
struct ChangeCounts: View {
    var file: ChangedFile
    var tint: (Color) -> Color = { $0 }

    var body: some View {
        HStack(spacing: 6) {
            if file.additions > 0 { Text("+\(file.additions)").foregroundStyle(tint(.green)) }
            if file.deletions > 0 { Text("−\(file.deletions)").foregroundStyle(tint(.red)) }
        }
        .font(.caption.monospacedDigit())
    }
}
