import Foundation

struct ReviewLink: Sendable {
    let project: Project
    let pull: PullID?

    init(project: Project) { (self.project, pull) = (project, nil) }

    init(_ input: String) throws {
        let invalid = ReaderError.message("Enter owner/repository, owner/repository#123 or a GitHub link.")
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = value.lowercased().hasPrefix("github.com/") ? "https://" + value : value
        let slug: String
        let number: String?

        if address.contains("://") {
            let lower = address.lowercased()
            guard lower.hasPrefix("https://github.com/") || lower.hasPrefix("bettergit://github.com/"),
                let url = URLComponents(string: address, encodingInvalidCharacters: false)
            else { throw invalid }

            // Split before decoding so an escaped slash cannot change which repository is opened.
            var parts = url.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
            if parts.last == "" { parts.removeLast() }
            let path = try parts.map { component in
                guard let part = component.removingPercentEncoding, !part.isEmpty, !part.contains("/") else {
                    throw invalid
                }
                return part
            }
            switch path.count {
            case 2: number = nil
            case 4, 5:
                guard path[2] == "pull", path.count == 4 || ["files", "commits", "changes"].contains(path[4]) else {
                    throw invalid
                }
                number = path[3]
            default: throw invalid
            }
            slug = path.prefix(2).joined(separator: "/")
        } else {
            let parts = value.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            slug = String(parts[0])
            number = parts.count == 2 ? String(parts[1]) : nil
        }

        guard let project = Project(slug), !slug.prefix(while: { $0 != "/" }).contains(".") else { throw invalid }
        self.project = project
        if let number {
            guard number.utf8.allSatisfy({ (48...57).contains($0) }), let id = Int(number), id > 0 else {
                throw invalid
            }
            pull = PullID(project: project, number: id)
        } else {
            pull = nil
        }
    }
}
