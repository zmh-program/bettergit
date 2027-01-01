import Foundation
import Observation

// A screen loads one thing at a time, for the account it was opened with. What arrives after something newer was asked
// for, after the screen was left or after the account changed has no place any more.
@MainActor @Observable
final class Loader {
    struct Turn {
        let reader: Reading
        fileprivate let stamp: UUID
        fileprivate let renewals: Int
    }

    private(set) var isLoading = false {
        didSet {
            guard goesFirst, isLoading != oldValue else { return }
            if isLoading { pocket.downloads.hold() } else { pocket.downloads.release() }
        }
    }
    private(set) var error: String?

    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let session: UUID
    // Somebody waits for it, so nothing is downloaded for later at the same time.
    @ObservationIgnored private let goesFirst: Bool
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var stamp = UUID()

    init(_ pocket: Pocket, goesFirst: Bool = false) {
        (self.pocket, session, self.goesFirst) = (pocket, pocket.session, goesFirst)
    }

    // The account it worked for is gone. What it holds must not reach the next one.
    var hasEnded: Bool { session != pocket.session }

    func begin(hasContent: @escaping @autoclosure () -> Bool, _ work: @escaping (Turn) async throws -> Void) {
        guard !hasEnded else { return stop() }
        job?.cancel()
        stamp = UUID()
        error = nil
        isLoading = true
        job = Task { [stamp] in
            defer { if self.stamp == stamp { isLoading = false } }
            guard await pocket.ready() else {
                if self.stamp == stamp { error = pocket.trouble }
                return
            }
            while true {
                let turn = Turn(reader: pocket.reading, stamp: stamp, renewals: pocket.renewals)
                do {
                    try check(turn)
                    return try await work(turn)
                } catch ReaderError.rejected where turn.renewals != pocket.renewals {
                    // The refusal is about a token that was replaced in the meantime.
                    continue
                } catch {
                    guard isCurrent(turn), !(error is CancellationError) else { return }
                    self.error = pocket.explain(error, hasContent: hasContent())
                    return
                }
            }
        }
    }

    // Belongs after every wait, before anything is shown or kept.
    func check(_ turn: Turn) throws {
        guard isCurrent(turn) else { throw CancellationError() }
    }

    private func isCurrent(_ turn: Turn) -> Bool {
        turn.stamp == stamp && !hasEnded && !Task.isCancelled
    }

    // Nobody waits for it any more. What is there already stays.
    func stop() {
        job?.cancel()
        stamp = UUID()
        isLoading = false
    }

    func reset() {
        stop()
        error = nil
    }

    func finish() async { await job?.value }
}
