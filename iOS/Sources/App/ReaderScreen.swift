import SwiftUI

struct ReaderScreen: View {
    let id: PullID
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(InboxModel.self) private var inbox
    @Environment(\.scenePhase) private var phase
    @State private var review: ReviewModel
    @State private var model = ReaderModel()
    @State private var showsFiles = false
    @State private var isNarrow = false

    init(_ id: PullID, in pocket: Pocket) {
        self.id = id
        _review = State(initialValue: ReviewModel(id, in: pocket))
    }

    var body: some View {
        @Bindable var model = model
        // The bar names the review once the title in the page has scrolled away.
        let title = model.isPastTitle ? review.preview?.title.replacing("`", with: "") : nil
        ReaderPage(
            review: review, pocket: pocket, model: model, showsTabs: { stage.hasTabs(below: .pull(id)) },
            onSignIn: { stage.sheet = .signIn }
        )
        .ignoresSafeArea()
        .onGeometryChange(for: Bool.self) {
            $0.size.width < 390
        } action: {
            isNarrow = $0
        }
        .navigationTitle(title ?? "")
        .navigationSubtitle(title == nil ? "" : place)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(model.isLeaving ? .automatic : .hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { menu }
            if !model.entries.isEmpty { ToolbarItem(placement: .bottomBar) { files } }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            if !model.stops.isEmpty { ToolbarItemGroup(placement: .bottomBar) { comments } }
        }
        .sheet(isPresented: $showsFiles) {
            FilesSheet(entries: model.entries, current: model.current) { path in
                showsFiles = false
                model.jump(to: path)
            }
        }
        .sheet(isPresented: $model.showsComments) {
            CommentsSheet(stops: model.stops, entries: model.entries, news: model.news, current: model.stop) {
                model.showsComments = false
                model.jump(to: $0)
            }
        }
        .sheet(item: $model.whole) { WholeFile(whole: $0, review: review) }
        .task {
            inbox.opened(id)
            review.start()
        }
        .onDisappear { review.stop() }
        .onChange(of: phase) { if phase == .active { review.resume() } }
        .onChange(of: pocket.reconnections) { review.start() }
        .onChange(of: pocket.renewals) { review.start() }
    }

    private var place: String { "\(id.project.name) #\(id.number)" + (pocket.offline ? " · Offline" : "") }

    // Many digits on both sides would leave no room for the rest of the bar.
    private func position(_ index: Int, _ count: Int) -> String {
        count > (isNarrow ? 9 : 99) ? "\(index + 1)/\(count)" : "\(index + 1) of \(count)"
    }

    private var files: some View {
        let count = model.entries.count
        let position = position(model.current ?? 0, count)
        return Button {
            showsFiles = true
        } label: {
            HStack(spacing: 6) {
                Text("Files").fontWeight(.medium)
                Text(isNarrow && count > 99 ? count.grouped : position).foregroundStyle(.secondary).monospacedDigit()
            }
            .inBar("Files, \(position)", "doc.on.doc")
            .padding(.horizontal, 4)
        }
        .accessibilityLabel("Files")
        .accessibilityValue(position)
    }

    @ViewBuilder private var comments: some View {
        let count = model.stops.count
        let position = model.stop.map { position($0, count) }
        Button("Previous Comment", systemImage: "chevron.up") { model.turn(-1) }
        Button {
            model.showsComments = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: Symbol.thread)
                Text(position ?? count.grouped).monospacedDigit()
            }
            .inBar("Comments, \(position ?? count.counted("thread"))", Symbol.thread)
        }
        .accessibilityLabel("Comments")
        .accessibilityValue(position ?? count.counted("thread"))
        Button("Next Comment", systemImage: "chevron.down") { model.turn(1) }
    }

    private var menu: some View {
        Menu("More", systemImage: "ellipsis") {
            Section {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await review.refresh() } }
                Link(destination: id.url) { Label("Open on GitHub", systemImage: "arrow.up.right") }
                ShareLink(item: id.url)
                CopyLink(url: id.url)
            }
            Section {
                Button("Collapse Files", systemImage: "rectangle.compress.vertical") { model.fold(true) }
                Button("Expand Files", systemImage: "rectangle.expand.vertical") { model.fold(false) }
            }
            .disabled(model.entries.isEmpty)
            ControlGroup("Code Size") {
                Button("Smaller", systemImage: "textformat.size.smaller") { model.resize(-1) }
                Button("Larger", systemImage: "textformat.size.larger") { model.resize(1) }
            }
            .menuActionDismissBehavior(.disabled)
        }
    }
}

