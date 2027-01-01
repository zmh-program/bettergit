import Foundation

// What the Inbox is made of, as GitHub answers it. A part that did not arrive is nil.
struct Feed: Codable, Equatable, Sendable {
    var requested: [Pull]?
    var authored: [Pull]?
    var projects: [Pull]?
    var closedAuthored: [Pull]?
    var closedProjects: [Pull]?
    // The sections with more than one request brings.
    var cut: Set<InboxSection.Kind> = []
    var warnings: [String] = []
    var fetched = Date()

    // What did not arrive this time stays as it was before.
    func recovering(_ previous: Feed?) -> Feed {
        guard let previous else { return self }
        var feed = self
        feed.requested = requested ?? previous.requested
        feed.authored = authored ?? previous.authored
        feed.projects = projects ?? previous.projects
        feed.closedAuthored = closedAuthored ?? previous.closedAuthored
        feed.closedProjects = closedProjects ?? previous.closedProjects
        return feed
    }

    // Every pull request once, in the first section it fits. A project that is unpinned takes its own along.
    func sections(pinned: [Project]) -> [InboxSection] {
        let pinned = Set(pinned)
        func kept(_ pulls: [Pull]?) -> [Pull] { (pulls ?? []).filter { pinned.contains($0.id.project) } }
        var seen = Set<PullID>()
        return InboxSection.Kind.allCases.compactMap { kind in
            let pulls: [Pull] =
                switch kind {
                case .requested: requested ?? []
                case .authored: authored ?? []
                case .projects: kept(projects)
                case .closed: (closedAuthored ?? []) + kept(closedProjects)
                }
            let new = pulls.filter { seen.insert($0.id).inserted }.sorted { $0.updated > $1.updated }
            return new.isEmpty ? nil : InboxSection(kind: kind, pulls: new, isCut: cut.contains(kind))
        }
    }

    var pulls: [Pull] {
        [requested, authored, projects, closedAuthored, closedProjects].flatMap { $0 ?? [] }
    }

    // What the person was asked to review, and what is their own.
    var addressed: Set<PullID> { Set([requested, authored, closedAuthored].flatMap { $0 ?? [] }.map(\.id)) }
}

struct InboxSection: Equatable, Identifiable, Sendable {
    enum Kind: String, CaseIterable, Codable, Sendable { case requested, authored, projects, closed }

    let kind: Kind
    var pulls: [Pull]
    var isCut = false
    var id: Kind { kind }
}
