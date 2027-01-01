import SwiftUI

// Every project that can be read, in the order it is likely to be wanted.
struct ProjectsScreen: View {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(InboxModel.self) private var inbox
    @Environment(RepositoriesModel.self) private var library
    @State private var search: SearchModel
    @State private var isSearching = false
    @State private var mode = EditMode.inactive

    init(_ pocket: Pocket, _ library: RepositoriesModel) {
        _search = State(initialValue: SearchModel(.repositories, in: pocket, library: library))
    }

    var body: some View {
        list
            .searches(search, isPresented: $isSearching, prompt: "Search Repositories") {
                if search.words.isEmpty { Hint() } else { SearchResults(search: search) }
            }
            .navigationTitle("Projects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isSearching {
                    if pocket.pinned.count > 1 {
                        ToolbarItem(placement: .topBarTrailing) {
                            EditButton().tint(mode.isEditing ? Color.filled : nil)
                        }
                    }
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) { SearchButton(isPresented: $isSearching) }
                }
            }
            .environment(\.editMode, $mode)
            // The button that ends it goes along with the last pins, and with the bar when something is looked for.
            // What is found is there to be opened.
            .onChange(of: pocket.pinned.count > 1) { _, isLong in if !isLong { withAnimation { mode = .inactive } } }
            .onChange(of: isSearching) { if isSearching { withAnimation { mode = .inactive } } }
            .task { library.loadAll() }
            .onChange(of: pocket.reconnections) { library.loadAll() }
            .onAppear {
                if stage.wantsSearch { isSearching = true }
                stage.wantsSearch = false
            }
    }

    private var list: some View {
        let unread = Set(inbox.unread.map(\.id.project))
        let recent = pocket.visited.filter { !pocket.isPinned($0) }
        let known = Set(pocket.pinned + recent)
        let own = library.repositories.filter { !known.contains($0.project) }
        return List {
            Section {
                ForEach(pocket.pinned) { project in
                    ProjectLink(project: project, isUnread: unread.contains(project))
                }
                .onMove { pocket.movePinned(from: $0, to: $1) }
                .deleteDisabled(true)
                Stay(isAlone: pocket.pinned.isEmpty)
            } header: {
                if !pocket.pinned.isEmpty { SectionTitle(title: "Pinned").pinned() }
            }
            Section {
                ForEach(recent) { project in
                    ProjectLink(project: project, isUnread: unread.contains(project)) {
                        withAnimation { pocket.forget(project) }
                    }
                }
                .deleteDisabled(true)
                Stay(isAlone: recent.isEmpty)
            } header: {
                if !recent.isEmpty { SectionTitle(title: "Recent").pinned() }
            }
            if pocket.account != nil { ownSection(own, unread) }
            if pocket.account == nil { if known.isEmpty { vacancy } else { Hint() } }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .hidesUnderBar()
        .measuresPage()
        .refreshable { await library.refresh() }
    }

    @ViewBuilder private func ownSection(_ own: [Repository], _ unread: Set<Project>) -> some View {
        if library.repositories.isEmpty {
            if library.isLoading {
                ProjectBones()
            } else if let error = library.error, !pocket.isRejected {
                Notice(text: error, action: ("Try Again", { library.loadAll() })).listRowSeparator(.hidden)
            }
        } else {
            Section {
                ForEach(own) { ProjectLink(project: $0.project, isUnread: unread.contains($0.project)) }
                if !own.isEmpty, !library.isComplete, library.isLoading {
                    Patience { ProgressView() }.frame(maxWidth: .infinity).listRowSeparator(.hidden)
                }
                Stay(isAlone: own.isEmpty)
            } header: {
                if !own.isEmpty { SectionTitle(title: "Your Repositories").pinned() }
            }
        }
        if library.isComplete, let page = pocket.choicePage { ChoiceRow(page: page) }
    }

    private var vacancy: some View {
        Vacancy(
            title: "No Projects Yet", symbol: "folder",
            detail: "Find a repository to read its pull requests and code, or sign in to see your own."
        ) {
            Button("Find a Repository") { isSearching = true }.prominent()
            Button("Sign In") { stage.sheet = .signIn }
        }
    }
}

// Keeps a part of the list in place while nothing is in it, at no height and without its title. A row that is the last
// to leave a part or the first to come to it travels then. Were the part taken away or put in, the list would show the
// row twice instead, one that goes and one that comes.
private struct Stay: View {
    let isAlone: Bool

    var body: some View {
        // The line above it is the one below the last row, which stays.
        Color.clear.frame(height: 0).listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden, edges: isAlone ? .all : .bottom)
            .accessibilityHidden(true)
    }
}

// What can be entered, where nothing else tells it.
private struct Hint: View {
    @Environment(Stage.self) private var stage
    @State private var clipboard = Clipboard()

