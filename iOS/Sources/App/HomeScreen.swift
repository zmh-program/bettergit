import SwiftUI

// What waits to be read in all projects, with the projects themselves one tap away.
struct HomeScreen: View {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(InboxModel.self) private var inbox
    @State private var search: SearchModel
    @State private var isSearching = false
    @State private var now = Date.now

    init(_ pocket: Pocket, _ library: RepositoriesModel) {
        _search = State(initialValue: SearchModel(.everything, in: pocket, library: library))
    }

    var body: some View {
        list
            .searches(search, isPresented: $isSearching, prompt: "Search GitHub") {
                if search.words.isEmpty { Suggestions() } else { SearchResults(search: search) }
            }
            .navigationTitle(isSearching ? "Search" : "Inbox")
            .navigationSubtitle(isSearching ? "" : status)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { AccountButton() }
                if !isSearching {
                    ToolbarItem(placement: .topBarTrailing) { filter }
                    ToolbarItem(placement: .bottomBar) {
                        Button("Projects", systemImage: "folder") { stage.open(.projects) }
                    }
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) { SearchButton(isPresented: $isSearching) }
                }
            }
            .task(id: inbox.feed?.fetched) {
                // The time since the last update goes on while nothing else changes.
                while !Task.isCancelled {
                    now = .now
                    try? await Task.sleep(for: .seconds(30))
                }
            }
    }

    private var list: some View {
        let sections = inbox.sections
        let places = sections.flatMap(\.pulls).places
        return List {
            Section {
                ProjectStrip()
                notices
            }
            ForEach(sections) { section in
                Section {
                    ForEach(section.pulls) { pull in
                        PullLink(
                            pull: pull, place: places[pull.id.project], canBeDone: true,
                            leaves: (inbox.showsUnreadOnly, !inbox.showsDone))
                    }
                } header: {
                    SectionTitle(title: section.kind.title, count: section.pulls.count, isCut: section.isCut).pinned()
                }
            }
            if sections.isEmpty {
                vacancy
            } else if pocket.account == nil {
                Invitation()
            }
        }
        .plainPage()
        .refreshable { await inbox.refresh() }
    }

    private var status: String {
        guard pocket.account != nil || !pocket.pinned.isEmpty else { return "Not signed in" }
        guard let date = inbox.feed?.fetched else {
            return pocket.offline ? "Offline" : inbox.error == nil ? "Updating…" : "Not updated yet"
        }
        let isToday = Calendar.current.isDate(date, inSameDayAs: now)
        let time =
            isToday
            ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.month(.abbreviated).day())
        if pocket.offline { return "Offline · updated \(time)" }
        let minutes = Int(now.timeIntervalSince(date) / 60)
        return minutes < 1 ? "Updated just now" : minutes < 60 ? "Updated \(minutes) min ago" : "Updated \(time)"
    }

    private var filter: some View {
        @Bindable var inbox = inbox
        let isActive = inbox.showsUnreadOnly || inbox.showsDone
        return Menu {
            Section {
                Toggle("Unread Only", isOn: $inbox.showsUnreadOnly.animation())
                Toggle("Show Done", isOn: $inbox.showsDone.animation())
            }
            Button("Mark All Read") { withAnimation { inbox.markAllRead() } }
                .disabled(inbox.unread.isEmpty)
        } label: {
            Label("Filter", systemImage: "line.3.horizontal.decrease")
        }
        .tint(isActive ? Color.accentColor : nil)
        .accessibilityValue(isActive ? "On" : "Off")
    }

    // MARK: What stands above the list

    @ViewBuilder private var notices: some View {
        if pocket.isRejected {
            // With nothing to show, the page itself says so.
            if inbox.feed != nil {
                row(
                    Notice(
                        text:
                            "GitHub no longer accepts your sign-in. Everything saved on this iPhone is still here.",
                        action: renewal))
            }
        } else if let account = pocket.account, account.expiresSoon(now), let expires = account.expires {
            row(
                Notice(
                    text: "Your GitHub sign-in expires \(expires.formatted(.dateTime.month(.wide).day())).",
                    symbol: "clock", action: renewal))
        }
        if inbox.feed != nil {
            if let error = inbox.error, !pocket.isRejected { row(Notice(text: error, action: ("Try Again", retry))) }
            ForEach(inbox.feed?.warnings ?? [], id: \.self) { row(Notice(text: $0)) }
        }
    }

    private func row(_ notice: Notice) -> some View {
        notice.listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)).listRowSeparator(.hidden)
    }

    private func retry() { Task { await inbox.refresh() } }

    private var renewal: (String, () -> Void) {
        (pocket.account?.renewal ?? "Sign In", { stage.sheet = .signIn })
    }

    // MARK: When there is nothing

    @ViewBuilder private var vacancy: some View {
        if pocket.account == nil, pocket.pinned.isEmpty {
            Vacancy(
                title: "Follow a Project", symbol: "tray",
                detail: "Pin a repository to see its pull requests here, or sign in to see your own."
            ) {
                Button("Find a Repository") { stage.findProject() }.prominent()
                Button("Sign In") { stage.sheet = .signIn }
            }
        } else if inbox.feed == nil {
            if pocket.isRejected {
                Vacancy(
                    title: "Your Sign-In Expired", symbol: "key",
                    detail: "GitHub no longer accepts it. Everything saved on this iPhone is still here."
                ) { Button(renewal.0, action: renewal.1).prominent() }
            } else if inbox.isLoading {
                RowBones()
            } else if pocket.offline {
                Vacancy(
                    title: "You’re Offline", symbol: "wifi.slash",
                    detail: "Your Inbox loads when you’re connected again. Pull requests you’ve opened are saved."
                ) { Button("Try Again", action: retry) }
            } else if let error = inbox.error {
                Vacancy(title: "Couldn’t Load Your Inbox", symbol: "exclamationmark.triangle", detail: error) {
                    Button("Try Again", action: retry)
                    if pocket.account == nil { Button("Sign In") { stage.sheet = .signIn } }
                }
            }
        } else if inbox.showsUnreadOnly {
            Vacancy(
                title: "No Unread Pull Requests", symbol: "tray", detail: "You’ve read everything in your Inbox."
            ) { Button("Show All") { withAnimation { inbox.showsUnreadOnly = false } } }
        } else {
            Vacancy(
                title: "You’re All Caught Up", symbol: "checkmark.circle",
                detail: pocket.account == nil
                    ? "New pull requests in your projects show up here."
                    : "Review requests, your pull requests and those in your projects show up here."
            ) {
                if inbox.hasDone { Button("Show Done") { withAnimation { inbox.showsDone = true } } }
            }
        }
    }
}

