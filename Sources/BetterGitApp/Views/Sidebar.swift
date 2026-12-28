import BetterGitCore
import SwiftUI

struct Sidebar: View {
    @Environment(Library.self) private var library
    @Environment(Browser.self) private var browser

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                IconButton(title: "Hide Sidebar (⌃⌘S)", symbol: "sidebar.left") { browser.toggleSidebar() }
            }
            .padding(.trailing, 10)
            .frame(height: Chrome.titlebar)
            RowList(key: "projects", rows: rows, selection: selection, inset: 10, menu: menu) { id in
                browser.go(project(id).map(Browser.Place.project) ?? .inbox)
            }
            .moving { id, before in
                if let repo = project(id) { library.move(repo, before: before.flatMap(project)) }
            }
            footer
        }
    }

    private var selection: String { browser.repo?.path ?? "inbox" }

    private var rows: [Row] {
        let tray = Row.Piece(symbol: "tray", font: .systemFont(ofSize: 13))
        var rows = [row("inbox", "Inbox", icon: tray, count: library.inbox.count)]
        if !library.repositories.isEmpty { rows.append(.caption("Projects", above: "projects")) }
        rows += library.repositories.map(row)
        if !library.visitors.isEmpty { rows.append(.caption("Opened", above: "visitors")) }
        return rows + library.visitors.map(row)
    }

    private var footer: some View {
        HStack(spacing: 4) {
            IconButton(title: "Choose Projects…", symbol: "plus") { browser.showsProjects = true }
            Spacer()
            if browser.seat == .sidebar {
                OfflineBadge()
            } else if let failure = library.failure, !Trouble(failure).isOffline, browser.footnote?.failure != failure {
                // The list says the same failure in words when it has met it too.
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(Color(nsColor: Theme.warning))
                    .help(failure)
                    .accessibilityLabel(failure)
                    .padding(.trailing, 6)
            }
            IconButton(title: "Go to… (⌘K)", symbol: "magnifyingglass") { browser.showsPalette = true }
        }
        .padding(.horizontal, 10)
        .frame(height: 42)
        .animation(Motion.fade, value: browser.seat)
    }

    private func project(_ id: String) -> Repository? { library.projects.first { $0.path == id } }

    private func row(_ repo: Repository) -> Row {
        let title = library.title(of: repo)
        let emblem = library.logo(of: repo).flatMap(Emblem.of)
        let letters = emblem == nil ? Library.letters(of: title) : ""
        let tile = Row.Piece(
            text: letters, color: Theme.secondary,
            font: .systemFont(ofSize: letters.count > 1 ? 9 : 10.5, weight: .semibold), isTile: true, emblem: emblem)
        var row = row(
            repo.path, title, icon: tile, count: library.openCount(repo), isMuted: library.isMuted(repo),
            help: URL(fileURLWithPath: repo.path).abbreviated)
        row.isMovable = !library.isVisiting(repo)
        return row
    }

    private func row(
        _ id: String, _ title: String, icon: Row.Piece, count: Int, isMuted: Bool = false, help: String = ""
    ) -> Row {
        var trailing: [Row.Piece] =
            isMuted ? [.init(symbol: "eye.slash", color: Theme.faint, font: .systemFont(ofSize: 11))] : []
        if count > 0 {
            trailing.append(
                .init(
                    text: String(count), color: Theme.faint,
                    font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular)))
        }
        return Row(
            id: id, title: .init(text: title, color: Theme.text, font: .systemFont(ofSize: 13.5)), truncation: .middle,
            icon: icon, iconWidth: 20, trailing: trailing, height: 32, help: help
        )
    }

    private func menu(_ id: String) -> NSMenu? {
        guard let repo = project(id) else { return nil }
        let menu = NSMenu()
        let library = library
        let browser = browser
        menu.append("Project Settings…") { browser.settings = repo }
        menu.addItem(.separator())
        if let slug = repo.slug {
            if !library.isVisiting(repo) {
                menu.append(library.isMuted(repo) ? "Show in Inbox" : "Hide from Inbox") { library.toggleMuted(repo) }
            }
            menu.append("Open on GitHub") {
                URL(string: "https://github.com/\(slug)").map { _ = NSWorkspace.shared.open($0) }
            }
            menu.addItem(.separator())
        }
        menu.appendTools(for: URL(fileURLWithPath: repo.path))
        menu.append("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: repo.path)])
        }
        menu.append("Copy Path") { NSPasteboard.general.copy(repo.path) }
        menu.addItem(.separator())
        // Dragging the row does the same.
        let order = library.repositories
        if let index = order.firstIndex(of: repo), order.count > 1 {
            if index > 0 { menu.append("Move Up") { library.move(repo, before: order[index - 1]) } }
            if index < order.count - 1 {
                menu.append("Move Down") { library.move(repo, before: order[safe: index + 2]) }
            }
            menu.addItem(.separator())
        }
        if library.isVisiting(repo) { menu.append("Keep in Sidebar") { library.keep(repo) } }
        menu.append(library.isVisiting(repo) ? "Close" : "Remove from Sidebar") {
            if browser.repo == repo { browser.go(.inbox) }
            library.remove(repo)
        }
        return menu
    }
}
