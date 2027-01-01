import Foundation
import Testing

@testable import PocketCore

func entry(_ sha: String, _ message: String = "Change", date: TimeInterval = 0, number: Int? = nil) -> Commit {
    Commit(
        project: repo, sha: sha, message: message, author: "dev", name: "Dev", date: Date(timeIntervalSince1970: date),
        number: number)
}

private func file(_ path: String, sha: String = "a") -> ChangedFile {
    ChangedFile(
        path: path, previousPath: nil, sha: sha, status: .modified, additions: 1, deletions: 0,
        patch: "@@ -0,0 +1 @@\n+let a = 1")
}

// A project in which every number belongs to an issue.
private actor Tracker: Service {
    var asked: [String] = []
    private var isSilent = false

    func fallSilent() { isSilent = true }

    func viewer() async throws -> String { "reader" }
    func pulls(_ project: Project, page: Int) async throws -> [Pull] { [] }
    func pull(_ id: PullID) async throws -> Pull {
        asked.append("pull")
        throw ReaderError.missing
    }
    func files(_ id: PullID) async throws -> Batch<ChangedFile> { throw ReaderError.missing }
    func comments(_ id: PullID) async throws -> Batch<ReviewComment> { throw ReaderError.missing }
    func blob(_ project: Project, sha: String) async throws -> Data { Data() }
    func issue(_ id: PullID) async throws -> Edition {
        asked.append("issue")
        var pull = example(id.number, in: id.project, rev: "")
        (pull.issue, pull.fileCount) = (.open, nil)
        var words = note("discussion-1")
        words = ReviewComment(
            id: words.id, author: words.author, avatar: nil, date: words.date, body: words.body, path: nil, line: nil,
            startLine: nil, isLeft: false, replyTo: nil, outdated: false, url: nil)
        return Edition(
            pull: pull, changes: Batch(items: [], warnings: []),
            comments: isSilent ? Batch(items: [], warnings: ["Later"]) : Batch(items: [words], warnings: []))
    }
}

// A repository with commits, files and people.
private actor Archive: Service {
    var log = (1...9).reversed().map { entry("c\($0)", date: TimeInterval($0)) }
    var tree = Tree(sha: "c9", files: [])
    var asked: [String] = []
    var isOffline = false
    var standing = Change.Standing.ahead
    var head = "a"
    var shas = ["App.swift": "a", "Other.swift": "a"]

    func push(_ sha: String) { log.insert(entry(sha), at: 0) }
    func fill(_ paths: [String], at sha: String = "c9") {
        tree = Tree(sha: sha, files: paths.map { Tree.File(path: $0, sha: "sha-\($0)", size: 4) })
    }
    func disconnect(_ isOffline: Bool = true) { self.isOffline = isOffline }
    func change(_ head: String, _ shas: [String: String], standing: Change.Standing = .ahead) {
        (self.head, self.standing) = (head, standing)
        self.shas.merge(shas) { $1 }
    }

    private func note(_ text: String) throws {
        asked.append(text)
        if isOffline { throw ReaderError.offline }
    }

    func viewer() async throws -> String { "reader" }
    func pulls(_ project: Project, page: Int) async throws -> [Pull] { [] }
    func pull(_ id: PullID) async throws -> Pull {
        try note("pull")
        var pull = example(id.number, in: id.project, rev: head)
        pull.fileCount = shas.count
        return pull
    }
    func files(_ id: PullID) async throws -> Batch<ChangedFile> {
        try note("files")
        return Batch(
            items: shas.sorted { $0.key < $1.key }.map { file($0.key, sha: $0.value) }, warnings: [], head: head)
    }
    func comments(_ id: PullID) async throws -> Batch<ReviewComment> { Batch(items: [], warnings: []) }
    func blob(_ project: Project, sha: String) async throws -> Data {
        try note("blob \(sha)")
        return sha.hasSuffix("png") ? Data([0x89, 0, 1]) : Data("struct A {\n    func b() {}\n}\n".utf8)
    }
    func history(_ project: Project, of branch: String?, path: String?, after cursor: String?) async throws -> Log {
        try note("history \(branch ?? "") \(cursor ?? "")")
        let start = cursor.flatMap { sha in log.firstIndex { $0.sha == sha } } ?? 0
        let page = Array(log[start...].prefix(3))
        return Log(commits: page, next: start + 3 < log.count ? log[start + 3].sha : nil, branch: "trunk")
    }
    func commits(_ id: PullID) async throws -> Batch<Commit> {
        try note("series")
        return Batch(items: [entry("s1"), entry("s2"), entry(head)], warnings: [])
    }
    func commit(_ project: Project, _ sha: String) async throws -> Change {
        try note("commit \(sha)")
        return Change(commits: [entry(sha)], count: 1, files: Batch(items: [file("App.swift")], warnings: []))
    }
    func compare(_ project: Project, _ base: String, _ head: String) async throws -> Change {
        try note("compare \(base) \(head)")
        // Something from the branch below came along.
        return Change(
            commits: [entry(head)], count: 1,
            files: Batch(items: [file("App.swift", sha: "b"), file("Below.swift")], warnings: []), standing: standing)
    }
    func tree(_ project: Project, at commit: String?) async throws -> Tree {
        try note("tree")
        return tree
    }
    func blame(_ path: String, in project: Project, at commit: String) async throws -> [Blame] {
        try note("blame")
        return [Blame(first: 1, last: 2, commit: entry("c1")), Blame(first: 3, last: 3, commit: entry("c2"))]
    }
    func checks(_ project: Project, _ sha: String) async throws -> Batch<Check> {
        if sha == "private" { throw ReaderError.denied }
        let results: [Check.Result] = [.skipped, .passed, .failed, .running, .failed]
        return Batch(
            items: results.enumerated().map { Check(id: "\($0)", name: "\(9 - $0)", result: $1) },
            warnings: sha == "part" ? ["More"] : [])
    }
    func person(_ login: String) async throws -> Person { throw ReaderError.message("Gone") }
    func work(of login: String) async throws -> Work {
        try note("work")
        return Work(authored: [example(4, author: login)], reviewed: [example(5)])
    }
    func code(matching text: String, in project: Project) async throws -> [Finding] {
        try note("code \(text)")
        if text == "restore" {
            return [
                Finding(path: "Use.swift", sha: "a", excerpts: ["    restore(anchor)"]),
                Finding(path: "Anchor.swift", sha: "b", excerpts: ["}\n\n    func restore(_ anchor: Anchor) {"]),
            ]
        }
        return [Finding(path: "App.swift", sha: "a", excerpts: ["let a = 1"])]
    }
    func people(matching text: String) async throws -> [Person] {
        try note("people \(text)")
        return [Person(login: "devon"), Person(login: "dev")]
    }
}