    var body: some View {
        Group {
            if clipboard.hasLink { PasteRow { stage.open($0) } }
            Text("Find any repository on GitHub by its name, owner/repository or a link.")
                .font(.footnote).foregroundStyle(Color.muted).listRowSeparator(.hidden)
        }
        .watches(clipboard)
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
                Avatar(name: project.owner, url: project.picture, size: 32, isRound: false)
                VStack(alignment: .leading, spacing: 1) {
                    Name(project.name).foregroundStyle(.primary).lines(1).truncationMode(.middle)
                    HStack(spacing: 4) {
                        if isPrivate { Image(systemName: "lock.fill").imageScale(.small) }
                        Name(project.owner).lines(1).truncationMode(.middle)
                    }
                    .font(.footnote).foregroundStyle(Color.muted)
                }
            }
            Spacer(minLength: 8)
            if isUnread { Circle().fill(.tint).frame(width: 8, height: 8) }
        }
        // What is unread is only known a moment after a project is pinned or let go.
        .animation(.default, value: isUnread)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [project.name, "by \(project.owner)", isPrivate ? "private" : nil, isUnread ? "has unread" : nil]
                .compactMap { $0 }.joined(separator: ", "))
    }
}

struct ProjectLink: View {
    let project: Project
    var isUnread = false
    // Takes it out of the list, where that is possible.
    var onRemove: (() -> Void)?
    @Environment(\.editMode) private var mode
    // A pin takes the row to another part of the list.
    @State private var lift = Lift()

    var body: some View {
        HStack(spacing: 0) {
            RowLink(route: .project(project), overhang: 48) { ProjectRow(project: project, isUnread: isUnread) }
                // The row is dragged then, and a slip would leave the page.
                .disabled(mode?.wrappedValue.isEditing == true)
            PinToggle(project: project, lift: lift).padding(.trailing, 4)
        }
        .lifted(by: lift)
        // The whole row, or the menu takes the part that opens the project for all of it and shifts it to the middle.
        .contentShape(.contextMenuPreview, RowShape())
        .listRowInsets(EdgeInsets())
        .line(from: 60)
        .swipeActions(edge: .trailing) {
            if let onRemove { Button("Remove", systemImage: "trash", role: .destructive, action: onRemove) }
            PinButton(project: project, lift: lift, wait: .swipe).tint(.orange)
        }
        .contextMenu {
            Section { PinButton(project: project, lift: lift, wait: .menu) }
            Section { ProjectActions(project: project) }
        }
    }
}

private struct PinToggle: View {
    let project: Project
    let lift: Lift
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(\.editMode) private var mode

    var body: some View {
        // The pin goes ahead of a row that waits for a swipe or a menu before it moves.
        let isPinned = pocket.isPinned(project) != lift.isWaiting
        Button {
            stage.tick()
            lift.carry { pocket.setPinned(project, !isPinned) }
        } label: {
            Image(systemName: isPinned ? "pin.fill" : "pin").font(.subheadline)
                .foregroundStyle(isPinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(isPinned ? "Unpin \(project.name)" : "Pin \(project.name)")
        .opacity(mode?.wrappedValue.isEditing == true ? 0 : 1)
    }
}

struct PinButton: View {
    let project: Project
    // The row it moves, where it stands in one, and what that row has to wait for.
    var lift: Lift?
    var wait = Lift.Wait.nothing
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @State private var own = Lift()

    var body: some View {
        let isPinned = pocket.isPinned(project)
        Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
            stage.tick()
            (lift ?? own).carry(after: wait) { pocket.setPinned(project, !isPinned) }
        }
    }
}

extension Pocket {
    // What was asked for, however often it is asked.
    func setPinned(_ project: Project, _ isPinned: Bool) { if isPinned { pin(project) } else { unpin(project) } }
}

struct ProjectActions: View {
    let project: Project

    var body: some View {
        WebActions(url: project.url)
    }
}

// What every page of GitHub offers. It opens in the browser, also where this app could show it.
struct WebActions: View {
    let url: URL

    // Side by side, so a menu has the room of two lines left for what it is about.
    var body: some View {
        ControlGroup {
            Button("GitHub", systemImage: "arrow.up.right") { UIApplication.shared.open(url) }
                .accessibilityLabel("Open on GitHub")
            ShareLink(item: url)
            CopyLink(url: url)
        }
    }
}

struct ProjectBones: View {
    var body: some View {
        Patience {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(0..<6, id: \.self) { index in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07))
                            .frame(width: 32, height: 32)
                        VStack(alignment: .leading, spacing: 8) {
                            Bone(width: [140, 180, 110, 160, 130, 150][index])
                            Bone(width: [80, 70, 90, 60, 75, 85][index], height: 9)
                        }
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading repositories")
    }
}
