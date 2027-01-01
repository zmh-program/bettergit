import SwiftUI

// A change on one page, whether it is asked for, was committed or came since the last visit. The page reaches to the end
// of the screen, and only a few buttons stand on it.
struct ReaderScreen: View {
    private enum Subject {
        case pull(ReviewModel)
        case diff(DiffModel)
    }

    private let subject: Subject
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(InboxModel.self) private var inbox
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var lectern: Lectern
    @State private var model = ReaderModel()
    @State private var series: SeriesModel?
    @State private var aspect: Aspect?
    // Coming back from a page on top of this one is no other visit.
    @State private var wasShown = false
    @Namespace private var space

    init(_ id: PullID, in pocket: Pocket) {
        let lectern = pocket.lectern(id)
        _lectern = State(initialValue: lectern)
        _series = State(initialValue: SeriesModel(id, in: pocket))
        subject = .pull(lectern.review as! ReviewModel)
    }

    init(_ source: DiffModel.Source, in pocket: Pocket) {
        let lectern = pocket.lectern(source)
        _lectern = State(initialValue: lectern)
        _series = State(initialValue: nil)
        subject = .diff(lectern.review as! DiffModel)
    }

    var body: some View {
        let review = lectern.review
        ReaderPage(lectern: lectern, model: model, surroundings: surroundings, ending: AnyView(ending))
            .ignoresSafeArea()
            .background(Color.surface.ignoresSafeArea())
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { title }
                ToolbarItem(placement: .topBarTrailing) { menu }
                ToolbarItem(placement: .bottomBar) { outline }.matchedTransitionSource(id: "outline", in: space)
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItemGroup(placement: .bottomBar) {
                    if isPull { comments }
                    if !isIssue { check }
                }
            }
            .sheet(item: $aspect) { aspect in
                if aspect == .checks, let commit = head {
                    ChecksSheet(project, commit, in: pocket)
                } else {
                    OutlineSheet(model: model, aspects: aspects, commits: commits, aspect: aspect) { self.aspect = nil }
                        .navigationTransition(.zoom(sourceID: "outline", in: space))
                }
            }
            .sensoryFeedback(.success, trigger: model.closings)
            .onAppear {
                if case .pull(let review) = subject { inbox.opened(review.id) }
                lectern.enter(isNew: !wasShown)
                wasShown = true
            }
            .onDisappear {
                lectern.leave()
                series?.stop()
            }
            .onChange(of: phase) { if phase == .active { review.resume(now: .now) } }
            .onChange(of: pocket.reconnections) { review.start() }
            .onChange(of: pocket.renewals) { review.start() }
    }

    // MARK: What it shows

    private var isPull: Bool { if case .pull = subject { true } else { false } }
    private var isIssue: Bool { if case .pull(let review) = subject { review.preview?.issue != nil } else { false } }
    private var project: Project { lectern.review.project }

    private var head: String? {
        switch subject {
        case .pull(let review): return review.preview.flatMap { $0.head.isEmpty ? nil : $0.head }
        case .diff(let diff):
            switch diff.source {
            case .commit(_, let sha): return sha
            case .range(_, _, let to), .news(_, _, let to): return to
            }
        }
    }

    private var url: URL {
        switch subject {
        case .pull(let review): review.id.url
        case .diff(let diff): diff.source.url
        }
    }

    private var name: String {
        switch subject {
        case .pull(let review): "\(project.name) #\(review.id.number)"
        case .diff(let diff): diff.source.name
        }
    }

    private var aspects: [Aspect] {
        switch subject {
        case .pull: isIssue ? [.comments] : [.files, .comments, .commits]
        case .diff(let diff): if case .commit = diff.source { [.files] } else { [.files, .commits] }
        }
    }

    private var commits: OutlineSheet.Commits {
        switch subject {
        case .pull: .series(series, head: head ?? "")
        // The newest one comes first everywhere, but they are read from the first to the last.
        case .diff(let diff): .known(diff.commits?.reversed() ?? [])
        }
    }

    private var surroundings: Surroundings {
        let (pocket, stage, inbox, openURL) = (pocket, stage, inbox, openURL)
        let home = Markdown.Home(project: project)
        return Surroundings(
            pocket: pocket,
            dress: { view in
                AnyView(
                    view.environment(pocket).environment(stage).environment(inbox).environment(\.openURL, openURL)
                        .environment(\.home, home))
            },
            open: { stage.open($0) },
            search: { stage.open(.word($0, $1)) },
            onAspect: { [model, $aspect] aspect in
                // The files are right there, so the way to them is the page itself when there are only a few.
                if aspect == .files, model.entries.count < 2 { model.begin() } else { $aspect.wrappedValue = aspect }
            },
            onSignIn: { stage.sheet = .signIn },
            departure: {
                defer { stage.departure = nil }
                return stage.departure
            })
    }

    @ViewBuilder private var ending: some View {
        let (stage, model) = (stage, model)
        let goOn = { (route: Route) in stage.replace(with: route, leaving: model.picture()) }
        switch subject {
        case .pull(let review): PullEnding(review: review, onNext: goOn)
        case .diff(let diff): ChangeEnding(source: diff.source, onNext: goOn)
        }
    }

    // MARK: Bars

    // Says where the page is, and has what can be done with the file that is read there.
    private var title: some View {
        let entry = model.current.flatMap { model.entries[safe: $0] }
        let position = model.current.map { "\($0 + 1) of \(model.entries.count.grouped)" }
        let text = entry?.name ?? (model.spot == .talks ? "Conversation" : name)
        let detail =
            entry.map {
                ([position] + [$0.folder.isEmpty ? nil : $0.folder]).compactMap { $0 }.joined(separator: " · ")
            }
            ?? (model.spot == .talks ? name : pocket.offline ? "Offline" : project.owner)
        return Menu {
            if entry != nil {
                ActList(groups: model.acts())
            } else {
                Button(project.name, systemImage: "folder") { stage.open(.project(project)) }
                WebActions(url: url)
            }
        } label: {
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    Text(verbatim: text).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                }
                Text(verbatim: detail).font(.caption2).foregroundStyle(Color.muted).lineLimit(1).truncationMode(.middle)
                    .monospacedDigit()
            }
            .foregroundStyle(Color.primary)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .inBar(text, "doc.text")
        .accessibilityLabel(text)
        .accessibilityValue(detail)
    }

    private var menu: some View {
        Menu("More", systemImage: "ellipsis") {
            if case .pull(let review) = subject {
                Menu("Mark", systemImage: "tag") { RemarkChoice(id: review.id) }
            }
            Section {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await lectern.review.refresh() } }
                if !isIssue {
                    Button("Find in Changes", systemImage: "text.magnifyingglass") { model.find() }
                        .disabled(model.entries.isEmpty)
                }
            }
            if !isIssue {
                Section {
                    Button("Collapse Files", systemImage: "rectangle.compress.vertical") { model.fold(true) }
                    Button("Expand Files", systemImage: "rectangle.expand.vertical") { model.fold(false) }
                }
                .disabled(model.entries.isEmpty)
            }
            WebActions(url: url)
            if !isIssue { SizeControl { model.resize($0) } }
        }
    }

    private var outline: some View {
        Button("Outline", systemImage: "list.bullet") {
            aspect = isIssue || (model.spot == .talks && isPull) ? .comments : .files
        }
        .disabled(model.entries.isEmpty && model.stops.isEmpty)
        .accessibilityHint(isIssue ? "Shows all comments" : "Shows all files, comments and commits")
    }

    // Goes from one thread that is still open to the next. Holding it shows the others.
    private var comments: some View {
        let turns = model.turns
        let place = model.stop.flatMap { stop in turns.lastIndex { $0 <= stop } }
        let position = place.map { "\($0 + 1)/\(turns.count)" } ?? turns.count.grouped
        return HoldButton(
            symbol: Icon.thread, text: turns.isEmpty ? nil : position, label: "Next Comment",
            value: turns.isEmpty ? "None" : place == nil ? turns.count.counted("thread") : position,
            action: { model.turn(1) },
            menu: [
                Act("Next Comment", "chevron.down") { model.turn(1) },
                Act("Previous Comment", "chevron.up") { model.turn(-1) },
                Act("All Comments", Icon.thread) { aspect = .comments },
            ]
        )
        .disabled(turns.isEmpty)
    }

    // Leads to the first file that is left. From there on it puts the file away that was just read, and goes on with the
    // next one.
    private var check: some View {
        let entry = model.current.flatMap { model.entries[safe: $0] }
        let isViewed = entry.map { model.viewed.contains($0.id) } ?? false
        let isAhead = entry == nil && model.spot == .title
        return Button(
            isAhead ? "Start Reading" : isViewed ? "Mark as Not Viewed" : "Viewed, Next File",
            systemImage: isAhead ? "arrow.down" : isViewed ? "checkmark.circle.fill" : "checkmark"
        ) { model.finish() }
        .contentTransition(.symbolEffect(.replace))
        .disabled(isAhead ? model.rest == nil : entry == nil)
    }
}

