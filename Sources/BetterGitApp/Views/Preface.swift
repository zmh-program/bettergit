import BetterGitCore
import SwiftUI

// Opens a chapter: what it is, where it stands among the others, and what it belongs to.
struct Cover: View {
    let book: Book
    let page: Page

    var body: some View {
        let index = book.chapters.firstIndex { $0 === page } ?? 0
        Preface(subject: page.subject, page: page, place: book.isStack ? (index, book.chapters.count) : nil)
    }
}

struct Preface: View {
    @Environment(Browser.self) private var browser
    @Environment(Preferences.self) private var preferences
    let subject: Subject
    var page: Page?
    var place: (index: Int, count: Int)?

    var body: some View {
        let isLater = (place?.index ?? 0) > 0
        VStack(alignment: .leading, spacing: 12) {
            context.font(.system(size: 12.5, weight: .medium)).monospacedDigit().foregroundStyle(Color.muted)
            Text(subject.title).font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            details.font(.system(size: 13.5)).foregroundStyle(Color.muted)
            if place == nil, case .pull(_, .all) = subject.kind, let base = browser.reviewBase {
                Notice(
                    text: "New commits arrived since your last review.", symbol: "arrow.trianglehead.clockwise",
                    color: Color(nsColor: Theme.attention),
                    action: ("Show only those changes", { browser.setLens(.since(base)) }))
            }
            if let warning = page?.warning { Notice(text: warning) }
            if let strays = page?.strays, strays > 0 {
                Notice(text: "Also shows \(Subject.count(strays, "other commit")) that the history places in between.")
            }
            if let page, subject.pull != nil { DiscussionNotice(page: page) }
            if let page {
                GuideCard(page: page)
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
                        _ in
                        guard let request = page.guide(in: preferences.language) else { return }
                        Task { await browser.library.insights.readWarmSnapshot(request) }
                    }
            }
            if !subject.prose.isEmpty {
                let request =
                    page?.descriptionQuestion(in: preferences.language)
                    ?? Question.translation(of: subject.prose, into: preferences.language, in: subject.repo)
                let insights = browser.library.insights
                let _ = request.map { insights.recall($0) }
                let translation = request.flatMap { insights.shown($0) }
                Excerpt(source: subject.prose, translation: translation, limit: place == nil ? 190 : 120)
                    .foregroundStyle(Color.ink).padding(.top, 4)
            }
            Asks(subject: subject, page: page)
            if subject.commits.count > 1 { roster }
            if let page { state(of: page) }
        }
        .frame(maxWidth: 820, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, isLater ? 22 : 14)
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { if isLater { Rectangle().fill(Color.hairline).frame(height: 1) } }
        .padding(.top, isLater ? 24 : 0)
    }

    // A commit is read inside its pull request, and a chapter inside its stack.
    @ViewBuilder private var context: some View {
        if let pr = subject.pull, !subject.commits.isEmpty {
            HStack(spacing: 6) {
                Text(subject.commits.place(in: browser.history(of: subject) ?? []))
                Text("in").foregroundStyle(Color.faint)
                Button {
                    browser.setLens(.all)
                } label: {
                    Text(verbatim: "#\(pr.number) \(pr.title)").lineLimit(1)
                }
                .buttonStyle(.quiet)
                .help("Read the whole pull request")
            }
        } else if let place {
            Text("\(place.index + 1) of \(place.count)")
        }
    }

    private var roster: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(subject.commits.prefix(8)) { commit in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    SHA(sha: commit.sha).foregroundStyle(Color.faint)
                    Text(commit.subject).foregroundStyle(Color.ink).lineLimit(1)
                }
            }
            if subject.commits.count > 8 {
                Text("and \(subject.commits.count - 8) more").foregroundStyle(Color.muted)
            }
        }
        .font(.system(size: 13.5))
        .padding(.top, 2)
    }

    @ViewBuilder private func state(of page: Page) -> some View {
        switch page.phase {
        case .waiting:
            VStack(alignment: .leading, spacing: 12) {
                ForEach([280, 360, 220], id: \.self) { Bone(width: $0) }
            }
            .padding(.top, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading")
        case .failed(let failure): Notice(Trouble(failure), action: ("Try Again", page.retry))
        case .ready:
            if page.blocks.isEmpty {
                Text(emptyText).font(.system(size: 14)).foregroundStyle(Color.muted).padding(.top, 8)
            } else if page.files(preferences.sieve).isEmpty {
                Text("\(Subject.count(page.blocks.count, "file")) hidden by your filters")
                    .font(.system(size: 14)).foregroundStyle(Color.muted).padding(.top, 8)
            }
        }
    }

    private var emptyText: String {
        switch subject.kind {
        case .worktree(_, nil): "No uncommitted changes"
        case .pull(_, .since): "Nothing changed since your last review"
        default: "No file changes"
        }
    }

    @ViewBuilder private var details: some View {
        switch subject.kind {
        case .pull(_, .commit(let commit)), .commit(let commit):
            Flow(spacing: 8) {
                Text(commit.author)
                Text(commit.date.formatted(date: .abbreviated, time: .shortened)).time()
                SHA(sha: commit.sha)
            }
        case .pull(_, .span(let commits)), .span(let commits):
            Flow(spacing: 8) {
                Text(authors(commits))
                if let first = commits.first, let last = commits.last {
                    SHA(sha: first.sha)
                    Text("to").foregroundStyle(Color.faint)
                    SHA(sha: last.sha)
                }
            }
        case .pull(let pr, let scope):
            Flow(spacing: 8) {
                StateLabel(pr: pr)
                Text(verbatim: "#\(pr.number)")
                Avatar(name: pr.author, address: pr.avatarURL, size: 18)
                Label("\(pr.headBranch) → \(pr.baseBranch)", systemImage: "arrow.triangle.branch").labelStyle(.compact)
                Text(pr.updated.age).time().help(pr.updated.formatted(date: .long, time: .shortened))
                if case .since(let sha) = scope { Text("Since \(sha.prefix(7))").foregroundStyle(Color.ink) }
            }
        case .branch(_, let base): Text("Changes that are not in \(base)")
        case .worktree(let tree, let base):
            Flow(spacing: 8) {
                Text(URL(fileURLWithPath: tree.path).abbreviated)
                if tree.isDetached { SHA(sha: tree.sha) }
                if let base { Text("Compared with \(base)") }
            }
        case .file, .saved: EmptyView()
        }
    }

    private func authors(_ commits: [Commit]) -> String {
        let names = commits.reduce(into: [String]()) { names, commit in
            if !names.contains(commit.author) { names.append(commit.author) }
        }
        return names.count > 2 ? "\(names[0]) and \(names.count - 1) others" : names.joined(separator: " and ")
    }
}

