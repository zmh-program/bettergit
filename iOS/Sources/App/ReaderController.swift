import Observation
import SwiftUI
import UIKit

// What the bars around the page know about it, and what they can ask of it.
@MainActor @Observable
final class ReaderModel {
    struct Entry: Identifiable {
        let id: Data
        let path, name, folder: String
        let status: FileStatus
        let part: Part
        let additions, deletions, talks: Int
    }

    // A file, opened in full at one of its lines.
    struct Whole: Identifiable {
        let file: ChangedFile
        let added: Set<Int>
        let line: Int?
        var id: Data { Data(file.path.utf8) }
    }

    fileprivate(set) var entries: [Entry] = []
    fileprivate(set) var talks = 0
    // The file at the top of the page.
    fileprivate(set) var current: Int?
    fileprivate(set) var isPastTitle = false
    var whole: Whole?
    var showsAccount = false

    @ObservationIgnored fileprivate weak var controller: ReaderController?

    func jump(to path: String) { controller?.jump(to: path) }
    func turn(_ step: Int) { controller?.turnTalk(step) }
    func fold(_ isFolded: Bool) { controller?.foldAll(isFolded) }
    func resize(_ step: CGFloat) { controller?.resize(by: step) }
}

struct ReaderPage: UIViewControllerRepresentable {
    let id: PullID
    let pocket: Pocket
    let model: ReaderModel

    func makeUIViewController(context: Context) -> ReaderController {
        ReaderController(id: id, pocket: pocket, model: model)
    }

    func updateUIViewController(_ controller: ReaderController, context: Context) {}
}

// The size of the code: what the system asks for, and how far a pinch went from there.
@MainActor
enum CodeSize {
    private static let key = "codeScale"

    static var scale: CGFloat {
        get { UserDefaults.standard.object(forKey: key).map { _ in UserDefaults.standard.double(forKey: key) } ?? 1 }
        set { UserDefaults.standard.set(Double(newValue), forKey: key) }
    }

    private static var base: CGFloat {
        min(UIFontMetrics(forTextStyle: .footnote).scaledValue(for: 12.5), 26)
    }

    static var current: CGFloat { fitted(base * scale) }

    static func fitted(_ size: CGFloat) -> CGFloat {
        ((min(max(size, Setting.sizes.lowerBound), Setting.sizes.upperBound)) * 2).rounded() / 2
    }

    static func set(_ size: CGFloat) { scale = fitted(size) / base }
}

final class ReaderController: UIViewController {
    // A leaf with the measures of its rows. Rows without a height are measured by what they show.
    private struct Section {
        var leaf: Leaf
        var rows: [Row] = []
        var breaks: [[Int]] = []
        var heights: [CGFloat] = []

        @MainActor mutating func set(in setting: Setting) {
            rows = leaf.rows()
            breaks = []
            heights = []
            breaks.reserveCapacity(rows.count)
            heights.reserveCapacity(rows.count)
            let gap = GapCell.height
            for row in rows {
                if let ink = leaf.ink(row) {
                    let turns = setting.breaks(ink)
                    breaks.append(turns)
                    heights.append(setting.height(rows: turns.count + 1))
                } else {
                    breaks.append([])
                    if case .gap = row { heights.append(gap) } else { heights.append(0) }
                }
            }
        }
    }

    // A place in the review that outlasts a new layout or a newer version of it.
    private struct Place {
        var file: Data?
        var line: Int?
        var row: Row?
        // How far below the top edge it stands.
        var offset: CGFloat = 0
    }

    // What a height was measured for.
    private enum Measure: Hashable {
        case preface(Int)
        case talk(String)
        case row(Data, Int)
    }

    private let id: PullID
    private let pocket: Pocket
    private let model: ReaderModel
    private let opened = Opened()
    private let table = UITableView(frame: .zero, style: .plain)

