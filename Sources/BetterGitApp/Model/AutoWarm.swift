import BetterGitCore
import Foundation
import Observation

struct WarmRevision: Hashable {
    let slug: String
    let number: Int
    let language: InsightLanguage
    let base, head, title, body, state: String

    init(_ pull: PullRequest, _ language: InsightLanguage) {
        slug = pull.slug.lowercased()
        number = pull.number
        self.language = language
        base = pull.base
        head = pull.head
        title = pull.title
        body = pull.body
        state = pull.state
    }
}

@MainActor @Observable
final class AutoWarm {
    struct Source: Sendable {
        static let production = Source { repo, pull, language, clones in
            try await Reader.shared.autoWarm(repo, pull: pull, language: language, clones: clones)
        }

        var interval: Duration?
        let generate: @Sendable (Repository, PullRequest, InsightLanguage, [Repository]) async throws -> WarmSnapshot
    }

    private(set) var status = "Waiting for updates"
    @ObservationIgnored private let source: Source
    @ObservationIgnored private let backend: any Backend
    @ObservationIgnored private let insights: Insights
    @ObservationIgnored private let activeClones: @MainActor () -> [Repository]
    @ObservationIgnored private(set) var project: Repository?
    @ObservationIgnored private var lookback: TimeInterval = 0
    @ObservationIgnored private var interval: Duration = .zero
    @ObservationIgnored private var language = InsightLanguage.simplifiedChinese
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var current: Int?
    @ObservationIgnored private var latest: [Int: PullRequest] = [:]
    @ObservationIgnored private var queue = [PullRequest]()
    @ObservationIgnored private var failures = Set<Int>()

    init(
        source: Source, backend: any Backend, insights: Insights, activeClones: @escaping @MainActor () -> [Repository]
    ) {
        self.activeClones = activeClones
        self.source = source
        self.backend = backend
        self.insights = insights
    }

    func stop() {
        poll?.cancel()
        poll = nil
        job?.cancel()
        job = nil
        current = nil
        latest.removeAll()
        queue.removeAll()
        failures.removeAll()
        project = nil
        status = "Waiting for updates"
    }

    func update(
        _ repo: Repository, language: InsightLanguage, config: WarmConfiguration,
        refreshOpen: @escaping @MainActor () async -> Void
    ) {
        let span = TimeInterval(config.lookbackDays) * 86_400
        let delay = source.interval ?? .seconds(config.pollSeconds)
        guard project != repo || self.language != language || lookback != span || interval != delay else { return }
        stop()
        lookback = span
        interval = delay
        project = repo
        self.language = language
        status = "Checking pull requests"
        poll = Task(priority: .utility) { [weak self, backend] in
            var watermark: Date?
            while !Task.isCancelled, self != nil {
                do {
                    let cutoff = max(Date.now.addingTimeInterval(-span), watermark ?? .distantPast)
                    var newest: Date?
                    var page = 1
                    while true {
                        let items = try await backend.pulls(repo, page: page, openOnly: false)
                        try Task.checkCancellation()
                        if page == 1 { newest = items.first?.updated }
                        self?.offer(items, for: repo)
                        guard items.count == 50, let last = items.last, last.updated >= cutoff else { break }
                        page += 1
                    }
                    watermark = newest
                    self?.showStatus()
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.status = Trouble(error.localizedDescription).isOffline ? "Offline" : "Could not refresh"
                }
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled, self != nil else { return }
                await refreshOpen()
            }
        }
    }

    func offer(_ items: [PullRequest], for repo: Repository) {
        guard project == repo, !Task.isCancelled else { return }
        let cutoff = Date.now.addingTimeInterval(-lookback)
        for pull in items where pull.slug == repo.slug && pull.updated >= cutoff && pull.number > 0 {
            let number = pull.number
            if let previous = latest[number] {
                guard previous.updated <= pull.updated else { continue }
                if WarmRevision(previous, language) == WarmRevision(pull, language) {
                    latest[number] = pull
                    continue
                }
            }
            latest[number] = pull
            if current == number {
                job?.cancel()
                job = nil
                current = nil
            }
            failures.remove(number)
            queue.removeAll { $0.number == number }
            queue.append(pull)
        }
        queue.sort { $0.updated > $1.updated }
        next()
    }

    private func next() {
        guard current == nil, let repo = project else { return }
        guard !queue.isEmpty else { return showStatus() }
        let pull = queue.removeFirst()
        current = pull.number
        showStatus()
        job = Task(priority: .utility) { [weak self, language, source] in
            do {
                try Task.checkCancellation()
                guard let clones = self?.activeClones(), clones.contains(repo) else { throw CancellationError() }
                try Task.checkCancellation()
                let result = try await source.generate(repo, pull, language, clones)
                try Task.checkCancellation()
                guard result.slug == pull.slug, result.number == pull.number, result.language == language,
                    result.head == pull.head, result.base == pull.base
                else { throw CocoaError(.fileReadCorruptFile) }
                self?.insights.deliver(result.snapshot, for: WarmRevision(pull, language))
            } catch {
                guard !Task.isCancelled else { return }
                if Trouble(error.localizedDescription).isOffline || error is CancellationError {
                    self?.latest[pull.number] = nil
                } else {
                    self?.failures.insert(pull.number)
                }
            }
            self?.current = nil
            self?.job = nil
            self?.next()
        }
    }

    private func showStatus() {
        if let current {
            status = "Preparing #\(current)"
        } else if !failures.isEmpty {
            status = "\(failures.count) unavailable"
        } else {
            status = "Up to date"
        }
    }
}
