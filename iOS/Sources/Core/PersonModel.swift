import Foundation
import Observation

// Somebody who writes or reviews, and what they are busy with.
@MainActor @Observable
final class PersonModel {
    private struct Portrait: Codable, Sendable {
        var person: Person?
        var work: Work?
    }

    let login: String
    private(set) var person: Person?
    private(set) var work: Work?
    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }

    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader

    init(_ login: String, in pocket: Pocket) {
        (self.login, self.pocket, loader) = (login, pocket, Loader(pocket))
    }

    // What the lists told is enough for the first moment.
    var avatar: URL? { person?.avatar ?? pocket.knownPulls.first { $0.author == login && $0.avatar != nil }?.avatar }
    var authored: [Pull] { (work?.authored ?? known).map(pocket.current) }
    var reviewed: [Pull] { (work?.reviewed ?? []).map(pocket.current) }
    private var known: [Pull] {
        pocket.knownPulls.filter { $0.author == login && PullFilter.open.includes($0.state) }
            .sorted { $0.updated > $1.updated }
    }

    func start() {
        loader.begin(hasContent: self.work != nil) { [self, login] turn in
            let (reader, key) = (turn.reader, "person/\(login.lowercased())")
            if work == nil, let saved = await reader.disk.load(Portrait.self, key: key, scope: reader.scope) {
                try loader.check(turn)
                (person, work) = (saved.person ?? person, saved.work)
            }
            // Each answer is shown when it comes, and one that fails does not hold back the other.
            var failure: (any Error)?
            await withTaskGroup(of: Result<Portrait, any Error>.self) { group in
                group.addTask {
                    do { return .success(Portrait(person: try await reader.service.person(login))) } catch {
                        return .failure(error)
                    }
                }
                group.addTask {
                    do { return .success(Portrait(work: try await reader.service.work(of: login))) } catch {
                        return .failure(error)
                    }
                }
                for await result in group {
                    guard (try? loader.check(turn)) != nil else { return }
                    switch result {
                    case .success(let part):
                        person = part.person ?? person
                        if let found = part.work {
                            pocket.meet(found.authored + found.reviewed)
                            work = found
                        }
                    case .failure(let error): failure = failure ?? error
                    }
                }
            }
            if let failure { throw failure }
            try loader.check(turn)
            pocket.answered()
            try await reader.disk.save(Portrait(person: person, work: work), key: key, scope: reader.scope)
        }
    }

    func refresh() async {
        start()
        await loader.finish()
    }

    func stop() { loader.stop() }
}