@Suite @MainActor struct CommitTests {
    private static let login = #"{"name":"reader","token":"ghp_a","scope":"one"}"#

    private func settle(_ isLoading: @escaping () -> Bool) async throws { try await until { !isLoading() } }

    @Test func aMergeIsNamedByWhatItIsAbout() {
        let merge = entry("abcdef0123", "Merge pull request #12 from team/fix\n\nKeep the order\n\nIt was lost.")
        #expect(merge.title == "Keep the order" && merge.details == "It was lost." && merge.pull?.number == 12)
        let squash = entry("abcdef0123", "Keep the order (#34)\r\n\r\n* One\r\n* Two")
        #expect(squash.title == "Keep the order" && squash.pull?.number == 34 && squash.details == "* One\n* Two")
        #expect(entry("abcdef0123", "Undo (#3) partly").pull == nil)
        #expect(entry("abcdef0123", " \n").title == "abcdef0" && entry("a", "Fix", number: 5).pull?.number == 5)
        #expect(entry("a", "Merge pull request #9 from team/fix").pull == nil)
    }

    @Test func aCommitIsCompletedByWhatAListTold() {
        var listed = entry("a", number: 4)
        (listed.checks, listed.additions, listed.deletions, listed.fileCount) = (.passing, 3, 1, 2)
        var loaded = entry("a")
        loaded.additions = 5
        let whole = loaded.completed(by: listed)
        #expect(whole.checks == .passing && whole.number == 4)
        #expect([whole.additions, whole.deletions, whole.fileCount] == [5, 1, 2])
        #expect(loaded.completed(by: nil) == loaded)
    }