// The projects in a row, those that are pinned first. None of them takes a detour.
private struct ProjectStrip: View {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(InboxModel.self) private var inbox

    var body: some View {
        let projects = pocket.pinned + pocket.visited.filter { !pocket.isPinned($0) }.prefix(12)
        let unread = Dictionary(grouping: inbox.unread, by: \.id.project).mapValues(\.count)
        if !projects.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(projects) { chip($0, unread: unread[$0] ?? 0) }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
            .listRowSeparator(.hidden)
        }
    }

    private func chip(_ project: Project, unread: Int) -> some View {
        let name = unread > 0 ? "\(project.name), \(unread) unread" : project.name
        return Holdable(name: name, room: 4, row: Act.page(project.url)) {
            [[pin(project)]]
        } onTouch: {
            pocket.warm(.project(project))
        } action: {
            stage.open(.project(project))
        } label: {
            HStack(spacing: 7) {
                Avatar(name: project.owner, url: project.picture, size: 20, isRound: false)
                Text(verbatim: project.name).font(.subheadline.weight(.medium)).lineLimit(1)
                if unread > 0 {
                    Text(unread.grouped).font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(.tint)
                        .contentTransition(.numericText(value: Double(unread)))
                }
            }
            .padding(.leading, 9).padding(.trailing, 13)
            .frame(minHeight: 36)
            .background(Color(.secondarySystemFill), in: .capsule)
            .padding(.vertical, 4)
        }
    }

    private func pin(_ project: Project) -> Act {
        let isPinned = pocket.isPinned(project)
        return Act(isPinned ? "Unpin" : "Pin", isPinned ? "pin.slash" : "pin") {
            stage.tick()
            Lift().carry(after: .menu) { pocket.setPinned(project, !isPinned) }
        }
    }
}

