import Observation
import SwiftUI
import UIKit

// What the bars around the page know about it, and what they can ask of it.
@MainActor @Observable
final class ReaderModel {
    struct Entry: Identifiable {
        let id: Data
        let file: ChangedFile
        let name, folder: String
        let part: Part
        // The threads that are not settled.
        let talks: Int
        var path: String { file.path }
    }

    // What people say in one place, in the order it is read.
    struct Stop: Identifiable {
        let talk: Talk
        // The file it stands in. What is said about all of them has none.
        let file: Data?
        var id: String { talk.id }
    }

    // What stands at the top of the page.
    enum Spot: Equatable {
        case title
        case file(Int)
        case talks
    }

    fileprivate(set) var entries: [Entry] = []
    // The files that were put away.
    fileprivate(set) var viewed: Set<Data> = []
    fileprivate(set) var stops: [Stop] = []
    // Comments that came after the last visit.
    fileprivate(set) var news: Set<String> = []
    fileprivate(set) var spot = Spot.title
    // The last thing that was said up to there.
    fileprivate(set) var stop: Int?
    // Counts the files that were put away here, which can be felt.
    fileprivate(set) var closings = 0

    @ObservationIgnored fileprivate weak var controller: ReaderController?

    var current: Int? { if case .file(let index) = spot { index } else { nil } }

    // The first file that is left to read.
    var rest: Int? { entries.firstIndex { !viewed.contains($0.id) } }

    // The threads that are worth a stop. Those that are settled only are when there is no other.
    var turns: [Int] {
        let open = stops.indices.filter { !stops[$0].talk.isResolved }
        return open.isEmpty ? Array(stops.indices) : open
    }

    func jump(to path: String) { controller?.jump(to: path) }
    func jump(to stop: Stop) { controller?.show(stop) }
    func turn(_ step: Int) { controller?.turnTalk(step) }
    func fold(_ isFolded: Bool) { controller?.foldAll(isFolded) }
    func resize(_ step: CGFloat) { controller?.resize(by: step) }
    // From the title to the first line that changed.
    func begin() { if let first = entries.first { jump(to: first.path) } }
    // Puts away the file at the top and goes on with the next one. From the title it goes to the first that is left.
    func finish() { controller?.finish() }
    func setViewed(_ entry: Entry, _ isViewed: Bool) { controller?.setViewed(entry.id, isViewed) }
    func find() { controller?.find(nil) }
    // What is seen of the page right now.
    func picture() -> UIView? { controller?.picture() }
    // What can be done with the file at the top.
    func acts() -> [[Act]] { current.flatMap { controller?.acts(on: $0) } ?? [] }
}

// What a page needs of the app around it.
@MainActor
struct Surroundings {
    let pocket: Pocket
    // Gives the rows what every other view finds in its environment.
    let dress: (AnyView) -> AnyView
    let open: (Route) -> Void
    let search: (String, Project) -> Void
    let onAspect: (Aspect) -> Void
    let onSignIn: () -> Void
    // The page this one takes the place of, once.
    let departure: () -> UIView?
}

struct ReaderPage: UIViewControllerRepresentable {
    let lectern: Lectern
    let model: ReaderModel
    let surroundings: Surroundings
    // Closes the page. Nothing but the page knows where it is.
    let ending: AnyView

    func makeUIViewController(context: Context) -> ReaderController {
        ReaderController(lectern, model: model, surroundings: surroundings, ending: ending)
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

    // The size it has from the start goes on following the system, also when it was set by hand.
    static func set(_ size: CGFloat) { scale = fitted(size) == fitted(base) ? 1 : fitted(size) / base }
}

final class ReaderController: UIViewController {
    // A leaf with the measures of its rows. Rows without a height are measured by what they show.
    private struct Section {
        var leaf: Leaf
        var rows: [Row] = []
        // The line that each row stands for, which tells a place that is kept.
        var numbers: [Int?] = []
        var breaks: [[Int]] = []
        var heights: [CGFloat] = []