    @Test func aMessageThatWasBrokenByHandReadsAsParagraphs() {
        let message = """
            The page keeps its offset in points, and rows above the reader can
            change their height afterwards.

            - A thread that collapses above the reader keeps the line under the
              finger in its place
            - Nothing else
            Short line
            stays.

            ```
            let offset = anchor.restore(in: layout, and: something, that: isLong)
            offset += 1
            ```
            Fixes: a crash that only happened with the largest text on the phone
            Signed-off-by: Dev <dev@example.com>
            """
        #expect(
            message.unwrapped == """
                The page keeps its offset in points, and rows above the reader can change their height afterwards.

                - A thread that collapses above the reader keeps the line under the finger in its place
                - Nothing else
                Short line
                stays.

                ```
                let offset = anchor.restore(in: layout, and: something, that: isLong)
                offset += 1
                ```
                Fixes: a crash that only happened with the largest text on the phone
                Signed-off-by: Dev <dev@example.com>
                """)
    }

    @Test func commitsSinceTheLastVisitAreNewUntilTheyWereRead() async throws {
        try await exercise { phone in
            let archive = Archive()
            @MainActor func visit(_ isSeen: Bool = true) async -> CommitsModel {
                let pocket = phone.launch(archive)
                let model = CommitsModel(CommitsModel.Place(project: repo), in: pocket)
                await model.refresh()
                if isSeen { model.see() }
                return model
            }
            let first = await visit()
            #expect(first.before == nil && first.newCount == 0 && first.main == "trunk")
            await archive.push("d1")
            // What is new is known before anybody looks at it, and it stays new until then.
            #expect(await visit(false).newCount == 1)
            let second = await visit()
            #expect(second.before?.head == "c9" && second.newCount == 1)
            // What comes later joins what was not read yet.
            await archive.push("d2")
            await archive.push("d3")
            let third = await visit()
            #expect(third.newCount == 3)
            await archive.push("d4")
            // So many are new that the last one is on no page that was loaded.
            #expect(await visit().newCount == 3)

            let pocket = phone.launch(archive)
            let diff = DiffModel(.range(repo, from: "c9", to: "d4"), in: pocket)
            await diff.refresh()
            #expect(diff.content != nil && pocket.ledger[repo]?.before == nil)
            #expect(await visit().newCount == 0)
            // Another branch has no news of its own.
            let other = CommitsModel(CommitsModel.Place(project: repo, branch: "fix"), in: pocket)
            await other.refresh()
            other.see()
            #expect(other.before == nil && pocket.ledger[repo]?.head == "d4")
        }
    }

    @Test func commitsAreReadPageByPageAndKept() async throws {
        try await exercise { phone in
            let archive = Archive()
            let model = CommitsModel(CommitsModel.Place(project: repo), in: phone.launch(archive))
            await model.refresh()
            model.loadMore()
            try await settle { model.isLoading }
            #expect(model.commits.map(\.sha) == ["c9", "c8", "c7", "c6", "c5", "c4"] && model.canLoadMore)
            await archive.push("d1")
            await model.refresh()
            #expect(model.commits.map(\.sha) == ["d1", "c9", "c8", "c7", "c6", "c5", "c4"])
            model.loadMore()
            try await settle { model.isLoading }
            #expect(model.commits.count == 10 && !model.canLoadMore)

            await archive.disconnect()
            let offline = CommitsModel(CommitsModel.Place(project: repo), in: phone.launch(archive))
            await offline.refresh()
            #expect(offline.commits.count == 10 && offline.error == nil && offline.main == "trunk")
        }
    }

    @Test func aCommitIsOnlyLoadedOnce() async throws {
        try await exercise { phone in
            let archive = Archive()
            let model = DiffModel(.commit(repo, "c5"), in: phone.launch(archive))
            await model.refresh()
            let changed = try #require(model.content?.files.first)
            #expect(changed.lines.count == 2 && model.change?.commits.first?.sha == "c5")
            model.remember(file: "App.swift", line: 1)
            model.setViewed(changed.file, true)

            await archive.disconnect()
            let again = DiffModel(.commit(repo, "c5"), in: phone.launch(archive))
            await again.refresh()
            #expect(again.content?.files.count == 1 && again.error == nil)
            #expect(again.focusPath == "App.swift" && again.focusLine == 1 && again.isViewed(changed.file))
            #expect(await archive.asked == ["commit c5"])
            let other = DiffModel(.commit(repo, "c4"), in: phone.launch(archive))
            await other.refresh()
            #expect(other.content == nil && other.error == "Offline")
        }
    }

    @Test func whatListsToldIsThereBeforeTheAnswer() async throws {
        try await exercise { phone in
            let pocket = phone.launch(Archive())
            _ = await pocket.ready()
            func step(_ sha: String, after parents: String...) -> Commit {
                var commit = entry(sha)
                (commit.parents, commit.checks) = (parents, .passing)
                return commit
            }
            @MainActor func known(_ source: DiffModel.Source) -> [String]? {
                DiffModel(source, in: pocket).commits?.map(\.sha)
            }
            pocket.meet([step("d", after: "c"), step("c", after: "b"), step("b", after: "a")])
            #expect(known(.commit(repo, "c")) == ["c"] && known(.commit(repo, "x")) == nil)
            #expect(known(.commit(secondRepo, "c")) == nil)
            #expect(known(.range(repo, from: "a", to: "d")) == ["d", "c", "b"])
            #expect(known(.news(example(1).id, from: "b", to: "d")) == ["d", "c"])
            // Nobody told what came before, or something was merged in between.
            #expect(known(.range(repo, from: "x", to: "d")) == nil && known(.range(repo, from: "d", to: "d")) == nil)
            pocket.meet([step("e", after: "d", "z")])
            #expect(known(.range(repo, from: "c", to: "e")) == nil)

            // The answer leaves out what only the list tells.
            let model = DiffModel(.commit(repo, "c"), in: pocket)
            await model.refresh()
            #expect(model.change?.commits.first?.checks == nil && model.commit?.checks == .passing)
            try await pocket.signIn(token: "ghp_a")
            #expect(pocket.commit(repo, "c") == nil)
        }
    }

    @Test func theCommitsOfAPullRequestAreAskedForOncePerPush() async throws {
        try await exercise { phone in
            let archive = Archive()
            let id = PullID(project: repo, number: 1)
            let model = SeriesModel(id, in: phone.launch(archive))
            model.start(head: "a")
            // Asked again while it is on its way.
            model.start(head: "a")
            try await until { model.commits != nil && !model.isLoading }
            #expect(model.commits?.map(\.sha) == ["s1", "s2", "a"])
            model.start(head: "a")
            #expect(!model.isLoading)

            let again = SeriesModel(id, in: phone.launch(archive))
            await archive.disconnect()
            again.start(head: "a")
            try await until { !again.isLoading }
            #expect(again.commits?.count == 3 && again.error == nil)
            // After a push the old ones stay until the new ones are there.
            await archive.disconnect(false)
            await archive.change("b", [:])
            again.start(head: "b")
            #expect(again.commits?.last?.sha == "a")
            try await until { !again.isLoading }
            #expect(again.commits?.last?.sha == "b")
            #expect(await archive.asked == ["series", "series"])
        }
    }

    @Test func whatAPushBroughtIsReadByItself() async throws {
        try await exercise { phone in
            let archive = Archive()
            let id = PullID(project: repo, number: 1)
            @MainActor func read() async throws -> ReviewModel {
                let model = ReviewModel(id, in: phone.launch(archive))
                try await model.settle()
                return model
            }
            #expect(try await read().before == nil)
            await archive.change("b", ["App.swift": "b"])
            let pushed = try await read()
            #expect(pushed.before?.head == "a" && pushed.before?.date != nil)
            // It stays until it was looked at, and another push joins it.
            await archive.change("c", ["App.swift": "c"])
            #expect(try await read().before?.head == "a")

            let pocket = phone.launch(archive)
            let news = DiffModel(.news(id, from: "a", to: "c"), in: pocket)
            await news.refresh()
            #expect(news.content?.files.map(\.file.path) == ["App.swift"] && news.change?.standing == .ahead)
            #expect(pocket.ledger[id]?.before == nil && pocket.ledger[id]?.head == "c")
            // A file that is put away in one place is put away in both.
            let part = file("App.swift", sha: "c")
            news.setViewed(part, true)
            #expect(try await read().isViewed(part))
        }
    }

    // GitHub compares with the place where both parted, which is long ago after a branch was rewritten.
    @Test func aRewrittenBranchShowsTheFilesThatChanged() async throws {
        try await exercise { phone in
            let archive = Archive()
            let id = PullID(project: repo, number: 1)
            try await ReviewModel(id, in: phone.launch(archive)).settle()
            await archive.change("b", ["Other.swift": "b", "New.swift": "a"], standing: .diverged)
            let pocket = phone.launch(archive)
            try await ReviewModel(id, in: pocket).settle()
            let news = DiffModel(.news(id, from: "a", to: "b"), in: pocket)
            await news.refresh()
            #expect(news.content?.files.map(\.file.path) == ["New.swift", "Other.swift"])
            #expect(news.content?.warnings.isEmpty == true && news.change?.standing == .diverged)
            // Without a trace of what was read, all of it is new.
            let unknown = DiffModel(.news(id, from: "z", to: "b"), in: pocket)
            await unknown.refresh()
            #expect(unknown.content?.files.count == 3 && unknown.content?.warnings.count == 1)
        }
    }

    @Test func failedChecksComeFirst() async throws {
        try await exercise { phone in
            let model = ChecksModel(repo, "a", in: phone.launch(Archive()))
            await model.refresh()
            #expect(model.checks?.map(\.result) == [.failed, .failed, .running, .passed, .skipped])
            #expect(model.checks?.first?.name == "5" && model.note == nil && !model.isDenied)
        }
    }

    // Checks are a permission of their own, and whoever reads the code can lack it.
    @Test func checksThatMayNotBeReadAreNoFailure() async throws {
        try await exercise { phone in
            let pocket = phone.launch(Archive())
            let part = ChecksModel(repo, "part", in: pocket)
            await part.refresh()
            #expect(part.checks?.count == 5 && part.note == "More" && !part.isDenied)
            let hidden = ChecksModel(repo, "private", in: pocket)
            await hidden.refresh()
            #expect(hidden.isDenied && hidden.checks == nil && hidden.error == nil && !hidden.isLoading)
        }
    }

    @Test func aPersonIsShownAsFarAsTheAnswersGo() async throws {
        try await exercise { phone in
            let archive = Archive()
            let pocket = phone.launch(archive)
            let model = PersonModel("sam", in: pocket)
            await model.refresh()
            #expect(model.authored.map(\.id.number) == [4] && model.reviewed.map(\.id.number) == [5])
            #expect(model.error == "Gone" && model.person == nil)
            // A list that knew nothing of it can open it at once.
            #expect(pocket.pull(example(4).id) != nil)
        }
    }

    @Test func aPersonIsMetWithWhatTheListsTold() async throws {
        try await exercise { phone in
            let pocket = phone.launch(Archive())
            let model = PersonModel("sam", in: pocket)
            #expect(model.authored.isEmpty && model.avatar == nil)
            let merged = example(7, state: .merged, author: "sam", updated: 3_000_000)
            pocket.meet([
                merged, example(6, author: "sam"), example(8, state: .draft, author: "sam", updated: 2_000_000),
            ])
            // What was merged is no open one, but it has the same face.
            #expect(model.authored.map(\.id.number) == [8, 6])
            let face = URL(string: "https://avatars.githubusercontent.com/u/1")
            pocket.meet([example(7, rev: "b", state: .merged, author: "sam", updated: 4_000_000, avatar: face)])
            #expect(model.avatar == face)
        }
    }

    @Test func aFileTellsWhatIsInItAndWhoWroteIt() async throws {
        try await exercise(Self.login) { phone in
            let archive = Archive()
            await archive.fill(["Sources/App.swift", "a.png"])
            let pocket = phone.launch(archive)
            let model = FileModel(FileModel.Place(project: repo, path: "Sources/App.swift", commit: "c9"), in: pocket)
            model.start()
            try await settle { model.isLoading }
            #expect(model.source?.lines.count == 3 && model.symbols.map(\.name) == ["A", "b"])
            model.ask()
            try await settle { model.isAsking }
            #expect(model.blame(at: 2)?.commit.sha == "c1" && model.blame(at: 3)?.commit.sha == "c2")
            #expect(model.blame(at: 4) == nil && pocket.commit(repo, "c1") != nil)
            #expect(model.url(at: 2).absoluteString.hasSuffix("/sample/project/blob/c9/Sources/App.swift#L2"))

            let picture = FileModel(FileModel.Place(project: repo, path: "a.png"), in: pocket)
            picture.start()
            try await settle { picture.isLoading }
            guard case .bytes(let bytes) = picture.content else { return #expect(Bool(false), "Not read as bytes") }
            #expect(bytes.count == 3 && picture.symbols.isEmpty)
            // It was opened from the newest version, and the link leads to the one that was read.
            #expect(picture.place.commit == nil && picture.url().absoluteString.hasSuffix("/blob/c9/a.png"))
            let asked = await archive.asked.count
            #expect(try await pocket.reading.data(FileModel.Place(project: repo, path: "a.png")).count == 3)
            #expect(await archive.asked.count == asked)
            await #expect(throws: ReaderError.message("This file is not there any more.")) {
                try await pocket.reading.data(FileModel.Place(project: repo, path: "b.png"))
            }
            let gone = FileModel(FileModel.Place(project: repo, path: "b.png"), in: pocket)
            gone.start()
            try await settle { gone.isLoading }
            #expect(gone.content == nil && gone.error == "This file is not there any more.")
        }
        // Without an account nobody tells, so nothing is asked for.
        try await exercise { phone in
            let archive = Archive()
            let place = FileModel.Place(project: repo, path: "App.swift", commit: "c9", sha: "a")
            let model = FileModel(place, in: phone.launch(archive))
            model.ask()
            try await settle { model.isAsking }
            #expect(model.question != nil && model.blame == nil)
            #expect(await archive.asked.isEmpty)
        }
    }

    @Test func insideAProjectFilesAndCodeAreFoundAsWell() async throws {
        try await exercise(Self.login) { phone in
            let archive = Archive()
            await archive.fill(["Sources/Reader.swift", "Tests/ReaderTests.swift"])
            let pocket = phone.launch(archive)
            let tree = TreeModel(repo, in: pocket)
            await tree.refresh()
            let search = SearchModel(
                .project(repo), in: pocket, library: RepositoriesModel(pocket), tree: tree, delay: .zero)
            search.text = "reader:12"
            try await until { !search.files.isEmpty }
            #expect(search.files.map(\.path) == ["Sources/Reader.swift", "Tests/ReaderTests.swift"])
            #expect(search.line == 12 && search.people.isEmpty)
            search.text = "let a"
            try await until { !search.isSearching }
            #expect(search.findings.map(\.path) == ["App.swift"])
            // Where it is declared is what somebody looks for who types a name.
            search.text = "restore"
            try await until { !search.isSearching }
            #expect(search.definitions.map(\.path) == ["Anchor.swift"] && search.findings.map(\.path) == ["Use.swift"])
            search.text = ""
            #expect(search.files.isEmpty && search.findings.isEmpty && search.definitions.isEmpty)

            let everywhere = SearchModel(.everything, in: pocket, library: RepositoriesModel(pocket), delay: .zero)
            pocket.meet([example(1, author: "devin"), example(2, author: "ghost")])
            everywhere.text = "dev"
            #expect(everywhere.people.map(\.login) == ["devin"])
            try await until { !everywhere.isSearching }
            #expect(everywhere.people.map(\.login) == ["devin", "devon", "dev"])
        }
    }
}

