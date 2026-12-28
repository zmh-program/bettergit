import AppKit
import BetterGitCore

// Where the pages of a spread go for a width.
struct Spreading {
    static let margin: CGFloat = 24
    static let gap: CGFloat = 16
    static let label: CGFloat = 34

    let old, new: NSRect?
    let height: CGFloat

    init(_ booklet: Booklet, _ index: Int, width: CGFloat) {
        let spread = booklet.spreads[index]
        let room = max(120, width - 2 * Self.margin)
        func page(_ size: CGSize, x: CGFloat, width: CGFloat) -> NSRect {
            NSRect(x: x, y: 14, width: width, height: (width * size.height / max(size.width, 1)).rounded())
        }
        if booklet.isCompared {
            let column = min(((room - Self.gap) / 2).rounded(.down), 760)
            old = spread.old.map { _ in page(spread.oldSize, x: Self.margin, width: column) }
            new = spread.new.map { _ in page(spread.newSize, x: Self.margin + column + Self.gap, width: column) }
        } else {
            let column = min(room, 860)
            let frame = page(spread.newSize, x: ((width - column) / 2).rounded(), width: column)
            (old, new) = (spread.old == nil ? nil : frame, spread.new == nil ? nil : frame)
        }
        height = max(old?.maxY ?? 0, new?.maxY ?? 0) + Self.label
    }
}

final class SpreadView: NSView {
    private let booklet: Booklet
    private let index: Int
    private var images: [Side: CGImage] = [:]
    private var places: [Side: [CGRect]] = [:]
    private var query = ""
    private var tasks: [Task<Void, Never>] = []
    private var wanted: [Side: Int] = [:]

    init(_ booklet: Booklet, _ index: Int) {
        (self.booklet, self.index) = (booklet, index)
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(title)
        setAccessibilityValue(booklet.texts[index])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    private var title: String {
        let spread = booklet.spreads[index]
        let numbers = (spread.old.map { $0 + 1 }, spread.new.map { $0 + 1 })
        guard booklet.isCompared else { return "Page \(numbers.1 ?? numbers.0 ?? 1) of \(booklet.spreads.count)" }
        return switch numbers {
        case (let old?, let new?): old == new ? "Page \(new)" : "Page \(old) → \(new)"
        case (nil, let new?): "Page \(new) is new"
        case (let old?, nil): "Page \(old) was removed"
        case (nil, nil): ""
        }
    }

    override func setFrameSize(_ size: NSSize) {
        let isWider = size.width != frame.width
        super.setFrameSize(size)
        if isWider {
            needsDisplay = true
            develop()
        }
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        guard window == nil else { return }
        for task in tasks { task.cancel() }
        tasks = []
        wanted = [:]
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { develop() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var pages: [(side: Side, number: Int, frame: NSRect, marks: [CGRect])] {
        let spread = booklet.spreads[index]
        let places = Spreading(booklet, index, width: bounds.width)
        return [
            spread.old.flatMap { number in places.old.map { (.left, number, $0, spread.oldMarks) } },
            spread.new.flatMap { number in places.new.map { (.right, number, $0, spread.newMarks) } },
        ].compactMap { $0 }
    }

    private func develop() {
        guard bounds.width > 0 else { return }
        let scale = window?.backingScaleFactor ?? 2
        for page in pages {
            let width = Int(page.frame.width * scale)
            if let ready = Darkroom.shared.page(booklet, page.side, page.number, width) {
                images[page.side] = ready
                continue
            }
            guard wanted[page.side] != width else { continue }
            wanted[page.side] = width
            tasks.append(
                Task { [weak self, booklet] in
                    let image = await Darkroom.shared.develop(booklet, page.side, page.number, width)
                    guard !Task.isCancelled, let self, let image, wanted[page.side] == width else { return }
                    images[page.side] = image
                    needsDisplay = true
                })
        }
    }

    func highlight(_ search: Search) {
        let query = search.matches[booklet.id]?[index] == nil ? "" : search.query
        guard query != self.query else { return }
        self.query = query
        places = [:]
        needsDisplay = true
        guard !query.isEmpty else { return }
        for page in pages {
            tasks.append(
                Task { [weak self, booklet] in
                    let found = await booklet.press.places(of: query, page.side, page.number)
                    guard !Task.isCancelled, let self, self.query == query else { return }
                    places[page.side] = found
                    needsDisplay = true
                })
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        Theme.surface.setFill()
        dirtyRect.fill()
        for page in pages {
            // A page is paper before its words are there, so nothing flashes when they come.
            NSColor.white.setFill()
            page.frame.fill()
            if let image = images[page.side] {
                context.saveGState()
                context.interpolationQuality = .high
                context.translateBy(x: page.frame.minX, y: page.frame.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: page.frame.size))
                context.restoreGState()
            }
            context.saveGState()
            context.setBlendMode(.multiply)
            func fill(_ marks: [CGRect], _ color: NSColor) {
                color.setFill()
                for mark in marks {
                    let place = NSRect(
                        x: page.frame.minX + mark.minX * page.frame.width,
                        y: page.frame.minY + mark.minY * page.frame.height,
                        width: mark.width * page.frame.width, height: mark.height * page.frame.height)
                    NSBezierPath(roundedRect: place.insetBy(dx: -2, dy: -1), xRadius: 4, yRadius: 4).fill()
                }
            }
            fill(page.marks, page.side == .left ? Self.gone : Self.fresh)
            fill(places[page.side] ?? [], Self.found)
            context.restoreGState()
            Theme.line.setStroke()
            let edge = NSBezierPath(rect: page.frame.insetBy(dx: -0.5, dy: -0.5))
            edge.stroke()
        }
        let caption = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular),
                .foregroundColor: Theme.secondary,
            ])
        let bottom = pages.map(\.frame.maxY).max() ?? 0
        caption.draw(at: NSPoint(x: pages.first?.frame.minX ?? Spreading.margin, y: bottom + 7))
    }

    // Paper is white in every appearance, and so are the colours on it.
    private static let gone = NSColor(srgbRed: 1, green: 0.84, blue: 0.84, alpha: 1)
    private static let fresh = NSColor(srgbRed: 0.8, green: 0.94, blue: 0.84, alpha: 1)
    private static let found = NSColor(srgbRed: 1, green: 0.86, blue: 0.45, alpha: 1)
}
