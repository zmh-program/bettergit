import UIKit

// Hides what scrolls under a bar. The system only blurs it there, and large code can still be read.
final class Cover: UIView {
    private let edge = UIView()

    // A line where the page goes on underneath.
    var hasEdge: Bool {
        get { !edge.isHidden }
        set { if edge.isHidden == newValue { edge.isHidden = !newValue } }
    }

    init() {
        super.init(frame: .zero)
        backgroundColor = Theme.surface
        isUserInteractionEnabled = false
        // Rows that come later are put on top of the others.
        layer.zPosition = 10
        edge.backgroundColor = Theme.line
        edge.isHidden = true
        addSubview(edge)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        edge.frame = CGRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5)
    }

    required init?(coder: NSCoder) { fatalError() }

    // Inside of what scrolls it has to follow the edge.
    func follow(_ page: UIScrollView) {
        frame = CGRect(x: 0, y: page.contentOffset.y, width: page.bounds.width, height: page.safeAreaInsets.top)
        hasEdge = page.contentOffset.y + page.adjustedContentInset.top > 0.5
    }
}

// A page of code that follows its width and the size of the text.
class CodeController: UITableViewController {
    // A point of the page that stays where it is while the lines around it are set anew: the row it is in, how far
    // into that row, and how far below the top edge.
    struct Hold {
        var row: Int
        let part, level: CGFloat
    }

    private let cover = Cover()
    private(set) var setting = Setting(size: 12, width: 0, digits: 1)
    private var pinch: CGFloat = 0
    // How far below the top edge two fingers came down. What stands between them stays there.
    private var grip: CGFloat?

    init() { super.init(style: .plain) }

    required init?(coder: NSCoder) { fatalError() }

    // How wide the numbers beside the lines are.
    var digits: Int { 0 }

    func lay() {}

    override func tableView(
        _ tableView: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        tableView.preview(for: configuration)
    }

    override func tableView(
        _ tableView: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        tableView.preview(for: configuration)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = Theme.surface
        tableView.separatorStyle = .none
        tableView.estimatedRowHeight = 0
        tableView.topEdgeEffect.isHidden = true
        tableView.bottomEdgeEffect.isHidden = true
        tableView.addSubview(cover)
        tableView.register(InkCell.self, forCellReuseIdentifier: "ink")
        tableView.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.update()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        cover.follow(tableView)
        if width != setting.width { update() }
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) { cover.follow(scrollView) }

    private var width: CGFloat { view.bounds.width - view.safeAreaInsets.left - view.safeAreaInsets.right }

    func update() {
        guard width > 0 else { return }
        setting = Setting(size: CodeSize.current, width: width, digits: digits)
        lay()
    }

    var top: CGFloat { tableView.contentOffset.y + tableView.adjustedContentInset.top }

    // What a new layout holds on to: the line under the fingers, or else the one at the top edge. The table also
    // counts the rows under the bar as visible, so the first of those is not where the page is.
    func hold() -> Hold? {
        guard top > 0.5 || grip != nil else { return nil }
        let level = grip ?? 0
        guard let path = tableView.indexPathForRow(at: CGPoint(x: 1, y: top + level + 0.5)) else { return nil }
        let row = tableView.rectForRow(at: path)
        return Hold(row: path.row, part: min(max((top + level - row.minY) / max(row.height, 1), 0), 1), level: level)
    }

    func stand(at hold: Hold) {
        guard hold.row < tableView.numberOfRows(inSection: 0) else { return }
        let inset = tableView.adjustedContentInset
        let limit = max(tableView.contentSize.height + inset.bottom - tableView.bounds.height, -inset.top)
        let row = tableView.rectForRow(at: IndexPath(row: hold.row, section: 0))
        let y = row.minY + hold.part * row.height - hold.level - inset.top
        tableView.contentOffset.y = min(max(y, -inset.top), limit)
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            pinch = CodeSize.current
            grip = gesture.location(in: tableView).y - top
        case .changed:
            let size = CodeSize.fitted(pinch * gesture.scale)
            guard size != CodeSize.current else { return }
            CodeSize.set(size)
            update()
        default: grip = nil
        }
    }
}

// One line from its beginning to its end. It can be as long as a file, so only the rows in view are set.
private final class LineController: CodeController {
    private let ink: Ink
    private var text: [UInt16] = []
    private var rows: [Range<Int>] = []
    private var preparation: Task<Void, Never>?

    init(_ ink: Ink) {
        self.ink = ink
        super.init()
        title = ink.number.map { "Line \($0.grouped)" } ?? "Line"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = closeButton
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Copy", image: UIImage(systemName: "doc.on.doc"),
            primaryAction: UIAction { [ink] _ in UIPasteboard.general.string = ink.source })
    }

    override func lay() {
        preparation?.cancel()
        preparation = Task { [weak self, ink, setting] in
            let (text, rows) = await Self.rows(of: ink, in: setting)
            guard !Task.isCancelled, let self else { return }
            // The rows are others now, so the place is kept by the character that one of them began with.
            var held = hold()
            let first = held.flatMap { self.rows[safe: $0.row]?.lowerBound }
            (self.text, self.rows) = (text, rows)
            tableView.rowHeight = setting.leading
            tableView.reloadData()
            tableView.layoutIfNeeded()
            guard let first, let row = rows.firstIndex(where: { $0.contains(first) }) else { return }
            held?.row = row
            if let held { stand(at: held) }
        }
    }

    @concurrent private static func rows(of ink: Ink, in setting: Setting) async -> ([UInt16], [Range<Int>]) {
        let shown = Ink.legible(ink.source, limit: .max)
        let breaks = setting.breaks(shown.text, isPlain: shown.isPlain, indent: ink.indent)
        let text = Array(shown.text.utf16)
        return (text, zip([ink.indent] + breaks, breaks + [text.count]).map { $0..<$1 })
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ink", for: path)
        let row = String(decoding: text[rows[path.row]], as: UTF16.self)
        (cell as? InkCell)?.show(Ink(row, kind: .context, old: nil, new: nil, unit: 4), setting, [])
        return cell
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt path: IndexPath) -> Bool { false }

    override func tableView(
        _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let row = rows[path.row]
        let start = row.lowerBound
        let part = max(start - Passage.line / 2, 0)..<min(start + Passage.line / 2, text.count)
        return UIContextMenuConfiguration(
            identifier: path as NSIndexPath,
            actionProvider: { [weak self] _ in
                UIMenu([
                    [
                        Act("Select Text", "selection.pin.in.out") {
                            guard let self else { return }
                            let length = min(row.count, part.upperBound - start)
                            self.select(
                                String(decoding: self.text[part], as: UTF16.self),
                                NSRange(location: start - part.lowerBound, length: length))
                        }
                    ]
                ])
            })
    }
}

