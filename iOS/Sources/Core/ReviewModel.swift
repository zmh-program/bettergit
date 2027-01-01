import Foundation
import Observation

// One pull request as one reader has it open. Two tabs can each hold their own.
@MainActor @Observable
final class ReviewModel {
    let id: PullID
    private(set) var preview: Pull?
    private(set) var review: Review?
    private(set) var focusPath: String?
    private(set) var focusLine: Int?
    // Up to when everything was read the last time. What was written since then is new.
    private(set) var lastVisit: Date?
    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }

    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader
    @ObservationIgnored private var edition: Edition?
    @ObservationIgnored private var isVisited = false

    init(_ id: PullID, in pocket: Pocket) {
        (self.id, self.pocket, loader) = (id, pocket, Loader(pocket, goesFirst: true))
        preview = pocket.pull(id)
    }

    func start() { begin() }

    func stop() { loader.stop() }

    // Back in front after a while, or after something went wrong.
    func resume(now: Date = .now) {
        let age = now.timeIntervalSince(edition?.fetchedAt ?? .distantPast)
        if !isLoading, error != nil || age > 300 { begin() }
    }

    func refresh() async {
        begin(force: true)
        await loader.finish()
    }

    private func begin(force: Bool = false) {
        loader.begin(hasContent: self.review != nil) { [self] turn in
            visit()
            let reader = turn.reader
            async let first = reader.service.pull(id)
            if review == nil, let saved = await reader.cached(id) {
                let result = try await reader.render(saved)
                try loader.check(turn)
                present(result, edition: saved)
            }
            let metadata = try await first
            try loader.check(turn)
            if review == nil { preview = metadata }
            if !force, edition?.matches(metadata) == true {
                pocket.answered()
                return
            }
            let next = try await reader.fetch(id, previous: edition, metadata: metadata) { [self] early in
                await displayEarly(early, turn)
            }
            let result = try await reader.render(next)
            try loader.check(turn)
            pocket.answered()
            present(result, edition: next)
            try await reader.disk.saveReview(next, scope: reader.scope)
        }
    }

    private func displayEarly(_ result: Review, _ turn: Loader.Turn) {
        guard (try? loader.check(turn)) != nil else { return }
        present(result, edition: nil)
    }

    private func visit() {
        guard !isVisited else { return }
        isVisited = true
        lastVisit = pocket.ledger[id]?.read
        preview = preview ?? pocket.pull(id)
    }

    private func present(_ result: Review, edition: Edition?) {
        if review?.pull.revision != result.pull.revision {
            let saved = pocket.position(in: id)
            let matches = saved?.revision == result.pull.revision
            focusPath = matches ? saved?.file : nil
            focusLine = matches ? saved?.line : nil
        }
        preview = result.pull
        self.edition = edition
        review = result
        note(result, edition)
    }

    // Only what was on the page was read. Comments that are still on their way were not.
    private func note(_ result: Review, _ edition: Edition?) {
        let before = pocket.pull(id)
        let pull = edition?.listed ?? result.pull
        pocket.ledger.open(id)
        pocket.noteOpened(pull)
        guard let edition, var count = pull.commentCount else { return pocket.ledger.see(pull) }
        // One that a list counts and that can't be read anywhere would be new forever. The number of an older state
        // says nothing, as what was deleted since then would hide the next one.
        if let before, before.updated == pull.updated { count = max(count, before.commentCount ?? 0) }
        pocket.ledger.see(pull, comments: count, asOf: edition.fetchedAt)
    }

    func isNew(_ comment: ReviewComment) -> Bool {
        guard let lastVisit, comment.date > lastVisit else { return false }
        return comment.author != pocket.account?.name
    }

    func source(_ file: ChangedFile) async throws -> SourceFile {
        guard !loader.hasEnded else { throw CancellationError() }
        guard let current = review?.files.first(where: { $0.file.path.utf8.elementsEqual(file.path.utf8) }),
            current.file.sha == file.sha
        else { throw ReaderError.changed }
        let revision = review?.pull.revision
        pocket.downloads.hold()
        defer { pocket.downloads.release() }
        let result = try await pocket.reading.source(id.project, file: file)
        guard revision == review?.pull.revision, !loader.hasEnded else { throw CancellationError() }
        return result
    }

    func remember(file: String, line: Int?) {
        guard let pull = review?.pull, !loader.hasEnded else { return }
        pocket.remember(pull, file: file, line: line)
    }
}
