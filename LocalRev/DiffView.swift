import AppKit
import SwiftUI

/// The side-by-side diff of one file: the working copy on the left and the base on the right, like in Xcode.
struct DiffView: NSViewRepresentable {
    var model: ReviewModel
    var diff: FileDiff
    var foldsUnchangedLines: Bool
    var unfolded: Set<Int>
    var theme: Theme
    var changeColors: ChangeColors
    var searchTerm: String
    var currentMatch: TextPlace?

    func makeNSView(context: Context) -> DiffContainerView { DiffContainerView(model: model) }

    func updateNSView(_ view: DiffContainerView, context: Context) {
        view.update(
            diff: diff, folding: foldsUnchangedLines ? .init(unfolded: unfolded) : nil, theme: theme, changeColors: changeColors,
            comments: model.comments(in: diff.file.path), drafts: model.drafts.filter { $0.path == diff.file.path },
            searchTerm: searchTerm, currentMatch: currentMatch)
    }
}

enum ChangeColors: String, CaseIterable {
    case xcode, greenAndRed

    var title: String {
        switch self {
        case .xcode: "One color, like Xcode"
        case .greenAndRed: "Green for added, red for removed"
        }
    }

    func color(for block: DiffBlock) -> NSColor {
        switch self {
        case .xcode: .systemRed
        case .greenAndRed: block.old.isEmpty ? .systemGreen : block.new.isEmpty ? .systemRed : .systemBlue
        }
    }
}

/// Holds the scroller, and keeps the canvas in step with it.
final class DiffContainerView: NSView {
    private let scrollView = NSScrollView()
    private let documentView = FlippedView()
    private let canvas: DiffCanvas
    private let model: ReviewModel
    private let marks = ChangeMarksView()
    /// Set while the view has no size yet, and so cannot tell where its first change goes.
    private var opensAtFirstChange = false