        @MainActor mutating func set(in setting: Setting) {
            rows = leaf.rows()
            numbers = leaf.numbers(of: rows)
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
                    switch row {
                    case .gap: heights.append(gap)
                    case .picture: heights.append(BlobPicture.height)
                    default: heights.append(0)
                    }
                }
            }
        }
    }

    // What a section of the table holds.
    private enum Area: Equatable {
        case preface
        case file(Int)
        case talks, end
    }

    // A place in the review that outlasts a new layout or a newer version of it.
    private struct Place {
        var file: Data?
        var line: Int?
        var row: Row?
        // Which of the rows that stand for that line it is, for a place that was kept.
        var step: Int?
        // What was said about all of it stands in no file.
        var talk: String?
        // How far below the top edge it stands.
        var offset: CGFloat = 0
        // How far into it the top edge stands instead, as a part of its height. A place that was kept is told like
        // that, so it holds for a page that is laid out anew.
        var part: CGFloat = 0

        // Anywhere but the title.
        var isSet: Bool { file != nil || talk != nil }
    }

    // What a height was measured for.
    private enum Measure: Hashable {
        case preface(Front)
        case talk(String)
        case row(Data, Int)
        case end
    }

    // Something on the page that is the same after the page was made anew.
    private enum Sight: Hashable {
        case preface(Front)
        case title(Data?)
        case talk(String)
        case row(Data, Row)
        case end
    }

    // Where everything in view stands, what moves it, and how it looks if that can change.
    private typealias Seen = [Sight: (y: CGFloat, motion: Motion, picture: UIView?)]

    private let lectern: Lectern
    private let model: ReaderModel
    private let surroundings: Surroundings
    private let ending: AnyView
    // Since when it is seen.
    private var beginning: Date?
    private let opened = Opened()
    private let table = RowTable(frame: .zero, style: .grouped)
    // Where the page ends under the bar. Below there is none, and it goes on to the end of the screen.
    private let lid = Cover()

    private var sections: [Section] = []
    private var folio: Folio?
    private var waiting: Folio?
    private var trouble: String?
    private var isLoading = true
    private var isOffline = false
    private var setting = Setting(size: 12, width: 0, digits: 1)
    private var measured: [Measure: CGFloat] = [:]
    // What was folded or opened by hand, for as long as the file stays the same.
    private var folds: [Data: (sha: String, isFolded: Bool)] = [:]
    private var viewed: Set<Data> {
        get { model.viewed }
        set { if model.viewed != newValue { model.viewed = newValue } }
    }
    private var busy: Set<Data> = []
    private var failed: Set<Data> = []
    private var turning: Place?
    // Where a page that just opened begins, until it stands there with the bars in their place.
    private var arrival: Place?
    // The page has come in, and the bars are where they stay.
    private var hasArrived = false
    // The place the page stands at while nothing moves it, with how far down and how long the page was then.
    private var rest: (place: Place, y: CGFloat, length: CGFloat)?
    // Where the page is on its way to, and the file that is put away once it is there.
    private var goal: ((UITableView) -> CGFloat)?
    private var closing: Data?
    // What the page is on its way to, which the bars tell from the start.
    private var heading: ReaderModel.Spot?
    // When a file was put away the last time.
    private var finished: CFTimeInterval = 0
    private var stops: [(section: Int, row: Int?)] = []
    // The stop that was asked for, until the page is moved by hand, and the one a jump has yet to reach.
    private var chosen, landing: Int?
    private var pinch: (size: CGFloat, place: Place)?
    private lazy var finder = PageFind(self, on: table)
    private var finds: [(section: Int, line: Int, range: Range<Int>)] = []
    private var found: Int?
    // What is only there while the page opens or closes at some place.
    private var props: [UIView] = []
    // The first rows as the table has them.
    private var fronts: [Front] = []

    init(_ lectern: Lectern, model: ReaderModel, surroundings: Surroundings, ending: AnyView) {
        (self.lectern, self.model, self.surroundings, self.ending) = (lectern, model, surroundings, ending)
        super.init(nibName: nil, bundle: nil)
        model.controller = self
    }

    required init?(coder: NSCoder) { fatalError() }

    private var review: any Readable { lectern.review }
    private var pocket: Pocket { surroundings.pocket }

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
        // Code under a bar would read as a part of it. Below there are only a few buttons, and the code goes on.
        table.topEdgeEffect.isHidden = true
        table.bottomEdgeEffect.isHidden = true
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
        view.addSubview(lid)
        setContentScrollView(table)

        let refresh = UIRefreshControl()
        refresh.addAction(
            UIAction { [weak self] _ in
                guard let self else { return }
                Task {
                    await self.review.refresh()
                    self.table.refreshControl?.endRefreshing()
                }
            }, for: .valueChanged)
        table.refreshControl = refresh
        table.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.measured = [:]
            controller.lay()
        }
        table.onLayout = { [weak self] in self?.hold(from: $0) }
        follow()
        followFolio()
        followTarget()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let insets = view.safeAreaInsets
        let lidFrame = CGRect(x: 0, y: 0, width: view.bounds.width, height: insets.top)
        let hasMoved = lid.frame != lidFrame
        lid.frame = lidFrame
        if view.bounds.width - insets.left - insets.right != setting.width {
            lay(at: turning ?? arrival)
        } else if hasMoved, let arrival {
            stand(at: arrival)
        }
    }

    // The page moves on its own while the phone turns, so the place is taken before.
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        turning = place()
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self, let turning else { return }
            self.turning = nil
            if turning.isSet { stand(at: turning) }
        }
    }

    // The size of the code can have changed in the settings.
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if setting.width > 0, CodeSize.current != setting.size { lay() }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        beginning = beginning ?? .now
        if let page = surroundings.departure() { follow(page) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let arrival, arrival.isSet, let path = indexPath(of: arrival) { cell(at: path)?.flash() }
        arrival = nil
        hasArrived = true
        goToTarget(animated: false)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        hasArrived = false
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        finder.end(along: transitionCoordinator)
        remember()
    }

    func picture() -> UIView? { table.snapshotView(afterScreenUpdates: false) }

    // Comes up from where the page before it ended, as if both were one.
    private func follow(_ page: UIView) {
        page.isUserInteractionEnabled = false
        page.frame.origin = .zero
        view.insertSubview(page, belowSubview: lid)
        guard !UIAccessibility.isReduceMotionEnabled else {
            UIView.animate(withDuration: 0.25) {
                page.alpha = 0
            } completion: { _ in
                page.removeFromSuperview()
            }
            return
        }
        let distance = view.bounds.height - view.safeAreaInsets.top
        page.frame.origin.y = -distance
        table.arrive(from: distance, in: 0.45)
        page.arrive(from: distance, in: 0.45) { page.removeFromSuperview() }
    }

    // MARK: What is shown

    private func follow() {
        withObservationTracking {
            (trouble, isLoading, isOffline) = (review.error, review.isLoading, pocket.offline)
            // What else the first rows tell.
            if let review = review as? ReviewModel { _ = (review.preview, review.review?.pull.revision, review.before) }
            if let diff = review as? DiffModel { _ = diff.commits }
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        showPreface()
    }

    private func followFolio() {
        let folio = withObservationTracking {
            lectern.folio
        } onChange: { [weak self] in
            Task { @MainActor in self?.followFolio() }
        }
        if let folio { take(folio) }
    }

    // A link can lead to another comment of the page that is open.
    private func followTarget() {
        let target = withObservationTracking {
            lectern.target
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTarget() }
        }
        if target != nil, view.window != nil { goToTarget(animated: true) }
    }

    // A file can also be put away in the list of them all.
    private func followViewed() {
        let now = withObservationTracking {
            Set(sections.map(\.leaf).filter { review.isViewed($0.file) }.map(\.id))
        } onChange: { [weak self] in
            Task { @MainActor in self?.followViewed() }
        }
        let changed = now.symmetricDifference(viewed)
        guard !changed.isEmpty else { return }
        let (place, seen) = (place(), seen())
        viewed = now
        for index in sections.indices where changed.contains(sections[index].leaf.id) {
            folds[sections[index].leaf.id] = nil
            sections[index].leaf.isFolded = now.contains(sections[index].leaf.id)
            sections[index].set(in: setting)
        }
        reload(at: place, from: seen)
    }

    // A page that is moving under a finger is not exchanged.
    private func take(_ folio: Folio) {
        guard folio.edition != self.folio?.edition else { return }
        if self.folio != nil, table.isDragging || table.isDecelerating || goal != nil {
            waiting = folio
            return
        }
        let isFirst = self.folio == nil
        let place = isFirst ? left() : place()
        // What comes after the page has come in has nothing to wait for. Holding on to it would keep the place from
        // being remembered until a finger moves the page.
        if isFirst, !hasArrived { arrival = place }
        // What was there before the page opened is simply there, and what comes late fades in.
        let seen = view.window == nil ? nil : seen()
        let known = Dictionary(sections.map { ($0.leaf.id, $0.leaf) }, uniquingKeysWith: { first, _ in first })
        self.folio = folio
        waiting = nil
        (finds, found) = ([], nil)
        viewed = Set(folio.leaves.filter { review.isViewed($0.file) }.map(\.id))
        sections = folio.leaves.map { leaf in
            var leaf = leaf
            if let old = known[leaf.id], old.file.sha == leaf.file.sha, old.gaps == leaf.gaps {
                (leaf.openings, leaf.source) = (old.openings, old.source)
            }
            if viewed.contains(leaf.id) { leaf.isFolded = true }
            if let fold = folds[leaf.id], fold.sha == leaf.file.sha { leaf.isFolded = fold.isFolded }
            return Section(leaf: leaf)
        }
        model.entries = sections.map { section in
            let leaf = section.leaf
            return ReaderModel.Entry(
                id: leaf.id, file: leaf.file, name: leaf.name, folder: leaf.folder, part: leaf.part,
                talks: leaf.talks.count { !$0.isResolved })
        }
        model.stops =
            sections.flatMap { section in
                section.leaf.talks.map { ReaderModel.Stop(talk: $0, file: section.leaf.id) }
            } + folio.talks.map { ReaderModel.Stop(talk: $0, file: nil) }
        model.news = Set(model.stops.flatMap(\.talk.comments).filter(review.isNew).map(\.id))
        chosen = nil
        lay(at: place, from: seen)
        followViewed()
        report()
        if view.window != nil { goToTarget(animated: !isFirst) }
    }

    private func takeWaiting() {
        if let waiting { take(waiting) }
    }

    // Goes to the comment that a link points at.
    private func goToTarget(animated: Bool) {
        guard setting.width > 0, let target = lectern.target,
            let index = model.stops.firstIndex(where: { $0.talk.comments.contains { $0.id == target } })
        else { return }
        lectern.target = nil
        go(to: index, animated: animated)
    }

    // Sets every line for the width and the size of the text, and stays at the same place.
    private func lay(at place: Place? = nil, from seen: Seen? = nil) {
        let insets = view.safeAreaInsets
        let width = view.bounds.width - insets.left - insets.right
        guard width > 0 else { return }
        let next = Setting(size: CodeSize.current, width: width, digits: folio?.digits ?? 1)
        let place = place ?? self.place()
        if next.width != setting.width { measured = [:] }
        setting = next
        for index in sections.indices { sections[index].set(in: next) }
        reload(at: place, from: seen)
    }

    // Rows come and go in one step. When the table animates them it chooses what stays in place, which goes wrong next
    // to rows it has only estimated.
    private func reload(at place: Place, from seen: Seen? = nil) {
        func change() {
            fronts = front()
            findStops()
            table.reloadData()
            table.layoutIfNeeded()
            if place.isSet { stand(at: place) }
        }
        if let seen { settle(from: seen, change) } else { change() }
    }

    private func fade(_ view: UIView) {
        let fade = CATransition()
        fade.duration = 0.2
        view.layer.add(fade, forKey: "fade")
    }

    private func showPreface() {
        guard table.window != nil || folio == nil else { return }
        let isLive = table.window != nil && setting.width > 0
        guard front() == fronts else { return reload(at: place(), from: isLive ? seen() : nil) }
        func change() {
            UIView.performWithoutAnimation {
                // A new height out of sight would move the lines that are being read.
                table.reconfigureRows(at: (table.indexPathsForVisibleRows ?? []).filter { $0.section == 0 })
                table.layoutIfNeeded()
            }
        }
        if isLive { settle(from: seen(), change) } else { change() }
    }

    // What a list told holds the place until it has arrived.
    private var isPart: Bool { folio == nil || isLoading }

    private var comments: Int {
        let count = model.stops.reduce(0) { $0 + $1.talk.comments.total }
        return count == 0 && isPart ? pull?.commentCount ?? 0 : count
    }

    private var reviewers: [Reviewer] {
        let known = pull?.reviewers ?? []
        return folio.map { $0.reviewers.isEmpty && isPart ? known : $0.reviewers } ?? known
    }

    private func front() -> [Front] {
        let text = pull?.body ?? (review as? DiffModel)?.commit?.details ?? ""
        let parts = pullPreface(.head)?.parts ?? changePreface(.head)?.parts ?? []
        return parts + (text.allSatisfy(\.isWhitespace) ? [] : [.text])
            + (folio == nil || (sections.isEmpty && pull?.issue == nil) ? [.instead] : [])
    }

    private var pull: Pull? { (review as? ReviewModel)?.preview }

    // MARK: Settling

    // It has to be asked for before anything else changes, because the rows only know by their place what they show.
    private func seen() -> Seen {
        var seen: Seen = [:]
        for (sight, y, view) in sights() {
            let canChange = sight == .preface(.head) || sight == .preface(.facts)
            seen[sight] = (y, view.motion, canChange ? view.snapshotView(afterScreenUpdates: false) : nil)
        }
        return seen
    }

    // What comes late fades in where it belongs, and what was there makes room for it. Nothing is seen twice, as it is
    // when one picture of the whole page turns into another.
    private func settle(from seen: Seen, _ change: () -> Void) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            fade(table)
            return change()
        }
        change()
        var last = Motion()
        for (sight, y, view) in sights() {
            guard let old = seen[sight] else {
                // Either it was below the end of the screen and comes along with the one before it, or it is new here.
                view.motion = last.way > 0.5 ? Motion(slides: last.slides) : Motion(fade: .appearing())
                continue
            }
            // Lines that only hold the place do not have to come from somewhere.
            guard sight != .preface(.instead) else {
                view.rest()
                continue
            }
            last = old.motion
            if abs(old.y - y) > 0.5 { last.slides.append(.arriving(from: old.y - y)) }
            view.motion = last
            if let picture = old.picture { (view as? RailCell)?.dissolve(from: picture) }
        }
    }

    // What is in view, from the top to the bottom, and how far down it stands.
    private func sights() -> [(sight: Sight, y: CGFloat, view: UIView)] {
        let offset = table.contentOffset.y
        var sights: [(sight: Sight, y: CGFloat, view: UIView)] = []
        for path in table.indexPathsForVisibleRows ?? [] {
            guard let cell = table.cellForRow(at: path), let sight = sight(path) else { continue }
            sights.append((sight, table.rectForRow(at: path).minY - offset, cell))
        }
        for section in 1..<max(numberOfSections(in: table), 1) {
            guard let header = table.headerView(forSection: section) else { continue }
            sights.append(
                (
                    .title(sections[safe: section - 1]?.leaf.id), table.rectForHeader(inSection: section).minY - offset,
                    header
                ))
        }
        return sights.sorted { $0.y < $1.y }
    }

    private func sight(_ path: IndexPath) -> Sight? {
        switch area(path.section) {
        case .preface: return fronts[safe: path.row].map { .preface($0) }
        case .talks: return folio?.talks[safe: path.row].map { .talk($0.id) }
        case .end: return .end
        case .file(let index):
            let section = sections[index]
            guard let row = section.rows[safe: path.row] else { return nil }
            if case .talk(let index) = row { return .talk(section.leaf.talks[index].id) }
            return .row(section.leaf.id, row)
        }
    }

    // MARK: Places

    private var inset: CGFloat { table.adjustedContentInset.top }
    private var top: CGFloat { table.contentOffset.y + inset }

    private func area(_ section: Int) -> Area {
        if section == 0 { return .preface }
        if section <= sections.count { return .file(section - 1) }
        return section == talkSection ? .talks : .end
    }

    private func place() -> Place {
        guard folio != nil, top > 1 else { return Place() }
        let path = table.indexPathForRow(at: CGPoint(x: 1, y: top + 1))
        if let path, let section = sections[safe: path.section - 1] {
            return Place(
                file: section.leaf.id, line: section.numbers[path.row], row: section.rows[path.row],
                offset: table.rectForRow(at: path).minY - top)
        }
        if let talkSection, let talks = folio?.talks, table.rect(forSection: talkSection).minY <= top + 1 {
            // Its title is no row, and what comes after the last one is held by that.
            let row = path.map { $0.section == talkSection ? $0.row : talks.count - 1 } ?? 0
            let y = table.rectForRow(at: IndexPath(row: row, section: talkSection)).minY
            return Place(talk: talks[row].id, offset: y - top)
        }
        // The title of a file is no row, and neither is what stands between two of them.
        guard let index = sections.indices.last(where: { table.rect(forSection: $0 + 1).minY <= top + 1 }) else {
            return Place()
        }
        return Place(file: sections[index].leaf.id, offset: table.rect(forSection: index + 1).minY - top)
    }

    // Where the page was left the last time.
    private func left() -> Place {
        let part = CGFloat(review.focusPart ?? 0)
        if let talk = review.focusTalk { return Place(talk: talk, part: part) }
        return Place(
            file: review.focusPath.map { Data($0.utf8) }, line: review.focusLine, step: review.focusStep, part: part)
    }

    // What a place stands on: its row, or the title of its section where it has none.
    private func ground(of place: Place) -> CGRect? {
        // One that is gone leaves the page where its section begins.
        let section = place.talk == nil ? sections.firstIndex { $0.leaf.id == place.file }.map { $0 + 1 } : talkSection
        guard let section else { return nil }
        return indexPath(of: place).map { table.rectForRow(at: $0) } ?? table.rectForHeader(inSection: section)
    }

    private func indexPath(of place: Place) -> IndexPath? {
        if let talk = place.talk {
            guard let talkSection, let row = folio?.talks.firstIndex(where: { $0.id == talk }) else { return nil }
            return IndexPath(row: row, section: talkSection)
        }
        guard let file = place.file, let index = sections.firstIndex(where: { $0.leaf.id == file }) else { return nil }
        let section = sections[index]
        if let row = place.row, let found = section.rows.firstIndex(of: row),
            place.line == nil || section.numbers[found] == place.line
        {
            return IndexPath(row: found, section: index + 1)
        }
        guard let line = place.line else { return nil }
        // A line that was taken out has the number of the one that follows it, and so has what is said about a line.
        if let step = place.step, let found = Pocket.Position.row(of: line, step: step, in: section.numbers) {
            return IndexPath(row: found, section: index + 1)
        }
        // The exact line, or else the one that follows it.
        let isGone = section.leaf.file.status == .removed
        func number(_ row: Row) -> Int? { section.leaf.ink(row).flatMap { isGone ? $0.old : $0.new } }
        let found =
            section.rows.firstIndex { number($0) == line } ?? section.rows.firstIndex { (number($0) ?? 0) > line }
        return found.map { IndexPath(row: $0, section: index + 1) }
    }

    private func stand(at place: Place) {
        guard ground(of: place) != nil else { return }
        move(animated: false) { [unowned self] _ in
            guard let ground = ground(of: place) else { return 0 }
            return ground.minY - place.offset + place.part * ground.height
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
        heading = nil
        report()
        remember()
        land()
    }

    private func report() {
        lid.hasEdge = top > 0.5
        let spot = heading ?? spot()
        if model.spot != spot { model.spot = spot }
        let stop = chosen ?? stopAtTop()
        if model.stop != stop { model.stop = stop }
    }

    private func spot() -> ReaderModel.Spot {
        guard !sections.isEmpty, top > 1 else { return .title }
        let last = (1..<numberOfSections(in: table)).last { table.rect(forSection: $0).minY <= top + 1 }
        switch area(last ?? 0) {
        case .preface: return .title
        case .file(let index): return .file(index)
        case .talks: return .talks
        case .end: return folio?.talks.isEmpty == false ? .talks : .file(sections.count - 1)
        }
    }

    private func remember() {
        let place = arrival ?? place()
        rest = (place, table.contentOffset.y, table.contentSize.height)
        guard folio != nil, arrival == nil else { return }
        let height = ground(of: place)?.height ?? 0
        // No file has an empty name, so a review that was left at its title opens there again.
        let step = indexPath(of: place).flatMap { path in
            sections[safe: path.section - 1].flatMap { Pocket.Position.step(of: path.row, in: $0.numbers) }
        }
        review.remember(
            file: place.file.map { String(decoding: $0, as: UTF8.self) } ?? "", line: place.line, step: step,
            talk: place.talk, part: height > 0 ? Double(-place.offset / height) : nil)
    }

    // A row that was never in view has a guessed height until something asks for the real one, as reading the page out
    // does for every row at once. All that stands below it moves then, and the table makes up for a part of that at
    // most. The page goes along with what is read, as long as nothing else has moved it since.
    private func hold(from before: CGFloat) {
        guard let rest, before == rest.y, goal == nil, turning == nil, pinch == nil, !table.isTracking,
            !table.isDecelerating, table.contentOffset.y != before || table.contentSize.height != rest.length
        else { return }
        self.rest = (rest.place, table.contentOffset.y, table.contentSize.height)
        if rest.place.isSet { stand(at: rest.place) }
    }

    // MARK: Moving around

    func jump(to path: String) {
        // Names that look the same can be two files, which their bytes tell apart.
        guard let index = sections.firstIndex(where: { $0.leaf.id == Data(path.utf8) }) else { return }
        if !viewed.contains(sections[index].leaf.id) { unfold(index) }
        leaveStop()
        move(animated: true) { $0.rect(forSection: index + 1).minY }
    }

    private var talkSection: Int? { folio?.talks.isEmpty == false ? sections.count + 1 : nil }

    // Where the stops stand, in the order of the model. One in a folded file is as far as its title.
    private func findStops() {
        stops = sections.enumerated().flatMap { index, section in
            section.leaf.talks.indices.map { (index + 1, section.rows.firstIndex(of: .talk($0))) }
        }
        if let talkSection, let talks = folio?.talks { stops += talks.indices.map { (talkSection, $0) } }
    }

    private func y(_ stop: Int) -> CGFloat {
        guard let (section, row) = stops[safe: stop] else { return 0 }
        guard let row else { return table.rect(forSection: section).minY }
        return table.rectForRow(at: IndexPath(row: row, section: section)).minY - lead(row, section)
    }

    // Goes to the talk after or before the one that is read, and around from the last to the first.
    func turnTalk(_ step: Int) {
        let turns = model.turns
        guard let first = turns.first, let last = turns.last else { return }
        guard let current = chosen ?? model.stop else { return go(to: step > 0 ? first : last) }
        if step > 0 { return go(to: turns.first { $0 > current } ?? first) }
        // The way up leads to the beginning of the one that is read, if the page is past it.
        let isPast = chosen == nil && turns.contains(current) && y(current) < top - 2
        go(to: isPast ? current : turns.last { $0 < current } ?? last)
    }

    func show(_ stop: ReaderModel.Stop) {
        if let index = model.stops.firstIndex(where: { $0.id == stop.id }) { go(to: index) }
    }

    private func go(to stop: Int, animated: Bool = true) {
        guard let place = stops[safe: stop] else { return }
        if place.section != talkSection { unfold(place.section - 1) }
        (chosen, landing) = (stop, stop)
        move(animated: animated) { [weak self] _ in self?.y(stop) ?? 0 }
    }

    // The page goes somewhere else by itself, so the stop that was asked for is no longer where it is.
    private func leaveStop() { (chosen, landing) = (nil, nil) }

    // Several short ones can share the end of the page, where a jump no longer moves it.
    private func land() {
        guard let landing, let (section, row) = stops[safe: landing], let row else { return }
        self.landing = nil
        cell(at: IndexPath(row: row, section: section))?.flash()
    }

    // The rows are in order, so the last stop before the place where a jump lands is the one that is read. That place
    // moves down with the last screen of the page, as what stands there never gets any higher.
    private func stopAtTop() -> Int? {
        guard !stops.isEmpty, top > 1 else { return nil }
        let insets = table.adjustedContentInset
        let left = table.contentSize.height + insets.bottom - table.bounds.maxY
        let landing = table.bounds.height * 0.25 + 2
        let edge = top + max(landing, table.bounds.height - insets.top - insets.bottom - max(left, 0) - 2)
        guard let path = table.indexPathForRow(at: CGPoint(x: 1, y: edge)) ?? table.indexPathsForVisibleRows?.last
        else { return nil }
        return stops.lastIndex { ($0.section, $0.row ?? 0) <= (path.section, path.row) }
    }

    // A talk is read with the lines it is about, so some of them stay in view above it.
    private func lead(_ row: Int, _ section: Int) -> CGFloat {
        guard let heights = sections[safe: section - 1]?.heights else { return FileHeader.height }
        let before = heights[max(row - 6, 0)..<row].reduce(0, +)
        return min(before, table.bounds.height * 0.25)
    }

    // MARK: Folding and opening

    private func set(_ index: Int, isFolded: Bool) {
        let leaf = sections[index].leaf
        sections[index].leaf.isFolded = isFolded
        folds[leaf.id] = (leaf.file.sha, isFolded)
        sections[index].set(in: setting)
    }

    // Opens a file the page is about to go to.
    private func unfold(_ index: Int) {
        guard sections[index].leaf.isFolded else { return }
        let place = place()
        set(index, isFolded: false)
        reload(at: place)
    }

    // Opens or closes the page at one place. What follows slides off what comes, or over what goes, and everything above
    // it stays. The rows themselves come and go in one step.
    private func part(
        _ seam: () -> (top: CGFloat, next: CGFloat), follows: (IndexPath) -> Bool, change: () -> Void
    ) {
        for prop in props { prop.removeFromSuperview() }
        props = []
        guard view.window != nil, !UIAccessibility.isReduceMotionEnabled else {
            fade(table)
            return change()
        }
        let (width, height) = (table.bounds.width, table.bounds.height)
        func measure() -> (top: CGFloat, next: CGFloat) {
            let seam = seam()
            let offset = table.contentOffset.y
            return (seam.top - offset, min(max(seam.next - offset, 0), height))
        }
        func picture(from start: CGFloat, to end: CGFloat) -> UIView? {
            guard end - start > 1 else { return nil }
            let frame = CGRect(x: 0, y: table.contentOffset.y + start, width: width, height: end - start)
            return table.resizableSnapshotView(from: frame, afterScreenUpdates: false, withCapInsets: .zero)
        }
        let old = measure()
        let (gone, tail) = (picture(from: max(old.top, 0), to: old.next), picture(from: old.next, to: height))
        change()
        table.layoutIfNeeded()
        let new = measure()
        let offset = table.contentOffset.y
        func put(_ prop: UIView, at y: CGFloat, level: CGFloat) {
            prop.frame.origin = CGPoint(x: 0, y: offset + y)
            prop.layer.zPosition = level
            prop.isUserInteractionEnabled = false
            table.addSubview(prop)
            prop.stay()
            props.append(prop)
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, props = [gone, tail]] in
            for prop in props { prop?.removeFromSuperview() }
            self?.props.removeAll { $0.superview == nil }
        }
        let distance = old.next - new.next
        if distance < 0 {
            if let tail {
                put(tail, at: new.next, level: 4)
                tail.arrive(from: distance)
            }
        } else {
            if let gone { put(gone, at: max(old.top, 0), level: 1) }
            let curtain = UIView(frame: CGRect(x: 0, y: 0, width: width, height: height))
            curtain.backgroundColor = Theme.surface
            put(curtain, at: new.next, level: 2)
            curtain.arrive(from: distance)
            for path in table.indexPathsForVisibleRows ?? [] where follows(path) {
                table.cellForRow(at: path)?.arrive(from: distance, level: 3)
            }
            for section in 0..<numberOfSections(in: table) where follows(IndexPath(row: NSNotFound, section: section)) {
                table.headerView(forSection: section)?.arrive(from: distance, level: 3)
            }
        }
        CATransaction.commit()
    }

    // The title of a file, and where the next one begins.
    private func seam(_ index: Int) -> (top: CGFloat, next: CGFloat) {
        let next =
            index + 2 < numberOfSections(in: table) ? table.rect(forSection: index + 2).minY : table.contentSize.height
        return (table.rectForHeader(inSection: index + 1).maxY, next)
    }

    // The title that was pressed is where the eye is, so it stays while the lines under it come and go.
    private func toggle(_ index: Int) {
        let isFolded = !sections[index].leaf.isFolded
        let edge = table.rect(forSection: index + 1).minY - top
        let place = edge > 1 ? place() : Place(file: sections[index].leaf.id, offset: isFolded ? 0 : edge)
        part(
            { seam(index) }, follows: { $0.section > index + 1 },
            change: {
                set(index, isFolded: isFolded)
                reload(at: place)
            })
        let header = table.headerView(forSection: index + 1) as? FileHeader
        header?.turn(!isFolded, animated: false)
        header?.turn(isFolded, animated: true)
        UIAccessibility.post(notification: .layoutChanged, argument: header?.contentView)
    }

    func foldAll(_ isFolded: Bool) {
        let seen = seen()
        let file = sections[safe: model.current ?? 0]?.leaf.id
        for index in sections.indices {
            sections[index].leaf.isFolded = isFolded
            folds[sections[index].leaf.id] = (sections[index].leaf.file.sha, isFolded)
        }
        let isAtTop = top < 1
        leaveStop()
        lay(at: isAtTop ? Place() : Place(file: file), from: seen)
        report()
    }

    private func note(_ index: Int, isViewed: Bool) {
        let leaf = sections[index].leaf
        if isViewed { viewed.insert(leaf.id) } else { viewed.remove(leaf.id) }
        // Without the choice that was made by hand, as the file follows this one from now on.
        folds[leaf.id] = nil
        review.setViewed(leaf.file, isViewed)
    }

    func setViewed(_ id: Data, _ isViewed: Bool) {
        guard let index = sections.firstIndex(where: { $0.leaf.id == id }) else { return }
        let (place, seen) = (place(), seen())
        note(index, isViewed: isViewed)
        sections[index].leaf.isFolded = isViewed
        sections[index].set(in: setting)
        reload(at: place, from: seen)
    }

    // What was read is put away, and the next file that is left comes to the top. A second tap while the page is still on
    // its way there was meant for the same file, and not for the one that nobody has seen yet.
    func finish() {
        guard heading == nil, closing == nil, CACurrentMediaTime() - finished > 0.45 else { return }
        guard let index = model.current, let leaf = sections[safe: index]?.leaf else { return start() }
        model.closings += 1
        if viewed.contains(leaf.id) {
            note(index, isViewed: false)
            return toggleOpen(index)
        }
        finished = CACurrentMediaTime()
        leaveStop()
        note(index, isViewed: true)
        let next = sections.indices[(index + 1)...].first { !viewed.contains(sections[$0].leaf.id) }
        let target = next.map { $0 + 1 } ?? sections.count + 1
        let distance = table.rect(forSection: target).minY - top
        if distance < table.bounds.height, !UIAccessibility.isReduceMotionEnabled {
            // It is in sight, so the page only goes on to it, and what was read folds once it is gone.
            closing = leaf.id
            head(for: target)
            move(animated: true) { $0.rect(forSection: target).minY }
            if goal == nil { close() }
            return
        }
        part(
            { (top, table.rect(forSection: target).minY) }, follows: { $0.section >= target },
            change: {
                sections[index].leaf.isFolded = true
                sections[index].set(in: setting)
                findStops()
                table.reloadData()
                table.layoutIfNeeded()
                move(animated: false) { $0.rect(forSection: target).minY }
            })
    }

    private func start() {
        guard let next = model.rest else { return }
        model.closings += 1
        finished = CACurrentMediaTime()
        leaveStop()
        head(for: next + 1)
        move(animated: true) { $0.rect(forSection: next + 1).minY }
    }

    // The bars name the place the page sets out for, and not every one it passes.
    private func head(for section: Int) {
        switch area(section) {
        case .file(let index): heading = .file(index)
        case .talks: heading = .talks
        case .preface, .end: heading = nil
        }
        report()
    }

    private func toggleOpen(_ index: Int) {
        guard sections[index].leaf.isFolded else { return refreshHeader(index) }
        let seen = seen()
        sections[index].leaf.isFolded = false
        sections[index].set(in: setting)
        reload(at: Place(file: sections[index].leaf.id), from: seen)
    }

    private func close() {
        guard let id = closing, let index = sections.firstIndex(where: { $0.leaf.id == id }) else { return }
        closing = nil
        let place = place()
        sections[index].leaf.isFolded = true
        sections[index].set(in: setting)
        reload(at: place)
    }

    private func refreshHeader(_ index: Int) {
        guard let header = table.headerView(forSection: index + 1) as? FileHeader else { return }
        header.show(sections[index].leaf, isViewed: viewed.contains(sections[index].leaf.id))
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
                let file = try await review.source(leaf.file)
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
        guard sections[index].leaf.gaps.indices.contains(gap),
            let row = sections[index].rows.firstIndex(of: .gap(gap))
        else { return }
        var place = place()
        // What was hidden at the top of the page starts there.
        if case .gap? = place.row { place.row = nil }
        // The row after it is what the page opens at.
        let next = sections[index].rows[safe: row + 1]
        let section = index + 1
        func position() -> Int? { next.flatMap { sections[index].rows.firstIndex(of: $0) } }
        part(
            {
                let start = table.rectForRow(
                    at: IndexPath(row: min(row, sections[index].rows.count - 1), section: section))
                guard let position = position() else { return (start.minY, seam(index).next) }
                return (start.minY, table.rectForRow(at: IndexPath(row: position, section: section)).minY)
            },
            follows: { path in
                path.section > section
                    || (path.section == section && path.row != NSNotFound && path.row >= position() ?? .max)
            },
            change: {
                sections[index].leaf.open(gap, whole: whole)
                sections[index].set(in: setting)
                reload(at: place)
            })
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

    // The commit that the files of this page are read at.
    private var commit: String? {
        if let review = review as? ReviewModel { return review.review?.pull.head }
        guard let diff = review as? DiffModel else { return nil }
        switch diff.source {
        case .commit(_, let sha): return sha
        case .range(_, _, let to), .news(_, _, let to): return to
        }
    }

    private func place(of leaf: Leaf, at line: Int? = nil) -> FileModel.Place {
        FileModel.Place(
            project: review.project, path: leaf.file.path, commit: commit,
            sha: leaf.file.sha.isEmpty ? nil : leaf.file.sha, line: line)
    }

    private func openWhole(_ leaf: Leaf, at line: Int?) {
        let place = place(of: leaf, at: line)
        pocket.script(place).file.added = Set(leaf.inks.lazy.filter { $0.kind == .addition }.compactMap(\.new))
        surroundings.open(.file(place))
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
                place = Place(
                    file: section.leaf.id, line: section.numbers[path.row], row: section.rows[path.row],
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

    func acts(on index: Int) -> [[Act]] {
        guard let leaf = sections[safe: index]?.leaf else { return [] }
        let isViewed = viewed.contains(leaf.id)
        let isGone = leaf.file.status == .removed
        var first = [
            Act(isViewed ? "Mark as Not Viewed" : "Mark as Viewed", isViewed ? "circle" : "checkmark.circle") {
                [weak self] in self?.setViewed(leaf.id, !isViewed)
            }
        ]
        if !isGone {
            first.append(Act("Open Whole File", "doc.text") { [weak self] in self?.openWhole(leaf, at: nil) })
        }
        first.append(
            Act("History", "clock.arrow.circlepath") { [weak self] in
                guard let self else { return }
                surroundings.open(.history(CommitsModel.Place(project: review.project, path: leaf.file.path)))
            })
        return [first, [.copy("Copy Path", leaf.file.path), .web(url(of: leaf))]]
    }

    // A place in the pull request where there is one, and else in the file.
    private func url(of leaf: Leaf, at ink: Ink? = nil) -> URL {
        if let review = review as? ReviewModel {
            return review.id.url(path: leaf.file.path, line: ink?.number, isLeft: ink?.kind == .deletion)
        }
        return place(of: leaf, at: ink?.new).url
    }

    private func acts(on ink: Ink, of leaf: Leaf, at path: IndexPath, word: String?) -> [[Act]] {
        let rows = sections[path.section - 1].rows
        // The changed lines around it, or the unchanged ones up to the next change.
        let line = acts(on: ink) {
            Passage.around(path.row, in: rows.count) { row in
                leaf.ink(rows[row]).flatMap { ($0.kind == .context) == (ink.kind == .context) ? $0.source : nil }
            }
        }
        var places: [Act] = []
        if leaf.file.status != .removed {
            let line = ink.new ?? rows[path.row...].lazy.compactMap { leaf.ink($0)?.new }.first
            places.append(Act("Open Whole File", "doc.text") { [weak self] in self?.openWhole(leaf, at: line) })
        }
        let url = url(of: leaf, at: ink)
        places += [Act("Copy Link", "link") { UIPasteboard.general.url = url }, .web(url)]
        let search = surroundings.search
        let project = review.project
        return [lookups(word, find: { [weak self] in self?.find($0) }, search: { search($0, project) }), line, places]
    }

    private func cell(at path: IndexPath) -> RailCell? { table.cellForRow(at: path) as? RailCell }
}

extension CAAnimation {
    fileprivate static func appearing() -> CABasicAnimation {
        let fade = CABasicAnimation(keyPath: "opacity")
        (fade.fromValue, fade.toValue, fade.duration) = (0, 1, 0.25)
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return fade
    }

    // Starts from somewhere else and runs to where the view already is. Nothing has to be cleaned up afterwards.
    fileprivate static func arriving(from distance: CGFloat, in time: TimeInterval = 0.34) -> CASpringAnimation {
        let slide = CASpringAnimation(perceptualDuration: time, bounce: 0)
        slide.keyPath = "transform.translation.y"
        (slide.fromValue, slide.toValue, slide.isAdditive) = (distance, 0, true)
        slide.duration = slide.settlingDuration
        return slide
    }
}

// What runs on a view. Another one that shows the same from now on takes it over as it is, and what comes on top of it is
// added. That way nothing stops and starts again when one thing arrives right after another.
private struct Motion {
    var slides: [CASpringAnimation] = []
    var fade: CABasicAnimation?

    // How far it still is from where it belongs.
    var way: CGFloat {
        slides.reduce(0) { way, slide in
            let time = slide.beginTime > 0 ? max(CACurrentMediaTime() - slide.beginTime, 0) : 0
            let turn = sqrt(slide.stiffness / slide.mass) * time
            return way + (slide.fromValue as? CGFloat ?? 0) * (1 + turn) * exp(-turn)
        }
    }
}

extension UIView {
    fileprivate func arrive(
        from distance: CGFloat, in time: TimeInterval = 0.34, level: CGFloat? = nil, then end: (() -> Void)? = nil
    ) {
        CATransaction.begin()
        if let end { CATransaction.setCompletionBlock(end) }
        let slide = CAAnimation.arriving(from: distance, in: time)
        layer.add(slide, forKey: "arrive")
        if let level { lift(to: level, for: slide.duration) }
        CATransaction.commit()
    }

    private func lift(to level: CGFloat, for time: TimeInterval) {
        let lift = CABasicAnimation(keyPath: "zPosition")
        (lift.fromValue, lift.toValue, lift.duration) = (level, level, time)
        layer.add(lift, forKey: "lift")
    }

    fileprivate var motion: Motion {
        get {
            let keys = layer.animationKeys() ?? []
            return Motion(
                slides: keys.filter { $0.hasPrefix("arrive") }.compactMap {
                    layer.animation(forKey: $0) as? CASpringAnimation
                }, fade: layer.animation(forKey: "appear") as? CABasicAnimation)
        }
        set {
            rest()
            for (index, slide) in newValue.slides.enumerated() { layer.add(slide, forKey: "arrive \(index)") }
            if let fade = newValue.fade { layer.add(fade, forKey: "appear") }
            if let last = newValue.slides.last { lift(to: 3, for: last.duration) }
        }
    }

    // Is only there while others are on their way, and gone in the frame they arrive in. Whoever takes it away afterwards
    // is a frame late, and that can be seen.
    fileprivate func stay(
        _ time: TimeInterval = CASpringAnimation(perceptualDuration: 0.34, bounce: 0).settlingDuration
    ) {
        let stay = CABasicAnimation(keyPath: "opacity")
        (stay.fromValue, stay.toValue, stay.duration) = (1, 1, time)
        layer.opacity = 0
        layer.add(stay, forKey: "stay")
    }

    // A view that is used for something else, or moved anew, is no longer on its way.
    fileprivate func rest() {
        for key in layer.animationKeys() ?? [] where key.hasPrefix("arrive") || key == "lift" || key == "appear" {
            layer.removeAnimation(forKey: key)
        }
    }
}

// MARK: Finding

extension ReaderController: Findable {
    func find(_ text: String?) { finder.begin(with: text) }

    func find(_ text: String, _ options: NSString.CompareOptions) -> Int {
        finds = sections.enumerated().flatMap { index, section in
            section.leaf.inks.enumerated().flatMap { line, ink in
                ink.kind.isCode ? ink.places(of: text, options).map { (index, line, $0) } : []
            }
        }
        found = nil
        refreshInks()
        return finds.count
    }

    var nearest: Int {
        guard let path = table.indexPathForRow(at: CGPoint(x: 1, y: top + 1)) else { return 0 }
        var line = 0
        if case .line(let index)? = sections[safe: path.section - 1]?.rows[safe: path.row] { line = index }
        return finds.firstIndex { ($0.section, $0.line) >= (path.section - 1, line) } ?? 0
    }

    func showFound(_ index: Int) {
        guard let find = finds[safe: index] else { return }
        found = index
        unfold(find.section)
        leaveStop()
        guard let row = sections[find.section].leaf.row(ofInk: find.line) else { return }
        let path = IndexPath(row: row, section: find.section + 1)
        move(animated: true) { $0.rectForRow(at: path).minY - $0.bounds.height * 0.2 }
        refreshInks()
    }

    func endFinding() {
        guard !finds.isEmpty else { return }
        (finds, found) = ([], nil)
        refreshInks()
    }

    private func refreshInks() {
        for path in table.indexPathsForVisibleRows ?? [] {
            guard let cell = table.cellForRow(at: path) as? InkCell, let section = sections[safe: path.section - 1],
                let row = section.rows[safe: path.row], let ink = section.leaf.ink(row)
            else { continue }
            cell.show(marked(ink, row, path.section - 1), setting, section.breaks[path.row])
        }
    }

    private func marked(_ ink: Ink, _ row: Row, _ section: Int) -> Ink {
        guard !finds.isEmpty, case .line(let index) = row else { return ink }
        var ink = ink
        ink.finds = finds.lazy.filter { $0.section == section && $0.line == index }.map(\.range)
        if let found, finds[found].section == section, finds[found].line == index { ink.find = finds[found].range }
        return ink
    }
}

// MARK: The table

extension ReaderController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        sections.count + 1 + (talkSection == nil ? 0 : 1) + (folio == nil ? 0 : 1)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch area(section) {
        case .preface: fronts.count
        case .file(let index): sections[index].rows.count
        case .talks: folio?.talks.count ?? 0
        case .end: 1
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        if let section = sections[safe: path.section - 1] {
            let row = section.rows[path.row]
            if let ink = section.leaf.ink(row), let cell = dequeue("ink", path) as? InkCell {
                cell.show(marked(ink, row, path.section - 1), setting, section.breaks[path.row])
                if ink.isDiscussed {
                    func goesOn(_ row: Int) -> Bool {
                        section.rows[safe: row].flatMap(section.leaf.ink)?.isDiscussed == true
                    }
                    cell.endRail(above: !goesOn(path.row - 1), below: !goesOn(path.row + 1))
                }
                return cell
            }
            if case .gap(let gap) = row, let cell = dequeue("gap", path) as? GapCell {
                show(gap, of: section.leaf, in: cell)
                return cell
            }
        }
        let cell = dequeue("hosted", path)
        (cell as? RailCell)?.hasRail = false
        let key = key(path)
        (cell as? RailCell)?.onFit = { [weak self] in self?.measured[key] = $0 }
        cell.backgroundColor = Theme.surface
        switch area(path.section) {
        case .preface:
            switch fronts[safe: path.row] {
            case .text: host(AnyView(text), in: cell)
            case .instead, nil: host(AnyView(instead), in: cell)
            case let part?: host(AnyView(preface(part)), in: cell)
            }
        case .end: host(ending, in: cell)
        case .talks:
            guard let talk = folio?.talks[safe: path.row] else { break }
            host(AnyView(TalkView(talk: talk, news: model.news, isConversation: true)), in: cell)
        case .file(let index):
            let leaf = sections[index].leaf
            switch sections[index].rows[path.row] {
            case .talk(let index): host(AnyView(TalkView(talk: leaf.talks[index], news: model.news)), in: cell)
            case .note(let text):
                host(
                    AnyView(
                        Text(text).font(.footnote).foregroundStyle(Color.muted).padding(.horizontal, 16)
                            .padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)), in: cell)
            case .picture: host(AnyView(BlobPicture(place: place(of: leaf))), in: cell)
            case .line, .source, .gap: cell.contentConfiguration = nil
            }
        }
        return cell
    }

    private func dequeue(_ name: String, _ path: IndexPath) -> UITableViewCell {
        let cell = table.dequeueReusableCell(withIdentifier: name, for: path)
        cell.rest()
        return cell
    }

    private func host(_ view: AnyView, in cell: UITableViewCell) {
        let dressed = surroundings.dress(view)
        cell.contentConfiguration = UIHostingConfiguration { dressed.environment(opened) }
            .margins(.all, 0).minSize(width: 0, height: 0)
    }

    @ViewBuilder private func preface(_ part: Front) -> some View {
        pullPreface(part)
        changePreface(part)
    }

    private func pullPreface(_ part: Front) -> PullPreface? {
        (review as? ReviewModel).map { review in
            PullPreface(
                part: part, id: review.id, pull: review.preview, before: review.before, files: folio?.leaves.count,
                comments: comments, reviewers: reviewers, warnings: folio?.warnings ?? [],
                trouble: folio == nil ? nil : trouble, isLoading: isLoading, onAspect: surroundings.onAspect,
                onNews: { [weak self] visit in
                    guard let self, let head = review.review?.pull.head else { return }
                    surroundings.open(.diff(.news(review.id, from: visit.head, to: head)))
                }, onRetry: { [weak self] in self?.retry() })
        }
    }

    private func changePreface(_ part: Front) -> ChangePreface? {
        (review as? DiffModel).map { diff in
            ChangePreface(
                part: part, source: diff.source, commits: diff.commits, change: diff.change,
                trouble: folio == nil ? nil : trouble, isLoading: isLoading,
                isPrivate: diff.commit.map { pocket.isPrivate($0.project) } ?? false, onAspect: surroundings.onAspect,
                onRetry: { [weak self] in self?.retry() })
        }
    }

    @ViewBuilder private var text: some View {
        if let pull {
            // An issue has nothing else to read.
            Prose(source: pull.body, id: "description", budget: pull.issue == nil ? 420 : .max)
                .inPreface(bottom: 10)
        } else if let commit = (review as? DiffModel)?.commit {
            Prose(source: commit.details.unwrapped, id: "details", budget: 600).inPreface(bottom: 10)
        }
    }

    @ViewBuilder private var instead: some View {
        if folio != nil {
            Text("No files changed").font(.subheadline).foregroundStyle(Color.muted).padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let trouble, !isLoading {
            Message(
                title: isOffline ? "You’re Offline" : "Couldn’t Load the Changes",
                symbol: isOffline ? "wifi.slash" : "exclamationmark.triangle",
                detail: isOffline ? "This isn’t saved on this iPhone yet." : trouble,
                action: ("Try Again", { [weak self] in self?.retry() }),
                // A guest reaches the limit of GitHub soon and sees nothing that is private.
                other: pocket.account == nil && !isOffline ? ("Sign In", surroundings.onSignIn) : nil
            )
            // In the middle of a page that has nothing else.
            .frame(minHeight: pull == nil && (review as? DiffModel)?.commit == nil ? table.bounds.height * 0.62 : nil)
        } else {
            CodeBones(since: beginning ?? .now)
        }
    }

    private func retry() { Task { await review.refresh() } }

    func tableView(_ tableView: UITableView, heightForRowAt path: IndexPath) -> CGFloat {
        let height = sections[safe: path.section - 1]?.heights[safe: path.row] ?? 0
        return height > 0 ? height : UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt path: IndexPath) -> CGFloat {
        let height = sections[safe: path.section - 1]?.heights[safe: path.row] ?? 0
        return height > 0 ? height : measured[key(path)] ?? estimate(path)
    }

    private func key(_ path: IndexPath) -> Measure {
        switch area(path.section) {
        case .preface: return .preface(fronts[safe: path.row] ?? .instead)
        case .talks: return .talk(folio?.talks[safe: path.row]?.id ?? "")
        case .end: return .end
        case .file(let index):
            let section = sections[index]
            if case .talk(let index)? = section.rows[safe: path.row] { return .talk(section.leaf.talks[index].id) }
            return .row(section.leaf.id, path.row)
        }
    }

    // A guess from the length of the text, for a row that was never measured.
    private func estimate(_ path: IndexPath) -> CGFloat {
        let talk: Talk?
        switch area(path.section) {
        case .preface:
            switch fronts[safe: path.row] {
            case .head: return 84
            case .facts, .notes: return 52
            case .news: return 72
            default: return 260
            }
        case .end: return 220
        case .talks: talk = folio?.talks[safe: path.row]
        case .file(let index):
            guard case .talk(let talkIndex)? = sections[index].rows[safe: path.row] else { return 36 }
            talk = sections[index].leaf.talks[talkIndex]
        }
        if talk?.isResolved == true { return 50 }
        let line = UIFont.preferredFont(forTextStyle: .subheadline).lineHeight + 3
        let columns = max((view.bounds.width - 40) / (line * 0.37), 10)
        let height = (talk?.comments ?? []).reduce(10) { sum, comment in
            sum + 46 + (CGFloat(min(comment.body.utf8.count, 1600)) / columns).rounded(.up) * line
        }
        // Whole points, or every row below would stand between two pixels.
        return height.rounded()
    }

    // No height at all would leave it to the table, which has one of its own.
    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        switch area(section) {
        case .file, .talks: FileHeader.height
        case .preface, .end: .leastNormalMagnitude
        }
    }

    // Some room after an open file, so the title of the next one starts something new.
    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        if section == 0 { return 6 }
        return sections[safe: section - 1]?.leaf.isFolded == false ? 14 : .leastNormalMagnitude
    }

    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? { nil }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        if section == talkSection {
            let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: "title")
            header?.rest()
            header?.contentConfiguration = UIHostingConfiguration {
                Text("Conversation").font(.headline).foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            }
            .margins(.horizontal, 16).margins(.vertical, 0)
            var ground = UIBackgroundConfiguration.clear()
            ground.backgroundColor = Theme.surface
            header?.backgroundConfiguration = ground
            return header
        }
        guard let leaf = sections[safe: section - 1]?.leaf,
            let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: "file") as? FileHeader
        else { return nil }
        header.rest()
        header.show(leaf, isViewed: viewed.contains(leaf.id))
        header.onTap = { [weak self] in
            guard let self, sections.indices.contains(section - 1) else { return }
            toggle(section - 1)
        }
        header.menu = { [weak self] in self.map { UIMenu($0.acts(on: section - 1)) } }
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
            return UIContextMenuConfiguration(
                identifier: path as NSIndexPath,
                actionProvider: { [weak self] _ in
                    UIMenu([
                        [
                            Act("Show All Lines", "arrow.up.and.down") {
                                self?.open(gap, in: path.section - 1, whole: true)
                            },
                            Act("Open Whole File", "doc.text") {
                                self?.openWhole(section.leaf, at: section.leaf.number(row))
                            },
                        ]
                    ])
                })
        }
        guard let ink = section.leaf.ink(row) else { return nil }
        let frame = tableView.rectForRow(at: path)
        let spot = CGPoint(x: point.x - view.safeAreaInsets.left, y: point.y - frame.minY)
        let word = setting.index(at: spot, of: ink, breaks: section.breaks[path.row]).flatMap(ink.word)
        return UIContextMenuConfiguration(
            identifier: path as NSIndexPath,
            actionProvider: { [weak self] _ in
                self.map { UIMenu($0.acts(on: ink, of: section.leaf, at: path, word: word)) }
            })
    }

    func tableView(
        _ tableView: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        tableView.preview(for: configuration)
    }

    func tableView(
        _ tableView: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        tableView.preview(for: configuration)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { report() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settle() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        (goal, chosen, landing, arrival, heading) = (nil, nil, nil, nil, nil)
    }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        // One that the page did not ask for itself, like a scroll by VoiceOver, ends somewhere else.
        if let goal { move(animated: false, to: goal) } else { leaveStop() }
        heading = nil
        settle()
    }
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        (goal, chosen, landing, arrival, heading) = (nil, nil, nil, nil, nil)
        return true
    }
    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { settle() }

    private func settle() {
        close()
        takeWaiting()
        remember()
    }
}
