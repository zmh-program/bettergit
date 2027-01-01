import SwiftUI

// Everything a change is made of, to get to any place of it in one step.
struct OutlineSheet: View {
    enum Commits {
        // Those of a pull request are asked for when somebody wants to see them.
        case series(SeriesModel?, head: String)
        case known([Commit])
    }

    let model: ReaderModel
    let aspects: [Aspect]
    let commits: Commits
    let close: () -> Void
    @State private var aspect: Aspect

    init(
        model: ReaderModel, aspects: [Aspect], commits: Commits, aspect: Aspect, close: @escaping () -> Void
    ) {
        (self.model, self.aspects, self.commits, self.close) = (model, aspects, commits, close)
        _aspect = State(initialValue: aspects.contains(aspect) ? aspect : aspects.first ?? .files)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch aspect {
                case .files, .checks: FilePane(model: model, close: close)
                case .comments: CommentPane(model: model, close: close)
                case .commits: CommitPane(commits: commits, close: close)
                }
            }
            .plainPage()
            .navigationTitle(aspect.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if aspects.count > 1 {
                    ToolbarItem(placement: .principal) {
                        Segments(items: aspects, selection: $aspect) { $0.title }
                    }
                }
                CloseButton()
            }
        }
        .overPage()
    }
}

extension View {
    // A sheet that covers half of the page, or all of it when the text is large. The system makes one of glass, which
    // would let the colours of the code through.
    func overPage() -> some View { modifier(OverPage()) }

    // Only a long list is worth a field. It waits behind a button like everywhere else.
    func filters(_ query: Binding<String>, when isLong: Bool, prompt: String) -> some View {
        modifier(Filtering(query: query, isLong: isLong, prompt: prompt))
    }
}

// How much of the screen a sheet takes.
@MainActor @Observable
private final class Extent { var detent = PresentationDetent.medium }

private struct OverPage: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    @State private var extent = Extent()

    func body(content: Content) -> some View {
        let isLarge = size.isAccessibilitySize
        content.environment(extent)
            .presentationDetents(
                isLarge ? [.large] : [.medium, .large],
                selection: Binding(get: { isLarge ? .large : extent.detent }, set: { extent.detent = $0 })
            )
            .presentationBackground(Color(.systemBackground))
    }
}

private struct Filtering: ViewModifier {
    @Binding var query: String
    let isLong: Bool
    let prompt: String
    @State private var isSearching = false
    @Environment(Extent.self) private var extent: Extent?

    func body(content: Content) -> some View {
        if isLong {
            content
                .scrollDismissesKeyboard(.immediately)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    ZStack {
                        if isSearching {
                            SearchField(text: $query, isPresented: $isSearching, prompt: prompt).transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.18), value: isSearching)
                }
                .toolbar {
                    if !isSearching {
                        ToolbarSpacer(.flexible, placement: .bottomBar)
                        ToolbarItem(placement: .bottomBar) { SearchButton(isPresented: $isSearching) }
                    }
                }
                .onChange(of: isSearching) {
                    // The keyboard would push the page up by itself and lose the field on the way.
                    if isSearching { extent?.detent = .large } else { query = "" }
                }
        } else {
            content
        }
    }
}

extension Aspect: Identifiable {
    var id: Self { self }
    var title: String {
        switch self {
        case .files: "Files"
        case .commits: "Commits"
        case .comments: "Comments"
        case .checks: "Checks"
        }
    }
}

// MARK: Files

private struct FilePane: View {
    let model: ReaderModel
    let close: () -> Void
    @State private var query = ""

