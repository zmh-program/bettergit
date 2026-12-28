import Foundation
import Synchronization

enum Connectivity: String, Sendable {
    case offline = "Offline"
    case rateLimited = "GitHub rate limit reached. Try again later."
    case signIn = "Sign in with gh auth login."
    case denied = "Check your access to this repository."
    case unavailable = "GitHub is unavailable. Try again later."

    static func check() throws {
        if ProcessInfo.processInfo.environment["BETTERGIT_OFFLINE"] == "1" {
            throw ReaderError.network(.offline)
        }
    }

    static func failure(_ diagnostic: String) -> Connectivity {
        let text = diagnostic.lowercased()
        if text.contains("rate limit") || text.contains("http 429") {
            return .rateLimited
        }
        if ["http 401", "bad credentials", "authentication failed", "gh auth login"].contains(where: text.contains) {
            return .signIn
        }
        if ["http 403", "http 404", "repository not found", "could not resolve to a repository"].contains(
            where: text.contains)
        {
            return .denied
        }
        if [
            "connection appears to be offline", "host is down",
            "error connecting to api.github.com", "could not resolve host", "no such host",
            "network is unreachable", "network is down", "no route to host", "nodename nor servname",
        ].contains(where: text.contains) {
            return offline
        }
        return .unavailable
    }
}

// Drain stderr alongside stdout so a verbose Git process cannot block on a full pipe.
// Only a bounded prefix is classified, and raw diagnostics never reach the UI or cache.
final class NetworkDiagnostics: Sendable {
    let pipe = Pipe()
    private let drained = DispatchSemaphore(value: 0)
    private let prefix = Mutex(Data())

    func start() {
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { drained.signal() }
            let handle = pipe.fileHandleForReading
            while let data = try? handle.read(upToCount: 16384), !data.isEmpty {
                prefix.withLock { $0.append(data.prefix(8192 - $0.count)) }
            }
        }
    }

    func failure() -> Connectivity {
        drained.wait()
        return prefix.withLock { Connectivity.failure(String(decoding: $0, as: UTF8.self)) }
    }
}
