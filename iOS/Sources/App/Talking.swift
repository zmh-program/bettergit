import SwiftUI

// What people say about the lines above it.
struct TalkView: View {
    let talk: Talk
    let news: Set<String>
    // One that is read away from any line, and says where it belongs.
    var isConversation = false
    @Environment(Opened.self) private var opened

    private var name: String { "resolved \(talk.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if talk.isResolved { settled }
            if !talk.isResolved || opened.contains(name) {
                if isConversation, let path = talk.comments[0].path {
                    Name(talk.comments[0].line.map { "\(path):\($0)" } ?? path)
                        .font(.caption.monospaced()).foregroundStyle(Color.muted).lines(2).truncationMode(.head)
                        .padding(.horizontal, 12).padding(.top, 12)
                }
                ForEach(talk.comments) { comment in
                    if comment.id != talk.id {
                        Rectangle().fill(Color.hairline).frame(height: 0.5).padding(.horizontal, 12)
                    }
                    CommentView(comment: comment, isNew: news.contains(comment.id), isReply: comment.id != talk.id)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: Theme.talk), in: .rect(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 8).padding(.vertical, 5)
    }

    // Nobody has to read it again, so it only says that it is there.
    private var settled: some View {
        let isOpen = opened.contains(name)
        return Button {
            opened.toggle(name)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle").foregroundStyle(Color.added)
                Text("Resolved").fontWeight(.medium).foregroundStyle(Color.muted)
                Text("\(talk.comments[0].author) · \(talk.comments.count.counted("comment"))")
                    .foregroundStyle(Color.muted).lines(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Color.faint)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
            .font(.footnote)
            .frame(minHeight: 40)
            .padding(.horizontal, 12)
            .contentShape(.rect)
        }
        .buttonStyle(Lighting(shape: .rect(cornerRadius: 16, style: .continuous)))
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
    }
}

private struct CommentView: View {
    let comment: ReviewComment
    let isNew, isReply: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Flow {
                PersonLink(login: comment.author) {
                    HStack(spacing: 8) {
                        Avatar(name: comment.author, url: comment.avatar)
                        Name(comment.author).fontWeight(.semibold).foregroundStyle(Color.ink).lines(1)
                    }
                }
                if let verdict = comment.verdict { VerdictLabel(verdict: verdict) }
                TimeLabel(date: comment.date)
                if comment.outdated, !isReply { Tag(text: "Outdated", color: .muted) }
                if isNew { Tag(text: "New", color: .attention) }
            }
            .font(.footnote)
            .accessibilityElement(children: .combine)
            if comment.hasText { Prose(source: comment.body, id: comment.id) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .contentShape(.contextMenuPreview, .rect(cornerRadius: 16, style: .continuous))
        .contextMenu {
            if comment.hasText {
                Button("Copy Text", systemImage: "doc.on.doc") { UIPasteboard.general.string = comment.body }
            }
            if let url = comment.url { WebActions(url: url) }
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

// Lines of code that are on their way.
struct CodeBones: View {
    let since: Date

    var body: some View {
        Patience(since: since) {
            VStack(alignment: .leading, spacing: 0) {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.raised).frame(height: 44)
                    .overlay(alignment: .leading) { Bone(width: 170).padding(.leading, 37) }
                    .padding(.horizontal, 8).padding(.vertical, 3)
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
