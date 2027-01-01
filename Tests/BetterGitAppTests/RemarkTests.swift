import AppKit
import SwiftUI
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private func saved(_ store: UserDefaults) -> [String: String]? {
    store.dictionary(forKey: "remarks") as? [String: String]
}

@Test @MainActor func aRemarkStaysWithItsPullRequest() async throws {
    try await withStore { store in
        let remarks = Remarks(store: store)
        #expect(remarks[.fixture(7)] == .empty)
        remarks.set(.doubted, on: .fixture(7))
        remarks.set(.later, on: .fixture(8))
        #expect(remarks[.fixture(7)] == .doubted && remarks[.fixture(7, in: "test/two")] == .empty)

        // Kept between launches, and for the same pull request after it was pushed to.
        let later = Remarks(store: store)
        #expect(later[.fixture(7, head: "newer")] == .doubted)
        later.set(.empty, on: .fixture(7))
        #expect(saved(store) == ["test/one#7": "empty", "test/one#8": "later"])
    }
}

@Test @MainActor func aRemarkThisVersionDoesNotKnowIsLeftAlone() async throws {
    try await withStore { store in
        store.set(["test/one#7": "praised"], forKey: "remarks")
        let remarks = Remarks(store: store)
        #expect(remarks[.fixture(7)] == .empty)
        remarks.set(.reviewed, on: .fixture(8))
        remarks.restoreReview(on: .fixture(7))
        #expect(saved(store) == ["test/one#7": "praised", "test/one#8": "reviewed"])
    }
}

@Test @MainActor func menuAndReaderShareOneReviewMarkAndKeepItsComparisonPoint() async throws {
    try await withStore { store in
        let library = Library(backend: Fixture(), store: store, folders: [])
        let pull = PullRequest.fixture(7)
        let newer = PullRequest.fixture(7, head: "next")
        @MainActor func menu(_ request: PullRequest) -> NSMenu {
            let menu = NSMenu()
            menu.append(library, on: request)
            return menu
        }
        @MainActor func choose(_ name: String, on request: PullRequest) throws {
            let option = try #require(menu(request).items.first { $0.title == name })
            _ = (option.target as? NSObject)?.perform(option.action)
        }
        try choose("Reviewed", on: pull)
        #expect(library.isReviewed(pull))
        #expect(library.reviewHeads[pull.id] == pull.head)
        #expect(!library.isReviewed(.fixture(7, in: "test/two")))
        #expect(library.isReviewed(newer))
        try choose("Doubted", on: newer)
        #expect(!library.isReviewed(newer))
        #expect(library.reviewHeads[pull.id] == pull.head)
        library.mark(newer, as: .reviewed)
        #expect(menu(newer).items.filter { $0.state == .on }.map(\.title) == ["Reviewed"])
        #expect(library.remarks[newer] == .reviewed)
        #expect(library.reviewHeads[newer.id] == newer.head)
        try choose("Empty", on: newer)
        #expect(!library.isReviewed(newer))
        #expect(library.reviewHeads[newer.id] == newer.head)
        let reopened = Remarks(store: store)
        reopened.restoreReview(on: newer)
        #expect(reopened[newer] == .empty)
    }
}

@Test @MainActor func anOldCheckpointOnlyFillsAnUnmarkedPullAtTheSameRevision() async throws {
    try await withStore { store in
        let library = Library(backend: Fixture(reviewCheckpoint: "head-7"), store: store, folders: [])
        let current = PullRequest.fixture(7)
        let changed = PullRequest.fixture(8)
        let marked = PullRequest.fixture(9, head: current.head)
        library.mark(marked, as: .important)
        for pull in [current, changed, marked] { await library.recall(pull) }
        #expect(library.isReviewed(current))
        #expect(!library.isReviewed(changed) && library.reviewHeads[changed.id] == current.head)
        #expect(library.remarks[marked] == .important)
        let row = Row.pull(.pull(7), current, project: nil, reviewed: current.head, face: .missing, remark: .reviewed)
        #expect(row.remark == .reviewed && !row.details.contains { $0.symbol == "checkmark" })
    }
}

