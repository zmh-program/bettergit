import SwiftUI

// What people say about the lines above it.
struct TalkView: View {
    let talk: Talk
    let news: Set<String>
    // One that is read away from any line, and says where it belongs.
    var isConversation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isConversation, let path = talk.comments[0].path {
                Name(talk.comments[0].line.map { "\(path):\($0)" } ?? path)
                    .font(.caption.monospaced()).foregroundStyle(Color.muted).lines(2).truncationMode(.head)
                    .padding(.top, 13)
            }
            ForEach(talk.comments) { comment in
                if comment.id != talk.id { Rectangle().fill(Color.hairline).frame(height: 0.5) }
                CommentView(comment: comment, isNew: news.contains(comment.id), isReply: comment.id != talk.id)
                    .padding(.vertical, 13)
            }
        }
        .padding(.leading, 15)
        .padding(.trailing, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            if isConversation { Rectangle().fill(Color.hairline).frame(height: 0.5) }
        }
    }
}

private struct CommentView: View {
    let comment: ReviewComment
    let isNew, isReply: Bool
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Flow {
                Avatar(name: comment.author, url: comment.avatar)
                Name(comment.author).fontWeight(.semibold).foregroundStyle(Color.ink).lines(1)
                if let verdict = comment.verdict { VerdictLabel(verdict: verdict) }
                TimeLabel(date: comment.date)
                if comment.outdated, !isReply { Tag(text: "Outdated", color: .muted) }
                if isNew { Tag(text: "New", color: .attention) }
            }
            .font(.footnote)
            .accessibilityElement(children: .combine)
            if comment.hasText { Prose(source: comment.body, id: comment.id) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .contextMenu {
            if comment.hasText {
                Button("Copy Text", systemImage: "doc.on.doc") { UIPasteboard.general.string = comment.body }
            }
            if let url = comment.url {
                Button("Copy Link", systemImage: "link") { UIPasteboard.general.url = url }
                Button("Open on GitHub", systemImage: "arrow.up.right") { openURL(url) }
            }
        }
    }
}

struct Tag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(color).lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.14), in: .capsule)
    }
}

struct VerdictLabel: View {
    let verdict: Verdict

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: verdict.symbol).imageScale(.small)
            Text(verdict.title)
        }
        .foregroundStyle(verdict.color)
    }
}

extension Verdict {
    var symbol: String {
        switch self {
        case .approved: "checkmark.circle.fill"
        case .changesRequested: "plusminus.circle.fill"
        case .dismissed: "minus.circle"
        }
    }

    var title: String {
        switch self {
        case .approved: "Approved"
        case .changesRequested: "Requested changes"
        case .dismissed: "Review dismissed"
        }
    }

    var color: Color {
        switch self {
        case .approved: .added
        case .changesRequested: .removed
        case .dismissed: .muted
        }
    }
}

// Opens the review: what it is, where it stands and what its author says about it.
struct Preface: View {
    let id: PullID
    let pull: Pull?
    let files: Int?
    let comments: Int
    let verdicts: [ReviewComment]
    let warnings: [String]
    let trouble: String?
    let isLoading, isOffline: Bool
    let onTalks: () -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "\(id.project.name) #\(id.number)" + (isOffline ? " · Offline" : ""))
                .font(.subheadline).foregroundStyle(Color.muted).monospacedDigit()
            if let pull {
                Title(text: pull.title).font(.title2.weight(.semibold)).foregroundStyle(Color.ink)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                byline(pull)
                if !pull.baseBranch.isEmpty, !pull.headBranch.isEmpty {
                    // What it goes into comes first, as the name of the other one can be cut short.
                    Name("\(pull.baseBranch) ← \(pull.headBranch)").font(.caption.monospaced())
                        .foregroundStyle(Color.muted).lines(2).truncationMode(.middle)
                        .accessibilityLabel("From \(pull.headBranch) into \(pull.baseBranch)")
                }
                numbers(pull)
                if let trouble { Notice(text: trouble, action: ("Try Again", onRetry)) }
                ForEach(warnings, id: \.self) { Notice(text: $0) }
                if !pull.body.allSatisfy(\.isWhitespace) {
                    Prose(source: pull.body, id: "description", budget: 420).padding(.top, 2)
                }
            } else if isLoading {
                Patience {
                    VStack(alignment: .leading, spacing: 12) {
                        Bone(width: 280, height: 16)
                        Bone(width: 160)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func byline(_ pull: Pull) -> some View {
        Flow(spacing: 10) {
            HStack(spacing: 5) {
                MarkView(pull.state)
                Text(pull.state.title).fontWeight(.semibold)
            }
            .foregroundStyle(pull.state.color)
            .padding(.leading, 8).padding(.trailing, 10).padding(.vertical, 4)
            .background(pull.state.color.opacity(0.13), in: .capsule)
            HStack(spacing: 6) {
                Avatar(name: pull.author, url: pull.avatar, size: 20)
                Name(pull.author).fontWeight(.medium).foregroundStyle(Color.ink).lines(1)
            }
            TimeLabel(date: pull.updated)
        }
        .font(.footnote)
    }

    private func numbers(_ pull: Pull) -> some View {
        Flow(spacing: 12) {
            if let files = files ?? pull.fileCount {
                Text(files.counted("file")).foregroundStyle(Color.muted).monospacedDigit()
            }
            if let additions = pull.additions, let deletions = pull.deletions {
                Delta(additions: additions, deletions: deletions)
            }
            if comments > 0 {
                // A finger reaches it from further away than its line is high.
                Button(action: onTalks) {
                    Count(value: comments, symbol: Symbol.comment).foregroundStyle(Color.attention)
                        .padding(14).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(-14)
                .accessibilityLabel(comments.counted("comment"))
                .accessibilityHint("Shows all comments")
            }
            ForEach([Verdict.approved, .changesRequested], id: \.self) { verdict in
                let people = verdicts.filter { $0.verdict == verdict }.map(\.author)
                if !people.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: verdict.symbol).imageScale(.small)
                        Text("\(verdict == .approved ? "Approved" : "Changes requested") by \(Self.named(people))")
                    }
                    .foregroundStyle(verdict.color)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .font(.footnote)
    }

    private static func named(_ people: [String]) -> String {
        let shown = people.count > 3 ? people.prefix(2) + ["\(people.count - 2) others"] : people
        return shown.formatted(.list(type: .and))
    }
}

// Lines of code that are on their way.
struct CodeBones: View {
    var body: some View {
        Patience {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(Color.raised).frame(height: 48)
                    .overlay(alignment: .leading) { Bone(width: 170).padding(.leading, 39) }
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(0..<16, id: \.self) { index in
                        Bone(width: [210, 260, 150, 290, 180, 240, 120][index % 7], height: 9)
                            .padding(.leading, [0, 12, 24, 24, 12][index % 5])
                    }
                }
                .padding(.leading, 39)
                .padding(.vertical, 14)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading changes")
    }
}
