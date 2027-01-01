import SwiftUI

// Finds a repository, to open or to pin.
struct PickerScreen: View {
    @Environment(Pocket.self) private var pocket
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PickerList(pocket)
                .navigationTitle("Find a Repository")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button(role: .close) { dismiss() } }
                }
        }
    }
}

private struct PickerList: View {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @State private var library: RepositoriesModel
    @State private var search: SearchModel
    @State private var clipboard = Clipboard()
    @FocusState private var isFocused: Bool

    init(_ pocket: Pocket) {
        let library = RepositoriesModel(pocket)
        _library = State(initialValue: library)
        _search = State(initialValue: SearchModel(.repositories, in: pocket, library: library))
    }

    var body: some View {
        let repositories = search.repositories
        List {
            if search.words.isEmpty, clipboard.hasLink { PasteRow { stage.open($0) } }
            if let link = search.link, link.pull != nil || !repositories.contains(where: { $0.project == link.project })
            {
                Button {
                    stage.open(link)
                } label: {
                    Label("Open \(link.pull?.id ?? link.project.slug)", systemImage: "arrow.right")
                        .foregroundStyle(.tint)
                }
            }
            ForEach(repositories) { repository in
                HStack(spacing: 4) {
                    Button {
                        stage.open(ReviewLink(project: repository.project))
                    } label: {
                        ProjectRow(project: repository.project)
                    }
                    PinToggle(project: repository.project)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)
                .listRowSeparator(repository.id == repositories.first?.id ? .hidden : .automatic, edges: .top)
            }
            if let error = search.error {
                Notice(text: error, action: ("Try Again", search.retry))
            } else if search.isSearching || (repositories.isEmpty && library.isLoading) {
                Patience { ProgressView() }.frame(maxWidth: .infinity).listRowSeparator(.hidden)
            } else if repositories.isEmpty, search.link == nil {
                if search.words.isEmpty {
                    ContentUnavailableView(
                        "Search GitHub", systemImage: "magnifyingglass",
                        description: Text("Enter a name, owner/repository or a link.")
                    )
                    .listRowSeparator(.hidden)
                } else {
                    NoResults(words: search.words)
                }
            }
            if let page = pocket.choicePage { ChoiceRow(page: page) }
        }
        .listStyle(.plain)
        .hidesUnderBar(edges: [.top, .bottom])
        .watches(clipboard)
        .searchable(text: $search.text, prompt: "Search Repositories")
        .searchFocused($isFocused)
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .onSubmit(of: .search) { if let link = search.link { stage.open(link) } }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .task {
            isFocused = true
            library.loadAll()
        }
        .onDisappear { search.stop() }
        .onChange(of: pocket.choices) { library.reload() }
    }
}

private struct PinToggle: View {
    let project: Project
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage

    var body: some View {
        let isPinned = pocket.isPinned(project)
        Button {
            stage.tick()
            if isPinned { pocket.unpin(project) } else { pocket.pin(project) }
        } label: {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .foregroundStyle(isPinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 44, height: 44).contentShape(.rect)
        }
        .accessibilityLabel(isPinned ? "Unpin \(project.name)" : "Pin \(project.name)")
    }
}