    init(model: ReviewModel) {
        self.model = model
        canvas = DiffCanvas(model: model)
        super.init(frame: .zero)
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .legacy
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = documentView
        scrollView.contentView.postsBoundsChangedNotifications = true
        canvas.scrollView = scrollView
        addSubview(scrollView)
        addSubview(canvas)
        addSubview(marks)
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        canvas.layoutChanged = { [weak self] in self?.resizeDocument() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        model.reveal = { [weak self] side, line in self?.reveal(side, line: line) }
        model.select = { [weak self] in self?.select($0) }
        model.moveToChange = { [weak self] step in self?.moveToChange(step) }
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        if window == nil { savePosition() }
    }

    /// Lets the tab of this file open where the user left it.
    private func savePosition() {
        guard !opensAtFirstChange, let path = canvas.diff?.file.path else { return }
        model.savePosition(scrollView.contentView.bounds.minY, of: path)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    func update(
        diff: FileDiff, folding: DiffCanvas.Folding?, theme: Theme, changeColors: ChangeColors, comments: [ReviewComment],
        drafts: [Draft], searchTerm: String, currentMatch: TextPlace?
    ) {
        let isNewFile = diff.file.path != canvas.diff?.file.path
        if isNewFile { savePosition() }
        // Showing the whole file, or only its changes again, keeps the same code on screen.
        let shownLine = !isNewFile && (folding == nil) != (canvas.folding == nil) ? canvas.lineNearTop : nil
        layer?.backgroundColor = theme.background.cgColor
        scrollView.verticalScroller?.knobStyle = theme.isDark ? .light : .dark
        // At another font size, the same part of the file stays on screen.
        let isResized = !isNewFile && theme.lineHeight != canvas.lineHeight
        let progress = scrollLimit > 0 ? scrollView.contentView.bounds.minY / scrollLimit : 0
        canvas.update(diff: diff, folding: folding, theme: theme, changeColors: changeColors, comments: comments, drafts: drafts)
        if isResized { scroll(to: progress * scrollLimit) }
        if let shownLine { scroll(to: canvas.diffLayout.scroll(
            toShow: canvas.diffLayout.new.top(of: shownLine), on: .new, viewHeight: bounds.height)) }
        let isNewMatch = currentMatch != nil && currentMatch != canvas.currentMatch
        canvas.searchTerm = searchTerm
        canvas.currentMatch = currentMatch
        if isNewFile {
            canvas.resetScroll()
            opensAtFirstChange = true
            showFirstChange()
        } else if isNewMatch {
            showCurrentMatch()
        }
        if bounds.height > 0 { model.didShow(diff, in: .file(diff.file.path)) }
    }

    override func makeBackingLayer() -> CALayer { CALayer() }
    override var wantsUpdateLayer: Bool { true }

    override func layout() {
        super.layout()
        let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        scrollView.frame = bounds
        canvas.frame = CGRect(x: 0, y: 0, width: bounds.width - scroller, height: bounds.height)
        marks.frame = CGRect(x: bounds.width - scroller, y: 0, width: 3, height: bounds.height)
        resizeDocument()
        showFirstChange()
        if bounds.height > 0, let diff = canvas.diff { model.didShow(diff, in: .file(diff.file.path)) }
    }

    /// A file opens at its first change, which is what there is to review, at the match that the user picked, or where
    /// the user left it.
    private func showFirstChange() {
        guard opensAtFirstChange, bounds.height > 0 else { return }
        opensAtFirstChange = false
        scroll(to: 0)
        if canvas.currentMatch != nil {
            showCurrentMatch()
        } else if let position = canvas.diff.flatMap({ model.position(of: $0.file.path) }) {
            scroll(to: position)
        } else if let first = canvas.diff?.blocks.first(where: \.isChange) { reveal(first) }
    }

    private func showCurrentMatch() {
        guard let match = canvas.currentMatch, bounds.height > 0 else { return }
        if !canvas.isOnScreen(match) { reveal(match.side, line: match.line + 1) }
        canvas.scrollSideways(to: match)
    }

    private func select(_ place: TextPlace) {
        opensAtFirstChange = false
        if !canvas.isOnScreen(place) { reveal(place.side, line: place.line + 1) }
        canvas.select(place)
        canvas.scrollSideways(to: place)
    }

    private func resizeDocument() {
        let size = CGSize(width: max(scrollView.contentSize.width, 1), height: max(canvas.diffLayout.height, bounds.height))
        if documentView.frame.size != size { documentView.setFrameSize(size) }
        marks.marks = canvas.changeMarks
        scrolled()
    }

    @objc private func scrolled() {
        canvas.scroll = scrollView.contentView.bounds.minY
    }

    private var scrollLimit: CGFloat { max(documentView.frame.height - bounds.height, 0) }

    private func scroll(to y: CGFloat) {
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: min(max(y, 0), scrollLimit)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func reveal(_ side: DiffSide, line: Int) {
        opensAtFirstChange = false
        canvas.unfold(line - 1, side)
        let layout = canvas.diffLayout
        scroll(to: layout.scroll(toShow: layout.side(side).top(of: line - 1), on: side, viewHeight: bounds.height))
    }

    private func reveal(_ block: DiffBlock) {
        // Of the two, the side that has lines says where the change is.
        if block.new.isEmpty { reveal(.old, line: block.old.lowerBound + 1) } else { reveal(.new, line: block.new.lowerBound + 1) }
    }

    private func moveToChange(_ step: Int) {
        guard let blocks = canvas.diff?.blocks.filter(\.isChange), !blocks.isEmpty else { return }
        let layout = canvas.diffLayout
        let positions = blocks.map { block in
            let side: DiffSide = block.new.isEmpty ? .old : .new
            let line = side == .new ? block.new.lowerBound : block.old.lowerBound
            return layout.scroll(toShow: layout.side(side).top(of: line), on: side, viewHeight: bounds.height)
        }
        let now = scrollView.contentView.bounds.minY
        if step > 0, let next = positions.first(where: { $0 > now + 1 }) { scroll(to: next) }
        if step < 0, let previous = positions.last(where: { $0 < now - 1 }) { scroll(to: previous) }
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Shows beside the scroller where the changes are.
private final class ChangeMarksView: NSView {
    /// Positions from 0 to 1.
    var marks: [(range: ClosedRange<CGFloat>, color: NSColor)] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        for mark in marks {
            mark.color.setFill()
            let top = mark.range.lowerBound * bounds.height
            CGRect(x: 0, y: top, width: bounds.width, height: max(mark.range.upperBound * bounds.height - top, 2)).fill()
        }
    }
}

/// Draws the lines that are on screen, and hosts the comments between them.
final class DiffCanvas: NSView, NSMenuItemValidation {
    /// Leaves out unchanged lines, except those that the user asked for.
    struct Folding: Equatable {
        /// The ids of the open folds.
        var unfolded: Set<Int> = []
    }

    private struct Position: Comparable {
        var line: Int
        var character: Int
        static func < (a: Position, b: Position) -> Bool { (a.line, a.character) < (b.line, b.character) }
    }

    private static let ribbonWidth: CGFloat = 44
    private static let buttonSize: CGFloat = 18

    private let model: ReviewModel
    /// Whether equal code is always side by side, for a file that shares its scroller with others.
    private let isAligned: Bool
    weak var scrollView: NSScrollView?
    var layoutChanged: () -> Void = {}

    private(set) var diff: FileDiff?
    private(set) var folding: Folding?
    private var folds: [DiffFold] = []
    private(set) var diffLayout = DiffLayout(
        blocks: [], new: .init(lineCount: 0, lineHeight: 1, inserts: []), old: .init(lineCount: 0, lineHeight: 1, inserts: []))
    private var theme = Theme.current(choice: Theme.matchXcode, appearance: NSApp.effectiveAppearance)
    private var changeColors = ChangeColors.xcode
    var lineHeight: CGFloat { theme.lineHeight }

    var searchTerm = "" { didSet { if searchTerm != oldValue { needsDisplay = true } } }
    var currentMatch: TextPlace? { didSet { if currentMatch != oldValue { needsDisplay = true } } }

    var scroll: CGFloat = 0 { didSet { if scroll != oldValue { positionChanged() } } }
    private var horizontalScroll: CGFloat = 0
    private var offsets: (new: CGFloat, old: CGFloat) = (0, 0)
    private var hovered: (side: DiffSide, line: Int)?
    private var hoveredFold: Int? { didSet { if hoveredFold != oldValue { needsDisplay = true } } }
    private var selection: (side: DiffSide, anchor: Position, head: Position)?
    /// The lines being picked for a comment, from where the plus button was pressed to where the pointer is. 0-based.
    private var picked: (side: DiffSide, anchor: Int, head: Int)?
    /// The 0-based lines of the comments and drafts of this file.
    private var commented: [(side: DiffSide, lines: ClosedRange<Int>, isDraft: Bool)] = []
    /// The name under the pointer while ⌘ is down.
    private var linkedSymbol: SymbolUse? { didSet { if linkedSymbol?.place != oldValue?.place { needsDisplay = true } } }
    private var modifierMonitor: Any?
    private var cachedLines: [DiffSide: [Int: CTLine]] = [:]
    private var cachedNumbers: [Int: (line: CTLine, width: CGFloat)] = [:]
    private var longestLine: CGFloat = 0
    private var gutterWidth: CGFloat = 60

    private var cards: [CardID: Card] = [:]

    init(model: ReviewModel, isAligned: Bool = false) {
        self.model = model
        self.isAligned = isAligned
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("Changes")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    /// The app is used next to a terminal, so one click must be enough to comment.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Content

    func update(
        diff: FileDiff, folding: Folding?, theme: Theme, changeColors: ChangeColors, comments: [ReviewComment], drafts: [Draft]
    ) {
        if diff.file.path != self.diff?.file.path {
            selection = nil
            hovered = nil
            picked = nil
        }
        let isSameText = diff.id == self.diff?.id && theme == self.theme
        self.diff = diff
        self.folding = folding
        self.theme = theme
        self.changeColors = changeColors
        if !isSameText { measure(diff) }
        folds = folding.map { Self.folds(in: diff, folding: $0, comments: comments, drafts: drafts) } ?? []
        commented = comments.filter { comment in !drafts.contains { $0.number == comment.number } }
            .map { ($0.side, $0.lines.lowerBound - 1...$0.lines.upperBound - 1, false) }
            + drafts.map { ($0.side, $0.lines.lowerBound - 1...$0.lines.upperBound - 1, true) }
        updateCards(comments: comments, drafts: drafts)
        rebuildLayout()
        horizontalScroll = min(horizontalScroll, horizontalLimit)
    }

    private func measure(_ diff: FileDiff) {
        cachedLines = [:]
        cachedNumbers = [:]
        let characterWidth = ("0" as NSString).size(withAttributes: [.font: theme.font]).width
        let digits = CGFloat(String(max(diff.new.lines.count, diff.old.lines.count, 100)).count)
        gutterWidth = (digits * characterWidth * 0.85 + 16 + Self.buttonSize).rounded(.up)
        longestLine = CGFloat(max(diff.new.lines.lazy.map(\.utf16.count).max() ?? 0, diff.old.lines.lazy.map(\.utf16.count).max() ?? 0))
            * characterWidth
    }

    static func folds(in diff: FileDiff, folding: Folding, comments: [ReviewComment], drafts: [Draft]) -> [DiffFold] {
        func lines(_ side: DiffSide) -> Set<Int> {
            let ranges = comments.filter { $0.side == side }.map(\.lines) + drafts.filter { $0.side == side }.map(\.lines)
            return Set(ranges.joined().map { $0 - 1 })
        }
        return DiffFold.folds(in: diff.blocks, keepingNew: lines(.new), old: lines(.old), unfolded: folding.unfolded)
    }

    /// Shows the unchanged lines around a line that is left out. Does nothing for a line that is not.
    func unfold(_ line: Int, _ side: DiffSide) {
        if let fold = folds.first(where: { $0.lines(side).contains(line) }) { unfold(fold) }
    }

    private func unfold(_ fold: DiffFold) {
        guard let diff else { return }
        folding?.unfolded.insert(fold.id)
        folds.removeAll { $0.id == fold.id }
        hoveredFold = nil
        rebuildLayout()
        model.unfold(fold.id, in: diff.file.path)
    }

    /// The line of the new side that is a bit below the top of the view.
    var lineNearTop: Int { diffLayout.new.firstLine(below: offsets.new + bounds.height * 0.3) }

    func resetScroll() { horizontalScroll = 0 }

    func isOnScreen(_ match: TextPlace) -> Bool {
        let top = diffLayout.side(match.side).top(of: match.line) - offset(match.side)
        return top >= 0 && top + theme.lineHeight <= bounds.height
    }

    func scrollSideways(to match: TextPlace) {
        guard diff?.text(match.side).lines.indices.contains(match.line) == true else { return }
        let line = cachedLine(match.line, match.side), width = paneWidth - gutterWidth
        let from = CTLineGetOffsetForStringIndex(line, match.range.location, nil)
        let to = CTLineGetOffsetForStringIndex(line, NSMaxRange(match.range), nil)
        guard from < horizontalScroll || to > horizontalScroll + width else { return }
        // At the start of the line when the match fits there, and in the middle otherwise.
        horizontalScroll = to <= width ? 0 : min(max((from + to - width) / 2, 0), horizontalLimit)
        needsDisplay = true
    }

    private func rebuildLayout() {
        guard let diff else { return }
        func side(_ side: DiffSide) -> DiffLayout.Side {
            var heights: [Int: CGFloat] = [:]
            for card in cards.values where card.side == side { heights[card.line, default: 0] += card.height }
            return Self.layoutSide(side, of: diff, folds: folds, lineHeight: theme.lineHeight,
                                   inserts: heights.map { .init(line: $0.key, height: $0.value) }.sorted { $0.line < $1.line })
        }
        diffLayout = DiffLayout(blocks: diff.blocks, new: side(.new), old: side(.old), isAligned: isAligned)
        layoutChanged()
        positionChanged()
    }

    /// The layout of a file that shares its scroller with others, without its comments.
    static func alignedLayout(of diff: FileDiff, unfolded: Set<Int>, lineHeight: CGFloat) -> DiffLayout {
        let folds = DiffFold.folds(in: diff.blocks, unfolded: unfolded)
        return DiffLayout(blocks: diff.blocks, new: layoutSide(.new, of: diff, folds: folds, lineHeight: lineHeight),
                          old: layoutSide(.old, of: diff, folds: folds, lineHeight: lineHeight), isAligned: true)
    }

    private static func layoutSide(
        _ side: DiffSide, of diff: FileDiff, folds: [DiffFold], lineHeight: CGFloat, inserts: [DiffLayout.Insert] = []
    ) -> DiffLayout.Side {
        .init(lineCount: diff.text(side).lines.count, lineHeight: lineHeight, inserts: inserts,
              folds: folds.map { $0.lines(side) }, foldHeight: (lineHeight * 1.4).rounded())
    }

    private func positionChanged() {
        offsets = diffLayout.offsets(scroll: scroll, viewHeight: bounds.height)
        placeCards()
        updateHover()
        needsDisplay = true
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        positionChanged()
    }

    // MARK: Geometry

    private var paneWidth: CGFloat { max((bounds.width - Self.ribbonWidth) / 2, 0) }
    private func paneStart(_ side: DiffSide) -> CGFloat { side == .new ? 0 : paneWidth + Self.ribbonWidth }
    private func offset(_ side: DiffSide) -> CGFloat { side == .new ? offsets.new : offsets.old }
    private var horizontalLimit: CGFloat { max(longestLine + 40 - (paneWidth - gutterWidth), 0) }

    private func side(at point: CGPoint) -> DiffSide? {
        if point.x < paneWidth { return .new }
        return point.x >= paneStart(.old) ? .old : nil
    }

    private func buttonFrame(_ side: DiffSide, line: Int) -> CGRect {
        let size = min(Self.buttonSize, theme.lineHeight)
        return CGRect(x: paneStart(side) + gutterWidth - size - 2,
                      y: diffLayout.side(side).top(of: line) - offset(side) + (theme.lineHeight - size) / 2,
                      width: size, height: size)
    }

    var changeMarks: [(range: ClosedRange<CGFloat>, color: NSColor)] {
        guard let diff, diffLayout.height > 0 else { return [] }
        return diff.blocks.filter(\.isChange).map { block in
            let side: DiffSide = block.new.isEmpty ? .old : .new
            let lines = side == .new ? block.new : block.old
            let layout = diffLayout.side(side), height = max(layout.height, 1)
            return (layout.top(of: lines.lowerBound) / height...layout.top(of: lines.upperBound) / height,
                    changeColors.color(for: block))
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        theme.background.setFill()
        bounds.fill()
        guard let diff, let context = NSGraphicsContext.current?.cgContext else { return }
        for (block, frame) in zip(diff.blocks, diffLayout.frames) where block.isChange {
            drawBand(frame, color: changeColors.color(for: block).withAlphaComponent(theme.isDark ? 0.2 : 0.14))
        }
        for (index, fold) in folds.enumerated() { drawFold(fold, isHovered: index == hoveredFold) }
        for item in commented { drawRange(item.side, item.lines, isActive: item.isDraft) }
        if let picked { drawRange(picked.side, min(picked.anchor, picked.head)...max(picked.anchor, picked.head), isActive: true) }
        for side in [DiffSide.new, .old] { drawText(side, diff.text(side), in: context) }
        if let button = picked.map({ ($0.side, $0.head) }) ?? hovered { drawButton(button.0, line: button.1) }
    }

    /// Marks the lines of a comment with a bar, and with a color behind them while the comment is being made.
    private func drawRange(_ side: DiffSide, _ lines: ClosedRange<Int>, isActive: Bool) {
        // The comment right below a single line already shows which one it is about.
        guard isActive || lines.count > 1 else { return }
        let layout = diffLayout.side(side), last = min(lines.upperBound, layout.lineCount - 1)
        guard lines.lowerBound <= last else { return }
        let top = layout.top(of: lines.lowerBound) - offset(side)
        let frame = CGRect(x: paneStart(side), y: top, width: paneWidth, height: layout.top(of: last) - offset(side) + theme.lineHeight - top)
        guard frame.intersects(bounds) else { return }
        if isActive {
            NSColor.systemYellow.withAlphaComponent(theme.isDark ? 0.16 : 0.22).setFill()
            frame.fill(using: .sourceOver)
        }
        NSColor.controlAccentColor.withAlphaComponent(isActive ? 1 : 0.6).setFill()
        CGRect(x: frame.minX, y: frame.minY, width: 3, height: frame.height).fill(using: .sourceOver)
    }

    /// Fills a stretch of both sides, and joins them in the middle.
    private func drawBand(_ frame: DiffLayout.Frame, color: NSColor) {
        let new = frame.new.lowerBound - offsets.new...frame.new.upperBound - offsets.new
        let old = frame.old.lowerBound - offsets.old...frame.old.upperBound - offsets.old
        guard max(new.upperBound, old.upperBound) >= 0, min(new.lowerBound, old.lowerBound) <= bounds.height else { return }

        // A side without lines still gets a thin line, which shows where the others belong.
        let left = paneWidth, right = paneStart(.old), middle = (left + right) / 2
        let path = NSBezierPath()
        path.move(to: CGPoint(x: 0, y: new.lowerBound))
        path.line(to: CGPoint(x: left, y: new.lowerBound))
        path.curve(to: CGPoint(x: right, y: old.lowerBound),
                   controlPoint1: CGPoint(x: middle, y: new.lowerBound), controlPoint2: CGPoint(x: middle, y: old.lowerBound))
        path.line(to: CGPoint(x: bounds.width, y: old.lowerBound))
        path.line(to: CGPoint(x: bounds.width, y: max(old.upperBound, old.lowerBound + 1)))
        path.line(to: CGPoint(x: right, y: max(old.upperBound, old.lowerBound + 1)))
        path.curve(to: CGPoint(x: left, y: max(new.upperBound, new.lowerBound + 1)),
                   controlPoint1: CGPoint(x: middle, y: max(old.upperBound, old.lowerBound + 1)),
                   controlPoint2: CGPoint(x: middle, y: max(new.upperBound, new.lowerBound + 1)))
        path.line(to: CGPoint(x: 0, y: max(new.upperBound, new.lowerBound + 1)))
        path.close()
        color.setFill()
        path.fill()
    }

    private func frame(of fold: DiffFold) -> DiffLayout.Frame {
        func range(_ side: DiffSide) -> ClosedRange<CGFloat> {
            let layout = diffLayout.side(side), lines = fold.lines(side)
            return layout.top(of: lines.lowerBound)...layout.top(of: lines.upperBound)
        }
        return .init(new: range(.new), old: range(.old))
    }

    private func drawFold(_ fold: DiffFold, isHovered: Bool) {
        let frame = frame(of: fold)
        guard max(frame.new.upperBound - offsets.new, frame.old.upperBound - offsets.old) >= 0,
              min(frame.new.lowerBound - offsets.new, frame.old.lowerBound - offsets.old) <= bounds.height else { return }
        drawBand(frame, color: theme.color(.plain).withAlphaComponent(isHovered ? 0.14 : 0.06))
        let text = NSAttributedString(string: "↕  \(fold.new.count) unchanged lines", attributes: [
            .font: NSFont.systemFont(ofSize: theme.font.pointSize * 0.85),
            .foregroundColor: isHovered ? theme.color(.plain) : theme.lineNumber,
        ])
        for (side, range) in [(DiffSide.new, frame.new), (.old, frame.old)] {
            let middle = (range.lowerBound + range.upperBound) / 2 - offset(side)
            text.draw(at: CGPoint(x: paneStart(side) + gutterWidth, y: middle - text.size().height / 2))
        }
    }

    private func foldIndex(at point: CGPoint) -> Int? {
        side(at: point).flatMap { diffLayout.side($0).foldIndex(at: point.y + offset($0)) }
    }

    private func drawText(_ side: DiffSide, _ text: FileText, in context: CGContext) {
        let layout = diffLayout.side(side), offset = offset(side), start = paneStart(side)
        let textStart = start + gutterWidth
        let baseline = ((theme.lineHeight - theme.font.ascender + theme.font.descender) / 2 + theme.font.ascender).rounded()

        var line = layout.firstLine(below: offset)
        while line < layout.lineCount {
            let y = layout.top(of: line) - offset
            guard y < bounds.height else { break }
            defer { line = layout.visibleLine(from: line + 1) }

            let number = cachedNumber(line + 1)
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: textStart - Self.buttonSize - 8 - number.width, y: y + baseline)
            CTLineDraw(number.line, context)

            let drawn = cachedLine(line, side)
            context.saveGState()
            context.clip(to: CGRect(x: textStart, y: y, width: paneWidth - gutterWidth, height: theme.lineHeight))
            if let emphasis = text.emphasis[line], emphasis.length > 0 {
                fill(emphasis.location..<NSMaxRange(emphasis), of: drawn, x: textStart, y: y,
                     with: (block(at: line, side).map(changeColors.color) ?? .systemRed).withAlphaComponent(0.3))
            }
            for range in TextSearch.ranges(of: searchTerm, in: text.lines[line]) {
                let isCurrent = currentMatch == TextPlace(side: side, line: line, range: range)
                fill(range.location..<NSMaxRange(range), of: drawn, x: textStart, y: y,
                     with: .systemYellow.withAlphaComponent(isCurrent ? 0.45 : 0.25), hasBorder: isCurrent)
            }
            if let selected = selectedCharacters(in: line, side) {
                fill(selected, of: drawn, x: textStart, y: y, with: theme.selection)
            }
            if let place = linkedSymbol?.place, place.side == side, place.line == line {
                let from = CTLineGetOffsetForStringIndex(drawn, place.range.location, nil)
                let to = CTLineGetOffsetForStringIndex(drawn, NSMaxRange(place.range), nil)
                theme.color(.plain).setFill()
                CGRect(x: textStart - horizontalScroll + from, y: y + baseline + 2, width: to - from, height: 1).fill()
            }
            context.textPosition = CGPoint(x: textStart - horizontalScroll, y: y + baseline)
            CTLineDraw(drawn, context)
            context.restoreGState()
        }
    }

    private func block(at line: Int, _ side: DiffSide) -> DiffBlock? {
        diff?.blocks.first { ($0.isChange) && (side == .new ? $0.new : $0.old).contains(line) }
    }

    private func fill(_ range: Range<Int>, of line: CTLine, x: CGFloat, y: CGFloat, with color: NSColor, hasBorder: Bool = false) {
        let from = CTLineGetOffsetForStringIndex(line, range.lowerBound, nil)
        let to = CTLineGetOffsetForStringIndex(line, range.upperBound, nil)
        color.setFill()
        let frame = CGRect(x: x - horizontalScroll + from, y: y, width: max(to - from, 3), height: theme.lineHeight)
        frame.fill(using: .sourceOver)
        if hasBorder {
            color.withAlphaComponent(1).setStroke()
            let border = NSBezierPath(rect: frame.insetBy(dx: 0.75, dy: 0.75))
            border.lineWidth = 1.5
            border.stroke()
        }
    }

    private func drawButton(_ side: DiffSide, line: Int) {
        let frame = buttonFrame(side, line: line)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5).fill()
        NSColor.white.setStroke()
        let plus = NSBezierPath()
        plus.lineWidth = 2
        plus.lineCapStyle = .round
        plus.move(to: CGPoint(x: frame.midX - 4, y: frame.midY))
        plus.line(to: CGPoint(x: frame.midX + 4, y: frame.midY))
        plus.move(to: CGPoint(x: frame.midX, y: frame.midY - 4))
        plus.line(to: CGPoint(x: frame.midX, y: frame.midY + 4))
        plus.stroke()
    }

    private func cachedNumber(_ number: Int) -> (line: CTLine, width: CGFloat) {
        if let cached = cachedNumbers[number] { return cached }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(number), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: theme.font.pointSize * 0.8, weight: .regular),
            .foregroundColor: theme.lineNumber,
        ]))
        let entry = (line: line, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        cachedNumbers[number] = entry
        return entry
    }

    /// Longer lines are cut on screen, because laying them out would stall scrolling.
    private static let drawnCharacters = 4000

    private func cachedLine(_ index: Int, _ side: DiffSide) -> CTLine {
        if let line = cachedLines[side]?[index] { return line }
        let text = diff?.text(side) ?? FileText()
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = []
        paragraph.defaultTabInterval = 4 * ("0" as NSString).size(withAttributes: [.font: theme.font]).width
        let string = NSMutableAttributedString(string: String(text.lines[index].prefix(Self.drawnCharacters)), attributes: [
            .font: theme.font, .foregroundColor: theme.color(.plain), .paragraphStyle: paragraph,
        ])
        if text.tokens.indices.contains(index) {
            for run in text.tokens[index] where NSMaxRange(run.range) <= string.length {
                string.addAttributes([.font: theme.font(run.token), .foregroundColor: theme.color(run.token)], range: run.range)
            }
        }
        let line = CTLineCreateWithAttributedString(string)
        cachedLines[side, default: [:]][index] = line
        return line
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { updateHover() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let modifierMonitor { NSEvent.removeMonitor(modifierMonitor) }
        // flagsChanged only reaches the view with the focus, which may be a comment.
        modifierMonitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.updateHover(modifiers: event.modifierFlags)
            return event
        }
    }

    override func mouseExited(with event: NSEvent) {
        linkedSymbol = nil
        hoveredFold = nil
        if hovered != nil {
            hovered = nil
            needsDisplay = true
        }
    }

    private func updateHover(modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let isOverCard = cards.values.contains { !$0.view.isHidden && $0.view.frame.contains(point) }
        var target: (side: DiffSide, line: Int)?
        if bounds.contains(point), !isOverCard, let side = side(at: point),
           let line = diffLayout.side(side).line(at: point.y + offset(side)) { target = (side, line) }
        if target?.side != hovered?.side || target?.line != hovered?.line {
            hovered = target
            needsDisplay = true
        }
        hoveredFold = bounds.contains(point) && !isOverCard ? foldIndex(at: point) : nil
        let isOverText = target != nil && point.x >= paneStart(target!.side) + gutterWidth
        linkedSymbol = isOverText && modifiers.contains(.command) ? symbol(at: point) : nil
        if bounds.contains(point), !isOverCard {
            (linkedSymbol != nil || hoveredFold != nil ? NSCursor.pointingHand : isOverText ? .iBeam : .arrow).set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        selection = nil
        needsDisplay = true
        let point = convert(event.locationInWindow, from: nil)
        if let path = diff?.file.path { model.focus(path) }
        if let index = foldIndex(at: point) { return unfold(folds[index]) }
        guard let side = side(at: point) else { return }
        if point.x < paneStart(side) + gutterWidth {
            guard let line = diffLayout.side(side).line(at: point.y + offset(side)),
                  buttonFrame(side, line: line).insetBy(dx: -3, dy: -3).contains(point) else { return }
            picked = (side, line, line)
            return
        }
        if event.modifierFlags.contains(.command) {
            if let symbol = symbol(at: point) { showDefinition(of: symbol) }
            return
        }
        guard let position = position(at: point, on: side) else { return }
        if event.clickCount > 1 {
            selectWord(at: position, on: side)
        } else {
            selection = (side, position, position)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let picked {
            self.picked?.head = nearestLine(at: convert(event.locationInWindow, from: nil), on: picked.side)
            scrollView?.documentView?.autoscroll(with: event)
            needsDisplay = true
            return
        }
        guard let current = selection,
              let head = position(at: convert(event.locationInWindow, from: nil), on: current.side) else { return }
        selection?.head = head
        scrollView?.documentView?.autoscroll(with: event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let picked else { return }
        self.picked = nil
        needsDisplay = true
        model.startDraft(side: picked.side, lines: min(picked.anchor, picked.head) + 1...max(picked.anchor, picked.head) + 1, in: diff)
        updateHover()
    }

    /// The line at a point, the one above it in the room for comments, and the first or the last one outside the text.
    private func nearestLine(at point: CGPoint, on side: DiffSide) -> Int {
        let layout = diffLayout.side(side), y = point.y + offset(side)
        return layout.line(at: y) ?? max(layout.firstLine(below: y) - 1, 0)
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            let limited = min(max(horizontalScroll - event.scrollingDeltaX, 0), horizontalLimit)
            if limited != horizontalScroll {
                horizontalScroll = limited
                needsDisplay = true
            }
        } else {
            scrollView?.scrollWheel(with: event)
        }
    }

    // MARK: Definitions

    private func symbol(at point: CGPoint) -> SymbolUse? {
        guard let diff, let side = side(at: point), let line = diffLayout.side(side).line(at: point.y + offset(side)),
              let position = position(at: point, on: side),
              let symbol = SymbolUse(
                  in: diff.text(side), side: side, line: line, character: position.character, language: .forFile(diff.file.name)),
              frame(of: symbol.place).insetBy(dx: -1, dy: 0).contains(point) else { return nil }
        return symbol
    }

    private func frame(of place: TextPlace) -> CGRect {
        let line = cachedLine(place.line, place.side)
        let from = CTLineGetOffsetForStringIndex(line, place.range.location, nil)
        let to = CTLineGetOffsetForStringIndex(line, NSMaxRange(place.range), nil)
        return CGRect(x: paneStart(place.side) + gutterWidth - horizontalScroll + from,
                      y: diffLayout.side(place.side).top(of: place.line) - offset(place.side),
                      width: to - from, height: theme.lineHeight)
    }

    private func showDefinition(of symbol: SymbolUse) {
        guard let shown = diff else { return }
        let path = shown.file.path
        Task {
            let definitions = await model.definitions(of: symbol, in: shown)
            // The user may have moved on meanwhile.
            guard diff?.file.path == path, diff?.text(symbol.place.side).lines.indices.contains(symbol.place.line) == true
            else { return }
            let others = definitions.filter { $0.path != path || $0.place != symbol.place }
            if others.isEmpty {
                showNote(definitions.isEmpty ? "No definition of “\(symbol.name)” in this repository" : "This is the definition",
                         at: symbol.place)
            } else if others.count == 1 {
                model.go(to: others[0], from: symbol, in: path)
            } else {
                showMenu(of: others, for: symbol, in: path)
            }
        }
    }

    private func showNote(_ text: String, at place: TextPlace) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: Text(text).padding(10))
        popover.show(relativeTo: frame(of: place), of: self, preferredEdge: .minY)
    }

    private func showMenu(of definitions: [Definition], for symbol: SymbolUse, in path: String) {
        let menu = NSMenu()
        for definition in definitions.prefix(30) {
            let name = definition.typeName.map { "\($0).\(symbol.name)" } ?? symbol.name
            let item = NSMenuItem(
                title: "\(name) — \((definition.path as NSString).lastPathComponent):\(definition.place.line + 1)",
                action: #selector(chooseDefinition), keyEquivalent: "")
            item.target = self
            item.toolTip = definition.path
            item.representedObject = { [model] in model.go(to: definition, from: symbol, in: path) }
            menu.addItem(item)
        }
        if definitions.count > 30 { menu.addItem(withTitle: "and \(definitions.count - 30) more", action: nil, keyEquivalent: "") }
        let frame = frame(of: symbol.place)
        menu.popUp(positioning: nil, at: CGPoint(x: frame.minX, y: frame.maxY + 4), in: self)
    }

    @objc private func chooseDefinition(_ item: NSMenuItem) { (item.representedObject as? () -> Void)?() }

    // MARK: Selecting and copying

    func select(_ place: TextPlace) {
        guard diff?.text(place.side).lines.indices.contains(place.line) == true else { return }
        selection = (place.side, Position(line: place.line, character: place.range.location),
                     Position(line: place.line, character: NSMaxRange(place.range)))
        needsDisplay = true
    }

    private func position(at point: CGPoint, on side: DiffSide) -> Position? {
        let layout = diffLayout.side(side)
        guard layout.lineCount > 0 else { return nil }
        let y = point.y + offset(side)
        let line = layout.line(at: y) ?? min(max(layout.firstLine(below: y), 0), layout.lineCount - 1)
        let x = point.x - paneStart(side) - gutterWidth + horizontalScroll
        return Position(line: line, character: max(CTLineGetStringIndexForPosition(cachedLine(line, side), CGPoint(x: x, y: 0)), 0))
    }

    private func selectWord(at position: Position, on side: DiffSide) {
        guard let text = diff?.text(side).lines[position.line], position.character < text.utf16.count else { return }
        let range = NSAttributedString(string: text).doubleClick(at: position.character)
        selection = (side, Position(line: position.line, character: range.location),
                     Position(line: position.line, character: NSMaxRange(range)))
    }

    private func selectedCharacters(in line: Int, _ side: DiffSide) -> Range<Int>? {
        guard let selection, selection.side == side, selection.anchor != selection.head else { return nil }
        let from = min(selection.anchor, selection.head), to = max(selection.anchor, selection.head)
        guard line >= from.line, line <= to.line, let length = diff?.text(side).lines[line].utf16.count else { return nil }
        let start = line == from.line ? min(from.character, length) : 0
        let end = line == to.line ? min(to.character, length) : length
        return start <= end ? start..<end : nil
    }

    @objc func copy(_ sender: Any?) {
        guard let selection, let diff else { return }
        let from = min(selection.anchor.line, selection.head.line), to = max(selection.anchor.line, selection.head.line)
        let layout = diffLayout.side(selection.side)
        let text = (from...to).filter { !layout.isHidden($0) }.compactMap { line -> String? in
            selectedCharacters(in: line, selection.side).map {
                (diff.text(selection.side).lines[line] as NSString).substring(with: NSRange($0))
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text.joined(separator: "\n"), forType: .string)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(copy(_:)) || selection.map { $0.anchor != $0.head } ?? false
    }

    // MARK: Comments

    private enum CardID: Hashable {
        case comment(Int)
        case draft(UUID)
    }

    private struct Card {
        var view: NSHostingView<AnyView>
        var side: DiffSide
        /// 0-based.
        var line: Int
        /// Where it goes among the cards on the same line.
        var order: Int
        var height: CGFloat
    }

    /// Whether it holds what the user is writing, or measured heights, which would be lost with it.
    var hasCards: Bool { !cards.isEmpty }

    private func updateCards(comments: [ReviewComment], drafts: [Draft]) {
        var wanted: [CardID: (side: DiffSide, line: Int, order: Int, view: AnyView)] = [:]
        for comment in comments where !drafts.contains(where: { $0.number == comment.number }) {
            wanted[.comment(comment.number)] = (
                comment.side, comment.lines.upperBound - 1, comment.number, AnyView(CommentCard(model: model, comment: comment)))
        }
        for (index, draft) in drafts.enumerated() {
            wanted[.draft(draft.id)] = (
                draft.side, draft.lines.upperBound - 1, draft.number ?? .max - drafts.count + index, AnyView(DraftCard(model: model, draft: draft)))
        }
        for (id, card) in cards where wanted[id] == nil {
            card.view.removeFromSuperview()
            cards[id] = nil
        }
        for (id, item) in wanted {
            // A comment on a side that no longer has lines, such as of a deleted file, has nowhere to go.
            let count = diff?.text(item.side).lines.count ?? 0
            guard count > 0 else {
                cards[id]?.view.removeFromSuperview()
                cards[id] = nil
                continue
            }
            let line = min(max(item.line, 0), count - 1)
            // Measured at its own height, whatever the height of the view around it, which follows from this.
            let root = AnyView(item.view
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { [weak self] in self?.setHeight($0, of: id) }
                .frame(maxHeight: .infinity, alignment: .top))
            if var card = cards[id] {
                card.view.rootView = root
                (card.side, card.line, card.order) = (item.side, line, item.order)
                cards[id] = card
            } else {
                let view = NSHostingView(rootView: root)
                view.sizingOptions = []
                addSubview(view)
                cards[id] = Card(view: view, side: item.side, line: line, order: item.order, height: 120)
            }
        }
    }

    private func setHeight(_ height: CGFloat, of id: CardID) {
        guard let card = cards[id], abs(card.height - height) > 0.5 else { return }
        cards[id]?.height = height
        // SwiftUI reports sizes in the middle of its own layout.
        DispatchQueue.main.async { self.rebuildLayout() }
    }

    private func placeCards() {
        let groups = Dictionary(grouping: cards.values) { "\($0.side.rawValue) \($0.line)" }
        for group in groups.values {
            guard let first = group.first else { continue }
            var y = diffLayout.side(first.side).top(of: first.line) + theme.lineHeight - offset(first.side)
            for card in group.sorted(by: { $0.order < $1.order }) {
                let frame = CGRect(x: paneStart(card.side) + gutterWidth, y: y,
                                   width: min(max(paneWidth - gutterWidth - 12, 200), 760), height: card.height)
                if card.view.frame != frame { card.view.frame = frame }
                card.view.isHidden = !frame.intersects(bounds)
                y += card.height
            }
        }
    }
}
