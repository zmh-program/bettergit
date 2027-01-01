import Observation
import SwiftUI
import UIKit

// A file that is set and ready, also while its page is closed.
@MainActor @Observable
final class Script {
    let file: FileModel
    private(set) var inks: [Ink]?
    // A text with headings, as it is meant to be read.
    private(set) var prose: Markdown?
    @ObservationIgnored private var preparation: Task<Void, Never>?

    init(_ file: FileModel) {
        self.file = file
        follow()
    }

    private func follow() {
        let (source, added) = withObservationTracking {
            (file.source, file.added)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        guard let source else { return }
        preparation?.cancel()
        let home = Markdown.Home(project: file.place.project, file: file.place.url)
        preparation = Task { [weak self] in
            async let prose = Markdown.isWritten(source.path) ? Markdown.make(source.lines, home) : nil
            let inks = await Self.inks(source, added)
            let text = await prose
            guard !Task.isCancelled, let self else { return }
            (self.prose, self.inks) = (text, inks)
        }
    }

    @concurrent private static func inks(_ source: SourceFile, _ added: Set<Int>) async -> [Ink] {
        var inker = Inker(path: source.path, unit: Ink.unit(of: source.lines))
        return source.lines.enumerated().map { index, line in
            inker.ink(line, kind: added.contains(index + 1) ? .addition : .context, old: nil, new: index + 1)
        }
    }
}

extension Pocket {
    func script(_ place: FileModel.Place) -> Script { shelf.take(place) { Script(FileModel(place, in: self)) } }
}

// One file from its first line to its last, as it is at some commit.
struct FileScreen: View {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @State private var script: Script
    @State private var page = FilePage()
    @State private var showsOutline = false
    @State private var asked: Asked?
    // A text with headings is shown as it was written.
    @State private var isRaw: Bool
    @State private var heading: Int?
    @Namespace private var space

    struct Asked: Identifiable {
        let line: Int
        var id: Int { line }
    }

    init(_ place: FileModel.Place, in pocket: Pocket) {
        _script = State(initialValue: pocket.script(place))
        // A line that was asked for can only be shown where there are lines.
        _isRaw = State(initialValue: place.line != nil || place.words != nil)
    }

