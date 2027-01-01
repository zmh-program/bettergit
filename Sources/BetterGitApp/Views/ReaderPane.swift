import BetterGitCore
import SwiftUI

struct ReaderPane: View {
    @Environment(Browser.self) private var browser
    let width: CGFloat
    let showsFiles: Bool

    var body: some View {
        let book = browser.book
        let talk = browser.mode == .conversation ? book?.speaker : nil
        VStack(spacing: 0) {
            // A scroll view that touches the title bar is stretched by the system to the top of the window. The header
            // covers what scrolls there and stays within reach of the pointer.
            ReaderHeader(width: width, showsFiles: showsFiles)
                .background(Color.surface)
                .zIndex(1)
            ZStack {
                let isReading = book != nil && talk == nil
                CodeView(
                    browser: browser, book: book, style: browser.preferences.style, sieve: browser.preferences.sieve,
                    quiet: browser.preferences.excluded,
                    notes: book.map { browser.library.insights.notes(in: $0, language: browser.preferences.language) }
                        ?? [:],
                    width: width, isShown: isReading
                )
                .opacity(isReading ? 1 : 0)
                .accessibilityHidden(!isReading)
                if let talk { Conversation(page: talk).id(talk.id) } else if book == nil { placeholder }
            }
            .onChange(of: browser.mode) { Explanation.keep(for: nil) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.surface)
    }

    @ViewBuilder private var placeholder: some View {
        if let failure = browser.reader.result?.failure {
            Message(Trouble(failure), title: "Could not open this", retry: browser.reader.refresh)
        } else if let reading = browser.reader.result?.key {
            Opening(reading: reading)
        } else if browser.reading == nil {
            switch (browser.place, browser.section) {
            case (.inbox, _), (_, .pulls):
                Message(title: "Select a pull request", detail: "Hold ⌘ or ⇧ to read several, one after another.")
            case (_, .commits): Message(title: "Select a commit", detail: "Hold ⌘ or ⇧ to read several together.")
            default: Message(title: "Nothing selected")
            }
        }
    }
}

private struct Opening: View {
    let reading: Reading

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let first = reading.subjects.first, first.comparison != nil {
                    Preface(subject: first, place: reading.isStack ? (0, reading.subjects.count) : nil)
                }
                Color.raised.frame(height: 44)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(0..<14, id: \.self) { index in
                        HStack(spacing: 24) {
                            Bone(width: 24)
                            Bone(width: [220, 340, 280, 160, 400, 310, 190][index % 7])
                                .padding(.leading, [0, 20, 40, 40, 60, 40, 20][index % 7])
                        }
                    }
                }
                .padding(.horizontal, 24).padding(.top, 14)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Loading")
            }
            .background { FloatingScroller() }
        }
        .scrollBounceBehavior(.basedOnSize)
        .emerging()
        .background(Color.surface, ignoresSafeAreaEdges: [])
    }
}

private struct ReaderHeader: View {
    @Environment(Browser.self) private var browser
    @Environment(Library.self) private var library
    @Environment(\.openURL) private var openURL
    let width: CGFloat
    let showsFiles: Bool

    var body: some View {
        HStack(spacing: 8) {
            if !browser.panes.list { PaneControls() }
            if browser.isSearching {
                FindField()
            } else if let reading = browser.reading {
                if let pr = reading.pull { modes(pr) }
                ScopeControl(width: width)
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                    .monospacedDigit()
                    .padding(.leading, 6)
                    .layoutPriority(-1)
                    .opacity(isTitleVisible ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: isTitleVisible)
                    .accessibilityHidden(!isTitleVisible)
            }
            Spacer(minLength: 0)
            Lingering(isActive: browser.reader.isLoading && browser.book != nil) {
                ProgressView().controlSize(.small).accessibilityLabel("Loading").padding(.trailing, 4)
            }
            if let book = browser.book, browser.hasFiles, !showsFiles, width > 760 {
                ProductionDelta(book: book).padding(.trailing, 6)
            }
            if browser.seat == .reader { OfflineBadge() }
            actions
        }
        .padding(.leading, browser.panes.list ? 14 : 0)
        .padding(.trailing, 10)
        .frame(height: Chrome.titlebar)
        .animation(Motion.fade, value: browser.seat)
    }

