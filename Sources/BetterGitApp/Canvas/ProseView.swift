import AppKit
import BetterGitCore

// Shows a galley. Words can be selected and links followed, and everything else is left to the canvas around it.
final class ProseView: NSTextView, NSTextViewDelegate {
    let galley: Galley
    var onLink: ((String) -> Void)?
    var onFocus: (() -> Void)?

    init(_ galley: Galley) {
        self.galley = galley
        super.init(frame: .zero, textContainer: galley.container)
        clipsToBounds = true
        isEditable = false
        isSelectable = true
        isRichText = true
        drawsBackground = true
        backgroundColor = Theme.surface
        isVerticallyResizable = false
        isHorizontallyResizable = false
        textContainerInset = .zero
        galley.container.widthTracksTextView = false
        galley.container.heightTracksTextView = false
        linkTextAttributes = [.foregroundColor: Theme.attention, .cursor: NSCursor.pointingHand]
        delegate = self
        galley.view = self
        setAccessibilityLabel("Document")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var textContainerOrigin: NSPoint { galley.inset }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        if galley.script.isCompared {
            for (index, span) in galley.spans.enumerated() where !span.isBlank {
                let kind = galley.script.entries[span.entry].kind
                if kind != .same { draw(kind, behind: index, in: rect) }
            }
        }
        for shape in galley.shapes where shape.frame.intersects(rect) {
            switch shape.kind {
            case .plate:
                Theme.plate.setFill()
                NSBezierPath(roundedRect: shape.frame, xRadius: 8, yRadius: 8).fill()
            case .rail:
                Theme.rail.setFill()
                NSBezierPath(roundedRect: shape.frame, xRadius: 1.5, yRadius: 1.5).fill()
            case .line:
                Theme.line.setFill()
                shape.frame.fill()
            }
        }
    }

    private func draw(_ kind: Manuscript.Kind, behind index: Int, in rect: NSRect) {
        let span = galley.spans[index]
        if kind == .changed, galley.key.side == nil {
            Theme.attention.withAlphaComponent(0.7).setFill()
            let rail = NSRect(x: galley.inset.x - 17, y: span.top, width: 3, height: span.bottom - span.top)
            NSBezierPath(roundedRect: rail, xRadius: 1.5, yRadius: 1.5).fill()
            return
        }
        let (top, bottom) = galley.band(index)
        let band = NSRect(x: 0, y: top, width: bounds.width, height: bottom - top)
        guard band.intersects(rect) else { return }
        let isAdded = kind == .added || kind == .changed && galley.key.side == .right
        (isAdded ? Theme.addedRow : Theme.removedRow).setFill()
        band.fill()
        let font = NSFont.monospacedSystemFont(ofSize: galley.key.size, weight: .regular)
        let sign = NSAttributedString(
            string: isAdded ? "+" : "−",
            attributes: [.font: font, .foregroundColor: isAdded ? Theme.added : Theme.removed])
        sign.draw(at: NSPoint(x: galley.inset.x - 20, y: span.baseline - font.ascender))
    }

    func highlight(_ search: Search) {
        let whole = NSRange(location: 0, length: galley.storage.length)
        galley.manager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: whole)
        guard let matches = search.matches[galley.script.id], !search.query.isEmpty else { return }
        for span in galley.spans where !span.isBlank {
            guard let ranges = matches[span.entry] else { continue }
            if galley.key.side == nil {
                for range in ranges {
                    let place = NSRange(location: span.start + range.lowerBound, length: range.count)
                    guard NSMaxRange(place) <= whole.length else { continue }
                    mark(place, isCurrent: search.isCurrent(galley.script.id, span.entry, range))
                }
            } else {
                let isCurrent = ranges.contains { search.isCurrent(galley.script.id, span.entry, $0) }
                var rest = span.range
                while rest.length > 0 {
                    let found = (string as NSString).range(of: search.query, options: .caseInsensitive, range: rest)
                    guard found.location != NSNotFound else { break }
                    mark(found, isCurrent: isCurrent)
                    rest = NSRange(location: NSMaxRange(found), length: NSMaxRange(span.range) - NSMaxRange(found))
                }
            }
        }
    }

    private func mark(_ range: NSRange, isCurrent: Bool) {
        galley.manager.addTemporaryAttribute(
            .backgroundColor, value: isCurrent ? Theme.currentMatch : Theme.match, forCharacterRange: range)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
        guard let address = (link as? URL)?.relativeString ?? link as? String else { return false }
        onLink?(address)
        return true
    }

    override func becomeFirstResponder() -> Bool {
        onFocus?()
        return super.becomeFirstResponder()
    }

    override func keyDown(with event: NSEvent) { nextResponder?.keyDown(with: event) }

    override func copy(_ sender: Any?) {
        let words = galley.words(in: selectedRange())
        guard words.length < selectedRange().length else { return super.copy(sender) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([words])
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = superview?.menu(for: event)
        guard let menu, selectedRange().length > 0 else { return menu }
        menu.insertItem(.separator(), at: 0)
        let titles: [(String, Selector)] = [
            ("Copy Location", #selector(Canvas.copyLocation(_:))),
            ("Copy with Location", #selector(Canvas.copyQuote(_:))),
            ("Copy", #selector(copy(_:))),
        ]
        for (title, action) in titles { menu.insertItem(withTitle: title, action: action, keyEquivalent: "", at: 0) }
        return menu
    }
}
