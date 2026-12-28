import Foundation
import Network
import Observation

// What stands between the reader and fresh data.
struct Trouble: Equatable {
    let failure: String

    init(_ failure: String) { self.failure = failure }

    var isOffline: Bool { failure == "Offline" }
    var symbol: String { isOffline ? "wifi.slash" : "exclamationmark.triangle" }
    // What a pane that could not be filled says. That there is no connection is said once for the whole window, so
    // such a pane only says what would fill it.
    var detail: String { isOffline ? "Connect to the internet to load this." : failure }

    func title(or other: String) -> String { isOffline ? "Not loaded yet" : other }
}

// Whether GitHub can be reached, as the latest request to it found. Being offline is a state of the whole app: it
// begins with a request that does not get through and ends with the first one that does. Until then it asks again by
// itself, less and less often.
@MainActor @Observable final class Reach {
    private(set) var isOffline = false
    @ObservationIgnored var pause = Duration.seconds(4)
    @ObservationIgnored private var askers: [() -> Void] = []
    @ObservationIgnored private var waiting: Task<Void, Never>?

    // Called when asking again may get through: every so often while offline, and at once when GitHub answers.
    func whenWorthAsking(_ ask: @escaping () -> Void) { askers.append(ask) }

    func report(isReached: Bool) {
        guard isReached == isOffline else { return }
        isOffline = !isReached
        waiting?.cancel()
        waiting = nil
        guard !isReached else { return ask() }
        waiting = Task { [weak self, pause] in
            var wait = pause
            while !Task.isCancelled {
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self else { return }
                self.ask()
                wait = min(wait * 2, pause * 30)
            }
        }
    }

    private func ask() { for ask in askers { ask() } }
}

// Tells when a connection comes back after there was none.
@MainActor final class Connection {
    private let monitor = NWPathMonitor()
    private var isDown = false

    init(onReturn: @escaping @MainActor () -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            let isUp = path.status == .satisfied
            MainActor.assumeIsolated {
                guard let self else { return }
                if isUp, self.isDown { onReturn() }
                self.isDown = !isUp
            }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }
}
