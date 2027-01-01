import SwiftUI

// A pull request, as every list shows it.
struct PullRow: View {
    let pull: Pull
    // The name of its repository, in a list that has more than one.
    var place: String?
    @Environment(Pocket.self) private var pocket
    @Environment(\.dynamicTypeSize) private var size
    // How high the middle of a line stands above its baseline.
    @ScaledMetric(relativeTo: .footnote) private var middle = 4.6
    @ScaledMetric(relativeTo: .footnote) private var dot = 8
    // Less than this of a name says nothing.
    @ScaledMetric(relativeTo: .footnote) private var stub = 64

    private var isUnread: Bool { pocket.isUnread(pull) }
    private var news: Int { pocket.ledger.news(pull) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // Its room is kept when there is no dot, so all rows start at the same edge.
            Circle().fill(.tint).frame(width: min(dot, 14), height: min(dot, 14)).opacity(isUnread ? 1 : 0)
                .alignmentGuide(.firstTextBaseline) { [middle] in $0.height / 2 + middle }
            VStack(alignment: .leading, spacing: 4) {
                heading.font(.footnote).foregroundStyle(Color.muted)
                Title(text: pull.title, breaksCode: true).fontWeight(isUnread ? .semibold : .regular).lines(2)
                footer.font(.footnote).foregroundStyle(Color.muted).padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    @ViewBuilder private var heading: some View {
        let name = Text(verbatim: "\(place.map { "\($0) " } ?? "")#\(pull.id.number)").monospacedDigit()
        let mark = StandingMark(pull: pull).foregroundStyle(pull.color)
        // What the reader made of it stands in the corner, so nothing else does.
        HStack(alignment: size.isAccessibilitySize ? .firstTextBaseline : .center, spacing: 6) {
            if size.isAccessibilitySize {
                Flow(spacing: 8) {
                    mark
                    name
                    TimeLabel(date: pull.updated)
                }
            } else {
                mark
                name.lineLimit(1).truncationMode(.middle)
                Text(verbatim: "·").accessibilityHidden(true)
                TimeLabel(date: pull.updated)
            }
            Spacer(minLength: 2)
            RemarkCorner(id: pull.id).alignmentGuide(.firstTextBaseline) { [middle] in $0.height / 2 + middle }
        }
    }

    // One line, which gives up the lines of the change first, then the end of the name and at last all of it. Large text
    // takes several.
    @ViewBuilder private var footer: some View {
        if size.isAccessibilitySize {
            Flow(spacing: 10) {
                author
                facts
                delta
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    author
                    facts
                    Spacer(minLength: 0)
                    delta
                }
                HStack(spacing: 10) {
                    author
                    facts
                }
                HStack(spacing: 10) {
                    author.frame(minWidth: stub, idealWidth: stub, maxWidth: .infinity, alignment: .leading)
                    facts
                }
                HStack(spacing: 10) {
                    avatar
                    facts
                }
            }
        }
    }

    private var avatar: some View { Avatar(name: pull.author, url: pull.avatar, size: 18) }

    private var author: some View {
        HStack(spacing: 6) {
            avatar
            Name(pull.author).lines(1)
        }
    }

    @ViewBuilder private var facts: some View {
        if let checks = pull.checks { Image(systemName: checks.symbol).foregroundStyle(checks.color) }
        if let title = pull.decision?.title {
            Text(title).foregroundStyle(pull.decision?.color ?? .secondary).lines(1)
        }
        if let count = pull.commentCount, count > 0 {
            Flow(spacing: 4) {
                Count(value: count, symbol: Icon.comment)
                if news > 0 { Text("· \(news.grouped) new").foregroundStyle(.tint).monospacedDigit() }
            }
            .whole()
        }
    }

    @ViewBuilder private var delta: some View {
        if let additions = pull.additions, let deletions = pull.deletions {
            Delta(additions: additions, deletions: deletions)
        }
    }

    private var spoken: String {
        let remark = pocket.remark(on: pull.id)
        var parts = [
            isUnread ? "Unread" : nil, pull.title.replacing("`", with: ""), remark == .empty ? nil : remark.title,
            pull.standing,
            "\(place ?? "") number \(pull.id.number)".trimmingCharacters(in: .whitespaces), "by \(pull.author)",
            pull.checks?.title, pull.decision?.title,
        ]
        if let count = pull.commentCount, count > 0 {
            parts.append(count.counted("comment") + (news > 0 ? ", \(news) new" : ""))
        }
        if let additions = pull.additions, let deletions = pull.deletions, additions + deletions > 0 {
            parts.append("\(additions) added, \(deletions) removed")
        }
        parts.append(Moment(pull.updated, now: .now).spoken)
        return parts.compactMap { $0 }.joined(separator: ", ")
    }
}

// Leads to a pull request, with what can be done to it from any list.
struct PullLink: View {
    let pull: Pull
    var place: String?
    var canBeDone = false
    // The list it stands in lets go of it once it is read, or once it is done.
    var leaves: (read: Bool, done: Bool) = (false, false)
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(\.openURL) private var openURL

