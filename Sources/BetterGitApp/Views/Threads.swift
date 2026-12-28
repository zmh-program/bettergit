import BetterGitCore
import SwiftUI

// Stands for a person on GitHub: their picture, and their name for the pointer. Without a picture it is their
// letter, and an empty round while that is not known, so that no letter shows up only to give way to the picture.
struct Avatar: View {
    @Environment(Library.self) private var library: Library?
    let name: String
    var address: String?
    var size: CGFloat = 24

    var body: some View {
        let face = library?.faces.face(of: name, at: address) ?? .missing
        ZStack {
            switch face {
            case .image(let image): Image(nsImage: image).resizable().interpolation(.high)
            case .missing:
                Text(name.prefix(1).uppercased())
                    .font(.system(size: (size * 0.46).rounded(), weight: .semibold)).foregroundStyle(Color.muted)
            case .pending: EmptyView()
            }
        }
        .frame(width: size, height: size)
        .background(Color.primary.opacity(0.08), in: .circle)
        .clipShape(.circle)
        .overlay { Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5) }
        .help(name)
        .accessibilityElement()
        .accessibilityLabel(name)
    }
}

struct CommentView: View {
    @Environment(\.openURL) private var openURL
    @Environment(Browser.self) private var browser: Browser?
    let comment: BetterGitCore.Comment

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Avatar(name: comment.author, address: comment.avatarURL)
                if let verdict {
                    Text(verdict.title).font(.system(size: 13, weight: .medium)).foregroundStyle(verdict.color)
                }
                Text(comment.date.age).time().font(.system(size: 13))
                    .help(comment.date.formatted(date: .long, time: .shortened))
                Spacer(minLength: 0)
            }
            if !comment.body.isEmpty {
                Group {
                    if let repo = browser?.reading?.repo {
                        Translated(source: comment.body, repo: repo) { Prose(source: $0, limit: 16) }
                    } else {
                        Prose(source: comment.body, limit: 16)
                    }
                }
                .foregroundStyle(Color.ink).padding(.leading, 32)
            }
        }
        .contentShape(.rect)
        .contextMenu {
            if let url = URL(string: comment.url) {
                Button("Open on GitHub") { openURL(url) }
                Button("Copy Link") { NSPasteboard.general.copy(comment.url) }
            }
            Button("Copy Text") { NSPasteboard.general.copy(comment.body) }
        }
    }

    private var verdict: (title: String, color: Color)? {
        switch comment.kind {
        case "APPROVED": ("Approved", .added)
        case "CHANGES_REQUESTED": ("Requested changes", .removed)
        case "DISMISSED": ("Review dismissed", .muted)
        default: nil
        }
    }
}

struct Prose: View {
    @State private var isExpanded = false
    let source: String
    let limit: Int

    var body: some View {
        let isLong = MarkdownView.isLong(source, limit: limit + 2)
        VStack(alignment: .leading, spacing: 10) {
            MarkdownView(source, limit: isLong && !isExpanded ? limit : nil)
            if isLong { Button(isExpanded ? "Show less" : "Show more") { isExpanded.toggle() }.buttonStyle(.quiet) }
        }
    }
}

struct ThreadCard: View {
    let thread: ReviewThread
    let page: Page
    var showsCode = false

    var body: some View {
        let isOpen = page.isOpen(thread)
        VStack(alignment: .leading, spacing: 0) {
            if showsCode { ThreadPlace(thread: thread, page: page) }
            if isOpen {
                if showsCode { Snippet(thread: thread) }
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(thread.comments) { CommentView(comment: $0) }
                }
                .padding(16)
                .overlay(alignment: .topTrailing) {
                    if !showsCode {
                        IconButton(title: "Collapse", symbol: "chevron.up") { page.toggle(thread) }.padding(10)
                    }
                }
            } else if !showsCode {
                summary
            }
        }
        .background(Color.surface)
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.hairline) }
    }

    private var summary: some View {
        Button {
            page.toggle(thread)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: thread.resolved ? "checkmark.circle" : "text.bubble").foregroundStyle(Color.muted)
                    .accessibilityHidden(true)
                Text(thread.resolved ? "Resolved" : "Open").fontWeight(.medium).foregroundStyle(Color.ink)
                if let first = thread.comments.first {
                    Avatar(name: first.author, address: first.avatarURL, size: 18)
                    Text(Markdown(first.body).opening).foregroundStyle(Color.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.faint)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 14)
            .frame(height: 38)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

}

private struct ThreadPlace: View {
    @Environment(Browser.self) private var browser
    let thread: ReviewThread
    let page: Page

    var body: some View {
        HStack(spacing: 10) {
            Button {
                page.toggle(thread)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: page.isOpen(thread) ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).frame(width: 12)
                    Text(place).font(.system(size: 13)).lineLimit(1).truncationMode(.head)
                }
                .foregroundStyle(Color.muted)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if let note { Text(note).font(.system(size: 12.5)).foregroundStyle(Color.faint).fixedSize() }
            Spacer(minLength: 0)
            if !thread.outdated, page.changes.contains(where: { $0.path == thread.path }) {
                Button("View in code") { browser.reveal(thread) }.buttonStyle(.quiet).fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Color.raised)
    }

    private var place: String { (thread.line ?? thread.originalLine).map { "\(thread.path):\($0)" } ?? thread.path }
    private var note: String? {
        let notes = [thread.resolved ? "Resolved" : nil, thread.outdated ? "Outdated" : nil].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " · ")
    }
}

private struct Snippet: View {
    @Environment(Preferences.self) private var preferences
    private let diff: Diff

    init(thread: ReviewThread) { diff = Diff(patch: thread.hunk, path: thread.path) }

    var body: some View {
        let size = preferences.fontSize - 1
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(diff.lines.suffix(6).enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(String(line.kind == .removed ? line.old : line.new)).font(.system(size: size - 1.5))
                        .monospacedDigit()
                        .foregroundStyle(Color.faint).frame(minWidth: 34, alignment: .trailing)
                    Text(diff.attributed(line))
                        .font(.system(size: size, design: .monospaced)).foregroundStyle(Color.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tint(line.kind))
            }
        }
        .padding(.vertical, 6)
        .textSelection(.enabled)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.hairline).frame(height: 1) }
    }

    private func tint(_ kind: Line.Kind) -> Color {
        switch kind {
        case .context: .clear
        case .added: Color(nsColor: Theme.addedRow)
        case .removed: Color(nsColor: Theme.removedRow)
        }
    }
}

extension NSPasteboard {
    func copy(_ text: String) {
        clearContents()
        setString(text, forType: .string)
    }
}
