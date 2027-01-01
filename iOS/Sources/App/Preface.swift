import SwiftUI

// Where the facts about a change lead.
enum Aspect { case files, commits, comments, checks }

// The first rows of a page, before its files. Each part is a row of its own, so what comes late in one of them only moves
// the others. The last one stands there instead of changes.
enum Front { case head, facts, news, notes, text, instead }

// Opens a pull request: what it is and where it stands. A list tells all of it, so the page stays as it is when the rest
// arrives.
struct PullPreface: View {
    let part: Front
    let id: PullID
    let pull: Pull?
    // The version that was read before the last push.
    let before: Ledger.Visit?
    let files: Int?
    let comments: Int
    let reviewers: [Reviewer]
    let warnings: [String]
    let trouble: String?
    let isLoading: Bool
    let onAspect: (Aspect) -> Void
    let onNews: (Ledger.Visit) -> Void
    let onRetry: () -> Void

    // Only what there is something to say about.
    var parts: [Front] {
        guard let pull else { return [.head] }
        let hasFacts =
            pull.issue == nil && (files ?? pull.fileCount) != nil || pull.commitCount ?? 0 > 0 || comments > 0
            || pull.checks != nil || !reviewers.isEmpty
        return [.head] + (hasFacts ? [.facts] : []) + (missed == nil ? [] : [.news])
            + (trouble == nil && warnings.isEmpty ? [] : [.notes])
    }

    private var missed: Ledger.Visit? { before?.head == pull?.head ? nil : before }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let pull {
                switch part {
                case .head:
                    Title(text: pull.title).font(.title3.weight(.semibold)).foregroundStyle(Color.ink)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    byline(pull)
                case .facts: facts(pull)
                case .news: if let missed { news(missed) }
                default: Notes(trouble: trouble, warnings: warnings, onRetry: onRetry)
                }
            } else if isLoading {
                HeadBones()
            }
        }
        .inPreface()
    }

    private func byline(_ pull: Pull) -> some View {
        Flow(spacing: 10) {
            HStack(spacing: 5) {
                StandingMark(pull: pull)
                Text(pull.standing).fontWeight(.semibold)
            }
            .foregroundStyle(pull.color)
            .padding(.leading, 8).padding(.trailing, 10).padding(.vertical, 4)
            .background(pull.color.opacity(0.13), in: .capsule)
            PersonLink(login: pull.author) {
                HStack(spacing: 6) {
                    Avatar(name: pull.author, url: pull.avatar, size: 20)
                    Name(pull.author).fontWeight(.medium).foregroundStyle(Color.ink).lines(1)
                }
            }
            TimeLabel(date: pull.updated)
            RemarkTag(id: id)
            if !pull.baseBranch.isEmpty, pull.baseBranch != "main", pull.baseBranch != "master" {
                // Only worth a word when it is not what everybody expects.
                Name("into \(pull.baseBranch)").font(.caption.monospaced()).foregroundStyle(Color.muted).lines(1)
                    .truncationMode(.middle)
            }
        }
        .font(.footnote)
    }

    private func facts(_ pull: Pull) -> some View {
        Flow(spacing: 8, lineSpacing: 8) {
            if pull.issue == nil, let count = files ?? pull.fileCount {
                Fact(title: count.counted("file"), action: { onAspect(.files) }) {
                    if let additions = pull.additions, let deletions = pull.deletions {
                        Delta(additions: additions, deletions: deletions)
                    }
                }
            }
            if let count = pull.commitCount, count > 0 {
                Fact(title: count.counted("commit"), action: { onAspect(.commits) }) {}
            }
            if let checks = pull.checks {
                Fact(title: checks.title, symbol: checks.symbol, color: checks.color, action: { onAspect(.checks) }) {}
            }
            // These can come later than the rest, so they stand behind it.
            if comments > 0 { Fact(title: comments.counted("comment"), action: { onAspect(.comments) }) {} }
            ForEach(reviewers) { ReviewerLink(reviewer: $0) }
        }
    }

    private func news(_ before: Ledger.Visit) -> some View {
        Banner(
            title: "Changed since you read it",
            detail: before.date.map { "You were here \(Moment($0, now: .now).spoken)" }, action: "What’s New"
        ) { onNews(before) }
    }
}

private struct HeadBones: View {
    var body: some View {
        Patience {
            VStack(alignment: .leading, spacing: 12) {
                Bone(width: 280, height: 16)
                Bone(width: 160)
            }
        }
    }
}

private struct Notes: View {
    let trouble: String?
    let warnings: [String]
    let onRetry: () -> Void

