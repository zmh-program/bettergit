import BetterGitCore
import SwiftUI

// What the reading is made of: its files, and for a pull request also its commits.
struct Outline: View {
    @Environment(Browser.self) private var browser
    @Environment(Library.self) private var library
    @Environment(Preferences.self) private var preferences
    @State private var filter = ""

    var body: some View {
        let book = browser.book
        let pull = browser.picks.count == 1 ? browser.picks.first.flatMap { $0.pull == nil ? nil : $0 } : nil
        let showsCommits = pull != nil && browser.tab == .commits
        let files = book?.files(Sieve(folders: preferences.sieve.folders)) ?? []
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let pull {
                    let commits = browser.history(of: pull)?.count
                    Segments(
                        items: [
                            (.files, files.isEmpty ? "Files" : "Files \(files.count.grouped)"),
                            (.commits, commits.map { "Commits \($0.grouped)" } ?? "Commits"),
                        ], selection: showsCommits ? .commits : .files, isCompact: true
                    ) { browser.tab = $0 }
                } else {
                    Text(files.isEmpty ? "Files" : Subject.count(files.count, "file"))
                        .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Color.ink).monospacedDigit()
                        .padding(.leading, 6)
                }
                Spacer(minLength: 0)
                FilesToggle()
            }
            .padding(.leading, 10)
            .padding(.trailing, 10)
            .frame(height: Chrome.titlebar)
            if showsCommits, let pull {
                CommitList(subject: pull)
            } else if let book, !files.isEmpty {
                let rows = rows(book)
                Statistics(files: files).padding(.horizontal, 16).padding(.bottom, 10)
                let viewed = library.viewed.count(in: files)
                if viewed > 0 {
                    Progress(done: viewed, of: files.count).padding(.horizontal, 16).padding(.bottom, 10)
                }
                HStack(spacing: 4) {
                    FilterField(prompt: "Filter files", text: $filter) { command in
                        guard command == #selector(NSResponder.insertNewline),
                            let first = rows.first(where: \.isSelectable)
                        else { return false }
                        browser.show(block: first.id)
                        return true
                    }
                    if files.contains(where: { !$0.categories.isDisjoint(with: preferences.excluded) }) {
                        let hides = preferences.hidesExcluded
                        IconButton(
                            title: hides ? "Show Files Not Counted (X)" : "Hide Files Not Counted (X)",
                            symbol: "eye.slash", isOn: hides
                        ) { preferences.hidesExcluded.toggle() }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 6)
                ChangedFiles(book: book, rows: rows)
            } else {
                Spacer(minLength: 0)
            }
            if !showsCommits, let book { Concealed(book: book) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.surface)
        .onChange(of: browser.reading?.item) { filter = "" }
    }

    private func rows(_ book: Book) -> [Row] {
        // What the files amount to is known once they are counted.
        let isCounted = book.tally.isComplete
        return Self.rows(
            of: book, sieve: preferences.sieve, excluded: preferences.excluded, filter: filter,
            notes: library.insights.notes(in: book, language: preferences.language), viewed: library.viewed,
            rules: isCounted ? preferences.rules : nil)
    }

    // The files in the order they are read, under their folders. Every part after the code opens with its title,
    // as it does in the code.
    static func rows(
        of book: Book, sieve: Sieve, excluded: Set<BetterGitCore.Category>, filter: String,
        notes: [String: Insight.Note] = [:], viewed: Viewed, rules: Rules? = nil
    ) -> [Row] {
        let matcher = Matcher(filter)
        var rows: [Row] = []
        for (index, page) in book.chapters.enumerated() {
            let files = page.files(sieve).filter { matcher.isEmpty || matcher.score($0.path) != nil }
            if book.isStack, let cover = page.cover, matcher.isEmpty || !files.isEmpty {
                rows.append(.chapter(cover.id, number: index + 1, page))
            }
            let isDiscussed = !page.threads.isEmpty
            var last: String?
            var part = Part.code
            for block in files {
                if block.part != part {
                    part = block.part
                    last = nil
                    rows.append(.part(page.band(of: part), count: files.count { $0.part == part }))
                }
                if block.folder != last {
                    rows.append(.caption(block.folder.isEmpty ? "/" : block.folder, above: block.id))
                }
                last = block.folder
                rows.append(
                    .file(
                        block, isCounted: excluded.isDisjoint(with: block.categories),
                        isViewed: viewed.contains(block), threads: isDiscussed ? block.openThreads : 0,
                        note: notes[block.id], tally: rules.map(block.tally)))
            }
        }
        return rows
    }
}

// How much of the reading is done.
private struct Progress: View {
    let done, of: Int

    var body: some View {
        HStack(spacing: 8) {
            GeometryReader { proxy in
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule().fill(Color.added).frame(width: proxy.size.width * CGFloat(done) / CGFloat(max(of, 1)))
                    .animation(Motion.glide, value: done)
            }
            .frame(height: 4)
            Text("\(done) of \(of) viewed").font(.system(size: 12)).foregroundStyle(Color.muted).monospacedDigit()
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(done) of \(of) files viewed")
    }
}

private struct ChangedFiles: View {
    @Environment(Browser.self) private var browser
    @Environment(Preferences.self) private var preferences
    let book: Book
    let rows: [Row]

