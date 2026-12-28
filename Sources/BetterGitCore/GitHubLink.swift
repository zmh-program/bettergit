import Foundation

extension ReaderCommand {
    struct Origin: Codable, Sendable, Equatable {
        let slug: String
        let explicitDirectory: Bool
    }

    static func link(_ value: String, explicitDirectory: Bool) throws -> (Origin, Target) {
        let invalid = ReaderError("Expected a GitHub pull request, commit or file link.")
        guard let url = URLComponents(string: value), url.scheme?.lowercased() == "https",
            url.host?.lowercased() == "github.com", url.port == nil, url.user == nil, url.password == nil
        else { throw invalid }
        var parts = url.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        if parts.last == "" { parts.removeLast() }
        let path = try parts.map { component in
            guard let part = component.removingPercentEncoding, !part.isEmpty, part != ".", part != "..",
                !part.contains("/"), !part.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { throw invalid }
            return part
        }
        guard path.count >= 4 else { throw invalid }
        let slug = path.prefix(2).joined(separator: "/")
        guard Projects.slug("https://github.com/" + slug) == slug else { throw invalid }
        let origin = Origin(slug: slug, explicitDirectory: explicitDirectory)
        func hash(_ value: String) throws -> String {
            guard (4...40).contains(value.count), value.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
                throw invalid
            }
            return value.lowercased()
        }
        switch path[2] {
        case "pull":
            guard path[3].allSatisfy(\.isNumber), let number = Int(path[3]), number > 0 else { throw invalid }
            if path.count == 6, path[4] == "commits" {
                return (origin, .pullCommit(number, try hash(path[5])))
            }
            guard path.count == 4 || (path.count == 5 && ["files", "changes", "commits"].contains(path[4])) else {
                throw invalid
            }
            return (origin, .pulls([number]))
        case "commit" where path.count == 4:
            return (origin, .commits([try hash(path[3])]))
        case "blob" where path.count > 4:
            let ref = path[3]
            guard !ref.hasPrefix("-"), !ref.contains(".."),
                ref.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) })
            else { throw invalid }
            return (origin, .file(path.dropFirst(4).joined(separator: "/"), ref))
        default: throw invalid
        }
    }

    func linkProject(_ origin: Origin, projects: [Repository]) async throws -> Repository {
        let slug = origin.slug.lowercased()
        if let current = try? await Projects.project(directory), current.slug?.lowercased() == slug { return current }
        try Task.checkCancellation()
        if !origin.explicitDirectory {
            let candidates = Set(projects.filter { $0.slug?.lowercased() == slug }.map(\.path))
            var match: Repository?
            for path in candidates {
                try Task.checkCancellation()
                guard let project = try? await Projects.project(URL(fileURLWithPath: path)),
                    project.slug?.lowercased() == slug
                else { continue }
                if let match, match != project {
                    throw ReaderError("Multiple local copies of \(origin.slug). Select one with -C.")
                }
                match = project
            }
            try Task.checkCancellation()
            if let match { return match }
        }
        throw ReaderError("Select a local copy of \(origin.slug) with -C or add it to Better Git.")
    }

    // Branch names and paths share the same URL. Prefer the longest local ref that leaves a file path.
    static func blob(in repo: Repository, first: String, rest: String) async throws -> (path: String, ref: String) {
        if first.count == 40 && first.allSatisfy(\.isHexDigit) { return (rest, first) }
        let namespaces = ["refs/remotes/origin/", "refs/heads/", "refs/tags/"]
        let names = try await Command.git(
            repo.path, ["for-each-ref", "--format=%(refname)"] + namespaces.map { $0 + first }
        ).value.split(separator: "\n").map(String.init)
        let full = first + "/" + rest
        var best: (path: String, ref: String)?
        for prefix in namespaces {
            for name in names where name.hasPrefix(prefix) {
                let relative = name.dropFirst(prefix.count) + "/"
                guard full.hasPrefix(relative) else { continue }
                let path = String(full.dropFirst(relative.count))
                if let best, best.path.count <= path.count { continue }
                best = (path, name)
            }
        }
        return best ?? (rest, first)
    }
}
