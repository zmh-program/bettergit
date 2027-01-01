import Foundation

// Where an address on GitHub leads in this app. Anything else is for the browser.
enum Destination: Codable, Hashable, Sendable {
    case project(Project)
    // With the comment it points at, if it does.
    case pull(PullID, comment: String?)
    case diff(DiffModel.Source)
    case file(FileModel.Place)
    case person(String)

    init?(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), ["https", "http", "bettergit"].contains(scheme),
            let host = url.host?.lowercased(), host == "github.com" || host == "www.github.com",
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        // Split before decoding, as a name can hold a slash of its own.
        let path = parts.percentEncodedPath.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        guard let owner = path.first else { return nil }
        if path.count == 1 || (path.count == 2 && ["orgs", "users"].contains(owner)) {
            self.init(person: path[path.count - 1])
            return
        }
        if owner == "apps" {
            self = .person("\(path[1])[bot]")
            return
        }
        guard !Self.reserved.contains(owner.lowercased()), let project = Project("\(owner)/\(path[1])") else {
            return nil
        }
        let rest = Array(path.dropFirst(2))
        guard let kind = rest.first else {
            self = .project(project)
            return
        }
        switch (kind, rest.count) {
        case ("pull", 2...), ("issues", 2):
            guard let number = Int(rest[1]), number > 0 else { return nil }
            if rest.count >= 4, rest[2] == "commits" || rest[2] == "changes", Self.isCommit(rest[3]) {
                self = .diff(.commit(project, rest[3]))
                return
            }
            self = .pull(PullID(project: project, number: number), comment: parts.fragment.flatMap(Self.comment))
        case ("commit", 2...):
            guard Self.isCommit(rest[1]) else { return nil }
            self = .diff(.commit(project, rest[1]))
        case ("compare", 2...):
            // The names of branches hold slashes as well.
            let names = rest.dropFirst().joined(separator: "/")
            guard let dots = names.firstRange(of: "...") else { return nil }
            let (from, to) = (String(names[..<dots.lowerBound]), String(names[dots.upperBound...]))
            guard !from.isEmpty, !to.isEmpty, !from.contains(":"), !to.contains(":") else { return nil }
            self = .diff(.range(project, from: from, to: to))
        case ("blob", 3...), ("blame", 3...):
            let line = parts.fragment?.firstMatch(of: /^L(\d+)/).flatMap { Int($0.1) }
            let commit = rest[1] == "HEAD" ? nil : rest[1]
            self = .file(
                FileModel.Place(
                    project: project, path: rest.dropFirst(2).joined(separator: "/"), commit: commit, line: line))
        default: return nil
        }
    }

    // How GitHub writes it in a text of one of its projects.
    func name(in project: Project) -> String? {
        switch self {
        case .pull(let id, let comment):
            return (id.project == project ? "" : id.project.slug) + "#\(id.number)"
                + (comment == nil ? "" : " (comment)")
        case .diff(.commit(let other, let sha)):
            return (other == project ? "" : "\(other.slug)@") + sha.prefix(7)
        default: return nil
        }
    }

    private init?(person login: String) {
        guard !Self.reserved.contains(login.lowercased()),
            login.wholeMatch(of: /[A-Za-z0-9](?:[A-Za-z0-9\-]{0,38})(?:_[A-Za-z0-9]+)?/) != nil
        else { return nil }
        self = .person(login)
    }

    // Pages of GitHub itself stand where the names of people do.
    private static let reserved: Set<String> = [
        "about", "account", "apps", "codespaces", "collections", "contact", "customer-stories", "dashboard",
        "discussions",
        "enterprise", "events", "explore", "features", "gist", "issues", "join", "login", "logout", "marketplace",
        "mobile", "models", "new", "notifications", "orgs", "organizations", "pricing", "pulls", "readme", "search",
        "security", "sessions", "settings", "signup", "site", "sponsors", "stars", "team", "topics", "trending",
        "users", "watching",
    ]

    private static func isCommit(_ text: String) -> Bool {
        (7...64).contains(text.count) && text.allSatisfy(\.isHexDigit)
    }

    // The names that the page of GitHub gives to its comments.
    private static func comment(_ fragment: String) -> String? {
        for (mark, name) in [
            ("discussion_r", "inline"), ("issuecomment-", "discussion"), ("pullrequestreview-", "review"),
            ("r", "inline"),
        ] where fragment.hasPrefix(mark) {
            let number = fragment.dropFirst(mark.count)
            if !number.isEmpty, number.allSatisfy(\.isNumber) { return "\(name)-\(number)" }
        }
        return nil
    }
}
