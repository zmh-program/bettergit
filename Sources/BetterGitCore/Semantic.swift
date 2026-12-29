import Foundation

package enum SemanticKind: String, Sendable, Hashable {
    case dependencies, schema, api, translations, tests
}

package enum SemanticAction: String, Sendable, Hashable {
    case added, removed, changed, upgraded, downgraded, missing
}

package enum SemanticLevel: String, Sendable, Hashable {
    case normal, attention, critical
}

package struct SemanticLocation: Hashable, Sendable {
    package let path: String
    package let side: Side
    package let line: Int
    package let endLine: Int

    package init(_ path: String, _ side: Side, _ line: Int, endLine: Int? = nil) {
        self.path = path
        self.side = side
        self.line = max(1, line)
        self.endLine = max(self.line, endLine ?? line)
    }
}

package struct SemanticItem: Hashable, Sendable {
    package let title, group: String
    package let action: SemanticAction
    package let level: SemanticLevel
    package let before, after: String?
    package let detail: String
    package let location: SemanticLocation?
    package let related: [SemanticLocation]

    package init(
        _ title: String, group: String, action: SemanticAction, level: SemanticLevel = .normal,
        before: String? = nil, after: String? = nil, detail: String = "",
        location: SemanticLocation? = nil, related: [SemanticLocation] = []
    ) {
        self.title = title
        self.group = group
        self.action = action
        self.level = level
        self.before = before
        self.after = after
        self.detail = detail
        self.location = location
        self.related = related
    }
}

package struct SemanticReport: Hashable, Sendable {
    package let kind: SemanticKind
    package let items: [SemanticItem]
    package let partial: Bool

    package init(_ kind: SemanticKind, items: [SemanticItem], partial: Bool = false) {
        self.kind = kind
        self.items = items
        self.partial = partial
    }
}

struct SemanticPeer: Sendable {
    let path: String
    let before, after: String?

    init(_ path: String, before: String? = nil, after: String? = nil) {
        self.path = path
        self.before = before
        self.after = after
    }
}

struct SemanticInput: Sendable {
    let path: String
    let before, after: String?
    let oldPath: String
    let peers: [SemanticPeer]
    var modules: [String: String] = [:]
    var oldModules: [String: String] = [:]
    let partial: Bool

    init(
        _ path: String, before: String? = nil, after: String? = nil, oldPath: String? = nil,
        peers: [SemanticPeer] = [], partial: Bool = false
    ) {
        self.path = path
        self.before = before
        self.after = after
        self.oldPath = oldPath ?? path
        self.peers = peers
        self.partial = partial
    }
}