@Suite @MainActor struct IssueTests {
    private let id = PullID(project: repo, number: 1)

    // A number in a text does not tell what it belongs to.
    @Test func aNumberCanLeadToAnIssue() async throws {
        try await exercise { phone in
            let tracker = Tracker()
            let pocket = phone.launch(tracker)
            let model = ReviewModel(id, in: pocket)
            try await model.settle()
            #expect(model.preview?.issue == .open && model.error == nil && model.review?.warnings.isEmpty == true)
            #expect(model.review?.files.isEmpty == true && model.review?.discussion.map(\.id) == ["discussion-1"])
            #expect(await tracker.asked == ["pull", "issue"])
            // It is found among what was read, and not among the pull requests.
            #expect(
                pocket.pull(id)?.issue == .open && pocket.recentPulls.map(\.id) == [id] && pocket.knownPulls.isEmpty)
            try await model.settle()
            #expect(await tracker.asked == ["pull", "issue"])

            // What was said before is better than nothing.
            await tracker.fallSilent()
            await model.refresh()
            #expect(await tracker.asked == ["pull", "issue", "issue"])
            #expect(model.review?.discussion.count == 1 && model.review?.warnings == ["Later"])
        }
    }

    @Test func whatIsNeitherStaysMissing() async throws {
        try await exercise { phone in
            let model = ReviewModel(id, in: phone.launch(Nothing()))
            try await model.settle()
            #expect(model.review == nil && model.error == ReaderError.missing.localizedDescription)
        }
    }

    private struct Nothing: Service {
        func viewer() async throws -> String { "reader" }
        func pulls(_ project: Project, page: Int) async throws -> [Pull] { [] }
        func pull(_ id: PullID) async throws -> Pull { throw ReaderError.missing }
        func files(_ id: PullID) async throws -> Batch<ChangedFile> { throw ReaderError.missing }
        func comments(_ id: PullID) async throws -> Batch<ReviewComment> { throw ReaderError.missing }
        func blob(_ project: Project, sha: String) async throws -> Data { throw ReaderError.missing }
    }
}

