import AppKit
import BetterGitCore

@MainActor
final class FileHeader: NSView {
    enum Action { case toggle, expand, view, turn, copyPath, open, reveal }

    private struct Content: Equatable {
        var path = "", oldPath: String?
        var kind: ChangeKind?
        // What the file is when it is not code, said before its name.
        var tag: String?
        var tier: Tier?
        var comment: String?
        // What the file amounts to when none of it has to be read.
        var verdict: String?
        var additions = 0, deletions = 0, threads = 0, open = 0
        var isCollapsed = false, isExpanded = false, isPinned = false, canExpand = false
        // A file that is not counted stands back behind the ones that are.
        var isQuiet = false
        // Nothing while it cannot be said, such as before the change is loaded.
        var isViewed: Bool?
        // Nothing for a file that has only one way to be shown.
        var isRendered: Bool?
        // Whether that other way is what the change means, and whether its lines wait inside of it.
        var hasMeaning = false, isBare = false

        var controls: CGFloat { (canExpand ? 52 : 20) + (isViewed == nil ? 0 : 30) + (isRendered == nil ? 0 : 30) }
    }

    // The words of a header are set once and drawn again as it pins, folds and is pressed.
    private struct Words {
        var tags: [(line: CTLine, width: CGFloat, fill: NSColor)]
        var title: CTLine
        var left: CGFloat
        var room: CGFloat
        var trailing: [(line: CTLine, width: CGFloat, gap: CGFloat)]
    }

    // Looking a symbol up takes about as long as drawing a header, so all headers share theirs.
    private enum Symbol {
        static let expand = make("arrow.up.and.line.horizontal.and.arrow.down", 12)
        static let contract = make("arrow.down.and.line.horizontal.and.arrow.up", 12)
        static let unread = make("circle", 13)
        static let read = make("checkmark.circle.fill", 13)
        static let source = make("chevron.left.forwardslash.chevron.right", 11.5)
        static let rendered = make("text.page", 13)
        static let meaning = make("list.bullet", 13)

        private static func make(_ name: String, _ size: CGFloat) -> NSImage? {
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
        }
    }