    var body: some View {
        RowList(
            key: book.reading.item, rows: rows, selection: book.current, menu: menu, onSelect: browser.show(block:))
    }

    // A folder is hidden from its caption or from any of its files.
    private func menu(_ id: String) -> NSMenu? {
        let caption = "above:"
        let file = id.hasPrefix(caption) ? String(id.dropFirst(caption.count)) : id
        guard let block = book.files(Sieve()).first(where: { $0.id == file }), let page = book.page(owning: block)
        else { return nil }
        let menu = NSMenu()
        let preferences = preferences
        let repo = page.subject.repo
        if file == id {
            menu.append("Copy Path") { NSPasteboard.general.copy(block.path) }
        } else if !block.folder.isEmpty {
            menu.append("Copy Path") { NSPasteboard.general.copy(block.folder) }
        }
        let top = block.path.split(separator: "/").first.map(String.init) ?? ""
        let folders = [block.folder, top].filter { !$0.isEmpty && block.path.contains("/") }
        guard let first = folders.first else { return menu.items.isEmpty ? nil : menu }
        menu.addItem(.separator())
        for folder in first == folders.last ? [first] : folders {
            menu.append("Hide “\(folder)” in \(repo.name)") { preferences.conceal(folder, in: repo) }
        }
        return menu
    }
}

// Folders left out of every reading of a project, with the way to bring them back.
private struct Concealed: View {
    @Environment(Preferences.self) private var preferences
    let book: Book

    var body: some View {
        let repos = book.chapters.reduce(into: [Repository]()) { result, page in
            if !result.contains(page.subject.repo) { result.append(page.subject.repo) }
        }
        let hidden = repos.flatMap { repo in preferences.concealed(in: repo).map { (repo: repo, folder: $0) } }
        if !hidden.isEmpty {
            Menu {
                ForEach(hidden, id: \.folder) { item in
                    Button("Show “\(item.folder)”") { preferences.reveal(item.folder, in: item.repo) }
                }
                Divider()
                Button("Show All") { for repo in repos { preferences.reveal(nil, in: repo) } }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash").font(.system(size: 11))
                    Text(Subject.count(hidden.count, "hidden folder")).font(.system(size: 12.5))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.muted)
                .padding(.horizontal, 16)
                .frame(height: 36)
                .contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .overlay(alignment: .top) { Rectangle().fill(Color.hairline).frame(height: 1) }
            .help("These folders stay out of the code and the line counts")
        }
    }
}

private struct CommitList: View {
    @Environment(Browser.self) private var browser
    let subject: Subject

    var body: some View {
        if let history = browser.history(of: subject) {
            RowList(
                key: "commits:\(subject.item)", rows: rows(history), selection: cursor, marked: marked,
                onPick: { id, pick in
                    switch id {
                    case "all": browser.setLens(.all)
                    case "since": browser.reviewBase.map { browser.setLens(.since($0)) }
                    default: history.first { $0.sha == id }.map { browser.pick($0, pick) }
                    }
                })
        } else if let failure = browser.trail.result?.failure {
            Message(Trouble(failure), title: "Could not load commits", retry: browser.trail.refresh)
        } else {
            Lingering(isActive: true) { RowBones() }
        }
    }

    private var marked: Set<String> {
        switch browser.lens {
        case .all: ["all"]
        case .since: ["since"]
        case .commits(let chosen): Set(chosen.map(\.sha))
        }
    }

    private var cursor: String? {
        switch browser.lens {
        case .all: "all"
        case .since: "since"
        case .commits(let chosen): chosen.last?.sha
        }
    }

    private func rows(_ history: [Commit]) -> [Row] {
        func whole(_ id: String, _ title: String, _ trailing: [Row.Piece] = []) -> Row {
            Row(
                id: id, title: .init(text: title, color: Theme.text, font: Row.strong), trailing: trailing, height: 34,
                help: title)
        }
        var rows = [whole("all", "All changes", subject.pull.map { Row.delta($0.additions, $0.deletions) } ?? [])]
        if browser.reviewBase != nil { rows.append(whole("since", "Since your review")) }
        rows.append(.caption(Subject.count(history.count, "commit"), above: "commits"))
        return rows + history.enumerated().map { .commit($1.sha, $1, number: $0 + 1) }
    }
}

@MainActor extension Row {
    fileprivate static func chapter(_ id: String, number: Int, _ page: Page) -> Row {
        let note: [Piece] =
            switch page.phase {
            case .ready: []
            case .waiting: [Piece(text: "Loading", color: Theme.faint, font: small)]
            case .failed: [Piece(text: "Failed", color: Theme.warning, font: small)]
            }
        return Row(
            id: id,
            title: Piece(text: page.subject.title, color: Theme.text, font: .systemFont(ofSize: 13, weight: .semibold)),
            icon: Piece(
                text: String(number), color: Theme.faint,
                font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)),
            iconWidth: 14, trailing: note, height: 36, leads: true, help: page.subject.title
        )
    }

