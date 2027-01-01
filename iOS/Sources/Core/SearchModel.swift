import Foundation
import Observation

// The repositories of the account, the last one that was pushed to first.
@MainActor @Observable
final class RepositoriesModel {
    private(set) var repositories: [Repository] = []
    private(set) var isComplete = false
    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }

    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader
    @ObservationIgnored private var wantsAll = false

    init(_ pocket: Pocket) { (self.pocket, loader) = (pocket, Loader(pocket)) }

    // The first page is enough for the newest ones.
    func start() {
        guard repositories.isEmpty, !isLoading else { return }
        begin()
    }

    func loadAll() {
        guard !isComplete, !(isLoading && wantsAll) else { return }
        wantsAll = true
        if !isLoading { begin() }
    }

    func refresh() async {
        begin()
        await loader.finish()
    }

    func reload() { begin() }

    private func begin() {
        loader.begin(hasContent: !self.repositories.isEmpty) { [self] turn in
            guard pocket.account != nil else { return }
            let reader = turn.reader
            async let first = reader.service.repositories(page: 1)
            if repositories.isEmpty {
                let saved = await reader.disk.load(
                    [Repository].self, key: Reading.repositoriesKey, scope: reader.scope)
                try loader.check(turn)
                repositories = saved ?? []
            }
            var page = try await first
            var found: [Repository] = []
            var number = 1
            while true {
                try loader.check(turn)
                found += page.items
                // What is on the page stays there until its place in the new list is known.
                let isLast = page.next == nil
                var seen = Set<String>()
                repositories = (found + (isLast ? [] : repositories)).filter { seen.insert($0.id).inserted }
                pocket.learn(page.items)
                pocket.answered()
                isComplete = isLast
                guard !isLast, wantsAll, number < 20 else { break }
                number += 1
                page = try await reader.service.repositories(page: number)
            }
            try await reader.disk.save(repositories, key: Reading.repositoriesKey, scope: reader.scope)
        }
    }
}

// Finds what is typed, first in what this phone knows and then on GitHub. Inside a project that includes its files.
@MainActor @Observable
final class SearchModel {
    enum Scope {
        case everything, repositories
        case project(Project)

        fileprivate var hasPulls: Bool { if case .repositories = self { false } else { true } }
        fileprivate var hasRepositories: Bool { if case .project = self { false } else { true } }
    }

    var text = "" { didSet { if text != oldValue { change() } } }
    // Where the text leads by itself, as a name, a number or a link.
    private(set) var link: ReviewLink?
    var isSearching: Bool { loader.isLoading }
    var error: String? { loader.error }
    // In the order they were found. Opening one changes what it says and not where it stands.
    private var rows: [Pull] = []
    private var foundRepositories: [Repository] = []
    private var foundPeople: [Person] = []
    private(set) var files: [Tree.File] = []
    // Places in the code, which GitHub only searches for an account. Those that declare the word are kept apart.
    private(set) var findings: [Finding] = []
    private(set) var definitions: [Finding] = []

    @ObservationIgnored private var foundPulls: [Pull] = []
    @ObservationIgnored private let scope: Scope
    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let library: RepositoriesModel
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let loader: Loader
    // Another branch has other files.
    @ObservationIgnored var tree: TreeModel? { didSet { if tree !== oldValue { follow() } } }
    @ObservationIgnored private var lookup: Task<Void, Never>?
    // A page that was opened on top came before the answer.
    @ObservationIgnored private var isCut = false

    init(
        _ scope: Scope, in pocket: Pocket, library: RepositoriesModel, tree: TreeModel? = nil,
        delay: Duration = .milliseconds(250)
    ) {
        (self.scope, self.pocket, self.library, self.delay) = (scope, pocket, library, delay)
        self.tree = tree
        loader = Loader(pocket)
        follow()
    }

    var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var pulls: [Pull] { rows.map(pocket.current) }

    private func arrange() {
        guard !words.isEmpty, scope.hasPulls else {
            rows = []
            return
        }
        var local = pocket.knownPulls
        if case .project(let project) = scope { local.removeAll { $0.id.project != project } }
        local = local.filter(fits).sorted { $0.updated > $1.updated }
        var seen = Set<PullID>()
        rows = (local.prefix(20) + foundPulls).filter { seen.insert($0.id).inserted }
    }

    // Inside a project its own name says nothing.
    private func fits(_ pull: Pull) -> Bool {
        if case .project = scope { pull.matches(words) } else { pull.matches(words, withProject: true) }
    }

    var repositories: [Repository] {
        guard scope.hasRepositories else { return [] }
        let own = library.repositories
        guard !words.isEmpty else { return own }
        let opened = (pocket.pinned + pocket.visited).map {
            Repository(project: $0, isPrivate: pocket.isPrivate($0))
        }
        var seen = Set<String>()
        let local = (own + opened).filter { $0.matches(words) }
        return (local + foundRepositories).filter { seen.insert($0.id).inserted }
    }

    // Who wrote what is known here comes first, and then whoever GitHub finds.
    var people: [Person] {
        guard case .everything = scope, !words.isEmpty, link?.pull == nil else { return [] }
        var seen = Set<String>()
        let known = pocket.knownPulls.filter { $0.author.localizedCaseInsensitiveContains(words) }
            .sorted { $0.updated > $1.updated }
            .map { Person(login: $0.author, avatar: $0.avatar) }
        return (known + foundPeople).filter { Person.isKnown($0.login) && seen.insert($0.id).inserted }
    }

