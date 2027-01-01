import SwiftUI

extension View {
    // The button at the end of the page that opens into a field. What it finds lies over the page, which stays where it
    // is underneath.
    func searches(
        _ search: SearchModel, isPresented: Binding<Bool>, prompt: String,
        @ViewBuilder results: @escaping () -> some View
    ) -> some View {
        modifier(Searching(search: search, isPresented: isPresented, prompt: prompt, results: results))
    }
}

private struct Searching<Results: View>: ViewModifier {
    @Bindable var search: SearchModel
    @Binding var isPresented: Bool
    let prompt: String
    @ViewBuilder let results: () -> Results
    @Environment(Stage.self) private var stage

    func body(content: Content) -> some View {
        content
            .ignoresSafeArea(.keyboard)
            .accessibilityHidden(isPresented)
            .overlay {
                ZStack {
                    if isPresented {
                        List {
                            PageTop()
                            results()
                        }
                        .plainPage()
                        .scrollDismissesKeyboard(.immediately)
                        .background { Color(.systemBackground).ignoresSafeArea() }
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            SearchField(text: $search.text, isPresented: $isPresented, prompt: prompt) {
                                if let link = search.link { stage.open(link) }
                            }
                        }
                        .transition(.opacity)
                        // What was found stays until it is out of sight.
                        .onDisappear { if !isPresented { search.text = "" } }
                    }
                }
                .animation(.easeOut(duration: 0.18), value: isPresented)
            }
            .onAppear { search.resume() }
            .onDisappear { search.stop() }
    }
}

// The button that opens the field.
struct SearchButton: View {
    @Binding var isPresented: Bool

    var body: some View { Button("Search", systemImage: "magnifyingglass") { isPresented = true } }
}

// The field above the keyboard, where the button was. The one of the system takes the bar at the top away with it, and the
// page behind it jumps.
struct SearchField: View {
    @Binding var text: String
    @Binding var isPresented: Bool
    let prompt: String
    var onSubmit: () -> Void = {}
    @FocusState private var isFocused: Bool
    // Coming back from what was found is about the list, which the keyboard would cover.
    @State private var wasFocused = false
    @ScaledMetric(relativeTo: .body) private var height = 48

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").fontWeight(.medium).accessibilityHidden(true)
                    TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(Color(.secondaryLabel)))
                        .focused($isFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityAddTraits(.isSearchField)
                        .onSubmit(onSubmit)
                    if !text.isEmpty {
                        Button("Clear Text", systemImage: "xmark.circle.fill") { text = "" }
                            .labelStyle(.iconOnly).foregroundStyle(.secondary).reachable()
                    }
                }
                .padding(.horizontal, 16).frame(minHeight: height).contentShape(.capsule)
                .onTapGesture { isFocused = true }
                .glassEffect(.regular.interactive(), in: .capsule)
                Button("Close Search", systemImage: "xmark") {
                    // The keyboard would stay until the field is gone and then be gone at once.
                    isFocused = false
                    isPresented = false
                }
                .labelStyle(.iconOnly).fontWeight(.medium).font(.title3)
                .frame(width: height, height: height).contentShape(.circle)
                .glassEffect(.regular.interactive(), in: .circle)
            }
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
        .onAppear {
            if !wasFocused { isFocused = true }
            wasFocused = true
        }
    }
}

// What was found, here first and then on GitHub.
struct SearchResults: View {
    let search: SearchModel
    // The only project it looks into, if there is one.
    var project: Project?
    // Where its files are read.
    var commit: String?
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage

