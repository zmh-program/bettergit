import CryptoKit
import Foundation
import Observation

// Which files of a review were read to the end and put away. Each is known by what is in it, so one that changes later
// comes back by itself.
@MainActor @Observable
final class Viewed {
    private struct Entry: Codable, Equatable {
        // Not only what was put away, but also what was taken out again after it had been marked elsewhere.
        var files: [String: Bool] = [:]
        var touched = Date()
    }

    private var entries: [String: Entry] = [:]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    static let limit = 300

    init(_ defaults: UserDefaults, key: String) {
        (self.defaults, self.key) = (defaults, key)
        if let data = defaults.data(forKey: key) {
            entries = (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
        }
    }

    // nil when nothing was said about it on this phone.
    subscript(file: ChangedFile, in id: String) -> Bool? {
        guard let entry = entries[id] else { return nil }
        return entry.files[Self.digest(file)]
    }

    func set(_ file: ChangedFile, in id: String, _ isViewed: Bool, now: Date = .now) {
        var entry = entries[id] ?? Entry()
        entry.files[Self.digest(file)] = isViewed
        entry.touched = now
        entries[id] = entry
        if entries.count > Self.limit, let old = entries.min(by: { $0.value.touched < $1.value.touched }) {
            entries[old.key] = nil
        }
        defaults.set(try? JSONEncoder().encode(entries), forKey: key)
    }

    private static func digest(_ file: ChangedFile) -> String {
        let bytes = SHA256.hash(data: Data("\(file.sha) \(file.path)".utf8)).prefix(9)
        return Data(bytes).base64EncodedString()
    }
}