// A passage as plain text, for copying a part of it. It opens at the line that was pressed, which is selected, so the
// handles only have to be pulled from there.
private final class SelectionController: UIViewController, UITextViewDelegate {
    private let text: String
    private let focus: NSRange
    private let cover = Cover()
    // Every line is set before the page is shown, so it is known exactly where one of them stands.
    private let page = UITextView(usingTextLayoutManager: false)
    private var hasOpened = false

    init(_ text: String, _ focus: NSRange) {
        (self.text, self.focus) = (text, focus)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        page.layoutManager.allowsNonContiguousLayout = false
        page.isEditable = false
        page.font = .monospacedSystemFont(ofSize: CodeSize.current, weight: .regular)
        page.textColor = Theme.text
        page.backgroundColor = Theme.surface
        page.topEdgeEffect.isHidden = true
        page.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 24, right: 12)
        page.text = text
        page.addSubview(cover)
        page.delegate = self
        view = page
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { cover.follow(scrollView) }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Select Text"
        navigationItem.leftBarButtonItem = closeButton
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard !hasOpened, NSMaxRange(focus) <= (text as NSString).length else { return }
        hasOpened = true
        page.layoutIfNeeded()
        let glyphs = page.layoutManager.glyphRange(forCharacterRange: focus, actualCharacterRange: nil)
        let line = page.layoutManager.boundingRect(forGlyphRange: glyphs, in: page.textContainer)
        // Two lines above it tell where it stands.
        let lead = (page.font?.lineHeight ?? 0) * 2
        let inset = page.adjustedContentInset
        let limit = max(page.contentSize.height + inset.bottom - page.bounds.height, -inset.top)
        let y = line.minY + page.textContainerInset.top - lead - inset.top
        page.contentOffset.y = min(max(y, -inset.top), limit)
        page.selectedRange = focus
        page.becomeFirstResponder()
    }
}

// The lines that are selected together. A text view sets a line as a whole, so it only gets lines of a limited length.
enum Passage {
    static let line = 20_000
    private static let size = 200_000

    // With where the line in the middle stands, as the text view counts.
    static func around(_ index: Int, in count: Int, line: (Int) -> String?) -> (text: String, focus: NSRange) {
        guard let middle = line(index) else { return ("", NSRange()) }
        func reach(_ indices: some Sequence<Int>) -> [String] {
            var lines: [String] = []
            var room = size
            for index in indices {
                guard let text = line(index), text.utf8.count <= min(Self.line, room) else { break }
                room -= text.utf8.count + 1
                lines.append(text)
            }
            return lines
        }
        let before = reach((0..<index).reversed())
        let text = (before.reversed() + [middle] + reach(index + 1..<count)).joined(separator: "\n")
        let start = before.reduce(0) { $0 + $1.utf16.count + 1 }
        return (text, NSRange(location: start, length: middle.utf16.count))
    }
}

extension UIViewController {
    // What a line offers wherever it stands.
    func acts(on ink: Ink, passage: @escaping () -> (text: String, focus: NSRange)) -> [Act] {
        var acts = [Act.copy("Copy Line", ink.source)]
        if ink.cut != nil {
            acts.append(Act("Read Whole Line", "text.alignleft") { [weak self] in self?.read(ink) })
        }
        if ink.source.utf8.count <= Passage.line {
            acts.append(
                Act("Select Text", "selection.pin.in.out") { [weak self] in
                    let passage = passage()
                    self?.select(passage.text, passage.focus)
                })
        }
        return acts
    }

    // Where else a name is used, without typing it.
    func lookups(
        _ word: String?, find: @escaping (String) -> Void, search: @escaping (String) -> Void
    ) -> [Act] {
        guard let word else { return [] }
        return [
            Act("Find “\(word)” Here", "text.magnifyingglass") { find(word) },
            Act("Find in Project", "magnifyingglass") { search(word) },
        ]
    }

    fileprivate var closeButton: UIBarButtonItem {
        UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    }

    func read(_ ink: Ink) { show(LineController(ink), at: .large) }

    fileprivate func select(_ text: String, _ focus: NSRange) { show(SelectionController(text, focus), at: .medium) }

    private func show(_ page: UIViewController, at detent: UISheetPresentationController.Detent.Identifier) {
        let sheet = UINavigationController(rootViewController: page)
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        sheet.sheetPresentationController?.selectedDetentIdentifier = detent
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        present(sheet, animated: true)
    }
}