    static let titleFont = NSFont.systemFont(ofSize: 13.5)
    static let nameFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    static let countFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    private static let tagFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)

    private var content = Content()
    private var words: Words?
    private var perform: ((Action) -> Void)?
    private weak var represented: Block?
    private var isTrackingPress = false
    private var isPressed = false
    private let expand = NSButton()
    private let check = NSButton()
    private let face = NSButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.zPosition = 1
        for (button, action) in [
            (expand, #selector(expandContext)), (check, #selector(view)), (face, #selector(turn)),
        ] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.target = self
            button.action = action
            button.isHidden = true
            addSubview(button)
        }
        expand.contentTintColor = Theme.secondary
        face.contentTintColor = Theme.secondary
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    func show(
        _ block: Block, isPinned: Bool, isViewed: Bool? = nil, isQuiet: Bool = false, note: Insight.Note? = nil,
        verdict: String? = nil, perform: @escaping (Action) -> Void
    ) {
        if represented !== block {
            represented = block
            cancelPress()
        }
        self.perform = perform
        let content = Content(
            path: block.path, oldPath: block.change?.oldPath, kind: block.change?.kind, tag: block.part.tag,
            tier: note.map(Tier.init), comment: note?.comment, verdict: verdict,
            additions: block.change?.additions ?? 0,
            deletions: block.change?.deletions ?? 0, threads: block.anchors.values.reduce(0) { $0 + $1.count },
            open: block.openThreads, isCollapsed: block.isCollapsed,
            isExpanded: block.isFullyRevealed, isPinned: isPinned, canExpand: block.canExpand,
            isQuiet: isQuiet, isViewed: isViewed,
            isRendered: block.hasFaces ? block.isRendered || block.isBrief : nil, hasMeaning: block.hasMeaning,
            isBare: block.isBare
        )
        guard content != self.content else { return }
        let old = self.content
        self.content = content
        needsDisplay = true
        if content.comment != old.comment || content.kind != old.kind {
            toolTip = [content.kind.map { ReaderMark.change($0).label }, content.comment.map(NoteText.opening)]
                .compactMap { $0 }.joined(separator: "\n")
        }
        var worded = (old, content)
        (worded.0.isPinned, worded.0.isCollapsed) = (false, false)
        (worded.1.isPinned, worded.1.isCollapsed) = (false, false)
        if worded.0 != worded.1 { words = nil }
        // A button asked to show what it shows already still lays itself out again.
        let titles = content.isBare ? ("Fold all lines", "Show all lines") : ("Show changes only", "Show full file")
        let title = content.isExpanded ? titles.0 : titles.1
        if expand.toolTip != title {
            expand.image = content.isExpanded ? Symbol.contract : Symbol.expand
            expand.toolTip = title
            expand.setAccessibilityLabel(title)
        }
        let isRead = content.isViewed == true
        let mark = isRead ? Symbol.read : Symbol.unread
        if check.image !== mark {
            let title = isRead ? "Viewed. Click to mark as unread (V)" : "Mark as viewed (V)"
            check.image = mark
            check.contentTintColor = isRead ? Theme.added : Theme.faint
            check.toolTip = title
            check.setAccessibilityLabel(title)
        }
        if let isRendered = content.isRendered {
            let title =
                isRendered ? "Show source (M)" : content.hasMeaning ? "Show semantic diff (M)" : "Show rendered (M)"
            if face.toolTip != title {
                face.image = isRendered ? Symbol.source : content.hasMeaning ? Symbol.meaning : Symbol.rendered
                face.toolTip = title
                face.setAccessibilityLabel(title)
            }
        }
        if face.isHidden != (content.isRendered == nil) { face.isHidden = content.isRendered == nil }
        if expand.isHidden == content.canExpand { expand.isHidden = !content.canExpand }
        if check.isHidden != (content.isViewed == nil) { check.isHidden = content.isViewed == nil }
        if content.controls != old.controls { needsLayout = true }
    }

    override func accessibilityLabel() -> String? {
        let tags = [content.tier?.tag, content.tag].compactMap { $0 }.map { "\($0), " }.joined()
        return "\(content.path), \(tags)\(content.additions) additions, \(content.deletions) deletions"
            + (content.kind.map { ", " + ReaderMark.change($0).label } ?? "")
            + (content.verdict.map { ", \($0)" } ?? "")
            + (content.open > 0 ? ", \(Subject.count(content.open, "open thread"))" : "")
    }

    override func isAccessibilityExpanded() -> Bool { !content.isCollapsed }

    override func setFrameSize(_ size: NSSize) {
        if size != frame.size {
            words = nil
            needsDisplay = true
            needsLayout = true
        }
        super.setFrameSize(size)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        words = nil
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        var right = bounds.width - 14
        for (button, isShown) in [
            (expand, content.canExpand), (check, content.isViewed != nil), (face, content.isRendered != nil),
        ] where isShown {
            let frame = NSRect(x: right - 28, y: 8, width: 28, height: 28)
            if button.frame != frame { button.frame = frame }
            right -= 30
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // Code passes under the header, so it reaches from edge to edge. What is pressed is a plate on it.
        Theme.raised.setFill()
        bounds.fill()
        if isPressed {
            Theme.hover.setFill()
            context.fill(plate: bounds.insetBy(dx: 6, dy: 4))
        }
        if content.isPinned || content.isCollapsed {
            Theme.line.setFill()
            NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        }
        if content.kind != nil { Chevron.draw(isFolded: content.isCollapsed, in: self, context) }

        let words = words ?? makeWords()
        self.words = words
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        var right = bounds.width - content.controls
        for piece in words.trailing {
            right -= piece.width
            context.textPosition = NSPoint(x: right, y: Self.baseline(of: Self.countFont, in: bounds.height))
            CTLineDraw(piece.line, context)
            right -= piece.gap
        }
        let y = (bounds.midY - 8).rounded()
        if let tier = content.tier {
            ReaderMark.bell(tier).draw(in: NSRect(x: right - 16, y: y, width: 16, height: 16), context)
        }
        if let kind = content.kind {
            ReaderMark.change(kind).draw(in: NSRect(x: words.left - 22, y: y, width: 16, height: 16), context)
        }
        var edge: CGFloat = content.kind == nil ? 20 : 38
        for tag in words.tags {
            let frame = NSRect(x: edge, y: ((bounds.height - 20) / 2).rounded(), width: tag.width + 14, height: 20)
            tag.fill.setFill()
            NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6).fill()
            context.textPosition = NSPoint(x: frame.minX + 7, y: Self.baseline(of: Self.tagFont, in: bounds.height))
            CTLineDraw(tag.line, context)
            edge = frame.maxX + 8
        }
        context.textPosition = NSPoint(x: words.left, y: Self.baseline(of: Self.titleFont, in: bounds.height))
        CTLineDraw(words.title, context)
    }

    // Where the system puts the baseline of one line of text centered in a height.
    static func baseline(of font: NSFont, in height: CGFloat) -> CGFloat {
        let ascent = font.ascender.rounded()
        return (height - ascent - (-font.descender).rounded()) / 2 + ascent
    }

    private func makeWords() -> Words {
        let ink = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        func line(_ text: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: font, ink: color.cgColor])
        }
        var trailing: [(line: CTLine, width: CGFloat, gap: CGFloat)] = []
        func count(_ text: String, _ color: NSColor, gap: CGFloat = 8) {
            let line = CTLineCreateWithAttributedString(line(text, Self.countFont, color))
            trailing.append((line, CTLineGetTypographicBounds(line, nil, nil, nil), gap))
        }
        if content.deletions > 0 { count("−\(content.deletions.formatted())", Theme.removed) }
        if content.additions > 0 { count("+\(content.additions.formatted())", Theme.added, gap: 14) }
        // A thread that nobody has settled asks to be read, wherever its file stands. Settled ones only say so.
        if content.open > 0 {
            count(Subject.count(content.open, "open thread"), Theme.attention, gap: 14)
        } else if content.threads > 0 {
            count("\(content.threads) resolved", Theme.faint, gap: 14)
        }
        if let verdict = content.verdict { count(verdict, Theme.secondary, gap: 14) }
        let title = NSMutableAttributedString()
        func append(_ path: String, isPrimary: Bool) {
            let folder = path.lastIndex(of: "/").map { path[...$0] } ?? ""
            title.append(line(String(folder), Self.titleFont, Theme.secondary))
            title.append(
                line(
                    String(path.dropFirst(folder.count)), isPrimary ? Self.nameFont : Self.titleFont,
                    isPrimary && content.isViewed != true && !content.isQuiet && content.verdict == nil
                        ? Theme.text : Theme.secondary))
        }
        if let old = content.oldPath, old != content.path {
            append(old, isPrimary: false)
            title.append(line("  →  ", Self.titleFont, Theme.faint))
        }
        append(content.path, isPrimary: true)
        var tags: [(line: CTLine, width: CGFloat, fill: NSColor)] = []
        func tag(_ text: String, _ color: NSColor, fill: NSColor) {
            let line = CTLineCreateWithAttributedString(line(text, Self.tagFont, color))
            tags.append((line, CTLineGetTypographicBounds(line, nil, nil, nil).rounded(.up), fill))
        }
        if let kind = content.tag { tag(kind, Theme.secondary, fill: Theme.line) }
        let left = (content.kind == nil ? 20 : 60) + tags.reduce(0) { $0 + $1.width + 22 }
        let right =
            bounds.width - content.controls - (content.tier == nil ? 0 : 24)
            - trailing.reduce(0) { $0 + $1.width + $1.gap }
        let room = max(right - left, 40)
        let whole = CTLineCreateWithAttributedString(title)
        let dots = CTLineCreateWithAttributedString(line("…", Self.titleFont, Theme.secondary))
        return Words(
            tags: tags, title: CTLineCreateTruncatedLine(whole, room, .start, dots) ?? whole, left: left, room: room,
            trailing: trailing)
    }

    @objc private func expandContext() { perform?(.expand) }
    @objc private func view() { perform?(.view) }
    @objc private func turn() { perform?(.turn) }

    override func mouseDown(with event: NSEvent) {
        // A press on a header that code is passing under stops the code, and does no more than that.
        if (superview as? Canvas)?.catchGlide() == true { return }
        guard content.kind != nil else { return }
        isTrackingPress = true
        isPressed = true
        needsDisplay = true
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(cancelPress), name: NSWindow.didResignKeyNotification, object: window)
        }
    }

    // A press that the window loses, or that its file is taken away from, folds nothing when it is let go.
    @objc private func cancelPress() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        isTrackingPress = false
        guard isPressed else { return }
        isPressed = false
        needsDisplay = true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        cancelPress()
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTrackingPress else { return }
        let isInside = bounds.contains(convert(event.locationInWindow, from: nil))
        guard isInside != isPressed else { return }
        isPressed = isInside
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isTrackingPress else { return }
        cancelPress()
        if !isHiddenOrHasHiddenAncestor, bounds.contains(convert(event.locationInWindow, from: nil)) {
            perform?(.toggle)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { superview?.menu(for: event) }

    override func accessibilityPerformPress() -> Bool {
        perform?(.toggle)
        return true
    }
}