@Test @MainActor func theMenuNamesEveryRemarkAndChecksTheOneThatIsSet() async throws {
    try await withStore { store in
        let library = Library(backend: Fixture(), store: store, folders: [])
        @MainActor func menu() -> NSMenu {
            let menu = NSMenu()
            menu.append(library, on: .fixture(7))
            return menu
        }
        @MainActor func checked() -> [String] { menu().items.filter { $0.state == .on }.map(\.title) }
        let items = menu().items
        #expect(items.map(\.title) == ["Mark", "Empty", "Reviewed", "Doubted", "Important", "Later", "Skipped"])
        #expect(items[0].isSectionHeader && checked() == ["Empty"])
        for (remark, item) in zip(Remark.allCases, items.dropFirst()).reversed() {
            _ = (item.target as? NSObject)?.perform(item.action)
            #expect(library.remarks[.fixture(7)] == remark && checked() == [item.title])
        }
    }
}

// Systems from macOS 27 on leave pictures out of menus that do not ask for them. How wide a menu is tells whether they
// are there, and whether the blank one takes as much room as the others.
@Test @MainActor func everyNameInTheMenuStandsBesideAPictureOfTheSameSize() async throws {
    try await withStore { store in
        let menu = NSMenu()
        menu.append(Library(backend: Fixture(), store: store, folders: []), on: .fixture(7))
        var widths: Set<CGFloat> = []
        for item in menu.items.dropFirst() {
            let alone = NSMenu()
            menu.removeItem(item)
            alone.addItem(item)
            (item.title, item.state) = ("Same", .off)
            let width = alone.size.width
            widths.insert(width)
            item.image = nil
            #expect(alone.size.width < width)
        }
        #expect(widths.count == 1)
    }
}

private let sentence = "Present interactive semantic diffs and highlight the visual changes in every document"

@MainActor private func row(_ title: String, _ remark: Remark = .empty, number: Int = 7) -> Row {
    let pull = PullRequest.fixture(number)
    var row = Row.pull(.pull(number), pull, project: nil, reviewed: nil, face: .missing, remark: remark)
    (row.title.text, row.help) = (title, title)
    return row
}

// As wide as the list usually is, and never shown.
@MainActor private func list(isDark: Bool = false) -> (list: ListView, scroll: ListScrollView) {
    let scroll = ListScrollView()
    scroll.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    scroll.frame = NSRect(x: 0, y: 0, width: 304, height: 200)
    scroll.tile()
    return (scroll.list, scroll)
}

// The corner of a row, up to where its text ends on the right.
private let corner = NSRect(x: 304 - 18 - 20, y: 9, width: 20, height: 18)

@Test(arguments: [false, true])
@MainActor func aRemarkStandsInTheCornerAndMovesNothing(_ isDark: Bool) throws {
    let (list, scroll) = list(isDark: isDark)
    defer { withExtendedLifetime(scroll) {} }
    // Titles of one line and of two, and every length at which they begin to wrap.
    let titles = ([12, 24] + Array(29...37) + [48, 84]).map { String(sentence.prefix($0)) }
    func tops(_ remark: Remark) -> [CGFloat] {
        let rows = titles.enumerated().map { row($1, remark, number: $0) }
        list.show(rows, key: "pulls", selection: nil)
        return rows.map { list.top(of: $0.id) }
    }
    let free = tops(.empty)
    #expect(Set(zip(free, free.dropFirst()).map { $1 - $0 }) == [56, 73])
    let bare = try colors(of: list)
    for top in free {
        for x in stride(from: corner.minX, to: corner.maxX, by: 2) {
            for y in stride(from: top + corner.minY, to: top + corner.maxY, by: 2) {
                #expect((bare(x, y)?.alphaComponent ?? 0) < 0.05, "\(x), \(y - top)")
            }
        }
    }

    var discs: Set<[CGFloat]> = []
    for remark in Remark.allCases.dropFirst() {
        #expect(tops(remark) == free)
        let color = try colors(of: list)
        // Above the sign there is nothing but the disc. It stands out from the pane and from the sign on it.
        for top in free {
            let disc = try #require(color(304 - 18 - 7.5, top + 18 - 5.4))
            #expect(disc.alphaComponent > 0.95 && disc.contrast(to: NSColor.white.drawn()) > 3, "\(remark)")
            #expect(disc.contrast(to: Theme.surface.drawn(isDark: isDark)) > 3, "\(remark)")
            discs.insert([disc.redComponent, disc.greenComponent, disc.blueComponent])
        }
    }
    #expect(discs.count == 5)
}

