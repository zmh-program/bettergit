import CryptoKit
import Foundation

package enum InsightLanguage: String, CaseIterable, Codable, Sendable {
    case original = "Original language"
    case simplifiedChinese = "Simplified Chinese"
    case traditionalChinese = "Traditional Chinese"
    case english = "English"
    case japanese = "Japanese"
    case korean = "Korean"
    case spanish = "Spanish"
    case french = "French"
    case german = "German"
    case portuguese = "Portuguese"
}

package struct InsightRequest: Sendable, Codable {
    package var profile = AgentProfile()
    package enum Action: String, Codable, Sendable { case review, explain, translate }

    package let action: Action
    package let language: InsightLanguage
    package let repository: String
    package let title: String
    package let pull: PullRequest?
    package let changes: ChangeSet?
    package let path: String?
    package let text: String?

    package init(
        _ action: Action, language: InsightLanguage = .simplifiedChinese, repository: String, title: String = "",
        pull: PullRequest? = nil, changes: ChangeSet? = nil, path: String? = nil, text: String? = nil
    ) {
        self.action = action
        self.language = language
        self.repository = repository
        self.title = title
        self.pull = pull
        self.changes = changes
        self.path = path
        self.text = text
    }
}

package struct Insight: Sendable, Equatable, Codable {
    package struct Note: Sendable, Equatable, Codable {
        package let path: String
        package let tier: Int
        package let comment: String
        package let segments: [ReviewSegment]

        package init(path: String, tier: Int, comment: String, segments: [ReviewSegment] = []) {
            self.path = path
            self.tier = tier
            self.comment = comment
            self.segments = segments
        }
    }

    package struct Usage: Codable, Sendable, Equatable {
        package let model: String
        package let input, hit, output: Int
    }

    package var usage: Usage?
    package var agent: ReviewAgent?
    package let translation: String?
    package let summary: String
    package let notes: [Note]
    package let sampledFiles: Int
    package let totalFiles: Int
    package let partial: Bool

    package init(
        summary: String, translation: String? = nil, notes: [Note] = [], sampledFiles: Int = 0, totalFiles: Int = 0,
        partial: Bool = false
    ) {
        self.summary = summary
        self.translation = translation
        self.notes = notes
        self.sampledFiles = sampledFiles
        self.totalFiles = totalFiles
        self.partial = partial
    }
}

extension Reader {
    package func cachedInsight(_ request: InsightRequest) -> Insight? {
        let account = scope
        guard let key = try? request.key(account: account) else { return nil }
        if let existing: Insight = store.get(key) { return existing }
        // Reuse a verified guide made before PR keys were shared across clones.
        guard let pull = request.sharedPull,
            let old = try? request.key(account: account, clone: Repository(path: request.repository, slug: pull.slug)),
            let legacy: Insight = store.get(old)
        else { return nil }
        store.put(key, legacy)
        return legacy
    }

    package func insight(_ request: InsightRequest, refresh: Bool = false) async throws -> Insight {
        try await insight(request, refresh: refresh, ask: nil)
    }

    func insight(
        _ request: InsightRequest, refresh: Bool, ask: (@Sendable (String) async throws -> String)?
    ) async throws -> Insight {
        try Task.checkCancellation()
        let account = scope
        let key = try request.key(account: account)
        if !refresh, let result = cachedInsight(request) { return result }
        let result = try await analyses.value(key) {
            if let ask { return try await InsightAnalysis.run(request, ask: ask) }
            return try await ToolReview.run(request)
        }
        try Task.checkCancellation()
        guard scope == account else { throw CancellationError() }
        guard store.put(key, result) else { throw ReaderError("Could not save this answer.") }
        if request.action == .review, let external = try? request.external().key(account: account) {
            store.put("present/" + external, false)
        }
        return result
    }
}

extension InsightRequest {
    fileprivate var sharedPull: PullRequest? {
        guard action == .review, let pull, let changes, !changes.working, changes.head == pull.head,
            path == nil, text == nil
        else { return nil }
        return pull
    }

    func key(account: String, clone: Repository? = nil) throws -> String {
        let shared = clone == nil ? sharedPull : nil
        let location = shared.map { "github.com/" + $0.slug.lowercased() } ?? clone?.path ?? repository
        let previousID = clone?.slug.flatMap { slug in pull.map { "\(slug)#\($0.number)" } }
        var values: [String?] = [
            account, location, action.rawValue, language.rawValue, title, path, text, changes?.base, changes?.head,
            shared?.id.lowercased() ?? previousID ?? pull?.id, pull?.title, pull?.body, pull?.head, pull?.base,
            pull?.state,
        ]
        // Preserve existing Flash snapshots and automatic warmups byte-for-byte.
        if profile != AgentProfile() {
            values += [profile.agent.rawValue, profile.model, profile.effort, profile.instructions]
        }
        let bytes = try JSONEncoder().encode(values)
        let prefix = action == .review ? "insights/v2/" : "insights/v1/"
        return prefix + Data(SHA256.hash(data: bytes)).base64EncodedString()
    }
}