    var body: some View {
        RowLink(route: .pull(pull.id), room: 12) { PullRow(pull: pull, place: place) }
            .line(from: 32)
            .swipeActions(edge: .leading) { read(.swipe).tint(.accentColor) }
            .swipeActions(edge: .trailing) { if canBeDone { done(.swipe).tint(.green) } }
            .contextMenu {
                ControlGroup {
                    read(.menu)
                    if canBeDone { done(.menu) }
                }
                RemarkChoice(id: pull.id)
                Section {
                    if Person.isKnown(pull.author) {
                        Button(pull.author, systemImage: "person.crop.circle") { openURL(Person.url(pull.author)) }
                    }
                    if place != nil {
                        Button(pull.id.project.name, systemImage: "folder") { stage.open(.project(pull.id.project)) }
                    }
                }
                WebActions(url: pull.id.url)
            }
    }

    // Where it is asked from. A row that a swipe takes out of its list leaves with the swipe, which only the system can
    // do, and it does that for what it takes to be a removal. One that a menu takes out waits until the menu has let go
    // of it.
    private enum Origin { case swipe, menu }

    private func read(_ origin: Origin) -> some View {
        let isUnread = pocket.isUnread(pull)
        let goes = isUnread && leaves.read
        return Button(
            isUnread ? "Mark as Read" : "Mark as Unread", systemImage: isUnread ? "envelope.open" : "envelope.badge",
            role: goes && origin == .swipe ? .destructive : nil
        ) {
            change(goes && origin == .menu) {
                if isUnread { pocket.ledger.markRead([pull]) } else { pocket.ledger.markUnread(pull) }
            }
        }
    }

    private func done(_ origin: Origin) -> some View {
        let isDone = pocket.ledger.isDone(pull)
        let goes = !isDone && leaves.done
        return Button(
            isDone ? "Move to Inbox" : "Done", systemImage: isDone ? "tray.and.arrow.down" : "checkmark",
            role: goes && origin == .swipe ? .destructive : nil
        ) {
            stage.tick()
            change(goes && origin == .menu) { pocket.ledger.setDone(pull, !isDone) }
        }
    }

    private func change(_ waits: Bool, _ change: @escaping () -> Void) {
        guard waits else { return withAnimation { change() } }
        Task {
            try? await Task.sleep(for: Lift.menuTime)
            withAnimation { change() }
        }
    }
}

struct CopyLink: View {
    let url: URL

    var body: some View {
        Button("Copy Link", systemImage: "link") { UIPasteboard.general.url = url }
    }
}

struct SectionTitle: View {
    let title: String
    var count: Int?
    // There are more than one request brings.
    var isCut = false

    var body: some View {
        // One text, so the count stays with the last word when the title takes two lines.
        let number = count.map { "\u{2002}\($0.grouped)" + (isCut ? "+" : "") } ?? ""
        let detail = Text(verbatim: number).fontWeight(.regular).foregroundStyle(Color.muted).monospacedDigit()
        Text("\(Text(verbatim: title).foregroundStyle(Color.primary))\(detail)")
            .font(.headline).accessibilityAddTraits(.isHeader)
    }
}

extension View {
    // The title of a section, on top of the rows that pass under it.
    func pinned() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 6, trailing: 16))
            .background(Color(.systemBackground))
            .listRowInsets(EdgeInsets())
    }
}

