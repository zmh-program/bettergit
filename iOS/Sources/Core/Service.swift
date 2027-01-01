import Foundation

struct Batch<Item: Codable & Sendable>: Codable, Sendable {
    let items: [Item]
    let warnings: [String]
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
    func files(_ id: PullID) async throws -> Batch<ChangedFile>
    func comments(_ id: PullID) async throws -> Batch<ReviewComment>
    func comments(_ id: PullID, recovering previous: [ReviewComment]) async throws -> Batch<ReviewComment>
    func blob(_ project: Project, sha: String) async throws -> Data
}

extension Service {
    func profile() async throws -> Profile { Profile(login: try await viewer()) }

    func inbox(_ projects: [Project], closedSince: Date) async throws -> Feed { Feed() }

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