    @ViewBuilder private func modes(_ pr: PullRequest) -> some View {
        if width >= 700 {
            Segments(
                items: [
                    (.changes, "Changes"),
                    (.conversation, pr.commentCount > 0 ? "Conversation \(pr.commentCount)" : "Conversation"),
                ], selection: browser.mode, isCompact: true
            ) { browser.mode = $0 }
        } else {
            IconButton(title: "Conversation (T)", symbol: "text.bubble", isOn: browser.mode == .conversation) {
                browser.mode = browser.mode == .changes ? .conversation : .changes
            }
        }
    }

    // The chapter under the eye. In a stack it also says how far along the reading is.
    private var title: String {
        guard let book = browser.book, book.reading == browser.reading, let page = book.chapters[safe: book.chapter]
        else { return browser.reading?.subjects.first?.title ?? "" }
        return book.isStack
            ? "\(book.chapter + 1) of \(book.chapters.count)   \(page.subject.title)" : page.subject.title
    }

    private var isTitleVisible: Bool {
        if browser.reading?.single?.file != nil { return false }
        return browser.isPastTitle && browser.mode == .changes && width >= 600
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 2) {
            if let pr = browser.reading?.pull {
                let isReviewed = library.isReviewed(pr)
                IconButton(
                    title: isReviewed && library.reviewHeads[pr.id] == pr.head
                        ? "Reviewed up to the latest commit" : "Mark as Reviewed (R)",
                    symbol: isReviewed ? "checkmark.circle.fill" : "checkmark.circle", isOn: isReviewed
                ) {
                    browser.markReviewed()
                }
                .disabled(!browser.canMarkReviewed)
            }
            if let url = browser.webURL {
                IconButton(title: "Open on GitHub (O)", symbol: "arrow.up.forward") { openURL(url) }
            }
            if browser.reading != nil {
                if browser.mode == .changes { ReadingControl(isWide: width >= 640) }
                InsightMenu()
                IconButton(title: "Find (⌘F)", symbol: "magnifyingglass", isOn: browser.isSearching) {
                    browser.isSearching ? browser.endSearch() : browser.beginSearch()
                }
                let isSplit = browser.preferences.isSplit
                IconButton(title: "Side by Side (S)", symbol: "rectangle.split.2x1", isOn: isSplit) {
                    browser.preferences.isSplit.toggle()
                }
                if !showsFiles, browser.hasFiles { FilesToggle() }
            }
        }
    }
}

struct FilesToggle: View {
    @Environment(Browser.self) private var browser
    var body: some View { IconButton(title: "Outline (⌥⌘0)", symbol: "sidebar.right") { browser.toggleFiles() } }
}

private struct ProductionDelta: View {
    @Environment(Preferences.self) private var preferences
    let book: Book

    var body: some View {
        let stats = book.stats(preferences.production)
        Delta(additions: stats.additions, deletions: stats.deletions, size: 13)
            .help("Production lines in \(Subject.count(stats.files, "file"))")
    }
}

// Says which part is being read: the lens on a pull request, the base of a comparison, or how a stack is arranged.
private struct ScopeControl: View {
    @Environment(Browser.self) private var browser
    let width: CGFloat

    var body: some View {
        let picks = browser.picks
        if picks.count > 1 {
            Text(summary(picks))
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink).monospacedDigit().lineLimit(1)
                .fixedSize()
            if browser.canArrange { Arrangement() }
        } else if let subject = picks.first {
            switch subject.kind {
            case .pull:
                LensMenu(subject: subject)
                if case .commits(let chosen) = browser.lens {
                    if chosen.count > 1 {
                        Arrangement()
                    } else if width >= 600, let history = browser.history(of: subject) {
                        IconButton(title: "Previous Commit ({)", symbol: "chevron.left") { browser.stepCommit(-1) }
                        IconButton(title: "Next Commit (})", symbol: "chevron.right") { browser.stepCommit(1) }
                            .disabled(chosen.last == history.last)
                    }
                }
            case .worktree(let tree, let base):
                sides(of: tree, in: subject.repo, base: base, isCommitted: base != nil)
            // A file of the worktree is neither of them. Both lead back to the changes around it.
            case .saved(_, let tree): sides(of: tree, in: subject.repo, base: nil, isCommitted: nil)
            case .branch(_, let base):
                BranchPicker(repo: subject.repo, title: "Compared with \(base)", selection: base) {
                    browser.setBase($0, for: subject.repo)
                }
            case .commit, .span, .file: EmptyView()
            }
        }
    }

    private func sides(of tree: Worktree, in repo: Repository, base: String?, isCommitted: Bool?) -> some View {
        let target = base ?? browser.base(for: repo)
        let items: [(value: Bool?, title: String)] = [
            (false, "Uncommitted"), (true, target.map { "Since \($0)" } ?? "Since base"),
        ]
        return Segments(items: items, selection: isCommitted, isCompact: true) { isCommitted in
            browser.open(Subject(repo: repo, kind: .worktree(tree, base: isCommitted == true ? target : nil)))
        }
        .disabled(target == nil && isCommitted != nil)
    }

    private func summary(_ picks: [Subject]) -> String {
        let noun =
            switch picks[0].kind {
            case .pull: "pull request"
            case .commit, .span: "commit"
            case .branch: "branch"
            case .worktree, .saved: "worktree"
            case .file: "file"
            }
        return noun == "branch" ? "\(picks.count) branches" : Subject.count(picks.count, noun)
    }
}