    var body: some View {
        if let trouble { Notice(text: trouble, action: ("Try Again", onRetry)) }
        ForEach(warnings, id: \.self) { Notice(text: $0) }
    }
}

// Somebody with what they came to, in one line with the facts.
private struct ReviewerLink: View {
    let reviewer: Reviewer
    @ScaledMetric(relativeTo: .subheadline) private var scale: CGFloat = 1

    var body: some View {
        PersonLink(login: reviewer.name) {
            HStack(spacing: 8) {
                Avatar(name: reviewer.name, url: reviewer.avatar, size: 20)
                    .overlay(alignment: .bottomTrailing) {
                        // No larger than it leaves the face to be seen.
                        Image(systemName: reviewer.verdict.symbol).font(.system(size: 11 * min(scale, 1.5)))
                            .imageScale(.small)
                            .foregroundStyle(.white, reviewer.verdict.color)
                            .background { Circle().fill(Color.surface).padding(-1) }
                            .alignmentGuide(.trailing) { $0[.trailing] - 4 }
                            .alignmentGuide(.bottom) { $0[.bottom] - 3 }
                    }
                Name(reviewer.name).foregroundStyle(Color.ink).lines(1)
            }
            .font(.footnote).frame(minHeight: 30).padding(.leading, 4)
        }
        .accessibilityLabel("\(reviewer.verdict.title): \(reviewer.name)")
    }
}

// Opens a commit, or several of them together.
struct ChangePreface: View {
    let part: Front
    let source: DiffModel.Source
    let commits: [Commit]?
    let change: Change?
    let trouble: String?
    let isLoading: Bool
    // A private project can keep its checks to itself, and then there is nothing to lead to.
    let isPrivate: Bool
    let onAspect: (Aspect) -> Void
    let onRetry: () -> Void
    @Environment(\.openURL) private var openURL

    // Only what there is something to say about.
    var parts: [Front] {
        guard commits != nil else { return [.head] }
        let hasFacts = total != nil || commit?.pull != nil || hasChecks
        return [.head] + (hasFacts ? [.facts] : [])
            + (trouble == nil && change?.files.warnings.isEmpty != false ? [] : [.notes])
    }

    private var commit: Commit? {
        if case .commit = source { commits?.first } else { nil }
    }

    private var hasChecks: Bool { commit.map { $0.checks != nil || !isPrivate } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch part {
            case .head:
                if let commit {
                    single(commit)
                } else if let title {
                    Text(title).font(.title3.weight(.semibold)).foregroundStyle(Color.ink)
                        .accessibilityAddTraits(.isHeader)
                    if let commits { several(commits) }
                }
                if commits == nil, isLoading { HeadBones() }
            case .facts: facts
            default: Notes(trouble: trouble, warnings: change?.files.warnings ?? [], onRetry: onRetry)
            }
        }
        .inPreface()
    }

    // A list told as much, until the files are here.
    private var total: (count: Int, additions: Int, deletions: Int)? {
        if let files = change?.files.items {
            return (files.count, files.reduce(0) { $0 + $1.additions }, files.reduce(0) { $0 + $1.deletions })
        }
        guard let commit, let count = commit.fileCount, let additions = commit.additions,
            let deletions = commit.deletions
        else { return nil }
        return (count, additions, deletions)
    }

    private var facts: some View {
        Flow(spacing: 8, lineSpacing: 8) {
            if let total {
                Fact(
                    title: total.count.counted("file"), action: { onAspect(.files) },
                    detail: { Delta(additions: total.additions, deletions: total.deletions) })
            }
            if let pull = commit?.pull {
                Fact(title: "#\(String(pull.number))", mark: .merged, action: { openURL(pull.url) }) {}
            }
            if hasChecks {
                let checks = commit?.checks
                Fact(
                    title: checks?.title ?? "Checks", symbol: checks?.symbol ?? "checklist",
                    color: checks?.color ?? .muted, action: { onAspect(.checks) }
                ) {}
            }
        }
    }

    @ViewBuilder private func single(_ commit: Commit) -> some View {
        Title(text: commit.title).font(.title3.weight(.semibold)).foregroundStyle(Color.ink)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        Flow(spacing: 10) {
            PersonLink(login: commit.author ?? "") {
                HStack(spacing: 6) {
                    Avatar(name: commit.author ?? commit.name, url: commit.avatar, size: 20)
                    Name(commit.author ?? commit.name).fontWeight(.medium).foregroundStyle(Color.ink).lines(1)
                }
            }
            TimeLabel(date: commit.date)
            Text(verbatim: commit.short).monospaced().foregroundStyle(Color.muted)
        }
        .font(.footnote)
    }

    @ViewBuilder private func several(_ commits: [Commit]) -> some View {
        let count = count ?? 0
        if change?.standing == .diverged, case .news = source {
            Text("The branch was rewritten, so these are the files that read differently now.")
                .font(.footnote).foregroundStyle(Color.muted)
        }
        if count > 0 {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(commits.prefix(4)) { commit in
                    Button {
                        openURL(commit.url)
                    } label: {
                        HStack(spacing: 8) {
                            Avatar(name: commit.author ?? commit.name, url: commit.avatar, size: 18)
                            Title(text: commit.title, breaksCode: true).lineLimit(1).foregroundStyle(Color.ink)
                            Spacer(minLength: 8)
                            TimeLabel(date: commit.date)
                        }
                        .font(.footnote).frame(minHeight: 36).contentShape(.rect)
                    }
                    .buttonStyle(Pressable())
                }
                if count > 4 {
                    Button("Show all \(count.grouped) commits") { onAspect(.commits) }
                        .font(.footnote.weight(.medium)).foregroundStyle(Color.attention)
                        .frame(minHeight: 36).contentShape(.rect)
                        .buttonStyle(Pressable())
                }
            }
        }
    }

    private var count: Int? { change?.count ?? commits?.count }

    // Nothing as long as it is not known.
    private var title: String? {
        switch source {
        case .commit: nil
        case .news(let id, _, _): "New in #\(id.number)"
        case .range: count.map { $0 > 0 ? $0.counted("new commit") : "Changes" }
        }
    }
}

