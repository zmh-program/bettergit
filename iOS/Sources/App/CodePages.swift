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
    private let cover = Cover()
    private(set) var setting = Setting(size: 12, width: 0, digits: 1)
    private var pinch: CGFloat = 0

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

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        if gesture.state == .began { pinch = CodeSize.current }
        guard gesture.state == .changed else { return }
        let size = CodeSize.fitted(pinch * gesture.scale)
        guard size != CodeSize.current else { return }
        CodeSize.set(size)
        update()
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
            let first = tableView.indexPathsForVisibleRows?.first.map { self.rows[$0.row].lowerBound }
            (self.text, self.rows) = (text, rows)
            tableView.rowHeight = setting.leading
            tableView.reloadData()
            tableView.layoutIfNeeded()
            guard let first, first > ink.indent, let row = rows.firstIndex(where: { $0.contains(first) }) else {
                return
            }
            tableView.scrollToRow(at: IndexPath(row: row, section: 0), at: .top, animated: false)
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
        let start = rows[path.row].lowerBound
        let part = max(start - Passage.line / 2, 0)..<min(start + Passage.line / 2, text.count)
        return UIContextMenuConfiguration(
            identifier: path as NSIndexPath,
            actionProvider: { [weak self] _ in
                UIMenu([
                    [
                        Act("Select Text", "selection.pin.in.out") {
                            guard let self else { return }
                            self.select(String(decoding: self.text[part], as: UTF16.self))
                        }
                    ]
                ])
            })
    }
}

// A passage as plain text, for copying a part of it.
private final class SelectionController: UIViewController, UITextViewDelegate {
    private let text: String
    private let cover = Cover()

    init(_ text: String) {
        self.text = text
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let page = UITextView()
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
}

// The lines that are selected together. A text view sets a line as a whole, so it only gets lines of a limited length.
enum Passage {
    static let line = 20_000
    private static let size = 200_000

    static func around(_ index: Int, in count: Int, line: (Int) -> String?) -> String {
        guard let middle = line(index) else { return "" }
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
        return (reach((0..<index).reversed()).reversed() + [middle] + reach(index + 1..<count)).joined(separator: "\n")
    }
}

extension UIViewController {
    // What a line offers wherever it stands.
    func acts(on ink: Ink, passage: @escaping () -> String) -> [Act] {
        var acts = [Act.copy("Copy Line", ink.source)]
        if ink.cut != nil {
            acts.append(Act("Read Whole Line", "text.alignleft") { [weak self] in self?.read(ink) })
        }
        if ink.source.utf8.count <= Passage.line {
            acts.append(
                Act("Select Text", "selection.pin.in.out") { [weak self] in self?.select(passage()) })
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

    fileprivate func select(_ text: String) { show(SelectionController(text), at: .medium) }

    private func show(_ page: UIViewController, at detent: UISheetPresentationController.Detent.Identifier) {
        let sheet = UINavigationController(rootViewController: page)
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        sheet.sheetPresentationController?.selectedDetentIdentifier = detent
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        present(sheet, animated: true)
    }
}