@Test @MainActor func aRemarkSpeaksForItself() throws {
    let (list, scroll) = list()
    defer { withExtendedLifetime(scroll) {} }
    func tip(_ x: CGFloat, _ y: CGFloat) -> String {
        list.view(list, stringForToolTip: 0, point: NSPoint(x: x, y: y), userData: nil)
    }
    for title in ["Short", sentence] {
        for remark in [Remark.doubted, .empty] {
            list.show([row(title, remark)], key: "pulls", selection: nil)
            let isEmpty = remark == .empty
            #expect(tip(corner.midX, corner.midY) == (isEmpty ? title : "Doubted"))
            #expect(tip(80, corner.midY) == title)
            let element = try #require(list.accessibilityChildren()?.first as? NSAccessibilityElement)
            let spoken = isEmpty ? "\(title), reader, " : "\(title), Doubted, reader, "
            #expect(element.accessibilityLabel()?.hasPrefix(spoken) == true)

            // Every point of the row has exactly one thing to say.
            let areas = list.tipAreas(of: 0)
            let size = areas.reduce(0) { $0 + $1.width * $1.height }
            #expect(abs(size - list.bounds.width * (title == sentence ? 73 : 56)) < 0.5)
            for (index, area) in areas.enumerated() {
                for other in areas[(index + 1)...] {
                    let shared = area.intersection(other)
                    #expect(shared.width * shared.height < 0.01)
                }
            }
        }
    }
}

// A pull request leaves the corner free, so it can take two lines where a commit of the same name takes one.
@Test @MainActor func everyRowWrapsByItsOwnRoom() throws {
    func height(_ rows: [Row]) -> CGFloat {
        let (list, scroll) = list()
        defer { withExtendedLifetime(scroll) {} }
        list.show(rows + [Row(id: "end", title: .init(text: "End"))], key: "rows", selection: nil)
        return list.top(of: "end")
    }
    var differing = 0
    for count in 29...39 {
        let pull = row(String(sentence.prefix(count)))
        var commit = Row.commit("c1", .fixture(1))
        commit.title.text = pull.title.text
        let (first, second) = (height([pull]), height([commit]))
        #expect(height([pull, commit]) == first + second && height([commit, pull]) == first + second)
        differing += first == second ? 0 : 1
    }
    #expect(differing > 0)
}

@Test @MainActor func aRemarkChosenByRightClickShowsInTheList() async throws {
    try await withStore { store in
        let browser = browser(Fixture(fetch: { _ in [.fixture(7), .fixture(8)] }), store)
        let project = Repository.fixture("one")
        browser.library.choose([project])
        browser.go(.project(project))
        try await reach(within: .seconds(10)) { browser.entries.count == 2 }
        let host = NSHostingView(
            rootView: ListPane(showsControls: false).environment(browser).environment(browser.library))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 304, height: 400), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        @MainActor func find(in view: NSView) -> ListView? {
            view as? ListView ?? view.subviews.lazy.compactMap(find).first
        }
        try await reach(within: .seconds(10)) { find(in: host)?.rows.count == 2 }
        let list = try #require(find(in: host))
        @MainActor func tops() -> [CGFloat] { list.rows.map { list.top(of: $0.id) } }
        let before = tops()

        let click = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: list.convert(NSPoint(x: 100, y: before[1] + 20), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))
        let menu = try #require(list.menu(for: click))
        #expect(menu.items.first?.title == "Mark" && menu.items.contains { $0.title == "Copy Branch Name" })
        let item = try #require(menu.items.first { $0.title == "Important" })
        _ = (item.target as? NSObject)?.perform(item.action)
        try await reach(within: .seconds(10)) { list.rows.map(\.remark) == [.empty, .important] }
        browser.pick(browser.entries[1], .one)
        let shortcut = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
        #expect(browser.handle(shortcut))
        try await reach { list.rows.map(\.remark) == [.empty, .reviewed] }
        let refreshed = try #require(list.menu(for: click))
        #expect(refreshed.items.contains { $0.title == "Reviewed" && $0.state == .on })
        let empty = try #require(refreshed.items.first { $0.title == "Empty" })
        _ = (empty.target as? NSObject)?.perform(empty.action)
        let pull = try #require(browser.reading?.pull)
        #expect(!browser.library.isReviewed(pull))
        try await reach { list.rows.map(\.remark) == [.empty, .empty] }
        #expect(tops() == before)
    }
}
