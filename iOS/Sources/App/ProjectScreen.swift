import SwiftUI

struct ProjectScreen: View {
    let project: Project
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @State private var model: ProjectModel
    @State private var search: SearchModel

    init(_ project: Project, in pocket: Pocket, library: RepositoriesModel) {
        self.project = project
        _model = State(initialValue: ProjectModel(project, in: pocket))
        _search = State(initialValue: SearchModel(.project(project), in: pocket, library: library))
    }

    var body: some View {
        List {
            if search.words.isEmpty { list } else { SearchResults(search: search, project: project) }
        }
        .listStyle(.plain)
        .hidesUnderBar(edges: [.top, .bottom])
        .measuresPage()
        .refreshable { await model.refresh() }
        .searchesBelowTitle($search.text, prompt: "Search Pull Requests")
        .onSubmit(of: .search) { if let link = search.link, link.pull != nil { stage.open(link) } }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle(project.name)
        .navigationSubtitle(project.owner)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu { switcher }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { filter }
            ToolbarItem(placement: .topBarTrailing) { menu }
        }
        .task { model.start() }
        .onDisappear {
            model.stop()
            search.stop()
        }
        .onChange(of: pocket.reconnections) { model.start() }
        .onChange(of: pocket.renewals) { model.start() }
    }

    @ViewBuilder private var list: some View {
        let pulls = model.pulls
        if let error = model.error, !pulls.isEmpty {
            Notice(text: error, action: ("Try Again", retry)).listRowSeparator(.hidden)
        }
        ForEach(pulls) { pull in
            PullLink(pull: pull)
                .listRowSeparator(pull.id == pulls.first?.id ? .hidden : .automatic, edges: .top)
                .onAppear { if pull.id == pulls.last?.id { model.loadMore() } }
        }
        if pulls.isEmpty {
            vacancy
        } else if model.isLoading, model.canLoadMore {
            Patience { ProgressView() }.frame(maxWidth: .infinity).padding(.vertical, 12).listRowSeparator(.hidden)
        }
    }

    private func retry() { model.start() }

    @ViewBuilder private var vacancy: some View {
        if model.isLoading {
            RowBones()
        } else if let error = model.error {
            if pocket.offline {
                Vacancy(
                    title: "You’re Offline", symbol: "wifi.slash",
                    detail: "This project loads when you’re connected again."
                ) { Button("Try Again", action: retry) }
            } else {
                Vacancy(title: "Couldn’t Load Pull Requests", symbol: "exclamationmark.triangle", detail: error) {
                    Button("Try Again", action: retry)
                    // A guest reaches the limit of GitHub soon and sees nothing that is private.
                    if pocket.account == nil { Button("Sign In") { stage.sheet = .signIn } }
                }
            }
        } else if model.filter == .all {
            Vacancy(
                title: "No Pull Requests", symbol: "arrow.triangle.pull",
                detail: "Nobody has opened a pull request here yet."
            ) {}
        } else {
            Vacancy(
                title: "No \(model.filter.title) Pull Requests", symbol: "line.3.horizontal.decrease",
                detail: "Other pull requests of this project are hidden by the filter."
            ) { Button("Show All") { model.show(.all) } }
        }
    }

    // MARK: Bars

    // Another project is one tap away, without going back first.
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

    private var filter: some View {
        Menu {
            Picker("Show", selection: Binding(get: { model.filter }, set: model.show)) {
                ForEach(PullFilter.allCases, id: \.self) { Text($0.title) }
            }
        } label: {
            Label("Filter", systemImage: "line.3.horizontal.decrease")
        }
        .tint(model.filter == .all ? nil : Color.accentColor)
        .accessibilityValue(model.filter.title)
    }

    private var menu: some View {
        Menu("More", systemImage: "ellipsis") {
            Section { PinButton(project: project) }
            Section { ProjectActions(project: project) }
        }
    }
}

extension PullFilter {
    var title: String { rawValue.capitalized }
}