    var body: some View {
        let pulls = search.pulls
        let repositories = search.repositories.prefix(20)
        let people = search.people.prefix(8)
        let files = search.files.prefix(12)
        let places = pulls.places
        // A number leads somewhere by itself unless its pull request is already on the list.
        let link = search.link.flatMap { link in pulls.contains { $0.id == link.pull } ? nil : link }
        if let link, project == nil || link.pull != nil {
            RowButton(room: 12) {
                stage.open(link)
            } label: {
                Label(link.title(in: project), systemImage: "arrow.right").foregroundStyle(.tint)
            }
            .listRowSeparator(.hidden)
        }
        if let project, !files.isEmpty {
            section("Files") {
                ForEach(files, id: \.path) { file in
                    FileLink(
                        place: FileModel.Place(
                            project: project, path: file.path, commit: commit, sha: file.sha, line: search.line))
                }
            }
        }
        if !repositories.isEmpty {
            section("Projects") {
                ForEach(repositories) { ProjectLink(project: $0.project) }
            }
        }
        if !people.isEmpty {
            section("People") {
                ForEach(people) { PersonRow(person: $0) }
            }
        }
        if !pulls.isEmpty {
            section("Pull Requests") {
                ForEach(pulls) { pull in
                    PullLink(pull: pull, place: project == nil ? places[pull.id.project] : nil)
                }
            }
        }
        if let project, !search.hasNoCode {
            section("Code") {
                ForEach(search.definitions + search.findings) { finding in
                    FindingLink(finding: finding, words: search.words, project: project)
                }
            }
        }
        if let error = search.error {
            Notice(text: error, action: ("Try Again", search.retry)).listRowSeparator(.hidden)
        } else if search.isSearching {
            Patience { ProgressView() }.frame(maxWidth: .infinity).padding(.vertical, 12).listRowSeparator(.hidden)
        } else if pulls.isEmpty, repositories.isEmpty, people.isEmpty, files.isEmpty, search.hasNoCode, link == nil {
            NoResults(words: search.words)
        }
        if project != nil, pocket.account == nil, search.words.count > 2 { CodeInvitation() }
    }

    private func section(_ title: String, @ViewBuilder _ rows: () -> some View) -> some View {
        Section {
            rows()
        } header: {
            SectionTitle(title: title).pinned()
        }
    }
}

// Every place in a project that has a word in it: where it comes from, and then where it is used. The code it was seen in
// is one step back.
struct WordScreen: View {
    let word: String
    let project: Project
    @Environment(Pocket.self) private var pocket
    @State private var search: SearchModel
    @State private var tree: TreeModel

    init(_ word: String, _ project: Project, in pocket: Pocket, library: RepositoriesModel) {
        (self.word, self.project) = (word, project)
        let tree = pocket.tree(project, branch: nil)
        _tree = State(initialValue: tree)
        _search = State(
            initialValue: SearchModel(.project(project), in: pocket, library: library, tree: tree, delay: .zero))
    }

    var body: some View {
        List {
            PageTop()
            // In one step, as what comes first takes the longest.
            if search.isSearching || search.words.isEmpty {
                RowBones()
            } else {
                answers
            }
        }
        .plainPage()
        .navigationTitle("“\(word)”")
        .navigationSubtitle(project.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            tree.start()
            if search.text.isEmpty { search.text = word } else { search.resume() }
        }
        .onDisappear {
            search.stop()
            tree.stop()
        }
        .onChange(of: pocket.reconnections) { search.retry() }
    }

    @ViewBuilder private var answers: some View {
        let pulls = search.pulls
        if let error = search.error {
            Notice(text: error, action: ("Try Again", search.retry)).listRowSeparator(.hidden)
        } else if search.hasNoCode, pulls.isEmpty, search.files.isEmpty, pocket.account != nil {
            NoResults(words: word)
        }
        if pocket.account == nil { CodeInvitation() }
        places("Definition", search.definitions)
        places("Used In", search.findings)
        if !search.files.isEmpty {
            section("Files", search.files.count) {
                ForEach(search.files.prefix(12), id: \.path) { file in
                    FileLink(
                        place: FileModel.Place(project: project, path: file.path, commit: tree.tree?.sha, sha: file.sha)
                    )
                }
            }
        }
        if !pulls.isEmpty {
            section("Pull Requests", pulls.count) { ForEach(pulls) { PullLink(pull: $0) } }
        }
    }