    private var file: FileModel { script.file }
    private var place: FileModel.Place { file.place }
    private var prose: Markdown? { isRaw ? nil : script.prose }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.surface.ignoresSafeArea())
            .navigationTitle(place.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { title }
                ToolbarItem(placement: .topBarTrailing) { menu }
                ToolbarItem(placement: .bottomBar) {
                    Button("Outline", systemImage: "list.bullet.indent") { showsOutline = true }
                        .disabled(file.symbols.isEmpty)
                        .accessibilityHint("Shows what is declared in this file")
                }
                .matchedTransitionSource(id: "outline", in: space)
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItemGroup(placement: .bottomBar) {
                    if script.prose != nil {
                        Button(
                            isRaw ? "Show Formatted" : "Show Source",
                            systemImage: isRaw ? "text.page" : "chevron.left.forwardslash.chevron.right"
                        ) { isRaw.toggle() }
                    }
                    Button("Find in File", systemImage: "text.magnifyingglass") { find() }
                        .disabled(script.inks?.isEmpty != false)
                }
            }
            .sheet(isPresented: $showsOutline) {
                SymbolSheet(symbols: file.symbols, current: prose == nil ? page.path.last : nil) { symbol in
                    showsOutline = false
                    if prose == nil {
                        page.show(symbol.line)
                    } else {
                        heading = file.symbols.firstIndex(of: symbol)
                    }
                }
                .navigationTransition(.zoom(sourceID: "outline", in: space))
            }
            .sheet(item: $asked) { BlameSheet(file: file, line: $0.line) }
            .onAppear { file.start() }
            .onDisappear { file.stop() }
            .onChange(of: file.content != nil, initial: true) { _, isThere in
                if isThere { pocket.noteFile(place.path, in: place.project) }
            }
            .onChange(of: pocket.reconnections) { file.start() }
    }

    @ViewBuilder private var content: some View {
        if let prose {
            ProsePage(markdown: prose, place: place, heading: $heading).transition(.opacity)
        } else if let inks = script.inks {
            if inks.isEmpty {
                Message(title: "This File Is Empty", symbol: "doc")
            } else {
                InkPage(
                    inks: inks, symbols: file.symbols, place: place, page: page,
                    acts: { [stage, file, $asked] line, word, find in acts(stage, file, $asked, line, word, find) }
                )
                .ignoresSafeArea()
            }
        } else if case .bytes(let data) = file.content {
            BytesPage(data: data, name: place.name)
        } else if let error = file.error {
            Message(
                title: pocket.offline ? "You’re Offline" : "Couldn’t Load the File",
                symbol: pocket.offline ? "wifi.slash" : "exclamationmark.triangle",
                detail: pocket.offline ? "This file isn’t saved on this iPhone yet." : error,
                action: ("Try Again", file.retry),
                other: pocket.account == nil && !pocket.offline ? ("Sign In", { stage.sheet = .signIn }) : nil)
        } else {
            LineBones().frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var title: some View {
        // What the page is in the middle of says more than the folder it is in.
        let path = prose == nil ? page.path.map(\.name).joined(separator: " › ") : ""
        return VStack(spacing: 1) {
            Text(verbatim: place.name).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            Text(verbatim: path.isEmpty ? place.folder.isEmpty ? place.project.name : place.folder : path)
                .font(.caption2).foregroundStyle(Color.muted).lineLimit(1).truncationMode(.head)
        }
        .inBar(place.name, "doc.text")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var menu: some View {
        Menu("More", systemImage: "ellipsis") {
            Section {
                Button("History", systemImage: "clock.arrow.circlepath") {
                    stage.open(.history(CommitsModel.Place(project: place.project, path: place.path)))
                }
                Button(place.project.name, systemImage: "folder") { stage.open(.project(place.project)) }
                Button("Copy Path", systemImage: "doc.on.doc") { UIPasteboard.general.string = place.path }
            }
            WebActions(url: file.url())
            if script.inks != nil { SizeControl { page.resize($0) } }
        }
    }

    private func find() {
        // What is looked for is marked in the source.
        if prose != nil {
            isRaw = true
            page.finds = true
        } else {
            page.find(nil)
        }
    }

    private func acts(
        _ stage: Stage, _ file: FileModel, _ asked: Binding<Asked?>, _ line: Int, _ word: String?,
        _ find: @escaping (String) -> Void
    ) -> (first: [Act], last: [Act]) {
        let (url, project) = (file.url(at: line), file.place.project)
        var first: [Act] = []
        if let word {
            first = [
                Act("Find “\(word)” Here", "text.magnifyingglass") { find(word) },
                Act("Find in Project", "magnifyingglass") { stage.open(.word(word, project)) },
            ]
        }
        return (
            first,
            [
                Act("Who Changed This Line", "person.crop.circle.badge.questionmark") {
                    asked.wrappedValue = Asked(line: line)
                },
                Act("Copy Link", "link") { UIPasteboard.general.url = url }, .web(url),
            ]
        )
    }
}

// Lines that are on their way, without the title of a file above them.
private struct LineBones: View {
    var body: some View {
        Patience {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(0..<24, id: \.self) { index in
                    Bone(width: [210, 260, 150, 290, 180, 240, 120][index % 7], height: 9)
                        .padding(.leading, [0, 12, 24, 24, 12][index % 5])
                }
            }
            .padding(.leading, 39).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading file")
    }
}

// MARK: Code

// What the bars know about a page of code, and what they can ask of it.
@MainActor @Observable
final class FilePage {
    // What the first line in view is a part of, from the outside to the inside.
    fileprivate(set) var path: [Symbol] = []
    // The page is not there yet and begins with the field to find something.
    @ObservationIgnored var finds = false
    @ObservationIgnored fileprivate weak var controller: InkController?

    func show(_ line: Int) { controller?.show(line, animated: true) }
    func find(_ text: String?) { controller?.find(text) }
    func resize(_ step: CGFloat) { controller?.resize(by: step) }
}

private struct InkPage: UIViewControllerRepresentable {
    typealias Acts = (_ line: Int, _ word: String?, _ find: @escaping (String) -> Void) -> (first: [Act], last: [Act])

    let inks: [Ink]
    let symbols: [Symbol]
    let place: FileModel.Place
    let page: FilePage
    let acts: Acts

    func makeUIViewController(context: Context) -> InkController {
        InkController(inks, symbols, place, page, acts)
    }

    func updateUIViewController(_ controller: InkController, context: Context) { controller.take(inks) }
}

private final class InkController: CodeController, Findable {
    private var inks: [Ink]
    private let symbols: [Symbol]
    private let page: FilePage
    private let acts: InkPage.Acts
    private var breaks: [[Int]] = []
    // Where the page starts: a line, or the first place where something stands.
    private var line: Int?
    private var words: String?
    private lazy var finder = PageFind(self, on: tableView)
    private var finds: [(line: Int, range: Range<Int>)] = []
    private var found: Int?

    init(_ inks: [Ink], _ symbols: [Symbol], _ place: FileModel.Place, _ page: FilePage, _ acts: @escaping InkPage.Acts)
    {
        (self.inks, self.symbols, self.page, self.acts) = (inks, symbols, page, acts)
        (line, words) = (place.line, place.words)
        super.init()
        page.controller = self
    }

    required init?(coder: NSCoder) { fatalError() }

    override var digits: Int { String(inks.count).count }

    func take(_ next: [Ink]) {
        // Only the lines that a change has added can be told later.
        guard next.count == inks.count, zip(next, inks).contains(where: { $0.kind != $1.kind }) else { return }
        inks = next
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if page.finds {
            page.finds = false
            find(nil)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        finder.end()
    }

    override func lay() {
        let first = breaks.isEmpty ? nil : tableView.indexPathsForVisibleRows?.first
        breaks = inks.map(setting.breaks)
        tableView.reloadData()
        tableView.layoutIfNeeded()
        if let first { tableView.scrollToRow(at: first, at: .top, animated: false) }
        if let line {
            self.line = nil
            show(line, animated: false)
        } else if let words, finds.isEmpty {
            // All of it, or at least a word of it.
            let parts = [words] + words.split(whereSeparator: \.isWhitespace).map(String.init)
            if parts.contains(where: { find($0, .caseInsensitive) > 0 }) {
                // Where a name comes from says more than where it is used first.
                let symbol = symbols.first { $0.isNamed(words) }
                show(symbol?.line ?? finds[0].line + 1, animated: false)
            }
        }
        report()
    }

    func show(_ line: Int, animated: Bool) {
        guard inks.indices.contains(line - 1), !breaks.isEmpty else { return }
        let path = IndexPath(row: line - 1, section: 0)
        // Some of what stands above it tells where it is.
        let lead = lead
        let inset = tableView.adjustedContentInset
        let limit = max(tableView.contentSize.height + inset.bottom - tableView.bounds.height, -inset.top)
        let y = min(max(tableView.rectForRow(at: path).minY - inset.top - lead, -inset.top), limit)
        let isNear = abs(y - tableView.contentOffset.y) < tableView.bounds.height * 2
        tableView.setContentOffset(
            CGPoint(x: 0, y: y), animated: animated && isNear && !UIAccessibility.isReduceMotionEnabled)
        tableView.layoutIfNeeded()
        (tableView.cellForRow(at: path) as? RailCell)?.flash()
        report()
    }

    func resize(by step: CGFloat) {
        CodeSize.set(CodeSize.current + step)
        update()
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        super.scrollViewDidScroll(scrollView)
        report()
    }

    private var lead: CGFloat { (tableView.bounds.height * 0.18).rounded() }
    private var top: CGFloat { tableView.contentOffset.y + tableView.adjustedContentInset.top }

    private func row(at y: CGFloat) -> Int { tableView.indexPathForRow(at: CGPoint(x: 1, y: y))?.row ?? 0 }

    // Where a jump lands is what the page is about.
    private func report() {
        let path = top < 1 ? [] : Symbol.path(to: row(at: top + lead + 2) + 1, in: symbols)
        if page.path != path { page.path = path }
    }

    // MARK: Finding

    func find(_ text: String?) {
        // What the page was opened for is the first thing to go on with.
        finder.begin(with: text ?? words)
        words = nil
    }

    func find(_ text: String, _ options: NSString.CompareOptions) -> Int {
        finds = inks.enumerated().flatMap { line, ink in ink.places(of: text, options).map { (line, $0) } }
        found = nil
        refresh()
        return finds.count
    }

    var nearest: Int {
        let first = row(at: top + 1)
        return finds.firstIndex { $0.line >= first } ?? 0
    }

    func showFound(_ index: Int) {
        guard let find = finds[safe: index] else { return }
        found = index
        refresh()
        show(find.line + 1, animated: true)
    }

    func endFinding() {
        guard !finds.isEmpty else { return }
        (finds, found) = ([], nil)
        refresh()
    }

    private func refresh() {
        for path in tableView.indexPathsForVisibleRows ?? [] {
            (tableView.cellForRow(at: path) as? InkCell)?.show(marked(path.row), setting, breaks[path.row])
        }
    }

    private func marked(_ line: Int) -> Ink {
        guard !finds.isEmpty else { return inks[line] }
        var ink = inks[line]
        ink.finds = finds.lazy.filter { $0.line == line }.map(\.range)
        if let found, finds[found].line == line { ink.find = finds[found].range }
        return ink
    }

    // MARK: The table

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { breaks.count }

    override func tableView(_ tableView: UITableView, heightForRowAt path: IndexPath) -> CGFloat {
        setting.height(rows: breaks[path.row].count + 1)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ink", for: path)
        (cell as? InkCell)?.show(marked(path.row), setting, breaks[path.row])
        return cell
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt path: IndexPath) -> Bool {
        inks[path.row].cut != nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) { read(inks[path.row]) }

    override func tableView(
        _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let inks = inks
        let spot = CGPoint(
            x: point.x - view.safeAreaInsets.left, y: point.y - tableView.rectForRow(at: path).minY)
        let word = setting.index(at: spot, of: inks[path.row], breaks: breaks[path.row]).flatMap(inks[path.row].word)
        return UIContextMenuConfiguration(
            identifier: path as NSIndexPath,
            actionProvider: { [weak self] _ in
                guard let self else { return nil }
                let (first, last) = acts(path.row + 1, word) { [weak self] in self?.find($0) }
                let line = self.acts(on: inks[path.row]) {
                    Passage.around(path.row, in: inks.count) { inks[$0].source }
                }
                return UIMenu([first, line, last])
            })
    }
}

// MARK: Symbols

// What is declared in a file, in its order and its depth.
private struct SymbolSheet: View {
    let symbols: [Symbol]
    let current: Symbol?
    let onSelect: (Symbol) -> Void
    @State private var query = ""
    @ScaledMetric(relativeTo: .body) private var step = 16
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        let shown = query.isEmpty ? symbols : symbols.filter { $0.name.localizedCaseInsensitiveContains(query) }
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(shown) { row($0) }
                    if shown.isEmpty { NoResults(words: query) }
                }
                .listStyle(.plain)
                .environment(\.defaultMinListRowHeight, 0)
                .onAppear { if let current { proxy.scrollTo(current.id, anchor: .center) } }
            }
            .hidesUnderBar()
            .navigationTitle("Outline")
            .navigationBarTitleDisplayMode(.inline)
            .filters($query, when: symbols.count > 12, prompt: "Search Outline")
            .toolbar { CloseButton() }
        }
        .overPage()
    }

    private func row(_ symbol: Symbol) -> some View {
        RowButton(isSelected: symbol == current, room: 0) {
            onSelect(symbol)
        } label: {
            HStack(spacing: 10) {
                Text(verbatim: symbol.kind.letter).font(.system(size: 11 * min(scale, 1.6), weight: .bold))
                    .foregroundStyle(symbol.kind.color)
                    .frame(width: 20 * min(scale, 1.6), height: 20 * min(scale, 1.6))
                    .background(symbol.kind.color.opacity(0.14), in: .rect(cornerRadius: 5, style: .continuous))
                    .accessibilityHidden(true)
                Name(symbol.name).foregroundStyle(Color.primary)
                    .fontWeight(symbol == current ? .semibold : .regular).lines(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text(verbatim: String(symbol.line)).font(.footnote).monospacedDigit().foregroundStyle(Color.muted)
            }
            .padding(.leading, CGFloat(min(symbol.depth, 6)) * min(step, 22))
            .frame(minHeight: 42)
        }
        .listRowSeparator(.hidden)
        .accessibilityLabel("\(symbol.name), line \(symbol.line)")
    }
}