    var body: some View {
        let entries = model.entries
        let shown = query.isEmpty ? entries : entries.filter { $0.path.localizedCaseInsensitiveContains(query) }
        let parts = Part.allCases.filter { part in shown.contains { $0.part == part } }
        let selected = model.current.flatMap { entries[safe: $0]?.id }
        let first = shown.first { $0.part == parts.first }?.id
        ScrollViewReader { proxy in
            List {
                PageTop()
                if query.isEmpty {
                    Headway(viewed: entries.count { model.viewed.contains($0.id) }, count: entries.count)
                }
                ForEach(parts, id: \.self) { part in
                    let files = shown.filter { $0.part == part }
                    Section {
                        ForEach(files) { entry in
                            FileRow(
                                entry: entry, isCurrent: entry.id == selected,
                                isViewed: model.viewed.contains(entry.id),
                                onSelect: {
                                    close()
                                    model.jump(to: entry.path)
                                }, onView: { model.setViewed(entry, $0) })
                        }
                    } header: {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                SectionTitle(title: part.title, count: files.count).fixedSize()
                                Spacer()
                                delta(files).font(.subheadline)
                            }
                            Flow(spacing: 12) {
                                SectionTitle(title: part.title, count: files.count)
                                delta(files).font(.subheadline)
                            }
                        }
                        .pinned()
                    }
                }
                if shown.isEmpty { NoResults(words: query) }
            }
            .onAppear {
                // With large text the middle of the first one is far enough down to push its title away.
                if let selected, selected != first { proxy.scrollTo(selected, anchor: .center) }
            }
        }
        .filters($query, when: entries.count > 12, prompt: "Search Files")
    }

    private func delta(_ files: [ReaderModel.Entry]) -> Delta {
        Delta(
            additions: files.reduce(0) { $0 + $1.file.additions }, deletions: files.reduce(0) { $0 + $1.file.deletions }
        )
    }

    // How much of it was read.
    private struct Headway: View {
        let viewed, count: Int

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(viewed.grouped) of \(count.grouped) viewed").font(.footnote).foregroundStyle(Color.muted)
                    .monospacedDigit().contentTransition(.numericText(value: Double(viewed)))
                GeometryReader { space in
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(Color.added)
                        .frame(width: space.size.width * CGFloat(viewed) / CGFloat(max(count, 1)))
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
            .animation(.snappy, value: viewed)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 2, trailing: 16))
            .listRowSeparator(.hidden)
        }
    }
}

