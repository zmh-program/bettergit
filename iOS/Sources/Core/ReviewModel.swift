import Foundation
import Observation

// What a reader needs, whether it shows a pull request or some commits.
@MainActor
protocol Readable: AnyObject, Observable {
    var project: Project { get }
    var content: Manuscript? { get }
    var isLoading: Bool { get }
    var error: String? { get }
    // Where it was left, as it is known right now. A page that opens a second time starts where the first one ended.
    var focusPath: String? { get }
    var focusLine: Int? { get }
    var focusStep: Int? { get }
    var focusTalk: String? { get }
    var focusPart: Double? { get }
    // Gets ready what is saved, while a finger still rests on what leads here.
    func warm()
    func start()
    func stop()
    // It was kept since it was read the last time, and is opened again.
    func reopen()
    func resume(now: Date)
    func refresh() async
    func source(_ file: ChangedFile) async throws -> SourceFile
    func remember(file: String, line: Int?, step: Int?, talk: String?, part: Double?)
    func isNew(_ comment: ReviewComment) -> Bool
    func isViewed(_ file: ChangedFile) -> Bool
    func setViewed(_ file: ChangedFile, _ isViewed: Bool)
}

extension Readable {
    func remember(file: String, line: Int?) { remember(file: file, line: line, step: nil, talk: nil, part: nil) }
}

// One pull request as one reader has it open.
@MainActor @Observable
final class ReviewModel: Readable {
    let id: PullID
    // What is known about it, also before the rest is there. It is what the review is about, with what only lists tell.
    private(set) var preview: Pull?
    private(set) var review: Review?
    // Up to when everything was read the last time. What was written since then is new.
    private(set) var lastVisit: Date?
    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }
    var project: Project { id.project }
    var content: Manuscript? { review?.content }

    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader
    @ObservationIgnored private var edition: Edition?
    @ObservationIgnored private var isVisited = false

    init(_ id: PullID, in pocket: Pocket) {
        (self.id, self.pocket, loader) = (id, pocket, Loader(pocket, goesFirst: true))
        preview = pocket.pull(id)
    }

    // It only counts as read once it is opened.
    func warm() {
        guard review == nil, !isLoading else { return }
        loader.begin(hasContent: true) { [self] turn in
            guard let saved = await turn.reader.cached(id) else { return }
            let result = try await turn.reader.render(saved)
            try loader.check(turn)
            present(result, edition: saved)
        }
    }

    func start() { begin() }

    func stop() { loader.stop() }

    func reopen() {
        stop()
        isVisited = false
    }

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
            if review == nil, let saved = await reader.cached(id) {
                let result = try await reader.render(saved)
                try loader.check(turn)
                present(result, edition: saved)
            }
            let next = try await reader.fetch(id, previous: edition, listed: pocket.pull(id), isForced: force) {
                await self.take($0, turn)
            }
            try loader.check(turn)
            pocket.answered()
            guard let next else { return }
            let result = try await reader.render(next)
            try loader.check(turn)
            present(result, edition: next)
            try await reader.disk.saveReview(next, scope: reader.scope)
            try await reader.keepFiles(of: next)
        }
    }

    private func take(_ news: Reading.News, _ turn: Loader.Turn) {
        guard (try? loader.check(turn)) != nil else { return }
        switch news {
        case .pull(let pull): if review == nil { preview = pull.completed(by: preview) }
        case .review(let early): present(early, edition: nil)
        }
    }

    private func visit() {
        guard !isVisited else { return }
        isVisited = true
        lastVisit = pocket.ledger[id]?.read
        preview = preview ?? pocket.pull(id)
        if let review { note(review, edition) }
    }

    // A place in another version says nothing about this one.
    private var left: Pocket.Position? {
        guard let pull = review?.pull, let saved = pocket.position(in: id), saved.revision == pull.revision else {
            return nil
        }
        return saved
    }

    var focusPath: String? { left?.file }
    var focusLine: Int? { left?.line }
    var focusStep: Int? { left?.step }
    var focusTalk: String? { left?.talk }
    var focusPart: Double? { left?.part }

    private func present(_ result: Review, edition: Edition?) {
        preview = result.pull.completed(by: preview)
        self.edition = edition
        review = result
        if isVisited { note(result, edition) }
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

    // The version that was read before the last push, until what came with it was looked at.
    var before: Ledger.Visit? { pocket.ledger[id]?.before(preview?.head ?? "") }

    func isViewed(_ file: ChangedFile) -> Bool {
        pocket.viewed[file, in: id.id] ?? review?.viewed.contains(file.path) ?? false
    }

    func setViewed(_ file: ChangedFile, _ isViewed: Bool) {
        guard !loader.hasEnded else { return }
        pocket.viewed.set(file, in: id.id, isViewed)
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

    func remember(file: String, line: Int?, step: Int?, talk: String?, part: Double?) {
        guard let pull = review?.pull, !loader.hasEnded else { return }
        pocket.remember(id.id, revision: pull.revision, file: file, line: line, step: step, talk: talk, part: part)
    }
}
