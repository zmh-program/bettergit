import SwiftUI

// What has happened, day by day. What came since the last visit can be read in one go.
struct CommitList<Heading: View>: View {
    let model: CommitsModel
    // A list that is hidden behind another one has not been seen.
    var isInFront = true
    @ViewBuilder let heading: Heading
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(\.calendar) private var calendar

    private struct Day: Identifiable {
        let date: Date
        var commits: [Commit]
        // A rewritten history can come back to a day, so the day alone is no name for it.
        var id: String { commits[0].sha }
    }

    var body: some View {
        let commits = model.commits
        let count = model.newCount
        List {
            heading
            if let error = model.error, !commits.isEmpty {
                Notice(text: error, action: ("Try Again", model.start)).listRowSeparator(.hidden)
            }
            if count > 0, let before = model.before, let newest = commits.first { news(count, before, newest) }
            ForEach(days(commits)) { day in
                Section {
                    ForEach(day.commits) { commit in
                        CommitLink(commit: commit, isNew: isNew(commit, count)) {
                            stage.neighbors = commits.map { Stage.Neighbor($0) }
                        }
                        .listRowSeparator(commit.id == day.commits.first?.id ? .hidden : .automatic, edges: .top)
                        .onAppear { if commit.id == commits.last?.id { model.loadMore() } }
                    }
                } header: {
                    SectionTitle(title: Moment.day(day.date, calendar: calendar)).pinned()
                }
            }
            if commits.isEmpty { vacancy } else if model.isLoading, model.canLoadMore { Waiting() }
        }
        .plainPage()
        .refreshable { await model.refresh() }
        .onChange(of: isInFront && model.hasAnswered ? commits.first?.sha : nil, initial: true) { _, head in
            if head != nil { model.see() }
        }
    }

    private func isNew(_ commit: Commit, _ count: Int) -> Bool {
        count > 0 && model.commits.prefix(count).contains { $0.sha == commit.sha }
    }

    private func days(_ commits: [Commit]) -> [Day] {
        commits.reduce(into: []) { days, commit in
            let date = calendar.startOfDay(for: commit.date)
            if days.last?.date == date {
                days[days.count - 1].commits.append(commit)
            } else {
                days.append(Day(date: date, commits: [commit]))
            }
        }
    }

    private func news(_ count: Int, _ before: Ledger.Visit, _ newest: Commit) -> some View {
        let isAll = count == model.commits.count
        return Banner(
            title: "\(count)\(isAll ? "+" : "") new \(count == 1 ? "commit" : "commits")",
            detail: before.date.map { "Since your last visit \(Moment($0, now: .now).spoken)" }, action: "Read All"
        ) {
            stage.open(.diff(.range(newest.project, from: before.head, to: newest.sha)))
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private var vacancy: some View {
        if model.isLoading {
            RowBones()
        } else if let error = model.error {
            if pocket.offline {
                Vacancy(
                    title: "You’re Offline", symbol: "wifi.slash",
                    detail: "The commits load when you’re connected again."
                ) { Button("Try Again", action: model.start) }
            } else {
                Vacancy(title: "Couldn’t Load the Commits", symbol: "exclamationmark.triangle", detail: error) {
                    Button("Try Again", action: model.start)
                    if pocket.account == nil { Button("Sign In") { stage.sheet = .signIn } }
                }
            }
        } else if model.hasAnswered {
            Vacancy(title: "No Commits", symbol: "clock.arrow.circlepath", detail: "Nothing was committed here yet.") {}
        }
    }
}

// The commits of one file, or of a branch.
struct HistoryScreen: View {
    @Environment(Pocket.self) private var pocket
    @State private var model: CommitsModel

    init(_ place: CommitsModel.Place, in pocket: Pocket) { _model = State(initialValue: pocket.commits(place)) }

    var body: some View {
        let place = model.place
        CommitList(model: model) {}
            .navigationTitle("History")
            .navigationSubtitle(place.path?.split(separator: "/").last.map(String.init) ?? place.branch ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if !model.hasAnswered { model.start() } }
            .onDisappear { model.stop() }
            .onChange(of: pocket.reconnections) { model.start() }
    }
}

// Leads to what a commit changed, with what can be done to it from any list.
struct CommitLink: View {
    let commit: Commit
    var isNew = false
    // The place to get ready whatever comes after it.
    var onOpen: () -> Void = {}
    @Environment(\.openURL) private var openURL
    @Environment(Stage.self) private var stage

    var body: some View {
        RowLink(route: .diff(.commit(commit.project, commit.sha)), onOpen: onOpen) {
            CommitRow(commit: commit, isNew: isNew)
        }
        .line(from: 16)
        .contextMenu {
            Section {
                if let pull = commit.pull {
                    Button("Open #\(String(pull.number))", systemImage: "arrow.triangle.pull") {
                        stage.open(.pull(pull))
                    }
                }
                if let author = commit.author, Person.isKnown(author) {
                    Button(author, systemImage: "person.crop.circle") { openURL(Person.url(author)) }
                }
            }
            Section {
                Button("Copy Commit ID", systemImage: "number") { UIPasteboard.general.string = commit.sha }
            }
            WebActions(url: commit.url)
        }
    }
}

struct CommitRow: View {
    let commit: Commit
    var isNew = false
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .footnote) private var dot = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Title(text: commit.title, breaksCode: true).foregroundStyle(Color.primary).lines(2)
                .fontWeight(isNew ? .semibold : .regular)
            let layout =
                size.isAccessibilitySize ? AnyLayout(Flow(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                if isNew { Circle().fill(.tint).frame(width: min(dot, 14), height: min(dot, 14)) }
                HStack(spacing: 6) {
                    Avatar(name: commit.author ?? commit.name, url: commit.avatar, size: 18)
                    Name(commit.author ?? commit.name).lines(1)
                }
                TimeLabel(date: commit.date)
                if let checks = commit.checks { Image(systemName: checks.symbol).foregroundStyle(checks.color) }
                if let pull = commit.pull { Text(verbatim: "#\(pull.number)").monospacedDigit().whole() }
                if !size.isAccessibilitySize { Spacer(minLength: 0) }
                if let additions = commit.additions, let deletions = commit.deletions {
                    Delta(additions: additions, deletions: deletions)
                }
            }
            .font(.footnote).foregroundStyle(Color.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var spoken: String {
        var parts = [
            isNew ? "New" : nil, commit.title.replacing("`", with: ""), "by \(commit.author ?? commit.name)",
            Moment(commit.date, now: .now).spoken, commit.checks?.title,
            commit.pull.map { "pull request \($0.number)" },
        ]
        if let additions = commit.additions, let deletions = commit.deletions, additions + deletions > 0 {
            parts.append("\(additions) added, \(deletions) removed")
        }
        return parts.compactMap { $0 }.joined(separator: ", ")
    }
}