@Suite @MainActor struct TreeTests {
    private func rows(_ model: TreeModel) -> [String] {
        model.rows.map { String(repeating: "  ", count: $0.depth) + $0.name + ($0.file == nil ? "/ \($0.count)" : "") }
    }

    @Test func foldersOpenInPlaceAndShareARowWhenThereIsNothingElse() async throws {
        try await exercise { phone in
            let archive = Archive()
            await archive.fill([
                "README.md", "Sources/App/Main.swift", "Sources/Core/a/b/One.swift", "Sources/Core/a/b/Two.swift",
                "docs/en/guide/start.md",
            ])
            let pocket = phone.launch(archive)
            let model = TreeModel(repo, in: pocket)
            await model.refresh()
            #expect(rows(model) == ["Sources/ 3", "docs/en/guide/ 1", "README.md"])
            model.toggle("Sources")
            #expect(rows(model).prefix(4) == ["Sources/ 3", "  App/ 1", "  Core/a/b/ 2", "docs/en/guide/ 1"])
            model.reveal("docs/en/guide/start.md")
            model.toggle("Sources")
            #expect(rows(model) == ["Sources/ 3", "docs/en/guide/ 1", "  start.md", "README.md"])
            // What was open inside is still open when its folder is opened again.
            model.toggle("Sources/Core/a/b")
            model.toggle("Sources")
            #expect(rows(model).contains("    Two.swift"))
            model.closeAll()
            #expect(model.rows.count == 3)

            // The list is only asked for again when there is another commit.
            let count = await archive.asked.count
            model.start(newest: "c9")
            try await until { !model.isLoading }
            #expect(await archive.asked.count == count)
            await archive.fill(["README.md"], at: "d1")
            model.start(newest: "d1")
            try await until { !model.isLoading }
            #expect(rows(model) == ["README.md"] && model.tree?.sha == "d1")

            await archive.disconnect()
            let offline = TreeModel(repo, in: phone.launch(archive))
            await offline.refresh()
            #expect(rows(offline) == ["README.md"] && offline.error == nil)
        }
    }

    @Test func theFilesCanComeAfterTheWords() async throws {
        try await exercise { phone in
            let archive = Archive()
            await archive.fill(["Sources/Reader.swift", "Tests/ReaderTests.swift"])
            let pocket = phone.launch(archive)
            let tree = TreeModel(repo, in: pocket)
            let search = SearchModel(
                .project(repo), in: pocket, library: RepositoriesModel(pocket), tree: tree, delay: .zero)
            search.text = "reader"
            #expect(search.files.isEmpty)
            await tree.refresh()
            try await until { search.files.count == 2 }

            // Another branch has others.
            await archive.fill(["Sources/ReaderView.swift"], at: "b1")
            let other = TreeModel(repo, branch: "fix", in: pocket)
            await other.refresh()
            search.tree = other
            try await until { search.files.map(\.path) == ["Sources/ReaderView.swift"] }
        }
    }

    @Test func theFilesThatWereReadComeBackLastFirst() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            _ = await pocket.ready()
            for number in 1...21 { pocket.noteFile("\(number).swift", in: repo) }
            pocket.noteFile("5.swift", in: repo)
            pocket.noteFile("5.swift", in: repo)
            #expect(pocket.recentFiles(in: repo).count == 20 && pocket.recentFiles(in: secondRepo).isEmpty)
            #expect(pocket.recentFiles(in: repo).prefix(3) == ["5.swift", "21.swift", "20.swift"])

