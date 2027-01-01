import SwiftUI

// Somebody who writes or reviews: what they are busy with first, and who they are in a few words.
struct PersonScreen: View {
    let login: String
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(\.dynamicTypeSize) private var size
    @State private var model: PersonModel

    init(_ login: String, in pocket: Pocket) {
        self.login = login
        _model = State(initialValue: pocket.shelf.take("person \(login)") { PersonModel(login, in: pocket) })
    }

    var body: some View {
        let (authored, reviewed) = (model.authored, model.reviewed)
        let repositories = model.work?.repositories ?? []
        let places = (authored + reviewed).places
        List {
            portrait
            if let error = model.error, model.work != nil || !authored.isEmpty {
                Notice(
                    text: pocket.offline ? "You’re offline, so this may not be everything." : error,
                    action: ("Try Again", model.start)
                )
                .listRowSeparator(.hidden)
            }
            section("Open Pull Requests", authored, places)
            section("Reviewed Lately", reviewed, places)
            if !repositories.isEmpty {
                Section {
                    ForEach(repositories) { ProjectLink(project: $0.project) }
                } header: {
                    SectionTitle(title: "Repositories").pinned()
                }
            }
            if authored.isEmpty, reviewed.isEmpty, repositories.isEmpty { vacancy }
        }
        .plainPage()
        .refreshable { await model.refresh() }
        .navigationTitle(login)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") { WebActions(url: Person.url(login)) }
            }
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .onChange(of: pocket.reconnections) { model.start() }
    }

    @ViewBuilder private var vacancy: some View {
        if model.work != nil {
            Vacancy(
                title: "Nothing to Show", symbol: "person",
                detail: "There are no open pull requests, reviews or repositories that you can see."
            ) {}
        } else if model.isLoading {
            RowBones()
        } else if let error = model.error {
            if pocket.offline {
                Vacancy(
                    title: "You’re Offline", symbol: "wifi.slash",
                    detail: "What they work on loads when you’re connected again."
                ) { Button("Try Again", action: model.start) }
            } else {
                Vacancy(title: "Couldn’t Load This Person", symbol: "exclamationmark.triangle", detail: error) {
                    Button("Try Again", action: model.start)
                    if pocket.account == nil { Button("Sign In") { stage.sheet = .signIn } }
                }
            }
        }
    }

    private var portrait: some View {
        let person = model.person
        let layout =
            size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        return layout {
            Avatar(
                name: login, url: model.avatar, size: 56, isRound: person?.isOrganization != true,
                isAwaited: model.isLoading)
            VStack(alignment: .leading, spacing: 4) {
                Name(person?.name ?? login).font(.title3.weight(.semibold))
                if person?.name != nil { Name(login).font(.subheadline).foregroundStyle(Color.muted) }
                if let bio = person?.bio, !bio.isEmpty { Text(bio).font(.subheadline).padding(.top, 2) }
                Flow(spacing: 12) {
                    if let company = person?.company, !company.isEmpty { fact("building.2", company) }
                    if let location = person?.location, !location.isEmpty { fact("mappin.and.ellipse", location) }
                    if let count = person?.followers, count > 0 { fact("person.2", count.counted("follower")) }
                }
                .font(.footnote).foregroundStyle(Color.muted).padding(.top, 2)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .listRowSeparator(.hidden)
        .animation(.easeOut(duration: 0.2), value: person)
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).imageScale(.small).accessibilityHidden(true)
            Text(text).lines(1)
        }
    }

    @ViewBuilder private func section(_ title: String, _ pulls: [Pull], _ places: [Project: String]) -> some View {
        if !pulls.isEmpty {
            Section {
                ForEach(pulls) { PullLink(pull: $0, place: places[$0.id.project]) }
            } header: {
                SectionTitle(title: title).pinned()
            }
        }
    }
}

// Somebody, as every list shows them.
struct PersonRow: View {
    let person: Person

    var body: some View {
        RowLink(route: .person(person.login), room: 8) {
            HStack(spacing: 12) {
                Avatar(name: person.login, url: person.avatar, size: 32, isRound: !person.isOrganization)
                VStack(alignment: .leading, spacing: 1) {
                    Name(person.login).lines(1)
                    if let name = person.name {
                        Text(name).font(.footnote).foregroundStyle(Color.muted).lines(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        }
        .line(from: 60)
        .accessibilityElement(children: .combine)
    }
}
