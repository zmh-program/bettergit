import SwiftUI

struct ProjectsScreen: View {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(InboxModel.self) private var inbox
    @Environment(RepositoriesModel.self) private var library
    @State private var mode = EditMode.inactive

    private static let portion = 10

    var body: some View {
        let unread = Set(inbox.unread.map(\.id.project))
        let recent = pocket.visited.filter { !pocket.isPinned($0) }
        let known = Set(pocket.pinned + recent)
        let own = library.repositories.filter { !known.contains($0.project) }
        List {
            if !pocket.pinned.isEmpty {
                Section {
                    ForEach(pocket.pinned) { project in
                        ProjectLink(project: project, isUnread: unread.contains(project))
                            .swipeActions { PinButton(project: project).tint(.orange) }
                    }
                    .onMove { pocket.movePinned(from: $0, to: $1) }
                    .onDelete { offsets in
                        for project in offsets.map({ pocket.pinned[$0] }) { pocket.unpin(project) }
                    }
                } header: {
                    WholePoints { Text("Pinned") }
                }
            }
            if !recent.isEmpty {
                Section {
                    ForEach(recent) { project in
                        ProjectLink(project: project, isUnread: unread.contains(project))
                            .swipeActions(edge: .leading) { PinButton(project: project).tint(.orange) }
                            .swipeActions(edge: .trailing) {
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    withAnimation { pocket.forget(project) }
                                }
                            }
                    }
                    .deleteDisabled(true)
                } header: {
                    WholePoints { Text("Recent") }
                }
            }
            if pocket.account != nil { ownSection(own, unread) }
            if pocket.account == nil, known.isEmpty { vacancy }
        }
        .hidesUnderBar(.systemGroupedBackground, edges: [.top, .bottom])
        .measuresPage()
        .navigationTitle("Projects")
        .toolbar {
            if !pocket.pinned.isEmpty {
                ToolbarItem(placement: .topBarLeading) { EditButton().tint(mode.isEditing ? Color.filled : nil) }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Find a Repository", systemImage: "plus") { stage.sheet = .picker }
            }
            AccountButton()
        }
        .environment(\.editMode, $mode)
        // The button that ends it goes along with the last pin.
        .onChange(of: pocket.pinned.isEmpty) { if pocket.pinned.isEmpty { withAnimation { mode = .inactive } } }
        .refreshable { await library.refresh() }
        .task { library.start() }
        .onChange(of: pocket.reconnections) { library.start() }
    }

    @ViewBuilder private func ownSection(_ own: [Repository], _ unread: Set<Project>) -> some View {
        if library.repositories.isEmpty {
            if library.isLoading {
                Section { ProjectBones() }
            } else if let error = library.error, !pocket.isRejected {
                Section("Your Repositories") {
                    Notice(text: error, action: ("Try Again", { library.start() }))
                }
            } else if library.isComplete, let page = pocket.choicePage {
                Section("Your Repositories") { ChoiceRow(page: page) }
            }
        } else if !own.isEmpty {
            Section {
                ForEach(own.prefix(Self.portion)) { repository in
                    ProjectLink(project: repository.project, isUnread: unread.contains(repository.project))
                        .swipeActions(edge: .leading) { PinButton(project: repository.project).tint(.orange) }
                }
                if own.count > Self.portion || !library.isComplete {
                    NavigationLink("Show All", value: Route.repositories)
                }
            } header: {
                WholePoints { Text("Your Repositories") }
            }
        }
    }

    private var vacancy: some View {
        Vacancy(
            title: "No Projects Yet", symbol: "folder",
            detail: "Find a repository to read its pull requests, or sign in to see your own."
        ) {
            Button("Find a Repository") { stage.sheet = .picker }.prominent()
            Button("Sign In") { stage.sheet = .signIn }
        }
    }
}

// A project, as every list shows it.
struct ProjectRow: View {
    let project: Project
    var isUnread = false
    @Environment(Pocket.self) private var pocket
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let isPrivate = pocket.isPrivate(project)
        let layout =
            size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        HStack(spacing: 12) {
            layout {
                Avatar(name: project.owner, url: project.picture, size: 36, isRound: false)
                VStack(alignment: .leading, spacing: 2) {
                    Name(project.name).foregroundStyle(.primary).lines(1).truncationMode(.middle)
                    HStack(spacing: 4) {
                        if isPrivate { Image(systemName: "lock.fill").imageScale(.small) }
                        Name(project.owner).lines(1).truncationMode(.middle)
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if isUnread { Circle().fill(.tint).frame(width: 8, height: 8) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [project.name, "by \(project.owner)", isPrivate ? "private" : nil, isUnread ? "has unread" : nil]
                .compactMap { $0 }.joined(separator: ", "))
    }
}

struct ProjectLink: View {
    let project: Project
    var isUnread = false

    var body: some View {
        NavigationLink(value: Route.project(project)) {
            WholePoints { ProjectRow(project: project, isUnread: isUnread) }
        }
        .contextMenu {
            Section { PinButton(project: project) }
            Section { ProjectActions(project: project) }
        }
    }
}

struct PinButton: View {
    let project: Project
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage

    var body: some View {
        let isPinned = pocket.isPinned(project)
        Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
            stage.tick()
            withAnimation { if isPinned { pocket.unpin(project) } else { pocket.pin(project) } }
        }
    }
}

struct ProjectActions: View {
    let project: Project

    var body: some View {
        Link(destination: project.url) { Label("Open on GitHub", systemImage: "arrow.up.right") }
        ShareLink(item: project.url)
        CopyLink(url: project.url)
    }
}

struct ProjectBones: View {
    var body: some View {
        Patience {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(0..<5, id: \.self) { index in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.07))
                            .frame(width: 36, height: 36)
                        VStack(alignment: .leading, spacing: 8) {
                            Bone(width: [140, 180, 110, 160, 130][index])
                            Bone(width: [80, 70, 90, 60, 75][index], height: 9)
                        }
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading repositories")
    }
}

// Every repository of the account.
struct RepositoriesScreen: View {
    @Environment(RepositoriesModel.self) private var library
    @State private var text = ""

    var body: some View {
        let words = text.trimmingCharacters(in: .whitespaces)
        let shown = words.isEmpty ? library.repositories : library.repositories.filter { $0.matches(words) }
        List {
            if let error = library.error { Notice(text: error, action: ("Try Again", { library.loadAll() })) }
            ForEach(shown) { ProjectLink(project: $0.project) }
            if shown.isEmpty {
                if library.isLoading { ProjectBones() } else if !words.isEmpty { NoResults(words: words) }
            }
        }
        .hidesUnderBar(.systemGroupedBackground, edges: [.top, .bottom])
        .searchesBelowTitle($text, prompt: "Search Repositories")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle("Your Repositories")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await library.refresh() }
        .task { library.loadAll() }
    }
}