            let again = phone.launch()
            _ = await again.ready()
            #expect(again.recentFiles(in: repo) == pocket.recentFiles(in: repo))
            // What a guest has read comes along, and what an account has read stays with it.
            try await again.signIn(token: "ghp_a")
            #expect(again.recentFiles(in: repo).first == "5.swift")
            again.noteFile("own.swift", in: repo)
            try await again.signOut()
            #expect(again.recentFiles(in: repo).first == "5.swift")
        }
    }

    @Test func aFileIsFoundByTheLettersOfItsName() async {
        let finder = Finder(
            [
                "Sources/App/ReaderController.swift", "Sources/App/ReaderScreen.swift", "Sources/Core/Reading.swift",
                "Tests/ReaderTests.swift", "docs/reader.md", "Sources/Core/GitHub+Lists.swift", "package.json",
                "web/src/components/Button/index.tsx", "web/src/components/Card/index.tsx", "README.md",
            ].map { Tree.File(path: $0, sha: "", size: 0) })
        func first(_ text: String) async -> String? { await finder.find(text).first?.path }
        #expect(await first("rc") == "Sources/App/ReaderController.swift")
        #expect(await first("rscr") == "Sources/App/ReaderScreen.swift")
        #expect(await first("reader") == "docs/reader.md")
        #expect(await first("README") == "README.md")
        #expect(await first("button index") == "web/src/components/Button/index.tsx")
        #expect(await first("card/in") == "web/src/components/Card/index.tsx")
        #expect(await first("github+l") == "Sources/Core/GitHub+Lists.swift")
        #expect(await first("tests read") == "Tests/ReaderTests.swift")
        #expect(await finder.find("zzz").isEmpty)
        #expect(await finder.find(" ").isEmpty)
        #expect(await finder.find("reader").count == 4)
        // A few letters may be left out, but not most of them along a whole path.
        #expect(await first("rdrtst") == "Tests/ReaderTests.swift")
        #expect(await first("srccard") == "web/src/components/Card/index.tsx")
        let feed = Finder([Tree.File(path: "Sources/Feed/FeedStore.swift", sha: "", size: 0)])
        #expect(await feed.find("offset").isEmpty)
        #expect(await feed.find("fstr").count == 1)
    }

    @Test func aTreeTakesLittleRoomAndComesBackWhole() throws {
        let tree = Tree(
            sha: "a",
            files: [Tree.File(path: "a/b.c", sha: "1", size: 3), Tree.File(path: "lib", sha: "2", size: nil)],
            isCut: true)
        let copy = try JSONDecoder().decode(Tree.self, from: JSONEncoder().encode(tree))
        #expect(copy.files == tree.files && copy.isCut && copy.sha == "a" && copy.files[0].folder == "a")
        #expect(copy.files[0].name == "b.c" && copy.files[1].folder.isEmpty && copy.files[1].size == nil)
    }
}

@Suite struct SymbolTests {
    private func names(_ path: String, _ text: String) -> [String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return Symbol.all(in: SourceFile(path: path, lines: lines)).map {
            "\($0.line) \(String(repeating: "-", count: $0.depth))\($0.name)"
        }
    }

    @Test func swift() {
        let text = """
            // struct Old {}
            @MainActor @Observable
            public final class Reader<Item>: Base {
                @available(iOS 18, *) private(set) static func open(_ a: Int) {}
                init?(_ a: Int) { func inner() {} }
                func == (a: Self, b: Self) -> Bool { true }
                let type = 1
                enum State { case open }
            }
            extension Reader.State {
            /* func gone() {
               func never() {
            */
                subscript(a: Int) -> Int { 1 }
            }
            """
        #expect(
            names("a.swift", text) == [
                "3 Reader", "4 -open", "5 -init", "6 -==", "8 -State", "10 Reader.State", "14 -subscript",
            ])
    }

    @Test func otherLanguages() {
        #expect(
            names(
                "a.tsx",
                """
                export default function App({ a }: Props) {
                  const handle = () => {}
                export const useIt = (a: string) => {
                export class Store extends Base<A> {
                  private async load(id: string): Promise<void> {
                    if (id) {
                  get size(): number {
                interface Props { a: string }
                type = 3
                describe("it", () => {
                fetch(url)
                """) == ["1 App", "3 useIt", "4 Store", "5 -load", "7 -size", "8 Props"])
        #expect(
            names("a.py", "class A(B):\n    async def b(self):\n        def c(): pass\ndef d():\n  pass\nx = 1")
                == ["1 A", "2 -b", "4 d"])
        #expect(
            names(
                "a.go",
                "package a\nfunc (r *Reader) Read(p []byte) (int, error) {\nfunc New() *Reader {\ntype Reader struct {"
            ) == ["2 Reader.Read", "3 New", "4 Reader"])
        #expect(
            names("a.rs", "pub struct A;\nimpl<T> Show for A {\n    pub(crate) async fn b() {\nmod tests {")
                == ["1 A", "2 impl<T> Show for A", "3 -b", "4 tests"])
        #expect(
            names(
                "a.java",
                "public class A {\n    @Override\n    public static void main(String[] args) {\n        call(a);\n        return b(c);"
            ) == ["1 A", "3 -main"])
        #expect(
            names(
                "a.c",
                "#include <a.h>\nstatic int add(int a, int b) {\n    if (a) {\n    call(a, b);\n}\nint main(void)\n{")
                == ["2 add", "6 main"])
        #expect(names("a.rb", "module A\n  class B < C\n    def d?\n") == ["1 A", "2 -B", "3 --d?"])
        #expect(
            names("a.md", "# One\ntext\n## Two ##\n```\n# no\n```\n#nothing\n### Three") == [
                "1 One", "3 -Two", "8 --Three",
            ])
        #expect(names("a.txt", "class A {").isEmpty)
    }

    @Test func aPlaceThatDeclaresANameIsToldFromOneThatUsesIt() {
        func declares(_ name: String, _ path: String, _ excerpts: String...) -> Bool {
            Finding(path: path, sha: "a", excerpts: excerpts).declares(name)
        }
        #expect(declares("restore", "A.swift", "let a = restore(b)", "  func restore(_ anchor: Anchor) {"))
        #expect(declares("Anchor", "a.ts", "export class Anchor {"))
        #expect(!declares("restore", "A.swift", "  restore(anchor)", "  func restored() {"))
        #expect(!declares("restore", "notes.txt", "func restore()") && !declares("restore", "A.swift"))
    }

    @Test func thePlaceInAFileIsNamedByWhatIsAround() {
        let text = "class A {\n    func b() {\n    }\n    func c() {\n    }\n}\nclass D {\n    func e() {}"
        let symbols = Symbol.all(
            in: SourceFile(path: "a.swift", lines: text.split(separator: "\n").map(String.init)))
        func path(_ line: Int) -> [String] { Symbol.path(to: line, in: symbols).map(\.name) }
        #expect(path(1) == ["A"] && path(3) == ["A", "b"] && path(5) == ["A", "c"])
        #expect(path(7) == ["D"] && path(8) == ["D", "e"])
        #expect(Symbol.path(to: 1, in: []).isEmpty)
    }
}