    func stop() {
        isCut = isSearching
        loader.stop()
    }

    func resume() { if isCut { change() } }

    func retry() { change() }

    // The files can come after the words, and others with a new commit.
    private func follow() {
        guard let tree else { return }
        withObservationTracking {
            _ = tree.tree?.sha
        } onChange: { [weak self, weak tree] in
            Task { @MainActor in if let self, let tree, self.tree === tree { self.follow() } }
        }
        lookUp(words)
    }

    // The files are all here, so they are found while somebody types.
    private func lookUp(_ words: String) {
        lookup?.cancel()
        guard let tree else { return }
        guard !words.isEmpty else {
            files = []
            return
        }
        // A line can be given along, as in Reader.swift:120.
        let text = words.replacing(/:\d+$/, with: "")
        lookup = Task {
            let found = await tree.find(text)
            if !Task.isCancelled { files = found }
        }
    }

    var line: Int? { words.firstMatch(of: /:(\d+)$/).flatMap { Int($0.1) } }

    private func change() {
        loader.reset()
        isCut = false
        let words = words
        link = try? ReviewLink(address(words))
        // What GitHub found before stays as far as it still fits, so the list does not blink with every letter.
        foundPulls.removeAll { !fits($0) }
        foundRepositories.removeAll { !$0.matches(words) }
        foundPeople.removeAll { !$0.login.localizedCaseInsensitiveContains(words) }
        (findings, definitions) = ([], [])
        lookUp(words)
        // An address leads to one place. There is nothing else to find with it.
        let isAddress = words.contains("://") || words.lowercased().hasPrefix("github.com/") || link?.pull != nil
        if words.isEmpty || isAddress { (foundPulls, foundRepositories, foundPeople) = ([], [], []) }
        arrange()
        guard !words.isEmpty, !isAddress else { return }
        loader.begin(hasContent: false) { [self, scope, delay] turn in
            try await Task.sleep(for: delay)
            try loader.check(turn)
            let service = turn.reader.service
            let projects = pocket.pinned + pocket.visited.filter { !pocket.isPinned($0) }
            let isSignedIn = pocket.account != nil
            // Each answer is shown when it comes, and one that fails does not hold back the other.
            var failure: (any Error)?
            await withTaskGroup(of: Result<Findings, any Error>.self) { group in
                if scope.hasRepositories {
                    group.addTask {
                        await Self.result { .repositories(try await service.repositories(matching: words)) }
                    }
                }
                if scope.hasPulls {
                    group.addTask {
                        await Self.result {
                            if case .project(let project) = scope {
                                return .pulls(try await service.pulls(matching: words, only: project))
                            }
                            return .pulls(try await service.pulls(matching: words, in: projects))
                        }
                    }
                }
                // A guest may only search a few times a minute, which goes to what is more likely meant.
                if isSignedIn, case .everything = scope, words.count > 1 {
                    group.addTask {
                        await Self.result { .people(try await service.people(matching: words)) }
                    }
                }
                if isSignedIn, case .project(let project) = scope, words.count > 2 {
                    group.addTask {
                        await Self.result { .code(try await service.code(matching: words, in: project)) }
                    }
                }
                for await result in group {
                    guard (try? loader.check(turn)) != nil else { return }
                    switch result {
                    case .success(let findings): take(findings)
                    case .failure(let error): failure = failure ?? error
                    }
                }
            }
            if let failure { throw failure }
        }
    }

    // Inside a project a number is enough.
    private func address(_ words: String) -> String {
        let number = words.hasPrefix("#") ? words.dropFirst() : words[...]
        guard case .project(let project) = scope, Int(number) != nil else { return words }
        return "\(project.slug)#\(number)"
    }

    private enum Findings: Sendable {
        case pulls([Pull])
        case repositories([Repository])
        case people([Person])
        case code([Finding])
    }

    private nonisolated static func result(
        _ load: @Sendable () async throws -> Findings
    ) async -> Result<Findings, any Error> {
        do { return .success(try await load()) } catch { return .failure(error) }
    }

    private func take(_ findings: Findings) {
        pocket.answered()
        switch findings {
        case .pulls(let pulls):
            foundPulls = pulls
            // A new one would count as known here with the next letter, and lose the place GitHub gave it.
            pocket.meet(pulls.filter { pocket.pull($0.id) != nil })
            arrange()
        case .repositories(let repositories): foundRepositories = repositories
        case .people(let people): foundPeople = people
        case .code(let found):
            let name = words
            definitions = found.filter { $0.declares(name) }
            self.findings = found.filter { !$0.declares(name) }
        }
    }
}

extension Pull {
    // Each word has to be found somewhere in it.
    func matches(_ text: String, withProject: Bool = false) -> Bool {
        text.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            let number = word.hasPrefix("#") ? word.dropFirst() : word
            return title.localizedCaseInsensitiveContains(word) || author.localizedCaseInsensitiveContains(word)
                || headBranch.localizedCaseInsensitiveContains(word)
                || (!number.isEmpty && String(id.number).hasPrefix(number))
                || (withProject && id.project.slug.localizedCaseInsensitiveContains(word))
        }
    }
}

extension Repository {
    func matches(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).allSatisfy { project.slug.localizedCaseInsensitiveContains($0) }
    }
}