// A description opens short, so the code stays on the first screen.
private struct Excerpt: View {
    @State private var isExpanded = false
    let source: String
    let translation: String?
    let limit: CGFloat

    @ViewBuilder private var prose: some View {
        MarkdownView(source)
        if let translation, translation != source {
            MarkdownView(translation)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Color.hairline).frame(width: 2) }
        }
    }

    var body: some View {
        if isExpanded {
            VStack(alignment: .leading, spacing: 8) {
                prose
                Button("Show less") { isExpanded = false }.buttonStyle(.quiet)
            }
        } else {
            // Whether it is cut is decided while measuring, so the cover has its final height from the first pass.
            Offer(height: limit + 56) {
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: 12) { prose }
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 12) { prose }
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(height: limit, alignment: .top)
                            .clipped()
                            .mask {
                                LinearGradient(
                                    stops: [.init(color: .black, location: 0.72), .init(color: .clear, location: 1)],
                                    startPoint: .top, endPoint: .bottom)
                            }
                        Button("Show more") { isExpanded = true }.buttonStyle(.quiet)
                    }
                }
            }
        }
    }
}

// Proposes a height to its content without taking it up.
private struct Offer: SwiftUI.Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: height))
    }
}

struct SHA: View {
    let sha: String

    var body: some View {
        Button(String(sha.prefix(7))) { NSPasteboard.general.copy(sha) }
            .buttonStyle(.plain)
            .font(.system(size: 13, design: .monospaced))
            .help("Copy \(sha)")
    }
}

struct StateLabel: View {
    let pr: PullRequest

    var body: some View {
        HStack(spacing: 5) {
            GlyphMark(glyph: pr.glyph).accessibilityHidden(true)
            Text(pr.status).fontWeight(.medium)
        }
        .foregroundStyle(Color(nsColor: pr.color))
    }
}

struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

extension LabelStyle where Self == CompactLabelStyle { static var compact: CompactLabelStyle { .init() } }

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color(nsColor: Theme.attention).opacity(configuration.isPressed ? 0.6 : 1))
            .contentShape(.rect)
    }
}

extension ButtonStyle where Self == QuietButtonStyle { static var quiet: QuietButtonStyle { .init() } }

struct Flow: SwiftUI.Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.init(width: bounds.width, height: nil))
                subviews[index].place(
                    at: CGPoint(x: x, y: bounds.minY + row.y + (row.height - size.height) / 2), proposal: .init(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var items: [Int] = []
        var y: CGFloat = 0, width: CGFloat = 0, height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.init(width: width, height: nil))
            var row = rows[rows.count - 1]
            if !row.items.isEmpty, row.width + spacing + size.width > width {
                rows.append(Row(y: row.y + row.height + lineSpacing))
                row = rows[rows.count - 1]
            }
            row.width += (row.items.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.items.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