extension Symbol.Kind {
    fileprivate var letter: String {
        switch self {
        case .type: "T"
        case .function: "ƒ"
        case .value: "V"
        case .heading: "#"
        }
    }

    fileprivate var color: Color {
        switch self {
        case .type: Color(uiColor: Theme.color(.type))
        case .function: Color(uiColor: Theme.color(.call))
        case .value: Color(uiColor: Theme.color(.property))
        case .heading: .muted
        }
    }
}

// MARK: Who wrote it

// The commit that a line came with, why it was made, and the way to all of it.
private struct BlameSheet: View {
    let file: FileModel
    let line: Int
    @Environment(Stage.self) private var stage
    @Environment(\.dismiss) private var dismiss
    @State private var opened = Opened()

    var body: some View {
        NavigationStack {
            List {
                if let blame = file.blame(at: line) {
                    CommitLink(commit: blame.commit) { dismiss() }.listRowSeparator(.hidden, edges: .top)
                    if let pull = blame.commit.pull {
                        RowButton(room: 0) {
                            dismiss()
                            stage.open(.pull(pull))
                        } label: {
                            Label("Pull Request #\(String(pull.number))", systemImage: "arrow.triangle.pull")
                                .foregroundStyle(.tint).frame(minHeight: 44)
                        }
                        .listRowSeparator(.hidden)
                    }
                    if !blame.commit.details.isEmpty {
                        Prose(source: blame.commit.details.unwrapped, id: "details").listRowSeparator(.hidden)
                    }
                } else if let question = file.question {
                    Notice(text: question, action: ("Try Again", file.ask)).listRowSeparator(.hidden)
                } else if file.blame != nil {
                    Text("GitHub doesn’t know who wrote this line.").foregroundStyle(Color.muted)
                        .listRowSeparator(.hidden)
                } else {
                    Waiting()
                }
            }
            .plainPage()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseButton() }
        }
        .environment(opened)
        .environment(\.home, Markdown.Home(project: file.place.project))
        .presentationDetents([.height(280), .large])
        .presentationBackground(Color(.systemBackground))
        .task { file.ask() }
    }

    private var title: String {
        guard let blame = file.blame(at: line), blame.last > blame.first else { return "Line \(line.grouped)" }
        return "Lines \(blame.first.grouped)–\(blame.last.grouped)"
    }
}