private struct FileRow: View {
    let entry: ReaderModel.Entry
    let isCurrent, isViewed: Bool
    let onSelect: () -> Void
    let onView: (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        HStack(spacing: 0) {
            RowButton(isSelected: isCurrent, room: 0, overhang: 52, action: onSelect) { label }
                .accessibilityLabel(spoken)
            Button {
                withAnimation(.snappy) { onView(!isViewed) }
            } label: {
                Image(systemName: isViewed ? "checkmark.circle.fill" : "circle")
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(isViewed ? AnyShapeStyle(Color.added) : AnyShapeStyle(.tertiary))
                    .font(.title3).frame(width: 52).frame(maxHeight: .infinity).contentShape(.rect)
            }
            .accessibilityLabel(isViewed ? "Mark \(entry.name) as Not Viewed" : "Mark \(entry.name) as Viewed")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
    }

    private var label: some View {
        let isLarge = size.isAccessibilitySize
        return HStack(spacing: 12) {
            MarkView(entry.file.status).foregroundStyle(Color(uiColor: entry.file.status.color))
            VStack(alignment: .leading, spacing: 2) {
                Name(entry.name).fontWeight(isCurrent ? .semibold : .regular).lines(1).truncationMode(.middle)
                if !entry.folder.isEmpty {
                    Name(entry.folder).font(.footnote).foregroundStyle(Color.muted).lines(1).truncationMode(.head)
                }
                if isLarge { Flow(spacing: 12) { numbers }.font(.footnote) }
            }
            Spacer(minLength: 8)
            if !isLarge { Group { numbers }.font(.footnote) }
        }
        .opacity(isViewed ? 0.55 : 1)
        .padding(.vertical, 9)
        .frame(minHeight: 50)
    }

    @ViewBuilder private var numbers: some View {
        if entry.talks > 0 { Count(value: entry.talks, symbol: Icon.thread).foregroundStyle(.tint) }
        Delta(additions: entry.file.additions, deletions: entry.file.deletions)
    }

    private var spoken: String {
        let file = entry.file
        return [
            entry.name, entry.folder, file.status.title, isViewed ? "viewed" : "",
            entry.talks > 0 ? entry.talks.counted("open thread") : "",
            file.additions + file.deletions > 0 ? "\(file.additions) added, \(file.deletions) removed" : "",
        ]
        .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

// MARK: Comments

// Every thread, in the order it is read. Those that are settled step back.
private struct CommentPane: View {
    let model: ReaderModel
    let close: () -> Void

    var body: some View {
        let (stops, news) = (model.stops, model.news)
        let selected = model.stop.flatMap { stops[safe: $0]?.id }
        let conversation = stops.filter { $0.file == nil }
        let files = model.entries.filter { entry in stops.contains { $0.file == entry.id } }
        ScrollViewReader { proxy in
            List {
                PageTop()
                ForEach(files) { entry in
                    Section {
                        ForEach(stops.filter { $0.file == entry.id }) { row($0, $0.id == selected, news) }
                    } header: {
                        VStack(alignment: .leading, spacing: 2) {
                            Name(entry.name).font(.headline).foregroundStyle(Color.primary)
                            if !entry.folder.isEmpty {
                                Name(entry.folder).font(.footnote).foregroundStyle(Color.muted)
                            }
                        }
                        .lines(1).truncationMode(.middle)
                        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                        .pinned()
                    }
                }
                if !conversation.isEmpty {
                    Section {
                        ForEach(conversation) { row($0, $0.id == selected, news) }
                    } header: {
                        SectionTitle(title: "Conversation").pinned()
                    }
                }
                if stops.isEmpty {
                    Message(title: "No Comments", symbol: Icon.thread, detail: "Nobody has said anything yet.")
                        .listRowSeparator(.hidden)
                }
            }
            .onAppear {
                if let selected, selected != stops.first?.id { proxy.scrollTo(selected, anchor: .center) }
            }
        }
    }

    private func row(_ stop: ReaderModel.Stop, _ isCurrent: Bool, _ news: Set<String>) -> some View {
        RowButton(isSelected: isCurrent, room: 11) {
            close()
            model.jump(to: stop)
        } label: {
            ThreadRow(
                talk: stop.talk, isNew: stop.talk.comments.contains { news.contains($0.id) },
                isConversation: stop.file == nil
            )
            .opacity(stop.talk.isResolved ? 0.55 : 1)
        }
        .line(from: 56)
        .listRowSeparator(stop.id == model.stops.first { $0.file == stop.file }?.id ? .hidden : .automatic, edges: .top)
        .listRowSeparatorTint(Color.hairline)
        .foregroundStyle(.primary)
    }
}

private struct ThreadRow: View {
    let talk: Talk
    let isNew, isConversation: Bool
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let first = talk.comments[0]
        let replies = talk.comments.count - 1
        // One that lost its line is read in the conversation, and says which file it is about.
        let file = isConversation ? first.path?.split(separator: "/").last : nil
        let isLarge = size.isAccessibilitySize
        let avatar = Avatar(name: first.author, url: first.avatar, size: 28)
        HStack(alignment: .top, spacing: 12) {
            if !isLarge { avatar }
            VStack(alignment: .leading, spacing: 4) {
                Flow(spacing: 6) {
                    // Large words need all of the width.
                    if isLarge { avatar }
                    Name(first.author).fontWeight(.semibold).lines(1)
                    TimeLabel(date: first.date)
                    if isNew { Tag(text: "New", color: .accentColor) }
                }
                .font(.subheadline)
                if let verdict = first.verdict { VerdictLabel(verdict: verdict).font(.footnote) }
                if first.hasText {
                    Title(text: Markdown(first.body).summary, breaksCode: true).font(.subheadline)
                        .lineLimit(isLarge ? 5 : 2)
                }
                if first.line != nil || replies > 0 || first.outdated || file != nil || talk.isResolved {
                    Flow(spacing: isLarge ? 24 : 8) {
                        if talk.isResolved { Text("Resolved") }
                        if let file { Name(String(file)).lines(1).truncationMode(.middle) }
                        if let line = first.line { Text("Line \(String(line))").monospacedDigit() }
                        if replies > 0 { Text(replies == 1 ? "1 reply" : "\(replies) replies") }
                        if first.outdated { Tag(text: "Outdated", color: .muted) }
                    }
                    .font(.footnote).foregroundStyle(Color.muted)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Commits

// The steps a change was made in, to read it one after the other.
private struct CommitPane: View {
    let commits: OutlineSheet.Commits
    let close: () -> Void
    @Environment(Stage.self) private var stage

    var body: some View {
        switch commits {
        case .known(let commits): list(commits)
        case .series(let series, let head):
            list(series?.commits ?? [], series?.warnings ?? [], series)
                .task(id: head) { if !head.isEmpty { series?.start(head: head) } }
        }
    }

    private func list(_ commits: [Commit], _ warnings: [String] = [], _ series: SeriesModel? = nil) -> some View {
        List {
            ForEach(warnings, id: \.self) { Notice(text: $0).listRowSeparator(.hidden) }
            if let error = series?.error {
                Notice(text: error, action: ("Try Again", { retry(series) })).listRowSeparator(.hidden)
            }
            ForEach(commits) { commit in
                CommitLink(commit: commit) {
                    stage.neighbors = commits.map { Stage.Neighbor($0) }
                    close()
                }
                .listRowSeparator(commit.id == commits.first?.id ? .hidden : .automatic, edges: .top)
                // The system draws darker lines in a sheet that grows out of a button.
                .listRowSeparatorTint(Color.hairline)
            }
            if commits.isEmpty, series?.error == nil { Waiting() }
        }
    }

    private func retry(_ series: SeriesModel?) {
        if case .series(_, let head) = commits { series?.start(head: head) }
    }
}
