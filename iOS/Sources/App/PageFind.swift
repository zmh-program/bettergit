import UIKit

// A page of code that something can be looked for in.
@MainActor
protocol Findable: AnyObject {
    // Marks every place where the text stands and tells how many there are.
    func find(_ text: String, _ options: NSString.CompareOptions) -> Int
    // The first one from where the page is now.
    var nearest: Int { get }
    func showFound(_ index: Int)
    func endFinding()
}

// The field of the system for finding something, above the keyboard. The page is drawn by itself, so it also finds by
// itself what is asked for.
@MainActor
final class PageFind: NSObject, UIFindInteractionDelegate {
    private final class Session: UIFindSession {
        weak var page: (any Findable)?
        weak var interaction: UIFindInteraction?
        private var count = 0
        private var index = NSNotFound

        override var resultCount: Int { count }
        override var highlightedResultIndex: Int { index }
        override var searchResultDisplayStyle: UIFindSession.SearchResultDisplayStyle {
            get { .currentAndTotal }
            set {}
        }
        override var supportsReplacement: Bool { false }
        override var allowsReplacementForCurrentlyHighlightedResult: Bool { false }

        override func performSearch(query: String, options: UITextSearchOptions?) {
            guard let page else { return }
            count = query.isEmpty ? 0 : page.find(query, options?.stringCompareOptions ?? .caseInsensitive)
            if query.isEmpty { page.endFinding() }
            index = count > 0 ? min(page.nearest, count - 1) : NSNotFound
            if count > 0 { page.showFound(index) }
            interaction?.updateResultCount()
        }

        override func highlightNextResult(in direction: UITextStorageDirection) {
            guard count > 0, index != NSNotFound else { return }
            index = (index + (direction == .forward ? 1 : count - 1)) % count
            page?.showFound(index)
            interaction?.updateResultCount()
        }

        override func invalidateFoundResults() {
            (count, index) = (0, NSNotFound)
            page?.endFinding()
        }
    }

    private weak var page: (any Findable)?
    private lazy var interaction = UIFindInteraction(sessionDelegate: self)

    init(_ page: any Findable, on view: UIView) {
        self.page = page
        super.init()
        view.addInteraction(interaction)
    }

    func begin(with text: String? = nil) {
        if let text { interaction.searchText = text }
        interaction.presentFindNavigator(showingReplace: false)
    }

    func end() { interaction.dismissFindNavigator() }

    // The page is about to leave. A finger that only began to pull it away may still let go, and then everything that
    // was found is where it was.
    func end(along transition: (any UIViewControllerTransitionCoordinator)?) {
        guard let transition, transition.isInteractive else { return end() }
        transition.notifyWhenInteractionChanges { [weak self] context in
            if !context.isCancelled { self?.end() }
        }
    }

    func findInteraction(_ interaction: UIFindInteraction, sessionFor view: UIView) -> UIFindSession? {
        let session = Session()
        (session.page, session.interaction) = (page, interaction)
        return session
    }

    func findInteraction(_ interaction: UIFindInteraction, didEnd session: UIFindSession) { page?.endFinding() }
}

extension Ink {
    // Where a text stands in what is drawn.
    func places(of text: String, _ options: NSString.CompareOptions) -> [Range<Int>] {
        let line = self.text as NSString
        var (places, start) = ([Range<Int>](), 0)
        let end = cut ?? line.length
        while start < end {
            let found = line.range(of: text, options: options, range: NSRange(location: start, length: end - start))
            guard found.location != NSNotFound, found.length > 0 else { break }
            places.append(found.location..<(found.location + found.length))
            start = found.location + found.length
        }
        return places
    }
}