// How large the code is, one step at a time.
struct SizeControl: View {
    let resize: (CGFloat) -> Void

    var body: some View {
        ControlGroup("Code Size") {
            Button("Smaller", systemImage: "textformat.size.smaller") { resize(-1) }
            Button("Larger", systemImage: "textformat.size.larger") { resize(1) }
        }
        .menuActionDismissBehavior(.disabled)
    }
}

// A button of a bar that acts when it is tapped and offers more when it is held. The menu of SwiftUI with a first action
// of its own takes the hold and loses the tap in the bar at the bottom, so this is the button of UIKit.
struct HoldButton: UIViewRepresentable {
    let symbol: String
    var text: String?
    let label, value: String
    let action: () -> Void
    let menu: [Act]

    final class Coordinator {
        var action: () -> Void = {}
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(configuration: .plain())
        let coordinator = context.coordinator
        button.addAction(UIAction { _ in coordinator.action() }, for: .primaryActionTriggered)
        button.preferredMenuElementOrder = .priority
        // The bar has no room for larger text. Holding a finger on it shows the same in large.
        button.showsLargeContentViewer = true
        button.addInteraction(UILargeContentViewerInteraction())
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.action = action
        let font = UIFont.systemFont(ofSize: 15)
        var look = UIButton.Configuration.plain()
        look.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: font))
        look.imagePadding = 5
        look.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
        look.baseForegroundColor = .label
        if let text {
            let digits = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular)
            look.attributedTitle = AttributedString(text, attributes: AttributeContainer([.font: digits]))
        }
        button.configuration = look
        button.menu = UIMenu(
            children: menu.map { act in
                UIAction(title: act.title, image: UIImage(systemName: act.symbol)) { _ in act.run() }
            })
        button.isEnabled = context.environment.isEnabled
        (button.accessibilityLabel, button.accessibilityValue) = (label, value)
        button.largeContentTitle = text.map { "\(label), \($0)" } ?? label
        button.largeContentImage = UIImage(systemName: symbol)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView button: UIButton, context: Context) -> CGSize? {
        let size = button.intrinsicContentSize
        return CGSize(width: size.width, height: max(size.height, 44))
    }
}

