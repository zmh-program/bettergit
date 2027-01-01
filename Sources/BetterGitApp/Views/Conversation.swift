import BetterGitCore
import SwiftUI

struct Conversation: View {
    private enum Item: Identifiable {
        case comment(BetterGitCore.Comment)
        case thread(ReviewThread)

        var id: String {
            switch self {
            case .comment(let comment): comment.id
            case .thread(let thread): thread.id
            }
        }
        var date: Date {
            switch self {
            case .comment(let comment): comment.date
            case .thread(let thread): thread.comments.first?.date ?? .distantPast
            }
        }
    }

    let page: Page

    private var items: [Item] {
        let comments = page.discussion?.comments.filter { !$0.body.isEmpty || $0.kind != "COMMENTED" } ?? []
        return (comments.map(Item.comment) + page.threads.map(Item.thread)).sorted { $0.date < $1.date }
    }

    var body: some View {
        let items = items
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let body = page.subject.pull?.body, !body.isEmpty {
                    Translated(source: body, repo: page.subject.repo) { Prose(source: $0, limit: 12) }
                        .foregroundStyle(Color.ink).padding(.bottom, 14)
                }
                DiscussionNotice(page: page)
                ForEach(items) { item in
                    switch item {
                    case .comment(let comment):
                        CommentView(comment: comment)
                            .padding(16)
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.hairline)
                            }
                    case .thread(let thread): ThreadCard(thread: thread, page: page, showsCode: true)
                    }
                }
                if items.isEmpty, page.discussion != nil {
                    Text("No comments yet").font(.system(size: 14)).foregroundStyle(Color.muted)
                }
            }
            .frame(maxWidth: 820)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
            .background { FloatingScroller() }
            .background { KeyScrolling() }
        }
        .background(Color.surface, ignoresSafeAreaEdges: [])
    }
}

struct DiscussionNotice: View {
    @Environment(Browser.self) private var browser
    let page: Page

    var body: some View {
        if let failure = page.discussionFailure {
            if let remark = browser.remark(on: page) { notice(remark, Trouble(failure)) }
        } else if page.discussion?.incomplete == true {
            Notice(text: "Some comments could not be loaded.", action: ("Retry", page.retryDiscussion))
        }
    }

    // Being offline ends by itself, so only another failure offers to try again.
    private func notice(_ remark: String, _ trouble: Trouble) -> Notice {
        trouble.isOffline
            ? Notice(text: remark, symbol: trouble.symbol, color: .muted)
            : Notice(text: remark, trouble, ("Retry", page.retryDiscussion))
    }
}

struct Notice: View {
    let text: String
    var symbol = "exclamationmark.triangle"
    var color = Color(nsColor: Theme.warning)
    var action: (title: String, run: () -> Void)?

    init(
        text: String, symbol: String = "exclamationmark.triangle", color: Color = Color(nsColor: Theme.warning),
        action: (title: String, run: () -> Void)? = nil
    ) {
        (self.text, self.symbol, self.color, self.action) = (text, symbol, color, action)
    }

    // Being offline is said calmly. Anything else is a warning.
    init(text: String, _ trouble: Trouble, _ action: (title: String, run: () -> Void)) {
        self.init(
            text: text, symbol: trouble.symbol, color: trouble.isOffline ? .muted : Color(nsColor: Theme.warning),
            action: action)
    }

    init(_ trouble: Trouble, action: (title: String, run: () -> Void)) {
        self.init(text: trouble.detail, trouble, action)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(color)
            Text(text).font(.system(size: 13)).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
            if let action { Button(action.title, action: action.run).buttonStyle(.quiet).fixedSize() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.raised, in: .rect(cornerRadius: 8, style: .continuous))
    }
}
