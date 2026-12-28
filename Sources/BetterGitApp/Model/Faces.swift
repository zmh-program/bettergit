import AppKit
import Observation

// What stands for a person: their picture, their letter when they have none, and nothing while that is not known.
enum Face: Hashable {
    case pending, missing
    case image(NSImage)
}

// The pictures of the people on GitHub. Each is asked for once, however many rows show it, and kept while the app
// runs, so it is there at once wherever the person appears again.
@MainActor @Observable final class Faces {
    private struct Request {
        let login: String
        let address: String?
    }

    private var known: [String: Face] = [:]
    @ObservationIgnored private var asked: [String: Request] = [:]
    @ObservationIgnored private var tried: Set<String> = []
    @ObservationIgnored private let backend: any Backend

    init(backend: any Backend) { self.backend = backend }

    // An address that was not seen before is asked about once, while the picture that is there stays. Rows that
    // give one person different addresses take turns asking, so each address counts once however often it comes
    // back. Without an address, what is there will do.
    func face(of login: String, at address: String?) -> Face {
        let key = login.lowercased()
        let isNew = address.map { tried.insert("\(key)\n\($0)").inserted } ?? false
        if isNew || asked[key] == nil { ask(Request(login: login, address: address), key) }
        return known[key] ?? .pending
    }

    // Asks again for the pictures that could not be had, as when the connection is back.
    func retry() {
        for (key, request) in asked where known[key] == .missing { ask(request, key) }
    }

    private func ask(_ request: Request, _ key: String) {
        asked[key] = request
        Task {
            let data = await backend.avatar(for: request.login, url: request.address)
            let image = data.flatMap(NSImage.init(data:)).flatMap { $0.isValid && $0.size.width > 0 ? $0 : nil }
            let isLatest = asked[key]?.address == request.address
            // An answer that a later question overtook still serves while there is no picture to show.
            if let image {
                if case .image = known[key], !isLatest { return }
                known[key] = .image(image)
            } else if isLatest, known[key] == nil {
                known[key] = .missing
            }
        }
    }
}