extension View {
    // The bar has no room for larger text. Holding a finger on it shows the same in large, as for the buttons of the
    // system.
    fileprivate func inBar(_ title: String, _ symbol: String) -> some View {
        font(.subheadline).dynamicTypeSize(.large)
            .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }

    // A sheet that covers half of the page, or all of it when the text is large. The system makes one of glass, which
    // would let the colours of the code through.
    fileprivate func overReader(_ size: DynamicTypeSize) -> some View {
        presentationDetents(size.isAccessibilitySize ? [.large] : [.medium, .large])
            .presentationBackground(Color(.systemGroupedBackground))
    }
}

// Every file of the change. Reading goes on behind it at half height.
private struct FilesSheet: View {
    let entries: [ReaderModel.Entry]
    let current: Int?
    let onSelect: (String) -> Void
    @Environment(\.dynamicTypeSize) private var size
    @State private var query = ""

    var body: some View {
        let shown = query.isEmpty ? entries : entries.filter { $0.path.localizedCaseInsensitiveContains(query) }
        let parts = Part.allCases.filter { part in shown.contains { $0.part == part } }
        let selected = current.flatMap { entries[safe: $0]?.id }
        let first = shown.first { $0.part == parts.first }?.id
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(parts, id: \.self) { part in
                        let files = shown.filter { $0.part == part }
                        Section {
                            ForEach(files) { row($0, isCurrent: $0.id == selected) }
                        } header: {
                            ViewThatFits(in: .horizontal) {
                                HStack {
                                    SectionTitle(title: part.title, count: files.count).fixedSize()
                                    Spacer()
                                    Self.delta(files).font(.subheadline)
                                }
                                Flow(spacing: 12) {
                                    SectionTitle(title: part.title, count: files.count)
                                    Self.delta(files).font(.subheadline)
                                }
                            }
                        }
                    }
                    if shown.isEmpty { NoResults(words: query) }
                }
                .onAppear {
                    // With large text the middle of the first one is far enough down to push its title away.
                    if let selected, selected != first { proxy.scrollTo(selected, anchor: .center) }
                }
            }
            .hidesUnderBar(.systemGroupedBackground)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Files")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationTitle("Files")
            .navigationSubtitle(total)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseButton() }
        }
        .overReader(size)
    }

    private var total: String {
        let additions = entries.reduce(0) { $0 + $1.additions }
        let deletions = entries.reduce(0) { $0 + $1.deletions }
        let lines = [additions > 0 ? "+\(additions.grouped)" : nil, deletions > 0 ? "−\(deletions.grouped)" : nil]
            .compactMap(\.self).joined(separator: " ")
        return entries.count.counted("file") + (lines.isEmpty ? "" : " · \(lines)")
    }

    private static func delta(_ files: [ReaderModel.Entry]) -> Delta {
        Delta(additions: files.reduce(0) { $0 + $1.additions }, deletions: files.reduce(0) { $0 + $1.deletions })
    }

    private func row(_ entry: ReaderModel.Entry, isCurrent: Bool) -> some View {
        Button {
            onSelect(entry.path)
        } label: {
            let isLarge = size.isAccessibilitySize
            HStack(spacing: 12) {
                MarkView(entry.status).foregroundStyle(Color(uiColor: entry.status.color))
                VStack(alignment: .leading, spacing: 2) {
                    Name(entry.name).fontWeight(isCurrent ? .semibold : .regular).lines(1)
                        .truncationMode(.middle)
                    if !entry.folder.isEmpty {
                        Name(entry.folder).font(.footnote).foregroundStyle(.secondary).lines(1)
                            .truncationMode(.head)
                    }
                    if isLarge { Flow(spacing: 12) { numbers(entry) }.font(.footnote) }
                }
                Spacer(minLength: 8)
                if !isLarge { Group { numbers(entry) }.font(.footnote) }
            }
        }
        .listRowBackground(isCurrent ? Color(.secondarySystemFill) : nil)
        .foregroundStyle(.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [
                entry.name, entry.folder, entry.status.title,
                entry.talks > 0 ? entry.talks.counted("thread") : "",
                entry.additions + entry.deletions > 0 ? "\(entry.additions) added, \(entry.deletions) removed" : "",
            ]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        )
        .accessibilityAddTraits(isCurrent ? [.isSelected, .isButton] : .isButton)
    }

    @ViewBuilder private func numbers(_ entry: ReaderModel.Entry) -> some View {
        if entry.talks > 0 { Count(value: entry.talks, symbol: Symbol.thread).foregroundStyle(.tint) }
        Delta(additions: entry.additions, deletions: entry.deletions)
    }
}

