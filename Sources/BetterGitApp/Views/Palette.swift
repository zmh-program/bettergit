import BetterGitCore
import SwiftUI

struct Palette: View {
    private enum Target {
        case project(Repository)
        case subject(Subject)
        case change(String)
        case file(Repository, String)
    }

    private struct Entry: Identifiable {
        let id, title, detail: String
        var symbol = ""
        let target: Target
        var isPath: Bool {
            switch target {
            case .change, .file: true
            case .project, .subject: false
            }
        }
        // A pull request shows the mark of its state in place of a symbol.
        var pull: PullRequest? {
            guard case .subject(let subject) = target, case .pull(let pr, _) = subject.kind else { return nil }
            return pr
        }
    }

    @Environment(Browser.self) private var browser
    @Environment(Library.self) private var library
    @Environment(Preferences.self) private var preferences
    @State private var query = ""
    @State private var entries: [Entry] = []
    @State private var selection: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(Color.faint)
                Field(
                    prompt: "Go to project, pull request, commit or file", text: $query, size: 17, takesFocus: true,
                    onCommand: run)
            }
            .padding(.horizontal, 18)
            .frame(height: 54)
            if !entries.isEmpty {
                Rectangle().fill(Color.hairline).frame(height: 1)
                RowList(key: query, rows: entries.map(row), selection: selection) { id in
                    entries.first { $0.id == id }.map(open)
                }
                .padding(.top, 8)
                .frame(height: min(CGFloat(entries.count) * 35 + 20, 380))
            }
        }
        .frame(width: 620)
        .background(.regularMaterial, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.1)) }
        .shadow(color: .black.opacity(0.22), radius: 28, y: 12)
        .task(id: query) { await search() }
    }

    private func row(_ entry: Entry) -> Row {
        Row(
            id: entry.id, title: .init(text: entry.title, color: Theme.text, font: .systemFont(ofSize: 14)),
            truncation: entry.isPath ? .start : .end,
            icon: entry.pull.map { .init(glyph: $0.glyph, color: $0.color) }
                ?? .init(symbol: entry.symbol, font: .systemFont(ofSize: 13)), iconWidth: 18,
            trailing: [.init(text: entry.detail, color: Theme.faint)], height: 35, help: entry.title
        )
    }

    private func run(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown): move(1)
        case #selector(NSResponder.moveUp): move(-1)
        case #selector(NSResponder.insertNewline): entries.first { $0.id == selection }.map(open)
        case #selector(NSResponder.cancelOperation): browser.showsPalette = false
        default: return false
        }
        return true
    }

    private func move(_ direction: Int) {
        let index = entries.firstIndex { $0.id == selection } ?? -1
        if let entry = entries[safe: index + direction] { selection = entry.id }
    }

    private func open(_ entry: Entry) {
        browser.showsPalette = false
        switch entry.target {
        case .project(let repo):
            library.visit(repo)
            browser.go(.project(repo))
        case .subject(let subject): browser.jump(to: subject)
        case .change(let block): browser.show(block: block)
        case .file(let repo, let path):
            browser.jump(to: Subject(repo: repo, kind: .file(path, ref: browser.ref(for: repo))))
        }
    }

    private func search() async {
        let matcher = Matcher(query)
        let isEmpty = matcher.isEmpty
        // Everything found on this Mac can be opened from here, so the sidebar only has to hold what was chosen.
        let listed = library.projects
        let others = isEmpty ? [] : library.candidates.map(\.repo).filter { !listed.contains($0) }
        let projects = matcher.rank(listed + others, limit: isEmpty ? 6 : 6) { repo in
            let names = "\(library.title(of: repo)) \(repo.name)"
            return matcher.matches(names) ? matcher.score(names) : nil
        }
        .map {
            Entry(
                id: "project:\($0.path)", title: library.title(of: $0),
                detail: listed.contains($0) ? "Project" : "Open project", symbol: "folder", target: .project($0))
        }
        var known = library.inbox
        if let repo = browser.repo, browser.pulls.result?.key.repo == repo {
            let seen = Set(known.map(\.id))
            known += (browser.pulls.value ?? []).map { Subject(repo: repo, kind: .pull($0, .all)) }.filter {
                !seen.contains($0.id)
            }
        }
        let pulls = matcher.rank(known, limit: isEmpty ? 5 : 8) { subject in
            guard let pr = subject.pull else { return nil }
            if matcher.matches(pr.title) { return 2 }
            return matcher.matches("\(pr.title) #\(pr.number) \(pr.author) \(pr.headBranch) \(subject.repo.name)")
                ? 1 : nil
        }.map { subject in
            Entry(
                id: subject.id, title: subject.title,
                detail: "\(library.title(of: subject.repo)) #\(subject.pull?.number ?? 0)", target: .subject(subject))
        }
        let changes =
            isEmpty
            ? []
            : matcher.rank(browser.book?.files(preferences.sieve) ?? [], limit: 6) { matcher.score($0.path) }
                .map {
                    Entry(
                        id: "change:\($0.id)", title: $0.path, detail: "In this change",
                        symbol: "plus.forwardslash.minus", target: .change($0.id))
                }
        let local = isEmpty ? pulls + projects : changes + projects + pulls
        show(local)
        guard !isEmpty, let repo = browser.repo ?? browser.selection?.repo else { return }

        let exact = await commit(in: repo)
        guard !Task.isCancelled else { return }
        if !exact.isEmpty { show(exact + local) }
        let key = Browser.TreeKey(repo: repo, ref: browser.ref(for: repo))
        let tree = if let cached = browser.trees.cached(key) { cached } else { await browser.load(tree: key) }
        guard let tree, !Task.isCancelled else { return }
        let changed = Set(changes.map(\.title))
        let name = library.title(of: repo)
        let files = await matcher.rank(tree.paths, limit: 12).filter { !changed.contains($0) }
            .map { Entry(id: "file:\($0)", title: $0, detail: name, symbol: "doc", target: .file(repo, $0)) }
        guard !Task.isCancelled else { return }
        show(exact + local + files)
    }

    private func commit(in repo: Repository) async -> [Entry] {
        let text = query.trimmingCharacters(in: .whitespaces)
        if let number = Int(text.drop { $0 == "#" }), number > 0, text.hasPrefix("#") || number < 1_000_000,
            !entries.contains(where: { $0.detail == "\(library.title(of: repo)) #\(number)" }),
            let pr = try? await library.backend.pull(repo, number: number)
        {
            let subject = Subject(repo: repo, kind: .pull(pr, .all))
            return [
                Entry(
                    id: subject.id, title: pr.title, detail: "\(library.title(of: repo)) #\(number)",
                    target: .subject(subject))
            ]
        }
        guard (7...40).contains(text.count), text.allSatisfy(\.isHexDigit),
            let commit = try? await library.backend.commits(repo, ref: text, skip: 0, limit: 1, search: "").first
        else { return [] }
        let subject = Subject(repo: repo, kind: .commit(commit))
        return [
            Entry(
                id: subject.id, title: commit.subject, detail: String(commit.sha.prefix(7)),
                symbol: "smallcircle.filled.circle", target: .subject(subject))
        ]
    }

    private func show(_ entries: [Entry]) {
        self.entries = entries
        if !entries.contains(where: { $0.id == selection }) { selection = entries.first?.id }
    }
}
