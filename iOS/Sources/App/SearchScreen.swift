import SwiftUI

struct SearchScreen: View {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @State private var search: SearchModel
    @State private var clipboard = Clipboard()
    @State private var hasKeyboard = false
    private let library: RepositoriesModel

    init(_ pocket: Pocket, _ library: RepositoriesModel) {
        self.library = library
        _search = State(initialValue: SearchModel(.everything, in: pocket, library: library))
    }

    var body: some View {
        List {
            if search.words.isEmpty { recent } else { SearchResults(search: search) }
        }
        .listStyle(.plain)
        .hidesUnderBar(edges: [.top, .bottom])
        // The field above the keyboard would stand on the last results, as the system makes no room for it.
        .safeAreaPadding(.bottom, hasKeyboard ? 62 : 0)
        .onGeometryChange(for: Bool.self) {
            $0.safeAreaInsets.bottom > 130
        } action: {
            hasKeyboard = $0
        }
        .measuresPage()
        .watches(clipboard)
        .searchable(text: $search.text, prompt: "Search GitHub")
        .onSubmit(of: .search) { if let link = search.link { stage.open(link) } }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle("Search")
        .toolbar { AccountButton() }
        .task { library.start() }
        .onDisappear { search.stop() }
    }

    @ViewBuilder private var recent: some View {
        if clipboard.hasLink { PasteRow { stage.open($0) } }
        let pulls = pocket.recentPulls.prefix(20)
        let places = pulls.places
        if pulls.isEmpty {
            Vacancy(
                title: "Find Anything", symbol: "magnifyingglass",
                detail: "Search for pull requests and projects, or enter owner/repository#123."
            ) {}
        } else {
            Section {
                ForEach(pulls) { PullLink(pull: $0, place: places[$0.id.project]) }
            } header: {
                SectionTitle(title: "Recently Opened").pinned()
            }
        }
    }
}

// What was found, here first and then on GitHub.
struct SearchResults: View {
    let search: SearchModel
    // The only project it looks into, if there is one.
    var project: Project?
    @Environment(Stage.self) private var stage

    var body: some View {
        let pulls = search.pulls
        let repositories = search.repositories.prefix(20)
        let places = pulls.places
        // A number leads somewhere by itself unless its pull request is already on the list.
        let link = search.link.flatMap { link in pulls.contains { $0.id == link.pull } ? nil : link }
        if let link, project == nil || link.pull != nil {
            Section {
                Button {
                    stage.open(link)
                } label: {
                    Label(link.title(in: project), systemImage: "arrow.right").foregroundStyle(.tint)
                }
                .listRowSeparator(.hidden, edges: .top)
            } header: {
                if project == nil { SectionTitle(title: "Go To").pinned() }
            }
        }
        if !pulls.isEmpty {
            Section {
                ForEach(pulls) { pull in
                    PullLink(pull: pull, place: project == nil ? places[pull.id.project] : nil)
                        .listRowSeparator(pull.id == pulls.first?.id ? .hidden : .automatic, edges: .top)
                }
            } header: {
                if project == nil { SectionTitle(title: "Pull Requests").pinned() }
            }
        }
        if !repositories.isEmpty {
            Section {
                ForEach(repositories) { ProjectLink(project: $0.project) }
            } header: {
                SectionTitle(title: "Projects").pinned()
            }
        }
        if let error = search.error {
            Notice(text: error, action: ("Try Again", search.retry)).listRowSeparator(.hidden)
        } else if search.isSearching {
            Patience { ProgressView() }.frame(maxWidth: .infinity).padding(.vertical, 12).listRowSeparator(.hidden)
        } else if pulls.isEmpty, repositories.isEmpty, link == nil {
            NoResults(words: search.words)
        }
    }
}

extension ReviewLink {
    fileprivate func title(in project: Project?) -> String {
        if project != nil, let pull { return "Open #\(pull.number)" }
        return pull.map { "\($0.project.slug) #\($0.number)" } ?? self.project.slug
    }
}
