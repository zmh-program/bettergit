import Foundation
import Observation

// What was read and what is done, on this phone alone. GitHub is never told.
@MainActor @Observable
final class Ledger {
    // What the newest commit was at a visit.
    struct Visit: Codable, Equatable, Sendable {
        let head: String
        var date: Date?
    }

    struct Record: Codable, Equatable {
        // The newest state of the pull request that was shown.
        var updated: Date?
        var head: String?
        // How many comments there were to read.
        var total: Int?
        // Everything written before this was there to read.
        var read: Date?
        var opened: Date?
        // The state it had when it was put away.
        var done: Date?
        // When it was marked as unread, to come back to it.
        var marked: Date?
        // What was there before new commits came, until they were looked at.
        var before: Visit?

        // The commits that come while others still wait to be read join them.
        fileprivate mutating func see(_ head: String) {
            if let old = self.head, old != head, before == nil { before = Visit(head: old, date: read ?? opened) }
            if before?.head == head { before = nil }
            self.head = head
        }

        // The same for a version that is on the page already and noted in a moment.
        func before(_ head: String) -> Visit? {
            var next = self
            if !head.isEmpty { next.see(head) }
            return next.before
        }

        fileprivate var touched: Date {
            [read, opened, done, marked, updated].compactMap { $0 }.max() ?? .distantPast
        }
    }

    private(set) var records: [String: Record] = [:]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    static let limit = 2_000

    init(_ defaults: UserDefaults, key: String) {
        (self.defaults, self.key) = (defaults, key)
        if let data = defaults.data(forKey: key) {
            records = (try? JSONDecoder().decode([String: Record].self, from: data)) ?? [:]
        }
    }

    subscript(id: PullID) -> Record? { records[id.id] }

    // nil when it was neither read nor marked on this phone.
    func isRead(_ pull: Pull) -> Bool? {
        guard let record = records[pull.id.id] else { return nil }
        return record.marked == nil ? record.updated.map { pull.updated <= $0 } : false
    }

    func isDone(_ pull: Pull) -> Bool {
        guard let done = records[pull.id.id]?.done else { return false }
        return pull.updated <= done
    }

    // Comments that came after the last visit. Before a first visit all of them are, so none stands out.
    func news(_ pull: Pull) -> Int {
        guard let known = records[pull.id.id]?.total, let count = pull.commentCount else { return 0 }
        return max(count - known, 0)
    }

    func open(_ id: PullID, now: Date = .now) {
        change(id) { $0.opened = now }
    }

    // What is on the page counts as seen. Comments only do when they were on it as well.
    func see(_ pull: Pull, comments: Int? = nil, asOf date: Date? = nil) {
        change(pull.id) { record in
            record.updated = max(record.updated ?? .distantPast, pull.updated)
            record.marked = nil
            if !pull.head.isEmpty { record.see(pull.head) }
            if let comments { record.total = comments }
            if let date { record.read = max(record.read ?? .distantPast, date) }
        }
    }

    // What came since the last visit was looked at.
    func catchUp(_ id: PullID) { change(id) { $0.before = nil } }

    // A project is kept like its pull requests, by the newest commit that was listed.
    subscript(project: Project) -> Record? { records[project.id] }

    func see(_ project: Project, head: String, now: Date = .now) {
        change(project.id) { record in
            record.see(head)
            record.read = now
        }
    }

    func catchUp(_ project: Project) { change(project.id) { $0.before = nil } }

    func markRead(_ pulls: [Pull]) {
        change(pulls.map(\.id.id)) { records in
            for pull in pulls {
                var record = records[pull.id.id] ?? Record()
                // How many there were in a newer state is not known without a number.
                let isNewer = pull.updated > record.updated ?? .distantPast
                record.total = pull.commentCount ?? (isNewer ? nil : record.total)
                if isNewer { record.updated = pull.updated }
                record.marked = nil
                records[pull.id.id] = record
            }
        }
    }

    // The last visit stays known, so opening it again still tells what is new.
    func markUnread(_ pull: Pull, now: Date = .now) {
        change(pull.id) { $0.marked = now }
    }

    func setDone(_ pull: Pull, _ isDone: Bool) {
        change(pull.id) { $0.done = isDone ? pull.updated : nil }
    }

    // Reading positions of an earlier version tell what was read and when.
    func adopt(_ visits: [String: Date]) {
        change(Array(visits.keys)) { records in
            for (id, date) in visits where records[id] == nil {
                records[id] = Record(updated: date, read: date, opened: date)
            }
        }
    }

    private func change(_ id: PullID, _ edit: (inout Record) -> Void) { change(id.id, edit) }

    private func change(_ id: String, _ edit: (inout Record) -> Void) {
        change([id]) { records in
            var record = records[id] ?? Record()
            edit(&record)
            records[id] = record
        }
    }

    private func change(_ ids: [String], _ edit: (inout [String: Record]) -> Void) {
        var next = records
        edit(&next)
        guard next != records else { return }
        if next.count > Self.limit {
            let kept = Set(ids)
            let old = next.filter { !kept.contains($0.key) }.sorted { $0.value.touched < $1.value.touched }
            for (id, _) in old.prefix(next.count - Self.limit) { next[id] = nil }
        }
        records = next
        defaults.set(try? JSONEncoder().encode(next), forKey: key)
    }
}
