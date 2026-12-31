import SwiftUI

struct Home: View {
    @Environment(Pocket.self) private var pocket
    @State private var showsLibrary = false
    @State private var query = ""
    @State private var trouble: String?

    var body: some View {
        NavigationStack {
            Group {
                // The projects are read from disk first, and a welcome must not flash up before them.
                if pocket.projects.isEmpty { Patience { Welcome() } } else { list }
            }
            .background(Color.surface)
            .navigationDestination(item: reading) { id in ReaderScreen(id: id).id(id) }
        }
        .sheet(isPresented: $showsLibrary) { Library() }
        .onOpenURL { url in
            go(url.absoluteString)
            if trouble == nil { showsLibrary = false }
        }
        .alert("Couldn’t open the link", isPresented: isTroubled) {
            Button("OK") { trouble = nil }
        } message: {
            Text(trouble ?? "")
        }
    }

    private var reading: Binding<PullID?> {
        Binding(get: { pocket.active }, set: { if $0 == nil { pocket.closeReview() } })
    }

    private var isTroubled: Binding<Bool> { Binding(get: { trouble != nil }, set: { if !$0 { trouble = nil } }) }

    private var pulls: [Pull] {
        guard !query.isEmpty else { return pocket.pulls }
        let number = query.hasPrefix("#") ? String(query.dropFirst()) : query
        return pocket.pulls.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.author.localizedCaseInsensitiveContains(query)
                || $0.headBranch.localizedCaseInsensitiveContains(query) || String($0.id.number).hasPrefix(number)
        }
    }

    // A number or a link that is typed leads there, whether or not the list has it.
    private var direct: (title: String, link: String)? {
        let text = query.trimmingCharacters(in: .whitespaces)
        if text.contains("github.com/") { return ("Open link", text) }
        let number = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard let project = pocket.selected, let value = Int(number), value > 0,
            !pocket.pulls.contains(where: { $0.id.number == value })
        else { return nil }
        return ("Open #\(value)", project.url.appending(path: "pull/\(value)").absoluteString)
    }

    private var list: some View {
        List {
            if pocket.projects.count > 1 {
                ProjectStrip().listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                    .listRowBackground(Color.surface)
            }
            if let direct {
                Button {
                    go(direct.link)
                } label: {
                    Label(direct.title, systemImage: "arrow.right").font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(.rect)
                }
                .plainRow()
            }
            if let error = pocket.listError, !pocket.pulls.isEmpty {
                Notice(text: error, action: ("Try Again", reload)).plainRow()
            }
            ForEach(pulls) { pull in
                Button {
                    pocket.show(pull)
                } label: {
                    PullRow(pull: pull)
                }
                .plainRow()
                .contextMenu {
                    Section(pull.author) {
                        Link(destination: pull.id.url) { Label("Open on GitHub", systemImage: "arrow.up.right") }
                        ShareLink(item: pull.id.url)
                    }
                }
                .onAppear { if query.isEmpty, pull.id == pocket.pulls.last?.id { pocket.loadMore() } }
            }
            footer.listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.surface)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .refreshable { await pocket.refreshList() }
        .searchable(text: $query, prompt: "Filter, number or link")
        .onSubmit(of: .search) { if let direct { go(direct.link) } }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle(pocket.selected?.name ?? "Pull Requests")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if pocket.offline { ToolbarItem(placement: .topBarLeading) { OfflineLabel() } }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Projects", systemImage: "plus") { showsLibrary = true }
            }
        }
    }

    private func go(_ link: String) {
        do { try pocket.open(link) } catch { trouble = error.localizedDescription }
    }

    private func reload() { Task { await pocket.refreshList() } }

    @ViewBuilder private var footer: some View {
        if pocket.pulls.isEmpty {
            if pocket.isLoadingList {
                Patience { RowBones() }.id(pocket.selected)
            } else if let error = pocket.listError {
                Message(
                    title: "Couldn’t load pull requests", detail: error, action: ("Try Again", reload),
                    other: pocket.account == nil ? ("Add a GitHub token", { showsLibrary = true }) : nil)
            } else {
                Message(title: "No pull requests")
            }
        } else if pulls.isEmpty, direct == nil {
            Message(title: "No matches", detail: "Enter a number to open any pull request of this project.")
        } else if pocket.canLoadMore, pocket.isLoadingList, query.isEmpty {
            Patience { ProgressView() }.frame(maxWidth: .infinity).padding(.vertical, 20)
        }
    }
}

extension View {
    fileprivate func plainRow() -> some View {
        buttonStyle(.borderless).tint(Color.ink)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.surface)
    }
}

private struct PullRow: View {
    let pull: Pull
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let isLarge = size.isAccessibilitySize
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            MarkView(pull.state).foregroundStyle(pull.state.color).alignmentGuide(.firstTextBaseline) {
                $0[.bottom] - 3
            }
            VStack(alignment: .leading, spacing: 6) {
                Title(text: pull.title).font(.body.weight(.medium)).foregroundStyle(Color.ink).lineLimit(
                    isLarge ? nil : 3
                )
                .multilineTextAlignment(.leading)
                HStack(spacing: 8) {
                    Flow {
                        Avatar(name: pull.author, url: pull.avatar, size: 18)
                        TimeLabel(date: pull.updated)
                        Text(verbatim: "#\(pull.id.number)").foregroundStyle(Color.muted).monospacedDigit()
                        if let count = pull.commentCount, count > 0 {
                            Count(value: count, symbol: "bubble").foregroundStyle(Color.muted)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(count.counted("comment"))
                        }
                        if isLarge { delta }
                    }
                    Spacer(minLength: 0)
                    if !isLarge { delta }
                }
                .font(.footnote)
            }
        }
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(pull.state.title), by \(pull.author)")
    }

    @ViewBuilder private var delta: some View {
        if let additions = pull.additions, let deletions = pull.deletions, additions + deletions > 0 {
            Delta(additions: additions, deletions: deletions)
        }
    }
}

private struct ProjectStrip: View {
    @Environment(Pocket.self) private var pocket

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(pocket.projects.inOrder) { project in
                        let isSelected = project == pocket.selected
                        Button {
                            pocket.select(project)
                        } label: {
                            HStack(spacing: 7) {
                                Avatar(name: project.name, url: Faces.owner(of: project), size: 20, isRound: false)
                                Text(project.name).font(.subheadline.weight(.medium))
                                    .foregroundStyle(isSelected ? Color.ink : .muted).lineLimit(1)
                            }
                            .padding(.leading, 8)
                            .padding(.trailing, 12)
                            .frame(minHeight: 38)
                            .background(Color.primary.opacity(isSelected ? 0.09 : 0), in: .capsule)
                            .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .id(project.id)
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.hidden)
            .onChange(of: pocket.selected, initial: true) { _, project in
                if let project { withAnimation(.snappy) { proxy.scrollTo(project.id) } }
            }
        }
        .padding(.bottom, 6)
    }
}

private struct RowBones: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            ForEach(0..<8, id: \.self) { index in
                VStack(alignment: .leading, spacing: 10) {
                    Bone(width: [270, 220, 300, 240][index % 4], height: 13)
                    Bone(width: [130, 160, 110, 140][index % 4], height: 10)
                }
            }
        }
        .padding(.leading, 43)
        .padding(.trailing, 16)
        .padding(.top, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading pull requests")
    }
}