    fileprivate static func part(_ band: Block, count: Int) -> Row {
        let title = band.band?.title ?? ""
        return Row(
            id: band.id,
            title: Piece(text: title, color: Theme.secondary, font: .systemFont(ofSize: 12, weight: .semibold)),
            trailing: [
                Piece(
                    text: count.grouped, color: Theme.faint,
                    font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
            ], height: 38, isCaption: true, isSelectable: false, help: "\(title): \(Subject.count(count, "file"))")
    }

    fileprivate static func file(
        _ block: Block, isCounted: Bool, isViewed: Bool, threads: Int, note: Insight.Note? = nil, tally: Tally? = nil
    ) -> Row {
        let verdict = tally?.verdict
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let change = block.change
        let icon = change.map { Piece(mark: .change($0.kind)) }
        var marks = [Piece]()
        if let note { marks.append(Piece(mark: .bell(Tier(note)))) }
        if threads > 0 {
            marks.append(Piece(symbol: "bubble.left.fill", color: Theme.attention, font: .systemFont(ofSize: 9.5)))
        }
        if verdict != nil, let tally {
            marks.append(
                Piece(symbol: tally.symbol, color: Theme.faint, font: .systemFont(ofSize: 10, weight: .medium)))
        }
        if let change, change.additions > 0 {
            marks.append(Piece(text: "+\(change.additions.grouped)", color: Theme.added, font: font))
        }
        if let change, change.deletions > 0 {
            marks.append(Piece(text: "−\(change.deletions.grouped)", color: Theme.removed, font: font))
        }
        if isViewed {
            marks.append(Piece(symbol: "checkmark", color: Theme.added, font: .systemFont(ofSize: 10, weight: .bold)))
        }
        return Row(
            id: block.id,
            title: Piece(
                text: (block.path as NSString).lastPathComponent,
                color: !isCounted || isViewed ? Theme.faint : verdict == nil ? Theme.text : Theme.secondary,
                font: .systemFont(ofSize: 13)),
            truncation: .middle, isStruck: change?.kind == .deleted, icon: icon, trailing: marks,
            help: ([block.path, icon?.label, verdict].compactMap { $0 }
                + (threads > 0 ? [Subject.count(threads, "open thread")] : [])
                + (note.map { [NoteText.opening(of: $0.comment)] } ?? [])).joined(separator: "\n")
        )
    }
}

private struct Statistics: View {
    @Environment(Preferences.self) private var preferences
    let files: [Block]

    var body: some View {
        // In the order the parts are read.
        let present = BetterGitCore.Category.allCases.filter { category in
            files.contains { $0.categories.contains(category) }
        }
        .sorted { Part([$0]) < Part([$1]) }
        let counted = stats { $0.categories.isDisjoint(with: preferences.excluded) }
        let total = stats { _ in true }
        VStack(alignment: .leading, spacing: 0) {
            row(counted, of: total) {
                Text(title(present)).fontWeight(.semibold).foregroundStyle(Color.ink)
            }
            .fontWeight(.medium)
            .help("Net \(signed(counted.net)) lines")
            ForEach(present, id: \.self) { category in
                let isIncluded = !preferences.excluded.contains(category)
                row(stats { $0.categories.contains(category) }, of: total) {
                    Toggle(
                        category.rawValue.capitalized,
                        isOn: Binding {
                            isIncluded
                        } set: { _ in
                            preferences.toggle(category)
                        }
                    )
                    .toggleStyle(.checkbox).controlSize(.small)
                    .help(isIncluded ? "Counted as production" : "Not counted as production")
                }
            }
            if !present.isEmpty {
                row(total, of: total) { Text("All files") }.help("Net \(signed(total.net)) lines")
            }
        }
        .font(.system(size: 13)).monospacedDigit().foregroundStyle(Color.muted)
    }

    private func stats(_ counts: (Block) -> Bool) -> Stats { Stats(files.filter(counts).compactMap(\.change)) }

    private func title(_ present: [BetterGitCore.Category]) -> String {
        let included = present.filter { !preferences.excluded.contains($0) }
        return included.count > 2
            ? "Production + \(included.count) more"
            : (["Production"] + included.map(\.rawValue)).joined(separator: " + ")
    }

    private func signed(_ value: Int) -> String { value == 0 ? "0" : (value > 0 ? "+" : "−") + abs(value).grouped }

    private func row(_ stats: Stats, of total: Stats, @ViewBuilder title: () -> some View) -> some View {
        HStack(spacing: 10) {
            title().lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            cell(stats.additions, "+", .added, widest: total.additions)
            cell(stats.deletions, "−", .removed, widest: total.deletions)
        }
        .frame(height: 24)
    }

    private func cell(_ value: Int, _ sign: String, _ color: Color, widest: Int) -> some View {
        Text(sign + widest.grouped).hidden().fixedSize().overlay(alignment: .trailing) {
            Text(value == 0 ? "0" : sign + value.grouped).foregroundStyle(value == 0 ? Color.faint : color).fixedSize()
        }
    }
}
