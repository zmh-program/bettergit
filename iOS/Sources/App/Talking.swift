import SwiftUI

// What people say about the lines above it.
struct TalkView: View {
    let talk: Talk
    // Where the talk belongs, for one that is read away from its lines.
    var showsPlace = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if showsPlace, let path = talk.comments[0].path {
                Text(talk.comments[0].line.map { "\(path):\($0)" } ?? path)
                    .font(.caption.monospaced()).foregroundStyle(Color.muted).lineLimit(2).truncationMode(.head)
            }
            ForEach(talk.comments) { CommentView(comment: $0, isReply: $0.id != talk.id) }
        }
        .padding(.leading, 15)
        .padding(.trailing, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CommentView: View {
    let comment: ReviewComment
    let isReply: Bool
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Flow {
                Avatar(name: comment.author, url: comment.avatar)
                Text(comment.author).fontWeight(.medium).foregroundStyle(Color.muted).lineLimit(1)
                TimeLabel(date: comment.date)
                if comment.outdated, !isReply { Text("Outdated").foregroundStyle(Color.muted) }
            }
            .font(.footnote)
            .accessibilityElement(children: .combine)
            Prose(source: comment.body, id: comment.id)
        }
        .contentShape(.rect)
        .contextMenu {
            Button("Copy Text", systemImage: "doc.on.doc") { UIPasteboard.general.string = comment.body }
            if let url = comment.url {
                Button("Copy Link", systemImage: "link") { UIPasteboard.general.url = url }
                Button("Open on GitHub", systemImage: "arrow.up.right") { openURL(url) }
            }
        }
    }
}

// Opens the review: what it is, where it stands and what its author says about it.
struct Preface: View {
    let id: PullID
    let pull: Pull?
    let files: Int?
    let talks: Int
    let warnings: [String]
    let trouble: String?
    let isLoading: Bool
    let onTalks: () -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let pull {
                Title(text: pull.title).font(.title2.weight(.semibold)).foregroundStyle(Color.ink).textSelection(
                    .enabled
                )
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                details(pull)
                Text("\(pull.headBranch) → \(pull.baseBranch)").font(.caption.monospaced())
                    .foregroundStyle(Color.muted).lineLimit(1).truncationMode(.middle)
                    .accessibilityLabel("From \(pull.headBranch) into \(pull.baseBranch)")
                if let trouble { Notice(text: trouble, action: ("Try Again", onRetry)) }
                ForEach(warnings, id: \.self) { Notice(text: $0) }
                if !pull.body.allSatisfy(\.isWhitespace) {
                    Prose(source: pull.body, id: "description", budget: 420).padding(.top, 2)
                }
            } else {
                Text(verbatim: "\(id.project.slug) #\(id.number)").font(.title3.weight(.semibold))
                    .foregroundStyle(Color.ink)
                if isLoading {
                    Patience {
                        VStack(alignment: .leading, spacing: 12) {
                            Bone(width: 280, height: 16)
                            Bone(width: 160)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func details(_ pull: Pull) -> some View {
        Flow(spacing: 9) {
            HStack(spacing: 4) {
                MarkView(pull.state)
                Text(pull.state.title).fontWeight(.medium)
            }
            .foregroundStyle(pull.state.color)
            HStack(spacing: 6) {
                Avatar(name: pull.author, url: pull.avatar, size: 20)
                Text(pull.author).foregroundStyle(Color.muted).lineLimit(1)
            }
            TimeLabel(date: pull.updated)
            Text(verbatim: "#\(pull.id.number)").foregroundStyle(Color.muted)
            if let additions = pull.additions, let deletions = pull.deletions, additions + deletions > 0 {
                Delta(additions: additions, deletions: deletions)
            }
            if let files = files ?? pull.fileCount {
                Text(files.counted("file")).foregroundStyle(Color.muted)
            }
            if talks > 0 {
                Button(action: onTalks) {
                    Count(value: talks, symbol: "bubble").foregroundStyle(Color.attention)
                        .padding(.vertical, 4)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Conversation, \(talks.counted("comment"))")
            }
        }
        .font(.footnote)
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
