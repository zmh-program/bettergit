import SwiftUI

struct InboxScreen: View {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(InboxModel.self) private var inbox
    @Environment(\.verticalSizeClass) private var height
    @State private var now = Date.now

    var body: some View {
        let sections = inbox.sections
        let places = sections.flatMap(\.pulls).places
        List {
            Section {
                // On its side the iPhone only has room for the small title, and that one shows it already.
                if height != .compact {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                        .listRowInsets(EdgeInsets(top: -4, leading: 16, bottom: 8, trailing: 16))
                        .listRowSeparator(.hidden)
                }
                notices
            }
            .listSectionSpacing(0)
            ForEach(sections) { section in
                Section {
                    ForEach(section.pulls) { pull in
                        PullLink(pull: pull, place: places[pull.id.project], canBeDone: true)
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
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .hidesUnderBar(edges: [.top, .bottom])
        .measuresPage()
        .refreshable { await inbox.refresh() }
        .navigationTitle("Inbox")
        .toolbar {
            // As the subtitle of the large title it would come too late for a list that was below another page at the
            // launch, and that list would count as scrolled.
            ToolbarItem(placement: .subtitle) { Text(status).font(.caption).foregroundStyle(.secondary) }
            if inbox.feed?.pulls.isEmpty == false { ToolbarItem(placement: .topBarTrailing) { filter } }
            AccountButton()
        }
        .task(id: inbox.feed?.fetched) {
            // The time since the last update goes on while nothing else changes.
            while !Task.isCancelled {
                now = .now
                try? await Task.sleep(for: .seconds(30))
            }
        }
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
                Button("Find a Repository") { stage.sheet = .picker }.prominent()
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

// A guest only sees what is in pinned projects.
private struct Invitation: View {
    @Environment(Stage.self) private var stage

    var body: some View {
        Button {
            stage.sheet = .signIn
        } label: {
            SignInLabel(text: "See review requests and your own pull requests.")
        }
        .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
        .listRowSeparator(.hidden, edges: .bottom)
    }
}

// Who is signed in, at the end of every bar, with the settings behind it.
struct AccountButton: ToolbarContent {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage

    var body: some ToolbarContent {
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                stage.sheet = .settings
            } label: {
                if let account = pocket.account {
                    // The bar leaves more room beside a label than above it, and the glass is meant to be round.
                    // Neither of them grows with the text.
                    Avatar(name: account.name, url: account.picture, size: 34).padding(.horizontal, -6)
                        .dynamicTypeSize(.large)
                } else {
                    Image(systemName: "person.crop.circle")
                }
            }
            .accessibilityLabel("Account and Settings")
        }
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
