import SwiftUI

// A project from its three sides: what is asked of it, what has happened to it and what it is made of.
struct ProjectScreen: View {
    enum Side: String, CaseIterable {
        case pulls, commits, code

        var title: String { rawValue.capitalized }
    }

    let project: Project
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(\.dynamicTypeSize) private var size
    @State private var side: Side
    // The sides that were looked at stay as they are behind the one in front.
    @State private var opened: Set<Side>
    // The main one has no name here, as it can be called anything.
    @State private var branch: String?
    @State private var showsBranches = false
    @State private var model: ProjectModel
    @State private var commits: CommitsModel
    @State private var tree: TreeModel
    @State private var search: SearchModel
    @State private var isSearching = false

    init(_ project: Project, in pocket: Pocket, library: RepositoriesModel) {
        self.project = project
        let side = pocket.pane(of: project).flatMap(Side.init) ?? .pulls
        let tree = pocket.tree(project, branch: nil)
        _side = State(initialValue: side)
        _opened = State(initialValue: [side])
        _model = State(initialValue: pocket.shelf.take(project) { ProjectModel(project, in: pocket) })
        _commits = State(initialValue: pocket.commits(CommitsModel.Place(project: project)))
        _tree = State(initialValue: tree)
        _search = State(initialValue: SearchModel(.project(project), in: pocket, library: library, tree: tree))
    }

    var body: some View {
        ZStack {
            ForEach(Side.allCases, id: \.self) { item in
                if opened.contains(item) {
                    Group {
                        switch item {
                        case .pulls: PullsSide(model: model) { heading(nil) }
                        case .commits: CommitList(model: commits, isInFront: side == .commits) { heading(commits.main) }
                        case .code: CodeSide(model: tree, newest: commits.newest) { heading(commits.main) }
                        }
                    }
                    .opacity(item == side ? 1 : 0)
                    .allowsHitTesting(item == side)
                    .accessibilityHidden(item != side)
                }
            }
        }
        .searches(search, isPresented: $isSearching, prompt: "Files, Code and Pull Requests") {
            if search.words.isEmpty {
                ProjectSuggestions(project: project, tree: tree)
            } else {
                SearchResults(search: search, project: project, commit: tree.tree?.sha)
            }
        }
        .navigationTitle(project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isSearching {
                ToolbarItem(placement: .principal) {
                    Segments(items: Side.allCases, selection: $side) { $0.title }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    Section { PinButton(project: project) }
                    Section { ProjectActions(project: project) }
                }
            }
            if !isSearching {
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) { SearchButton(isPresented: $isSearching) }
            }
        }
        .sheet(isPresented: $showsBranches) {
            BranchSheet(project: project, main: commits.main, selection: $branch, pocket: pocket)
        }
        .onChange(of: side) {
            opened.insert(side)
            pocket.setPane(side.rawValue, of: project)
        }
        .onAppear {
            model.start()
            look()
        }
        .onDisappear {
            model.stop()
            commits.stop()
            tree.stop()
        }
        .onChange(of: branch) {
            commits.stop()
            tree.stop()
            commits = pocket.commits(CommitsModel.Place(project: project, branch: branch))
            tree = pocket.tree(project, branch: branch)
            search.tree = tree
            look()
        }
        .onChange(of: opened) { look() }
        .onChange(of: isSearching) { look() }
        .onChange(of: commits.isLoading) { if !commits.isLoading { look() } }
        .onChange(of: pocket.reconnections) { start() }
        .onChange(of: pocket.renewals) { start() }
    }

    private func start() {
        model.start()
        if commits.hasAnswered || commits.error != nil { commits.start() }
        look()
    }

    // An account has requests to spare, so the other sides are there before they are asked for. A guest shares a few of
    // them with everybody else in the same network.
    private func look() {
        let isAhead = pocket.account != nil && !pocket.isConstrained
        if isAhead || opened.contains(.commits), !commits.hasAnswered, !commits.isLoading, commits.error == nil {
            commits.start()
        }
        // The newest commit tells whether the files that are saved are still the right ones.
        if isAhead || opened.contains(.code) || isSearching {
            tree.start(newest: commits.newest, waits: commits.isLoading)
        }
    }

    // MARK: The first row

    // It scrolls away with the page, and another project is one tap away without going back.
    private func heading(_ main: String?) -> some View {
        let isLarge = size.isAccessibilitySize
        let layout =
            isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Menu {
                switcher
            } label: {
                HStack(spacing: 8) {
                    Avatar(name: project.owner, url: project.picture, size: 22, isRound: false)
                    Text(
                        "\(Text(verbatim: project.name).fontWeight(.semibold).foregroundStyle(Color.primary)) \(Text(verbatim: project.owner))"
                    )
                    .lines(1).truncationMode(.tail).multilineTextAlignment(.leading)
                    if pocket.offline { Glyph(symbol: "wifi.slash", size: 12, width: 16) }
                    Glyph(symbol: "chevron.up.chevron.down", size: 11, width: 10).fontWeight(.semibold)
                }
                .foregroundStyle(Color.muted)
                .frame(minHeight: 44).contentShape(.rect)
            }
            .accessibilityLabel("\(project.name) by \(project.owner)\(pocket.offline ? ", offline" : "")")
            .accessibilityHint("Switches to another project")
            .frame(maxWidth: .infinity, alignment: .leading)
            if let name = branch ?? main {
                Button {
                    showsBranches = true
                } label: {
                    HStack(spacing: 5) {
                        Glyph(symbol: "arrow.triangle.branch", size: 12, width: 16)
                        Name(name).lines(1).truncationMode(.middle).multilineTextAlignment(.leading)
                        Glyph(symbol: "chevron.down", size: 11, width: 12).fontWeight(.semibold)
                    }
                    .foregroundStyle(branch == nil ? Color.secondary : Color.accentColor)
                    .frame(minHeight: 44).contentShape(.rect)
                }
                .frame(maxWidth: isLarge ? .infinity : 160, alignment: isLarge ? .leading : .trailing)
                .accessibilityLabel("Branch \(name)")
            }
        }
        .font(.subheadline)
        .buttonStyle(.borderless)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private var switcher: some View {
        let recent = pocket.visited.filter { !pocket.isPinned($0) }.prefix(8)
        if !pocket.pinned.isEmpty { Section("Pinned") { ForEach(pocket.pinned) { turn(to: $0) } } }
        if !recent.isEmpty { Section("Recent") { ForEach(recent) { turn(to: $0) } } }
    }

    private func turn(to other: Project) -> some View {
        Toggle(isOn: Binding(get: { other == project }, set: { if $0 { stage.turn(to: other) } })) {
            Text(other.name)
            Text(other.owner)
        }
    }
}