// Every thread, in the order it is read.
private struct CommentsSheet: View {
    let stops: [ReaderModel.Stop]
    let entries: [ReaderModel.Entry]
    let news: Set<String>
    let current: Int?
    let onSelect: (ReaderModel.Stop) -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let selected = current.flatMap { stops[safe: $0]?.id }
        let conversation = stops.filter { $0.file == nil }
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(entries.filter { $0.talks > 0 }) { entry in
                        Section {
                            ForEach(stops.filter { $0.file == entry.id }) { row($0, isCurrent: $0.id == selected) }
                        } header: {
                            VStack(alignment: .leading, spacing: 2) {
                                Name(entry.name).font(.headline).foregroundStyle(Color.primary)
                                if !entry.folder.isEmpty {
                                    Name(entry.folder).font(.footnote).foregroundStyle(Color.secondary)
                                }
                            }
                            .lines(1).truncationMode(.middle)
                            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                        }
                    }
                    if !conversation.isEmpty {
                        Section {
                            ForEach(conversation) { row($0, isCurrent: $0.id == selected) }
                        } header: {
                            SectionTitle(title: "Conversation")
                        }
                    }
                }
                .onAppear {
                    if let selected, selected != stops.first?.id { proxy.scrollTo(selected, anchor: .center) }
                }
            }
            .hidesUnderBar(.systemGroupedBackground)
            .navigationTitle("Comments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .subtitle) { total.font(.caption).foregroundStyle(.secondary) }
                CloseButton()
            }
        }
        .overReader(size)
    }

    private var total: some View {
        HStack(spacing: 4) {
            Image(systemName: Symbol.thread).imageScale(.small).accessibilityHidden(true)
            Text(stops.count.counted("thread") + (news.isEmpty ? "" : " · \(news.count.grouped) new"))
        }
    }

    private func row(_ stop: ReaderModel.Stop, isCurrent: Bool) -> some View {
        Button {
            onSelect(stop)
        } label: {
            ThreadRow(
                talk: stop.talk, isNew: stop.talk.comments.contains { news.contains($0.id) },
                isConversation: stop.file == nil)
        }
        .listRowBackground(isCurrent ? Color(.secondarySystemFill) : nil)
        .foregroundStyle(.primary)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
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
                if first.line != nil || replies > 0 || first.outdated || file != nil {
                    Flow(spacing: isLarge ? 24 : 8) {
                        if let file { Name(String(file)).lines(1).truncationMode(.middle) }
                        if let line = first.line { Text("Line \(String(line))").monospacedDigit() }
                        if replies > 0 { Text(replies == 1 ? "1 reply" : "\(replies) replies") }
                        if first.outdated { Tag(text: "Outdated", color: .secondary) }
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