    @ViewBuilder private func places(_ title: String, _ findings: [Finding]) -> some View {
        if !findings.isEmpty {
            section(title, findings.count) {
                ForEach(findings) { FindingLink(finding: $0, words: word, project: project) }
            }
        }
    }

    private func section(_ title: String, _ count: Int, @ViewBuilder _ rows: () -> some View) -> some View {
        Section {
            rows()
        } header: {
            SectionTitle(title: title, count: count > 1 ? count : nil).pinned()
        }
    }
}

extension SearchModel {
    fileprivate var hasNoCode: Bool { definitions.isEmpty && findings.isEmpty }
}

private struct CodeInvitation: View {
    @Environment(Stage.self) private var stage

    var body: some View {
        RowButton(room: 12) {
            stage.sheet = .signIn
        } label: {
            SignInLabel(text: "GitHub only searches the code of a project for an account.")
        }
        .listRowSeparator(.hidden)
    }
}

// A file by its name, with where it is.
struct FileLink: View {
    let place: FileModel.Place

    var body: some View {
        RowLink(route: .file(place)) {
            HStack(spacing: 12) {
                Glyph(symbol: FileKind(place.path).symbol, size: 17).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Name(place.line.map { "\(place.name):\($0)" } ?? place.name).lines(1).truncationMode(.middle)
                    if !place.folder.isEmpty {
                        Name(place.folder).font(.footnote).foregroundStyle(Color.muted).lines(1).truncationMode(.head)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .line(from: 50)
        .accessibilityElement(children: .combine)
    }
}

// What a file is, as far as its name tells.
enum FileKind {
    case code, text, picture, other

    init(_ path: String) {
        let kind = path.lowercased().split(separator: "/").last?.split(separator: ".").last.map(String.init) ?? ""
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "ico", "pdf"].contains(kind) {
            self = .picture
        } else if ["md", "markdown", "mdx", "txt", "rst", "adoc"].contains(kind) {
            self = .text
        } else if Language.detect(path) != nil {
            self = .code
        } else {
            self = .other
        }
    }

    var symbol: String {
        switch self {
        case .code: "chevron.left.forwardslash.chevron.right"
        case .text: "text.alignleft"
        case .picture: "photo"
        case .other: "doc"
        }
    }
}

// Some code that was found, with the lines around it.
private struct FindingLink: View {
    let finding: Finding
    let words: String
    let project: Project

    var body: some View {
        // Where in the file it stands is only known once the file is there.
        RowLink(route: .file(FileModel.Place(project: project, path: finding.path, sha: finding.sha, words: words))) {
            VStack(alignment: .leading, spacing: 6) {
                Name(finding.path).font(.subheadline).lines(1).truncationMode(.head)
                if let excerpt = finding.excerpts.first {
                    Text(marked(excerpt)).font(.caption.monospaced()).lineLimit(4).foregroundStyle(Color.muted)
                        .typesettingLanguage(.code)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .line(from: 16)
        .accessibilityElement(children: .combine)
    }

    private func marked(_ excerpt: String) -> AttributedString {
        let words = words.split(whereSeparator: \.isWhitespace)
        // It starts with the line that was looked for, whatever GitHub sends before it.
        let lines = excerpt.split(separator: "\n", omittingEmptySubsequences: true)
            .drop { line in !words.contains { line.localizedCaseInsensitiveContains($0) } }.prefix(3)
        let shared = lines.map { $0.prefix { $0 == " " || $0 == "\t" }.count }.min() ?? 0
        var text = AttributedString(lines.map { String($0.dropFirst(shared)) }.joined(separator: "\n"))
        for word in words {
            var start = text.startIndex
            while let range = text[start...].range(of: word, options: .caseInsensitive) {
                text[range].foregroundColor = .primary
                text[range].inlinePresentationIntent = .stronglyEmphasized
                start = range.upperBound
            }
        }
        return text
    }
}

extension ReviewLink {
    fileprivate func title(in project: Project?) -> String {
        if project != nil, let pull { return "Open #\(pull.number)" }
        return pull.map { "\($0.project.slug) #\($0.number)" } ?? self.project.slug
    }
}