private struct Arrangement: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let canCombine = browser.canCombine
        Segments(items: [(true, "Combined"), (false, "Each")], selection: browser.isCombined, isCompact: true) {
            browser.setCombined($0)
        }
        .disabled(!canCombine && !browser.isCombined)
        .help(
            canCombine
                ? "Read the commits as one change, or one after another (E)"
                : "Only neighbouring commits can be read as one change")
    }
}

private struct LensMenu: View {
    @Environment(Browser.self) private var browser
    let subject: Subject

    var body: some View {
        let history = browser.history(of: subject) ?? []
        let chosen: [Commit] = if case .commits(let commits) = browser.lens { commits } else { [] }
        Menu {
            item("All Changes", isOn: browser.lens == .all) { browser.setLens(.all) }
            if let base = browser.reviewBase {
                item("Since Your Review", isOn: browser.lens == .since(base)) { browser.setLens(.since(base)) }
            }
            if history.count > 1 {
                item("Commit by Commit", isOn: chosen == history && !browser.isCombined, browser.walk)
            }
            if !history.isEmpty {
                Section(Subject.count(history.count, "commit")) {
                    ForEach(history) { commit in
                        item("\(commit.subject)  \(commit.sha.prefix(7))", isOn: chosen == [commit]) {
                            browser.pick(commit, .one)
                        }
                    }
                }
            }
        } label: {
            PickerLabel(title: browser.lens.title(in: history))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Choose the part of this pull request to read")
    }

    private func item(_ title: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Toggle(
            title,
            isOn: Binding {
                isOn
            } set: { _ in
                action()
            })
    }
}

extension Lens {
    func title(in history: [Commit]) -> String {
        switch self {
        case .all: "All changes"
        case .since: "Since your review"
        case .commits(let chosen): chosen.place(in: history)
        }
    }
}

extension [Commit] {
    // Where these commits stand in the history they belong to: "Commit 3 of 7", "Commits 2–4 of 7".
    func place(in history: [Commit]) -> String {
        let places = compactMap(history.firstIndex)
        guard places.count == count, let first = places.min(), let last = places.max() else {
            return count == 1 ? "Commit \(self[0].sha.prefix(7))" : Subject.count(count, "commit")
        }
        if first == last { return "Commit \(first + 1) of \(history.count)" }
        return last - first + 1 == count
            ? "Commits \(first + 1)–\(last + 1) of \(history.count)" : "\(count) of \(history.count) commits"
    }
}

private struct FindField: View {
    @Environment(Browser.self) private var browser
    @State private var query = ""

    var body: some View {
        HStack(spacing: 6) {
            FilterField(prompt: "Find in changed files", text: $query, takesFocus: true, onCommand: run)
                .id(browser.searches)
                .frame(maxWidth: 360)
            Text(count).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Color.muted).lineLimit(1)
                .fixedSize()
            IconButton(title: "Previous Match (⇧⌘G)", symbol: "chevron.up") { browser.canvas?.step(.match, -1) }
            IconButton(title: "Next Match (⌘G)", symbol: "chevron.down") { browser.canvas?.step(.match, 1) }
        }
        .onChange(of: query) { browser.canvas?.find(query) }
    }

    private func run(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline):
            browser.canvas?.step(.match, NSEvent.modifierFlags.contains(.shift) ? -1 : 1)
        case #selector(NSResponder.moveDown): browser.canvas?.step(.match, 1)
        case #selector(NSResponder.moveUp): browser.canvas?.step(.match, -1)
        case #selector(NSResponder.cancelOperation): browser.endSearch()
        default: return false
        }
        return true
    }

    private var count: String {
        let search = browser.search
        guard !search.query.isEmpty, search.query == query else { return "" }
        guard let current = search.current else { return "No matches" }
        return "\(current + 1) of \(search.results.count)"
    }
}