// The chevron that folds a row as tall as a header. It is drawn once for each appearance and scale, on the pixels
// it lands on, and stamped from then on.
@MainActor enum Chevron {
    private struct Key: Hashable {
        let isFolded: Bool
        let appearance: NSAppearance.Name
        let scale: CGFloat
    }

    private static var stamps: [Key: (image: CGImage, frame: NSRect)] = [:]

    static func draw(isFolded: Bool, in view: NSView, top: CGFloat = 0, _ context: CGContext) {
        let scale = view.window?.backingScaleFactor ?? 2
        let key = Key(isFolded: isFolded, appearance: view.effectiveAppearance.name, scale: scale)
        guard let stamp = stamps[key] ?? make(key) else { return }
        stamps[key] = stamp
        context.saveGState()
        context.translateBy(x: stamp.frame.minX, y: top + stamp.frame.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(stamp.image, in: CGRect(origin: .zero, size: stamp.frame.size))
        context.restoreGState()
    }

    private static func make(_ key: Key) -> (image: CGImage, frame: NSRect)? {
        guard
            let symbol = NSImage(
                systemSymbolName: key.isFolded ? "chevron.right" : "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(
                    .init(pointSize: 10, weight: .semibold).applying(.init(paletteColors: [Theme.secondary]))),
            let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        let size = symbol.size
        let origin = NSPoint(x: 22 - size.width / 2, y: (Metrics.header - size.height) / 2)
        let corner = NSPoint(x: (origin.x * key.scale).rounded(.down), y: (origin.y * key.scale).rounded(.down))
        let width = Int((size.width * key.scale).rounded(.up)) + 1
        let height = Int((size.height * key.scale).rounded(.up)) + 1
        guard
            let bitmap = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // The bitmap is the row's own pixels around the symbol, top down like the row.
        bitmap.translateBy(x: 0, y: CGFloat(height))
        bitmap.scaleBy(x: key.scale, y: -key.scale)
        bitmap.translateBy(x: -corner.x / key.scale, y: -corner.y / key.scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
        symbol.draw(in: NSRect(origin: origin, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let image = bitmap.makeImage() else { return nil }
        return (
            image,
            NSRect(
                x: corner.x / key.scale, y: corner.y / key.scale, width: CGFloat(width) / key.scale,
                height: CGFloat(height) / key.scale)
        )
    }
}
