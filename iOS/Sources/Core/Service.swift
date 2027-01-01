import Foundation

struct Batch<Item: Codable & Sendable>: Codable, Sendable {
    let items: [Item]
    let warnings: [String]
    // The newest commit it was read at, if it tells that.
    var head: String?
}

struct Page<Item: Sendable>: Sendable {
    let items: [Item]
    // Where the next page begins, if there is one.
    var next: String?
}

struct Profile: Equatable, Sendable {
    let login: String
    var name: String?
    var avatar: URL?
    // GitHub does not document the header this comes from, so it can be missing.
    var expires: Date?
}

// How far a review has come, which GitHub only tells an account.
struct Headway: Codable, Equatable, Sendable {
    // Whether a thread is settled, by its first comment.
    var threads: [String: Bool] = [:]
    // The files that were marked as viewed.
    var viewed: [String] = []
}

protocol Service: Sendable {
    func viewer() async throws -> String
    func profile() async throws -> Profile
    func inbox(_ projects: [Project], closedSince: Date) async throws -> Feed
    func repositories(page: Int) async throws -> Page<Repository>
    func repositories(matching text: String) async throws -> [Repository]
    func pulls(matching text: String, in projects: [Project]) async throws -> [Pull]
    func pulls(matching text: String, only project: Project) async throws -> [Pull]
    func pulls(_ project: Project, page: Int) async throws -> [Pull]
    func pulls(_ project: Project, _ filter: PullFilter, after cursor: String?) async throws -> Page<Pull>
    func pull(_ id: PullID) async throws -> Pull
    func issue(_ id: PullID) async throws -> Edition
    func files(_ id: PullID) async throws -> Batch<ChangedFile>
    func comments(_ id: PullID) async throws -> Batch<ReviewComment>
    func comments(_ id: PullID, recovering previous: [ReviewComment]) async throws -> Batch<ReviewComment>
    func blob(_ project: Project, sha: String) async throws -> Data
    func headway(_ id: PullID) async throws -> Headway
    func history(_ project: Project, of branch: String?, path: String?, after cursor: String?) async throws -> Log
    func commits(_ id: PullID) async throws -> Batch<Commit>
    func commit(_ project: Project, _ sha: String) async throws -> Change
    func compare(_ project: Project, _ base: String, _ head: String) async throws -> Change
    func tree(_ project: Project, at commit: String?) async throws -> Tree
    func branches(_ project: Project) async throws -> [String]
    func code(matching text: String, in project: Project) async throws -> [Finding]
    func blame(_ path: String, in project: Project, at commit: String) async throws -> [Blame]
    // Warns when there can be more than this sign-in may read.
    func checks(_ project: Project, _ sha: String) async throws -> Batch<Check>
    func person(_ login: String) async throws -> Person
    func people(matching text: String) async throws -> [Person]
    func work(of login: String) async throws -> Work
    // An app by its name in addresses. Only public ones are found that way.
    func app(_ slug: String) async throws -> Registration
    // Whether the app of this sign-in was given any repositories.
    func isInstalled() async throws -> Bool
}

extension Service {
    func profile() async throws -> Profile { Profile(login: try await viewer()) }

    func inbox(_ projects: [Project], closedSince: Date) async throws -> Feed { Feed() }

    func issue(_ id: PullID) async throws -> Edition { throw ReaderError.missing }

    func headway(_ id: PullID) async throws -> Headway { Headway() }

    func history(
        _ project: Project, of branch: String?, path: String?, after cursor: String?
    ) async throws -> Log { Log(commits: []) }

    func commits(_ id: PullID) async throws -> Batch<Commit> { Batch(items: [], warnings: []) }

    func commit(_ project: Project, _ sha: String) async throws -> Change { throw ReaderError.offline }

    func compare(_ project: Project, _ base: String, _ head: String) async throws -> Change {
        throw ReaderError.offline
    }

    func tree(_ project: Project, at commit: String?) async throws -> Tree { throw ReaderError.offline }

    func branches(_ project: Project) async throws -> [String] { [] }

    func code(matching text: String, in project: Project) async throws -> [Finding] { [] }

    func blame(_ path: String, in project: Project, at commit: String) async throws -> [Blame] { [] }

    func checks(_ project: Project, _ sha: String) async throws -> Batch<Check> { Batch(items: [], warnings: []) }

    func person(_ login: String) async throws -> Person { Person(login: login) }

    func people(matching text: String) async throws -> [Person] { [] }

    func work(of login: String) async throws -> Work { Work() }

    func app(_ slug: String) async throws -> Registration { throw ReaderError.missing }

    func isInstalled() async throws -> Bool { true }

    func repositories(page: Int) async throws -> Page<Repository> { Page(items: []) }

    func repositories(matching text: String) async throws -> [Repository] { [] }

    func pulls(matching text: String, in projects: [Project]) async throws -> [Pull] { [] }

    func pulls(matching text: String, only project: Project) async throws -> [Pull] { [] }

    func pulls(_ project: Project, _ filter: PullFilter, after cursor: String?) async throws -> Page<Pull> {
        let page = cursor.flatMap { Int($0) } ?? 1
        let pulls = try await pulls(project, page: page)
        return Page(
            items: pulls.filter { filter.includes($0.state) }, next: pulls.count == 30 ? String(page + 1) : nil)
    }

    func comments(_ id: PullID, recovering previous: [ReviewComment]) async throws -> Batch<ReviewComment> {
        try await comments(id)
    }
}
