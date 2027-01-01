import BetterGitCore
import SwiftUI

struct CodeView: NSViewRepresentable {
    let browser: Browser
    let book: Book?
    let style: Style
    let sieve: Sieve
    let quiet: Set<BetterGitCore.Category>
    let notes: [String: Insight.Note]
    let width: CGFloat
    // Whether the code is what is read, and not what stands in front of it.
    var isShown = true

    // It takes the room it is given. Left to the system, that answer is worked out from the constraints of
    // everything inside, again whenever something around it changes.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CodeScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func makeNSView(context: Context) -> CodeScrollView {
        let view = CodeScrollView()
        let browser = browser
        view.canvas.makeCover = { book, page in
            AnyView(
                Cover(book: book, page: page).environment(browser).environment(browser.preferences)
                    .environment(browser.library))
        }
        view.canvas.makeThread = { page, thread in
            AnyView(
                ThreadCard(thread: thread, page: page).padding(.vertical, 8)
                    .environment(browser).environment(browser.preferences).environment(browser.library))
        }
        view.canvas.onExplain = { [weak canvas = view.canvas] passage in
            let language = browser.preferences.language
            guard let canvas,
                let question = passage.page.explanation(of: passage.path, text: passage.text, in: language)
            else { return }
            Explanation.present(question, title: passage.title, at: passage.place, of: canvas, browser: browser)
        }
        view.canvas.makeExhibit = { exhibit, width in
            AnyView(ExhibitView(exhibit: exhibit, width: width).environment(browser.preferences))
        }
        view.canvas.onLink = { browser.follow($0, from: $1) }
        view.canvas.onPlace = { browser.open($0, from: $1) }
        view.canvas.onRule = { browser.preferences.rules[$0] = $1 }
        view.canvas.viewed = browser.library.viewed
        view.canvas.onScroll = { browser.isPastTitle = $0 }
        view.canvas.onSearch = { browser.search = $0 }
        browser.canvas = view.canvas
        return view
    }

    func updateNSView(_ view: CodeScrollView, context: Context) {
        view.fit(width)
        view.canvas.apply(style, sieve: sieve, quiet: quiet, notes: notes)
        view.canvas.present(book)
        view.canvas.isReading = isShown
        Explanation.keep(for: book)
    }
}

final class CodeScrollView: PaneScrollView {
    let canvas = Canvas(frame: .zero)

    init() {
        super.init(canvas)
        backgroundColor = Theme.surface
    }

    func fit(_ width: CGFloat) {
        canvas.fit(
            width - (scrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0))
    }

    override func tile() {
        super.tile()
        canvas.fit(canvas.metrics.width)
    }

    override func scrolled() { canvas.arrange() }
}