// What was read here before, as it is likely to be looked for again.
private struct ProjectSuggestions: View {
    let project: Project
    let tree: TreeModel
    @Environment(Pocket.self) private var pocket

    var body: some View {
        let files = files
        let pulls = pocket.recentPulls.filter { $0.id.project == project }.prefix(8)
        if !files.isEmpty {
            Section {
                ForEach(files, id: \.path) { FileLink(place: $0) }
            } header: {
                SectionTitle(title: "Recent Files").pinned()
            }
        }
        if !pulls.isEmpty {
            Section {
                ForEach(pulls) { PullLink(pull: $0) }
            } header: {
                SectionTitle(title: "Recently Opened").pinned()
            }
        }
        if files.isEmpty, pulls.isEmpty {
            Vacancy(
                title: "Find Anything in \(project.name)", symbol: "magnifyingglass",
                detail:
                    "Search for files, code and pull requests. Reader.swift:120 goes to a line, and 482 to its pull request."
            ) {}
        }
    }

    // Those that were deleted since then are left out.
    private var files: [FileModel.Place] {
        let recent = pocket.recentFiles(in: project).prefix(8)
        guard let tree = tree.tree else { return recent.map { FileModel.Place(project: project, path: $0) } }
        let wanted = Set(recent)
        let known = Dictionary(
            tree.files.lazy.filter { wanted.contains($0.path) }.map { ($0.path, $0.sha) }, uniquingKeysWith: { $1 })
        return recent.compactMap { path in
            known[path].map { FileModel.Place(project: project, path: path, commit: tree.sha, sha: $0) }
        }
    }
}

extension Pocket {
    func commits(_ place: CommitsModel.Place) -> CommitsModel { shelf.take(place) { CommitsModel(place, in: self) } }

    func tree(_ project: Project, branch: String?) -> TreeModel {
        shelf.take("\(project.id) \(branch ?? "")") { TreeModel(project, branch: branch, in: self) }
    }
}

extension CommitsModel {
    // What the tree has to be as new as, once it is known.
    var newest: String? { hasAnswered ? commits.first?.sha : nil }
}

// MARK: Pull requests

// The open ones, and below them what came of the others.
private struct PullsSide<Heading: View>: View {
    let model: ProjectModel
    @ViewBuilder let heading: Heading
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage

    var body: some View {
        let open = model.pulls(.open)
        let past = model.pulls(.past)
        List {
            heading
            if let error = model.error(.open), !open.isEmpty || !past.isEmpty {
                Notice(text: error, action: ("Try Again", { model.start() })).listRowSeparator(.hidden)
            }
            rows(open, .open)
            if open.isEmpty { vacancy(hasPast: !past.isEmpty) }
            if !open.isEmpty || model.hasAnswered(.open) || !past.isEmpty {
                Section {
                    rows(past, .past)
                    if past.isEmpty { pastVacancy }
                } header: {
                    SectionTitle(title: "Merged and Closed").pinned()
                        // They are asked for when they come into sight.
                        .onAppear { if !model.hasAnswered(.past), !model.isLoading(.past) { model.start(.past) } }
                }
            }
        }
        .plainPage()
        .refreshable { await model.refresh() }
    }

    @ViewBuilder private func rows(_ pulls: [Pull], _ filter: PullFilter) -> some View {
        ForEach(pulls) { pull in
            PullLink(pull: pull)
                .listRowSeparator(pull.id == pulls.first?.id ? .hidden : .automatic, edges: .top)
                .onAppear { if pull.id == pulls.last?.id { model.loadMore(filter) } }
        }
        if !pulls.isEmpty, model.isLoading(filter), model.canLoadMore(filter) { Waiting() }
    }

    @ViewBuilder private var pastVacancy: some View {
        if model.isLoading(.past) {
            RowBones(count: 3)
        } else if let error = model.error(.past) {
            Notice(text: error, action: ("Try Again", { model.start(.past) })).listRowSeparator(.hidden)
        } else if model.hasAnswered(.past) {
            Text("None yet").foregroundStyle(Color.muted).padding(.vertical, 8).listRowSeparator(.hidden)
        }
    }

    @ViewBuilder private func vacancy(hasPast: Bool) -> some View {
        if model.hasAnswered(.open) || (hasPast && model.error(.open) != nil) {
            Text("No open pull requests").foregroundStyle(Color.muted).padding(.vertical, 12).listRowSeparator(.hidden)
        } else if model.isLoading(.open) {
            RowBones()
        } else if let error = model.error(.open) {
            if pocket.offline {
                Vacancy(
                    title: "You’re Offline", symbol: "wifi.slash",
                    detail: "This project loads when you’re connected again."
                ) { Button("Try Again") { model.start() } }
            } else {
                Vacancy(title: "Couldn’t Load Pull Requests", symbol: "exclamationmark.triangle", detail: error) {
                    Button("Try Again") { model.start() }
                    // A guest reaches the limit of GitHub soon and sees nothing that is private.
                    if pocket.account == nil { Button("Sign In") { stage.sheet = .signIn } }
                }
            }
        }
    }
}

// More of a list is on its way.
struct Waiting: View {
    var body: some View {
        Patience { ProgressView() }.frame(maxWidth: .infinity).padding(.vertical, 12).listRowSeparator(.hidden)
    }
}

// MARK: Branches

private struct BranchSheet: View {
    let main: String?
    @Binding var selection: String?
    @State private var model: BranchesModel
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    init(project: Project, main: String?, selection: Binding<String?>, pocket: Pocket) {
        (self.main, _selection) = (main, selection)
        _model = State(initialValue: BranchesModel(project, in: pocket))
    }

    var body: some View {
        let current = selection ?? main
        let names = (model.names ?? [current].compactMap { $0 }).sorted { ($0 == main ? 0 : 1) < ($1 == main ? 0 : 1) }
        let shown = query.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(query) }
        NavigationStack {
            List {
                if let error = model.error { Notice(text: error, action: ("Try Again", model.start)) }
                ForEach(shown, id: \.self) { name in
                    RowButton(room: 12) {
                        selection = name == main ? nil : name
                        dismiss()
                    } label: {
                        HStack {
                            Name(name).foregroundStyle(.primary)
                            Spacer(minLength: 12)
                            if name == current {
                                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                            }
                        }
                    }
                    .accessibilityAddTraits(name == current ? .isSelected : [])
                    .line(from: 16)
                    .listRowSeparator(name == shown.first ? .hidden : .automatic, edges: .top)
                }
                if shown.isEmpty, !query.isEmpty { NoResults(words: query) }
            }
            .plainPage()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Branches")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationTitle("Branches")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseButton() }
        }
        .overPage()
        .task { model.start() }
        .onDisappear { model.stop() }
    }
}