@Suite struct DestinationTests {
    private func lead(_ path: String) -> Destination? { Destination(URL(string: "https://github.com/\(path)")!) }
    private let sha = String(repeating: "a1", count: 20)

    @Test func addressesLeadToTheirPages() {
        let id = PullID(project: repo, number: 12)
        #expect(lead("sample/project") == .project(repo) && lead("Sample/Project/") == .project(repo))
        #expect(lead("sample/project/pull/12") == .pull(id, comment: nil))
        #expect(lead("sample/project/pull/12/files#diff-abc") == .pull(id, comment: nil))
        #expect(lead("sample/project/issues/12") == .pull(id, comment: nil))
        #expect(lead("sample/project/pull/12#discussion_r345") == .pull(id, comment: "inline-345"))
        #expect(lead("sample/project/pull/12/files#r345") == .pull(id, comment: "inline-345"))
        #expect(lead("sample/project/pull/12#issuecomment-9") == .pull(id, comment: "discussion-9"))
        #expect(lead("sample/project/pull/12#pullrequestreview-9") == .pull(id, comment: "review-9"))
        #expect(lead("sample/project/commit/\(sha)") == .diff(.commit(repo, sha)))
        #expect(lead("sample/project/pull/12/commits/\(sha)") == .diff(.commit(repo, sha)))
        #expect(lead("sample/project/compare/v1...fix/a") == .diff(.range(repo, from: "v1", to: "fix/a")))
        #expect(
            lead("sample/project/blob/main/a%20b/c.swift#L10-L20")
                == .file(FileModel.Place(project: repo, path: "a b/c.swift", commit: "main", line: 10)))
        #expect(lead("sam-rivera") == .person("sam-rivera") && lead("apps/renovate") == .person("renovate[bot]"))
        #expect(lead("orgs/swiftlang") == .person("swiftlang") && lead("sam_corp") == .person("sam_corp"))
    }

    @Test(arguments: [
        "", "settings", "settings/tokens", "notifications", "sample/project/actions", "sample/project/pull/0",
        "sample/project/commit/main", "sample/project/compare/a..b", "sample/project/wiki", "sample/project/releases/1",
        "sample/project/compare/main...someone:fix", "topics/swift",
    ])
    func everythingElseIsForTheBrowser(_ path: String) { #expect(lead(path) == nil) }

    @Test func otherHostsAreForTheBrowser() {
        for text in [
            "https://example.org/a/b", "https://gist.github.com/a/b", "mailto:a@github.com", "ftp://github.com/a/b",
        ] {
            #expect(Destination(URL(string: text)!) == nil)
        }
        #expect(Destination(URL(string: "http://www.github.com/sample/project")!) == .project(repo))
    }

    // As GitHub shortens the addresses in its texts.
    @Test func anAddressIsNamedByWhatItLeadsTo() {
        let id = PullID(project: repo, number: 12)
        #expect(Destination.pull(id, comment: nil).name(in: repo) == "#12")
        #expect(Destination.pull(id, comment: "inline-3").name(in: repo) == "#12 (comment)")
        #expect(Destination.pull(id, comment: nil).name(in: secondRepo) == "sample/project#12")
        #expect(Destination.diff(.commit(repo, sha)).name(in: repo) == "a1a1a1a")
        #expect(Destination.diff(.commit(repo, sha)).name(in: secondRepo) == "sample/project@a1a1a1a")
        #expect(Destination.person("sam").name(in: repo) == nil && Destination.project(repo).name(in: repo) == nil)
    }

    @Test func aFileLeadsBackToItsPage() {
        let place = FileModel.Place(project: repo, path: "a b/c.swift", commit: "main", line: 3)
        #expect(place.url.absoluteString == "https://github.com/sample/project/blob/main/a%20b/c.swift#L3")
        #expect(place.name == "c.swift" && place.folder == "a b" && Destination(place.url) == .file(place))
    }
}

@Suite @MainActor struct ViewedTests {
    @Test func aFileComesBackWhenItChanges() async throws {
        try await exercise { phone in
            let viewed = Viewed(phone.defaults, key: "viewed.test")
            viewed.set(file("a.swift"), in: "one", true)
            let again = Viewed(phone.defaults, key: "viewed.test")
            #expect(again[file("a.swift"), in: "one"] == true && again[file("a.swift", sha: "b"), in: "one"] == nil)
            #expect(again[file("b.swift"), in: "one"] == nil && again[file("a.swift"), in: "two"] == nil)
            again.set(file("a.swift"), in: "one", false)
            #expect(again[file("a.swift"), in: "one"] == false)
            for number in 0...Viewed.limit {
                again.set(
                    file("a.swift"), in: "\(number)", true, now: Date(timeIntervalSinceNow: TimeInterval(number + 1)))
            }
            #expect(again[file("a.swift"), in: "one"] == nil && again[file("a.swift"), in: "0"] == nil)
            #expect(again[file("a.swift"), in: "1"] == true)
        }
    }

