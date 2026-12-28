import Foundation

package actor Reader {
    package static let shared = Reader()

    var batches = [String: Batch]()
    var sets: [String: ChangeSet] = [:]
    let documents = NSCache<NSString, CachedDocument>()
    let store: Store
    let previews = SharedReads<PreviewFile>(capacity: 32, bytes: 48 * 1024 * 1024) {
        $0.data.count + ($0.text?.utf8.count ?? 0)
    }
    let portraits = SharedReads<Data>()
    let analyses = SharedReads<Insight>()
    let folder: URL
    init(
        root: URL = URL.applicationSupportDirectory.appendingPathComponent("bettergit"),
        folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("projects")
    ) {
        self.store = Store(root: root)
        documents.totalCostLimit = 64 * 1024 * 1024
        self.folder = folder
    }

    private var cursors: [String: [Int: String]] = [:]
    private let conversations = SharedReads<Discussion>()
    private let lists = SharedReads<[PullRequest]>()
    var scope: String {
        let config =
            ProcessInfo.processInfo.environment["GH_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/gh")
        let file = config.appendingPathComponent("hosts.yml")
        let stamp = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return String(stamp?.timeIntervalSince1970 ?? 0)
    }

    package func cachedPulls(_ repo: Repository) -> [PullRequest] {
        guard let slug = repo.slug else { return [] }
        return store.get("list/\(scope)/\(slug)") ?? []
    }

    private func save(_ entries: [PullRequest], repo: Repository, open: Bool = false, complete: Bool = false) {
        guard let slug = repo.slug else { return }
        var existing = cachedPulls(repo)
        if complete { existing.removeAll { !open || $0.state == "OPEN" } }
        let merged = Dictionary(
            (existing + entries).map { ($0.number, $0) },
            uniquingKeysWith: { first, second in
                first.updated > second.updated ? first : second
            })
        let sorted = merged.values.sorted { $0.updated == $1.updated ? $0.number > $1.number : $0.updated > $1.updated }
        store.put("list/\(scope)/\(slug)", Array(sorted.prefix(500)))
    }

    package func pulls(_ repo: Repository, page: Int = 1, openOnly: Bool = false) async throws -> [PullRequest] {
        guard let slug = repo.slug, page > 0 else { return [] }
        let account = scope
        let key = "\(account)/\(slug)/\(openOnly)"
        return try await lists.value(key + "/\(page)") {
            try await self.loadList(repo, slug: slug, page: page, openOnly: openOnly, key: key, account: account)
        }
    }

    private func loadList(_ repo: Repository, slug: String, page: Int, openOnly: Bool, key: String, account: String)
        async throws -> [PullRequest]
    {
        var pages = page == 1 ? [:] : (cursors[key] ?? [:])
        var current = pages.keys.filter { $0 <= page }.max() ?? 1
        while true {
            let (items, next) = try await GitHub.pulls(slug, open: openOnly, cursor: pages[current])
            try Task.checkCancellation()
            guard account == scope else { throw CancellationError() }
            if let next { pages[current + 1] = next }
            cursors[key] = pages
            save(items, repo: repo, open: openOnly, complete: next == nil && current == 1)
            if current == page { return items }
            guard next != nil else { return [] }
            current += 1
        }
    }

    package func pull(_ repo: Repository, number: Int) async throws -> PullRequest {
        guard let slug = repo.slug, number > 0 else { throw GitHub.unavailable }
        let account = scope
        let result: PullRequest
        do {
            result = try await GitHub.fetch(slug, number).0.model(slug)
        } catch {
            try Task.checkCancellation()
            guard account == scope, let saved = cachedPulls(repo).first(where: { $0.number == number }) else {
                throw error
            }
            return saved
        }
        try Task.checkCancellation()
        guard account == scope else { throw CancellationError() }
        save([result], repo: repo)
        return result
    }

    package func cachedDiscussion(_ pr: PullRequest) -> Discussion? {
        store.get("discussion/\(scope)/\(pr.id)/\(pr.head)")
    }
    package func discussion(_ pr: PullRequest) async throws -> Discussion {
        let account = scope
        let key = "discussion/\(account)/\(pr.id)/\(pr.head)"
        let discussion = try await conversations.value(key) { try await GitHub.discussion(pr) }
        try Task.checkCancellation()
        guard account == scope else { throw CancellationError() }
        guard discussion.head == pr.head else {
            throw ReaderError("New commits arrived. Refresh this pull request to view current comments.")
        }
        if !discussion.incomplete || cachedDiscussion(pr) == nil { store.put(key, discussion) }
        return discussion
    }

    package func reviewedSHA(_ pr: PullRequest) -> String? {
        store.get("keep/review/\(scope)/\(pr.id)")
    }

    package func markReviewed(_ pr: PullRequest) {
        store.put("keep/review/\(scope)/\(pr.id)", pr.head)
    }
}