    private var sections: [Section] = []
    private var folio: Folio?
    private var waiting: Folio?
    private var pull: Pull?
    private var trouble: String?
    private var isLoading = true
    private var setting = Setting(size: 12, width: 0, digits: 1)
    private var measured: [Measure: CGFloat] = [:]
    private var folds: [Data: Bool] = [:]
    private var busy: Set<Data> = []
    private var failed: Set<Data> = []
    private var preparation: Task<Void, Never>?
    private var turning: Place?
    // Where the page is on its way to.
    private var goal: ((UITableView) -> CGFloat)?
    private var pinch: (size: CGFloat, place: Place)?

    init(id: PullID, pocket: Pocket, model: ReaderModel) {
        (self.id, self.pocket, self.model) = (id, pocket, model)
        super.init(nibName: nil, bundle: nil)
        model.controller = self
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.surface
        table.backgroundColor = Theme.surface
        table.separatorStyle = .none
        table.sectionHeaderTopPadding = 0
        table.estimatedSectionHeaderHeight = 0
        table.estimatedSectionFooterHeight = 0
        table.cellLayoutMarginsFollowReadableWidth = false
        table.scrollsToTop = true
        table.dataSource = self
        table.delegate = self
        table.register(InkCell.self, forCellReuseIdentifier: "ink")
        table.register(GapCell.self, forCellReuseIdentifier: "gap")
        table.register(RailCell.self, forCellReuseIdentifier: "hosted")
        table.register(FileHeader.self, forHeaderFooterViewReuseIdentifier: "file")
        table.register(UITableViewHeaderFooterView.self, forHeaderFooterViewReuseIdentifier: "title")
        table.frame = view.bounds
        table.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(table)
        setContentScrollView(table)

        let refresh = UIRefreshControl()
        refresh.addAction(
            UIAction { [weak self] _ in
                guard let self else { return }
                Task {
                    await self.pocket.refreshReview()
                    self.table.refreshControl?.endRefreshing()
                }
            }, for: .valueChanged)
        table.refreshControl = refresh
        table.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.measured = [:]
            controller.lay()
        }
        follow()
        followReview()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let insets = view.safeAreaInsets
        guard view.bounds.width - insets.left - insets.right != setting.width else { return }
        lay(at: turning)
    }

    // The page moves on its own while the phone turns, so the place is taken before.
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        turning = place()
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self, let turning else { return }
            self.turning = nil
            if turning.file != nil { stand(at: turning) }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        remember()
    }

    // MARK: What is shown

    // The review of another pull request can take its place while this page is still sliding away.
    private var isActive: Bool { pocket.active == id }

    private func follow() {
        withObservationTracking {
            guard isActive else { return }
            let pull = pocket.review?.pull ?? pocket.preview
            (self.pull, trouble, isLoading) = (pull ?? self.pull, pocket.reviewError, pocket.isLoadingReview)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        guard isActive else { return }
        showPreface()
    }

    private func followReview() {
        let review = withObservationTracking {
            isActive ? pocket.review : nil
        } onChange: { [weak self] in
            Task { @MainActor in self?.followReview() }
        }
        guard let review else { return }
        preparation?.cancel()
        preparation = Task { [weak self] in
            let folio = await Folio.make(review)
            guard !Task.isCancelled else { return }
            self?.take(folio)
        }
    }

    // A page that is moving under a finger is not exchanged.
    private func take(_ folio: Folio) {
        guard folio.edition != self.folio?.edition else { return }
        if self.folio != nil, table.isDragging || table.isDecelerating {
            waiting = folio
            return
        }
        let isFirst = self.folio == nil
        let place = isFirst ? Place(file: pocket.focusPath.map { Data($0.utf8) }, line: pocket.focusLine) : place()
        let known = Dictionary(sections.map { ($0.leaf.id, $0.leaf) }, uniquingKeysWith: { first, _ in first })
        self.folio = folio
        waiting = nil
        sections = folio.leaves.map { leaf in
            var leaf = leaf
            if let old = known[leaf.id], old.file.sha == leaf.file.sha, old.gaps == leaf.gaps {
                (leaf.openings, leaf.source) = (old.openings, old.source)
            }
            if let isFolded = folds[leaf.id] { leaf.isFolded = isFolded }
            return Section(leaf: leaf)
        }
        model.entries = sections.map { section in
            let leaf = section.leaf
            return ReaderModel.Entry(
                id: leaf.id, path: leaf.file.path, name: leaf.name, folder: leaf.folder, status: leaf.file.status,
                part: leaf.part,
                additions: leaf.file.additions, deletions: leaf.file.deletions, talks: leaf.talks.count)
        }
        model.talks = sections.reduce(0) { $0 + $1.leaf.talks.count } + (folio.talks.isEmpty ? 0 : 1)
        lay(at: place)
        if isFirst, place.file != nil, let path = indexPath(of: place) { cell(at: path)?.flash() }
        report()
    }

    private func takeWaiting() {
        if let waiting { take(waiting) }
    }

    // Sets every line for the width and the size of the text, and stays at the same place.
    private func lay(at place: Place? = nil) {
        let insets = view.safeAreaInsets
        let width = view.bounds.width - insets.left - insets.right
        guard width > 0 else { return }
        let next = Setting(size: CodeSize.current, width: width, digits: folio?.digits ?? 1)
        let place = place ?? self.place()
        if next.width != setting.width { measured = [:] }
        setting = next
        for index in sections.indices { sections[index].set(in: next) }
        reload(at: place)
    }

    // Rows come and go in one step. When the table animates them it chooses what stays in place, which goes wrong next
    // to rows it has only estimated.
    private func reload(at place: Place, fades: Bool = false) {
        if fades {
            let fade = CATransition()
            fade.duration = 0.2
            table.layer.add(fade, forKey: "fade")
        }
        table.reloadData()
        table.layoutIfNeeded()
        if place.file != nil { stand(at: place) }
    }

    private func showPreface() {
        guard table.window != nil || folio == nil else { return }
        UIView.performWithoutAnimation {
            if table.numberOfRows(inSection: 0) == numberOfPrefaceRows {
                // A new height out of sight would move the lines that are being read.
                table.reconfigureRows(at: (table.indexPathsForVisibleRows ?? []).filter { $0.section == 0 })
            } else {
                table.reloadSections(IndexSet(integer: 0), with: .none)
            }
        }
    }

    // Under the preface stands what there is instead of the changes.
    private var numberOfPrefaceRows: Int { folio == nil || sections.isEmpty ? 2 : 1 }

    // MARK: Places

    private var inset: CGFloat { table.adjustedContentInset.top }
    private var top: CGFloat { table.contentOffset.y + inset }

    private func place() -> Place {
        guard folio != nil, top > 1 else { return Place() }
        guard let path = table.indexPathForRow(at: CGPoint(x: 1, y: top + FileHeader.height + 1)),
            let section = sections[safe: path.section - 1]
        else {
            // Between two folded files there is no row, only the header at the top.
            guard let index = sections.indices.last(where: { table.rect(forSection: $0 + 1).minY <= top + 1 }) else {
                return Place()
            }
            return Place(file: sections[index].leaf.id, offset: table.rect(forSection: index + 1).minY - top)
        }
        let row = section.rows[path.row]
        return Place(
            file: section.leaf.id, line: section.leaf.number(row), row: row,
            offset: table.rectForRow(at: path).minY - top)
    }

    private func indexPath(of place: Place) -> IndexPath? {
        guard let file = place.file, let index = sections.firstIndex(where: { $0.leaf.id == file }) else { return nil }
        let section = sections[index]
        if let row = place.row, let found = section.rows.firstIndex(of: row),
            place.line == nil || section.leaf.number(row) == place.line
        {
            return IndexPath(row: found, section: index + 1)
        }
        guard let line = place.line else { return nil }
        // The exact line, or else the one that follows it.
        let isGone = section.leaf.file.status == .removed
        func number(_ row: Row) -> Int? { section.leaf.ink(row).flatMap { isGone ? $0.old : $0.new } }
        let found =
            section.rows.firstIndex { number($0) == line } ?? section.rows.firstIndex { (number($0) ?? 0) > line }
        return found.map { IndexPath(row: $0, section: index + 1) }
    }

    private func stand(at place: Place) {
        guard let file = place.file, let index = sections.firstIndex(where: { $0.leaf.id == file }) else { return }
        let found = indexPath(of: place)
        let offset = place.offset == 0 ? FileHeader.height : place.offset
        move(animated: false) { table in
            if let found { return table.rectForRow(at: found).minY - offset }
            return table.rect(forSection: index + 1).minY - min(place.offset, 0)
        }
    }

    // Rows that were never shown have an estimated height. They settle as the page gets there, and the table moves the
    // page along with them, so a jump is made again until it lands.
    private func move(animated: Bool, to target: @escaping (UITableView) -> CGFloat) {
        func end() -> CGFloat {
            let limit = table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.height
            return min(max(target(table) - inset, -inset), max(limit, -inset))
        }
        goal = nil
        let distance = abs(end() - table.contentOffset.y)
        if animated, distance > 1, distance < table.bounds.height * 1.5, !UIAccessibility.isReduceMotionEnabled {
            goal = target
            return table.setContentOffset(CGPoint(x: 0, y: end()), animated: true)
        }
        // Setting the place it is at already would stop a page that is still running.
        for _ in 0..<8 where abs(end() - table.contentOffset.y) >= 0.5 {
            table.setContentOffset(CGPoint(x: 0, y: end()), animated: false)
            table.layoutIfNeeded()
        }
        report()
        remember()
    }

    private func report() {
        let isPastTitle = top > 56
        if model.isPastTitle != isPastTitle { model.isPastTitle = isPastTitle }
        let index = sections.isEmpty ? nil : fileAtTop()
        if model.current != index { model.current = index }
    }

    private func fileAtTop() -> Int? {
        let point = CGPoint(x: 1, y: top + FileHeader.height + 1)
        if let path = table.indexPathForRow(at: point), path.section > 0 {
            return min(path.section - 1, sections.count - 1)
        }
        return sections.indices.last { table.rect(forSection: $0 + 1).minY <= top + 1 }
    }

    private func remember() {
        guard isActive, folio != nil else { return }
        let place = place()
        // No file has an empty name, so a review that was left at its title opens there again.
        pocket.remember(file: place.file.map { String(decoding: $0, as: UTF8.self) } ?? "", line: place.line)
    }

    // MARK: Moving around

    func jump(to path: String) {
        // Names that look the same can be two files, which their bytes tell apart.
        guard let index = sections.firstIndex(where: { $0.leaf.id == Data(path.utf8) }) else { return }
        unfold(index)
        move(animated: true) { $0.rect(forSection: index + 1).minY }
    }

    private var talkSection: Int? { folio?.talks.isEmpty == false ? sections.count + 1 : nil }

    // Goes to the talk after or before the top of the page, and around from the last to the first.
    func turnTalk(_ step: Int) {
        var stops: [(section: Int, talk: Int?)] = []
        for (index, section) in sections.enumerated() {
            stops += section.leaf.talks.indices.map { (index + 1, $0) }
        }
        if let talkSection { stops.append((talkSection, nil)) }
        guard !stops.isEmpty else { return }
        func y(_ stop: (section: Int, talk: Int?)) -> CGFloat {
            guard let talk = stop.talk, let row = sections[stop.section - 1].rows.firstIndex(of: .talk(talk)) else {
                return table.rect(forSection: stop.section).minY
            }
            return table.rectForRow(at: IndexPath(row: row, section: stop.section)).minY - lead(row, stop.section)
        }
        let isAtEnd =
            table.contentOffset.y >= table.contentSize.height + table.adjustedContentInset.bottom
            - table.bounds.height - 1
        let next =
            step > 0
            ? (isAtEnd ? nil : stops.first { y($0) > top + 2 }) ?? stops[0]
            : stops.last { y($0) < top - 2 } ?? stops[stops.count - 1]
        if next.talk != nil { unfold(next.section - 1) }
        move(animated: true) { _ in y(next) }
    }

    // A talk is read with the lines it is about, so some of them stay in view above it.
    private func lead(_ row: Int, _ section: Int) -> CGFloat {
        let heights = sections[section - 1].heights
        let before = heights[max(row - 6, 0)..<row].reduce(0, +)
        return FileHeader.height + min(before, table.bounds.height * 0.25)
    }

    private func showConversation() {
        guard let talkSection else { return }
        move(animated: true) { $0.rect(forSection: talkSection).minY }
    }

    // MARK: Folding and opening

    private func set(_ index: Int, isFolded: Bool) {
        sections[index].leaf.isFolded = isFolded
        folds[sections[index].leaf.id] = isFolded
        sections[index].set(in: setting)
    }

    // Opens a file the page is about to go to.
    private func unfold(_ index: Int) {
        guard sections[index].leaf.isFolded else { return }
        let place = place()
        set(index, isFolded: false)
        reload(at: place)
    }

    // The header that was pressed is where the eye is, so it stays while the lines under it come and go.
    private func toggle(_ index: Int) {
        let isFolded = !sections[index].leaf.isFolded
        let edge = table.rect(forSection: index + 1).minY - top
        let place = edge > 1 ? place() : Place(file: sections[index].leaf.id, offset: isFolded ? 0 : edge)
        set(index, isFolded: isFolded)
        reload(at: place, fades: true)
        let header = table.headerView(forSection: index + 1) as? FileHeader
        header?.turn(!isFolded, animated: false)
        header?.turn(isFolded, animated: true)
        UIAccessibility.post(notification: .layoutChanged, argument: header?.contentView)
    }

    func foldAll(_ isFolded: Bool) {
        let file = sections[safe: model.current ?? 0]?.leaf.id
        for index in sections.indices {
            sections[index].leaf.isFolded = isFolded
            folds[sections[index].leaf.id] = isFolded
        }
        let isAtTop = top < 1
        lay(at: isAtTop ? Place() : Place(file: file))
        report()
    }

    private func open(_ gap: Int, in index: Int, whole: Bool = false) {
        let leaf = sections[index].leaf
        if leaf.source != nil { return reveal(gap, in: index, whole: whole) }
        guard busy.insert(leaf.id).inserted else { return }
        failed.remove(leaf.id)
        refreshGaps(index)
        Task {
            defer { busy.remove(leaf.id) }
            do {
                let file = try await pocket.source(leaf.file)
                let inks = await Task.detached { leaf.sourced(file.lines) }.value
                // The review may have changed in the meantime.
                guard let index = sections.firstIndex(where: { $0.leaf.id == leaf.id }),
                    sections[index].leaf.file.sha == leaf.file.sha
                else { return }
                sections[index].leaf.source = inks
                busy.remove(leaf.id)
                refreshGaps(index)
                reveal(gap, in: index, whole: whole)
            } catch {
                busy.remove(leaf.id)
                failed.insert(leaf.id)
                if let index = sections.firstIndex(where: { $0.leaf.id == leaf.id }) { refreshGaps(index) }
            }
        }
    }

    private func reveal(_ gap: Int, in index: Int, whole: Bool) {
        guard sections[index].leaf.gaps.indices.contains(gap) else { return }
        var place = place()
        // What was hidden at the top of the page starts there.
        if case .gap? = place.row { place.row = nil }
        sections[index].leaf.open(gap, whole: whole)
        sections[index].set(in: setting)
        reload(at: place, fades: true)
    }

    private func refreshGaps(_ index: Int) {
        guard let section = sections[safe: index] else { return }
        for path in table.indexPathsForVisibleRows ?? [] where path.section == index + 1 {
            guard case .gap(let gap)? = section.rows[safe: path.row], let cell = table.cellForRow(at: path) as? GapCell
            else { continue }
            show(gap, of: section.leaf, in: cell)
        }
    }

    private func show(_ gap: Int, of leaf: Leaf, in cell: GapCell) {
        let place = leaf.gaps[gap]
        cell.show(
            count: leaf.remaining(gap), scope: place.scope, isBusy: busy.contains(leaf.id),
            hasFailed: failed.contains(leaf.id))
        cell.onFile = { [weak self] in self?.openWhole(leaf, at: place.last.map { $0 + 1 } ?? place.first) }
    }

    private func openWhole(_ leaf: Leaf, at line: Int?) {
        model.whole = ReaderModel.Whole(
            file: leaf.file, added: Set(leaf.inks.lazy.filter { $0.kind == .addition }.compactMap(\.new)), line: line)
    }

    // MARK: Size

    func resize(by step: CGFloat) {
        CodeSize.set(CodeSize.current + step)
        lay()
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            let point = gesture.location(in: table)
            var place = place()
            if let path = table.indexPathForRow(at: point), let section = sections[safe: path.section - 1] {
                let row = section.rows[path.row]
                place = Place(
                    file: section.leaf.id, line: section.leaf.number(row), row: row,
                    offset: table.rectForRow(at: path).minY - top)
            }
            pinch = (CodeSize.current, place)
        case .changed:
            guard let pinch else { return }
            let size = CodeSize.fitted(pinch.size * gesture.scale)
            guard size != CodeSize.current else { return }
            CodeSize.set(size)
            lay(at: pinch.place)
        default:
            pinch = nil
            remember()
        }
    }

    // MARK: Menus

    private func menu(for index: Int) -> UIMenu? {
        guard let leaf = sections[safe: index]?.leaf else { return nil }
        var actions: [UIMenuElement] = []
        if leaf.file.status != .removed {
            actions.append(
                UIAction(title: "Open Whole File", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                    self?.openWhole(leaf, at: nil)
                })
        }
        actions.append(
            UIAction(title: "Copy Path", image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = leaf.file.path
            })
        actions.append(openOnGitHub(id.url(path: leaf.file.path)))
        return UIMenu(children: actions)
    }

    private func openOnGitHub(_ url: URL) -> UIAction {
        UIAction(title: "Open on GitHub", image: UIImage(systemName: "arrow.up.right")) { _ in
            UIApplication.shared.open(url)
        }
    }

    private func menu(for ink: Ink, of leaf: Leaf, at path: IndexPath) -> UIMenu {
        let rows = sections[path.section - 1].rows
        // The changed lines around it, or the unchanged ones up to the next change.
        var actions = actions(for: ink) {
            Passage.around(path.row, in: rows.count) { row in
                leaf.ink(rows[row]).flatMap { ($0.kind == .context) == (ink.kind == .context) ? $0.source : nil }
            }
        }
        if leaf.file.status != .removed {
            let line = ink.new ?? rows[path.row...].lazy.compactMap { leaf.ink($0)?.new }.first
            actions.append(
                UIAction(title: "Open Whole File", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                    self?.openWhole(leaf, at: line)
                })
        }
        let url = id.url(path: leaf.file.path, line: ink.number, isLeft: ink.kind == .deletion)
        actions.append(
            UIAction(title: "Copy Link", image: UIImage(systemName: "link")) { _ in UIPasteboard.general.url = url })
        actions.append(openOnGitHub(url))
        return UIMenu(children: actions)
    }

    private func cell(at path: IndexPath) -> RailCell? { table.cellForRow(at: path) as? RailCell }
}