    // It was put away on a computer, and can still be taken out again here.
    @Test func whatWasViewedOnGitHubIsPutAwayHereAsWell() async throws {
        try await exercise { phone in
            await phone.api.answer(Headway(threads: ["c": true], viewed: ["App.swift"]))
            let model = ReviewModel(example(1).id, in: phone.launch())
            try await model.settle()
            let first = try #require(model.review?.files.first)
            #expect(model.isViewed(first.file) && first.comments.values.first?.first?.isResolved == true)
            model.setViewed(first.file, false)
            #expect(!model.isViewed(first.file))

            // What was known stays when nobody tells it this time.
            await phone.api.answer(nil as Headway?)
            let pocket = phone.launch()
            let again = ReviewModel(example(1).id, in: pocket)
            await again.refresh()
            #expect(again.review?.viewed == ["App.swift"] && !again.isViewed(first.file))
            #expect(again.review?.files.first?.comments.values.first?.first?.isResolved == true)
        }
    }
}

@Suite @MainActor struct RoundTests {
    private let id = PullID(project: repo, number: 1)

    @Test func everythingIsAskedForAtOnce() async throws {
        try await exercise { phone in
            let model = ReviewModel(id, in: phone.launch())
            try await model.settle()
            #expect(model.review?.files.first?.comments.count == 1)
            #expect(await phone.api.asked == [1, 1, 1])
        }
    }

    // The first answer was written before a push and the others after it.
    @Test func aPushInBetweenIsSettledWithOneMoreQuestion() async throws {
        try await exercise { phone in
            await phone.api.configure("a", drift: true)
            await phone.api.delay(files: .milliseconds(40), comments: .milliseconds(80))
            let model = ReviewModel(id, in: phone.launch())
            try await model.settle()
            #expect(
                model.review?.pull.head == "ax" && model.review?.files.first?.file.sha == "ax" && model.error == nil)
            #expect(model.review?.files.first?.comments.count == 1)
            #expect(await phone.api.asked == [2, 1, 1])
        }
    }

    @Test func commentsOfAnotherVersionAreNeverShown() async throws {
        try await exercise { phone in
            await phone.api.delay(files: .milliseconds(60), comments: .zero)
            await phone.api.configure("a", drift: true)
            let model = ReviewModel(id, in: phone.launch())
            try await model.settle()
            // They came first, for the version before. The ones that are shown were asked for again.
            #expect(model.review?.pull.head == "ax" && model.review?.files.first?.comments.count == 1)
            #expect(await phone.api.commentRequests == 2)
        }
    }

    @Test func aListThatKnowsMoreSavesARound() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            let model = ReviewModel(id, in: pocket)
            try await model.settle()
            await phone.api.configure("b")
            await phone.api.write([note("c"), note("d")], updated: 2_000_000)
            pocket.meet([example(1, rev: "b", updated: 2_000_000)])
            try await model.settle()
            #expect(model.review?.pull.head == "b" && model.review?.files.first?.comments[1]?.count == 2)
            #expect(await phone.api.asked == [2, 2, 2])
        }
    }

    @Test func aKeptReaderKnowsWhatIsNewWhenItIsOpenedAgain() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            let model = pocket.shelf.take(id) { ReviewModel(id, in: pocket) }
            try await model.settle()
            #expect(model.lastVisit == nil)
            #expect(pocket.shelf.take(id) { ReviewModel(id, in: pocket) } === model)
            model.reopen()
            try await model.settle()
            #expect(model.lastVisit != nil)
            try await pocket.signIn(token: "ghp_a")
            #expect(pocket.shelf.take(id) { ReviewModel(id, in: pocket) } !== model)
        }
    }

    // A finger that only rests on a row has read nothing, and asks GitHub for nothing.
    @Test func gettingReadyIsNotReading() async throws {
        try await exercise { phone in
            try await ReviewModel(id, in: phone.launch()).settle()
            let pocket = phone.launch()
            await phone.api.write([note("b")], updated: 2_000_000)
            pocket.meet([example(1, updated: 2_000_000)])
            let asked = await phone.api.asked
            let model = ReviewModel(id, in: pocket)
            model.warm()
            try await until { model.review != nil && !model.isLoading }
            #expect(await phone.api.asked == asked)
            #expect(pocket.ledger.isRead(example(1, updated: 2_000_000)) == false && model.lastVisit == nil)

            try await model.settle()
            #expect(pocket.ledger.isRead(example(1, updated: 2_000_000)) == true)
            #expect(model.lastVisit != nil && model.review?.files.first?.comments.count == 1)
        }
    }

    @Test func whatWasNeverReadHasNothingToGetReady() async throws {
        try await exercise { phone in
            let model = ReviewModel(id, in: phone.launch())
            model.warm()
            try await until { !model.isLoading }
            #expect(model.review == nil && model.error == nil)
            #expect(await phone.api.asked == [0, 0, 0])
        }
    }

    @Test func eachProjectOpensOnTheSideItWasLeft() async throws {
        try await exercise(#"{"name":"reader","token":"ghp_a","scope":"one"}"#) { phone in
            let pocket = phone.launch()
            _ = await pocket.ready()
            #expect(pocket.pane(of: repo) == nil)
            pocket.setPane("commits", of: repo)
            let again = phone.launch()
            _ = await again.ready()
            #expect(again.pane(of: repo) == "commits" && again.pane(of: Project("a/other")!) == nil)
            try await again.signOut()
            #expect(again.pane(of: repo) == nil)
        }
    }

    @Test func aShelfHoldsWhatWasUsedLast() {
        let shelf = Shelf(limit: 2)
        final class Item {}
        let one = shelf.take("1") { Item() }
        _ = shelf.take("2") { Item() }
        #expect(shelf.take("1") { Item() } === one)
        _ = shelf.take("3") { Item() }
        #expect(shelf.take("1") { Item() } === one)
        let two = shelf.take("2") { Item() }
        #expect(shelf.take("2") { Item() } === two && shelf.take("1") { Item() } === one)
    }
}
