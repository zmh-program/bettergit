import Foundation

struct Batch<Item: Codable & Sendable>: Codable, Sendable {
    let items: [Item]
    let warnings: [String]
}

protocol Service: Sendable {
    func viewer() async throws -> String
    func pulls(_ project: Project, page: Int) async throws -> [Pull]
    func pull(_ id: PullID) async throws -> Pull
    func files(_ id: PullID) async throws -> Batch<ChangedFile>
    func comments(_ id: PullID) async throws -> Batch<ReviewComment>
    func comments(_ id: PullID, recovering previous: [ReviewComment]) async throws -> Batch<ReviewComment>
    func blob(_ project: Project, sha: String) async throws -> Data
}

extension Service {
    func comments(_ id: PullID, recovering previous: [ReviewComment]) async throws -> Batch<ReviewComment> {
        try await comments(id)
    }
}