extension View {
    // The bar has no room for larger text. Holding a finger on it shows the same in large, as for the buttons of the
    // system.
    func inBar(_ title: String, _ symbol: String) -> some View {
        font(.subheadline).dynamicTypeSize(.large)
            .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }
}

extension DiffModel.Source {
    var name: String {
        switch self {
        case .commit(_, let sha): String(sha.prefix(7))
        case .range: "Changes"
        case .news(let id, _, _): "New in #\(id.number)"
        }
    }

    var url: URL {
        switch self {
        case .commit(let project, let sha): project.url.appending(path: "commit/\(sha)")
        case .range(let project, let from, let to): project.url.appending(path: "compare/\(from)...\(to)")
        case .news(let id, let from, let to): id.project.url.appending(path: "compare/\(from)...\(to)")
        }
    }
}

// MARK: What comes after it

// A pull request is put away where it ends, and the next one that waits is right there.
private struct PullEnding: View {
    let review: ReviewModel
    let onNext: (Route) -> Void
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(InboxModel.self) private var inbox

    var body: some View {
        let pull = review.preview
        Ending(
            isDone: inbox.holds(review.id) ? pull.map(pocket.ledger.isDone) : nil,
            // An issue was opened on the way to something else.
            next: pull?.issue == nil ? inbox.next(after: review.id).map(Ending.Next.pull) : nil,
            onDone: {
                guard let pull else { return }
                stage.tick()
                withAnimation(.snappy) { pocket.ledger.setDone(pull, !pocket.ledger.isDone(pull)) }
            }, onNext: onNext)
    }
}

private struct ChangeEnding: View {
    let source: DiffModel.Source
    let onNext: (Route) -> Void
    @Environment(Stage.self) private var stage

    var body: some View {
        let next = stage.next(after: .diff(source))
        Ending(
            isDone: nil, next: next.map { .commit($0.route, title: $0.title) }, onDone: {}, onNext: onNext)
    }
}