// Stands before the first title of a list, which the system keeps away from the bar otherwise.
struct PageTop: View {
    var body: some View {
        Color.clear.frame(height: 0).listRowInsets(EdgeInsets()).listRowSeparator(.hidden).accessibilityHidden(true)
    }
}

// The rows of a list that takes a while.
struct RowBones: View {
    var count = 7

    var body: some View {
        Patience {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0..<count, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 10) {
                        Bone(width: [150, 120, 170, 135][index % 4], height: 10)
                        Bone(width: [290, 240, 310, 260][index % 4], height: 14)
                        Bone(width: [190, 230, 160, 210][index % 4], height: 10)
                    }
                    .padding(.vertical, 16)
                }
            }
            .padding(.leading, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading pull requests")
    }
}

// Says why a list is empty, in the middle of the page. It is a row, so the page can still be pulled to refresh.
struct Vacancy<Actions: View>: View {
    let title: String
    let symbol: String
    let detail: String
    @ViewBuilder var actions: Actions
    @Environment(\.pageHeight) private var height

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(detail)
        } actions: {
            actions.buttonStyle(.bordered)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: height * 0.62)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

// Says that a search found nothing. As a row it can be scrolled out from behind the keyboard.
struct NoResults: View {
    let words: String

    var body: some View {
        ContentUnavailableView.search(text: words)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

extension EnvironmentValues { @Entry fileprivate(set) var pageHeight: CGFloat = 0 }

extension View {
    // A list that is the page itself. The titles of its sections bring the room above them along.
    func plainPage() -> some View {
        listStyle(.plain).listSectionSpacing(0).environment(\.defaultMinListRowHeight, 0).hidesUnderBar().measuresPage()
    }

    // Bars that come and go don't change what counts as the height.
    func measuresPage() -> some View { modifier(PageMeasure()) }
}

private struct PageMeasure: ViewModifier {
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content.environment(\.pageHeight, height)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom
            } action: {
                height = $0
            }
    }
}

extension Sequence<Pull> {
    // How each repository is called. Two that share a name are told apart by their owner.
    var places: [Project: String] {
        let projects = Set(map(\.id.project))
        let names = Dictionary(grouping: projects) { $0.name.lowercased() }
        return Dictionary(
            uniqueKeysWithValues: projects.map { ($0, names[$0.name.lowercased()]?.count == 1 ? $0.name : $0.slug) })
    }
}

// Where a pull request stands, or an issue.
struct StandingMark: View {
    let pull: Pull

    var body: some View {
        if let issue = pull.issue {
            Image(systemName: issue.symbol).accessibilityHidden(true)
        } else {
            MarkView(pull.state)
        }
    }
}

extension Pull {
    var standing: String { issue?.title ?? state.title }
    var color: Color { issue?.color ?? state.color }
}

extension IssueState {
    fileprivate var symbol: String {
        switch self {
        case .open: "smallcircle.filled.circle"
        case .done: "checkmark.circle"
        case .dropped: "slash.circle"
        }
    }

    fileprivate var title: String {
        switch self {
        case .open: "Open Issue"
        case .done: "Closed Issue"
        case .dropped: "Not Planned"
        }
    }

    fileprivate var color: Color {
        switch self {
        case .open: PullState.open.color
        case .done: PullState.merged.color
        case .dropped: .secondary
        }
    }
}

extension Checks {
    var symbol: String {
        switch self {
        case .passing: "checkmark.circle.fill"
        case .failing: "xmark.circle.fill"
        case .pending: "clock.fill"
        }
    }

    var color: Color {
        switch self {
        case .passing: .added
        case .failing: .removed
        case .pending: .warning
        }
    }

    var title: String {
        switch self {
        case .passing: "Checks passed"
        case .failing: "Checks failed"
        case .pending: "Checks running"
        }
    }
}

extension Decision {
    // Most open ones still need a review, so saying it on every row would only hide the others.
    var title: String? {
        switch self {
        case .approved: "Approved"
        case .changesRequested: "Changes Requested"
        case .reviewRequired: nil
        }
    }

    var color: Color { self == .approved ? .added : .removed }
}