// What is likely to be looked for, before anything is typed.
private struct Suggestions: View {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @State private var clipboard = Clipboard()

    var body: some View {
        let pulls = pocket.recentPulls.prefix(20)
        let places = pulls.places
        Group {
            if clipboard.hasLink { PasteRow { stage.open($0) } }
            PeopleStrip()
            if pulls.isEmpty, pocket.knownPulls.isEmpty {
                Vacancy(
                    title: "Find Anything", symbol: "magnifyingglass",
                    detail: "Search for pull requests, projects and people, or enter owner/repository#123."
                ) {}
            } else if !pulls.isEmpty {
                Section {
                    ForEach(pulls) { PullLink(pull: $0, place: places[$0.id.project]) }
                } header: {
                    SectionTitle(title: "Recently Opened").pinned()
                }
            }
        }
        .watches(clipboard)
    }
}

// Who wrote what is known here, the last one first. Nobody has to type a name that was already on the screen.
private struct PeopleStrip: View {
    @Environment(Pocket.self) private var pocket
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .caption) private var width = 76

    var body: some View {
        let people = people
        if !people.isEmpty {
            Section {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 4) {
                        ForEach(people) { person in
                            Button {
                                openURL(person.url)
                            } label: {
                                VStack(spacing: 6) {
                                    Avatar(name: person.login, url: person.avatar, size: 48)
                                    Text(verbatim: person.login).font(.caption).lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                .frame(width: width)
                                .contentShape(.rect)
                            }
                            .buttonStyle(Pressable())
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .scrollIndicators(.hidden)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 10, trailing: 0))
                .listRowSeparator(.hidden)
            } header: {
                SectionTitle(title: "People").pinned()
            }
        }
    }

    private var people: [Person] {
        var seen = Set<String>()
        return pocket.knownPulls.sorted { $0.updated > $1.updated }
            .filter { Person.isKnown($0.author) && !Person.isBot($0.author) && seen.insert($0.author).inserted }
            .prefix(20).map { Person(login: $0.author, avatar: $0.avatar) }
    }
}

// A guest only sees what is in pinned projects.
private struct Invitation: View {
    @Environment(Stage.self) private var stage

    var body: some View {
        RowButton(room: 14) {
            stage.sheet = .signIn
        } label: {
            SignInLabel(text: "See review requests and your own pull requests.")
        }
        .line(from: 16)
        .listRowSeparator(.hidden, edges: .bottom)
    }
}

// Who is signed in, with the settings behind it.
private struct AccountButton: View {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage

    var body: some View {
        Button {
            stage.sheet = .settings
        } label: {
            if let account = pocket.account {
                // The bar leaves more room beside a label than above it, and the glass is meant to be round. Neither of
                // them grows with the text.
                Avatar(name: account.name, url: account.picture, size: 34).padding(.horizontal, -6)
                    .dynamicTypeSize(.large)
            } else {
                Image(systemName: "person.crop.circle")
            }
        }
        .accessibilityLabel("Account and Settings")
    }
}

extension InboxSection.Kind {
    var title: String {
        switch self {
        case .requested: "Review Requested"
        case .authored: "Your Pull Requests"
        case .projects: "In Your Projects"
        case .closed: "Recently Closed"
        }
    }
}