// One thing that is known about a change, and leads to all of it.
struct Fact<Detail: View>: View {
    let title: String
    var symbol: String?
    var mark: PullState?
    var color = Color.ink
    let action: () -> Void
    @ViewBuilder let detail: Detail

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).imageScale(.small).foregroundStyle(color) }
                if let mark { MarkView(mark).foregroundStyle(mark.color) }
                Text(title).fontWeight(.medium).foregroundStyle(Color.ink).monospacedDigit()
                detail
            }
            .font(.footnote)
            .padding(.horizontal, 11).frame(minHeight: 30)
            .background(Color.raised, in: .capsule)
            .overlay { Capsule().strokeBorder(Color.hairline, lineWidth: 0.5) }
            .reachable(7)
        }
        .buttonStyle(Pressable())
        .accessibilityElement(children: .combine)
    }
}

// What is worth a look before the rest.
struct Banner: View {
    let title: String
    let detail: String?
    let action: String
    let run: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let isLarge = size.isAccessibilitySize
        let layout =
            isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        Button(action: run) {
            layout {
                if !isLarge {
                    Image(systemName: "sparkles").foregroundStyle(Color.attention).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Color.ink)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(Color.muted) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(action).font(.subheadline.weight(.semibold)).foregroundStyle(Color.attention)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(Color.attention.opacity(0.1), in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(Pressable())
        .accessibilityElement(children: .combine)
    }
}

extension View {
    // Half of the room between two parts, which also is as far as a fact can be touched beside it.
    func inPreface(top: CGFloat = 7, bottom: CGFloat = 7) -> some View {
        padding(.horizontal, 16).padding(.top, top).padding(.bottom, bottom)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Closes a page, with what to read after it.
struct Ending: View {
    // What can be put away here. Nothing when it is no part of the Inbox.
    let isDone: Bool?
    let next: Next?
    let onDone: () -> Void
    let onNext: (Route) -> Void

    enum Next {
        case pull(Pull)
        case commit(Route, title: String)

        var route: Route {
            switch self {
            case .pull(let pull): .pull(pull.id)
            case .commit(let route, _): route
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let isDone {
                Button(action: onDone) {
                    // A label would give its symbol the colour of the button, in which it is not seen.
                    HStack(spacing: 8) {
                        Image(systemName: isDone ? "tray.and.arrow.down" : "checkmark").fontWeight(.semibold)
                        Text(isDone ? "Move to Inbox" : "Done")
                    }
                    .frame(maxWidth: .infinity)
                }
                .prominent().controlSize(.large)
            }
            if let next {
                Button {
                    onNext(next.route)
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Up Next").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
                        HStack(spacing: 12) {
                            switch next {
                            case .pull(let pull): PullRow(pull: pull, place: pull.id.project.name)
                            case .commit(_, let title):
                                Title(text: title, breaksCode: true).foregroundStyle(Color.ink)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.faint)
                        }
                    }
                    .padding(14)
                    .background(Color.raised, in: .rect(cornerRadius: 16, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(Pressable())
            }
        }
        .padding(.horizontal, 16).padding(.top, 28).padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