extension ReaderController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int { sections.count + 1 + (talkSection == nil ? 0 : 1) }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return numberOfPrefaceRows }
        return section == talkSection ? folio?.talks.count ?? 0 : sections[section - 1].rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        if let section = sections[safe: path.section - 1] {
            let row = section.rows[path.row]
            if let ink = section.leaf.ink(row), let cell = dequeue("ink", path) as? InkCell {
                cell.show(ink, setting, section.breaks[path.row])
                return cell
            }
            if case .gap(let gap) = row, let cell = dequeue("gap", path) as? GapCell {
                show(gap, of: section.leaf, in: cell)
                return cell
            }
        }
        let cell = dequeue("hosted", path)
        (cell as? RailCell)?.hasRail = false
        cell.backgroundColor = Theme.surface
        if path.section == 0 {
            host(path.row == 0 ? AnyView(preface) : AnyView(instead), in: cell)
        } else if path.section == talkSection, let talk = folio?.talks[safe: path.row] {
            host(AnyView(TalkView(talk: talk, showsPlace: true)), in: cell)
        } else if let section = sections[safe: path.section - 1] {
            switch section.rows[path.row] {
            case .talk(let index):
                cell.backgroundColor = Theme.talk
                (cell as? RailCell)?.hasRail = true
                host(AnyView(TalkView(talk: section.leaf.talks[index])), in: cell)
            case .note(let text):
                host(
                    AnyView(
                        Text(text).font(.footnote).foregroundStyle(Color.muted).padding(.horizontal, 16)
                            .padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)), in: cell)
            case .line, .source, .gap: cell.contentConfiguration = nil
            }
        }
        return cell
    }

    private func dequeue(_ name: String, _ path: IndexPath) -> UITableViewCell {
        table.dequeueReusableCell(withIdentifier: name, for: path)
    }

    private func host(_ view: AnyView, in cell: UITableViewCell) {
        cell.contentConfiguration = UIHostingConfiguration { view.environment(opened) }
            .margins(.all, 0).minSize(width: 0, height: 0)
    }

    private var preface: some View {
        Preface(
            id: id, pull: pull, files: folio?.leaves.count,
            talks: folio?.talks.reduce(0) { $0 + $1.comments.count } ?? 0,
            warnings: folio?.warnings ?? [], trouble: folio == nil ? nil : trouble,
            isLoading: isLoading,
            onTalks: { [weak self] in self?.showConversation() }, onRetry: { [weak self] in self?.retry() })
    }

    @ViewBuilder private var instead: some View {
        if folio != nil {
            Text("No files changed").font(.subheadline).foregroundStyle(Color.muted).padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let trouble, !isLoading {
            Message(
                title: pocket.offline ? "You’re offline" : "Couldn’t load the changes",
                detail: pocket.offline ? "This pull request isn’t saved on this iPhone yet." : trouble,
                action: ("Try Again", { [weak self] in self?.retry() }),
                // A guest reaches the limit of GitHub soon and sees nothing that is private.
                other: pocket.account == nil && !pocket.offline
                    ? ("Add a GitHub token", { [model] in model.showsAccount = true }) : nil)
        } else {
            CodeBones()
        }
    }

    private func retry() { Task { await pocket.refreshReview() } }

    func tableView(_ tableView: UITableView, heightForRowAt path: IndexPath) -> CGFloat {
        let height = sections[safe: path.section - 1]?.heights[safe: path.row] ?? 0
        return height > 0 ? height : UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt path: IndexPath) -> CGFloat {
        let height = sections[safe: path.section - 1]?.heights[safe: path.row] ?? 0
        return height > 0 ? height : measured[key(path)] ?? estimate(path)
    }

    private func key(_ path: IndexPath) -> Measure {
        if path.section == talkSection { return .talk(folio?.talks[safe: path.row]?.id ?? "") }
        guard let section = sections[safe: path.section - 1] else { return .preface(path.row) }
        if case .talk(let index)? = section.rows[safe: path.row] { return .talk(section.leaf.talks[index].id) }
        return .row(section.leaf.id, path.row)
    }

    // A guess from the length of the text, for a row that was never on screen.
    private func estimate(_ path: IndexPath) -> CGFloat {
        let talk: Talk?
        if path.section == talkSection {
            talk = folio?.talks[safe: path.row]
        } else if case .talk(let index)? = sections[safe: path.section - 1]?.rows[safe: path.row] {
            talk = sections[path.section - 1].leaf.talks[index]
        } else {
            return path.section == 0 ? 260 : 36
        }
        let line = UIFont.preferredFont(forTextStyle: .subheadline).lineHeight + 3
        let columns = max((view.bounds.width - 30) / (line * 0.37), 10)
        return (talk?.comments ?? []).reduce(10) { sum, comment in
            sum + 46 + (CGFloat(min(comment.body.utf8.count, 1600)) / columns).rounded(.up) * line
        }
    }

    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt path: IndexPath) {
        guard cell is RailCell, !(cell is InkCell), path.section < numberOfSections(in: tableView),
            path.row < self.tableView(tableView, numberOfRowsInSection: path.section)
        else { return }
        measured[key(path)] = cell.bounds.height
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        section == 0 ? 0 : FileHeader.height
    }

    // Some room after an open file, so the title of the next one starts something new.
    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        sections[safe: section - 1]?.leaf.isFolded == false ? 14 : 0
    }

    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? { nil }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        if section == talkSection {
            let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: "title")
            header?.contentConfiguration = UIHostingConfiguration {
                Text("Conversation").font(.headline).foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .margins(.horizontal, 16).margins(.vertical, 0)
            var plate = UIBackgroundConfiguration.clear()
            plate.backgroundColor = Theme.raised
            header?.backgroundConfiguration = plate
            return header
        }
        guard let leaf = sections[safe: section - 1]?.leaf,
            let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: "file") as? FileHeader
        else { return nil }
        header.show(leaf)
        header.onTap = { [weak self] in
            guard let self, sections.indices.contains(section - 1) else { return }
            toggle(section - 1)
        }
        header.menu = { [weak self] in self?.menu(for: section - 1) }
        return header
    }

    func tableView(_ tableView: UITableView, shouldHighlightRowAt path: IndexPath) -> Bool {
        guard let section = sections[safe: path.section - 1], let row = section.rows[safe: path.row] else {
            return false
        }
        if case .gap = row { return true }
        return section.leaf.ink(row)?.cut != nil
    }

    func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        guard let section = sections[safe: path.section - 1], let row = section.rows[safe: path.row] else { return }
        if case .gap(let gap) = row { return open(gap, in: path.section - 1) }
        if let ink = section.leaf.ink(row), ink.cut != nil { read(ink) }
    }

    func tableView(
        _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let section = sections[safe: path.section - 1] else { return nil }
        let row = section.rows[path.row]
        if case .gap(let gap) = row {
            return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
                UIMenu(children: [
                    UIAction(title: "Show All Lines", image: UIImage(systemName: "arrow.up.and.down")) { _ in
                        self?.open(gap, in: path.section - 1, whole: true)
                    },
                    UIAction(title: "Open Whole File", image: UIImage(systemName: "doc.text")) { _ in
                        self?.openWhole(section.leaf, at: section.leaf.number(row))
                    },
                ])
            })
        }
        guard let ink = section.leaf.ink(row) else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            self?.menu(for: ink, of: section.leaf, at: path)
        })
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { report() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settle() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { goal = nil }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if let goal { move(animated: false, to: goal) }
        settle()
    }
    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { settle() }

    private func settle() {
        takeWaiting()
        remember()
    }
}
