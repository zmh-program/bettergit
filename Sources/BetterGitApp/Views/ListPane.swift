import BetterGitCore
import SwiftUI

struct ListPane: View {
    @Environment(Browser.self) private var browser
    @Environment(Library.self) private var library
    let showsControls: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if showsControls { PaneControls() }
                Text(browser.repo.map(library.title) ?? "Inbox")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if browser.picks.count > 1 {
                    Text("\(browser.picks.count) selected").font(.system(size: 12.5)).monospacedDigit()
                        .foregroundStyle(Color.muted).lineLimit(1).fixedSize()
                }
                Activity()
                if let repo = browser.repo {
                    IconButton(title: "Project Settings", symbol: "slider.horizontal.3") { browser.settings = repo }
                }
            }
            .padding(.leading, showsControls ? 0 : 18)
            .padding(.trailing, browser.repo == nil ? 12 : 8)
            .frame(height: Chrome.titlebar)
            if browser.repo != nil {
                Segments(items: Browser.Section.allCases.map { ($0, $0.rawValue) }, selection: browser.section) {
                    browser.show($0)
                }
                // The tabs need slightly more room than the narrowest pane has. They may not widen it, because then its
                // divider would slip under the reader and its background over the edge of the sidebar.
                .frame(minWidth: 0, maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
            controls.padding(.horizontal, 12).padding(.bottom, 8)
            if browser.section == .worktrees, browser.status == .ready, let trees = browser.worktrees.value,
                !trees.isEmpty, browser.repo != nil
            {
                StorageSummary(trees: trees).padding(.horizontal, 18).padding(.top, 4).padding(.bottom, 10)
            }
            // The pane keeps its shape while there is nothing to show yet.
            ZStack { content }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Footer()
        }
        .background(Color.surface)
        .onChange(of: survey, initial: true) { browser.survey() }
    }

    // Sits under the rows and says why they could not be brought up to date. When no pane before this one is in
    // view, it is also where being offline is said.
    private struct Footer: View {
        @Environment(Browser.self) private var browser

        var body: some View {
            let trouble = browser.footnote
            let isSeat = browser.seat == .list
            if isSeat || trouble != nil {
                HStack(spacing: 6) {
                    if isSeat { OfflineBadge() }
                    if let trouble {
                        Image(systemName: trouble.symbol).font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color(nsColor: Theme.warning))
                            .accessibilityHidden(true)
                        Text(trouble.failure).font(.system(size: 12.5)).foregroundStyle(Color.muted).lineLimit(1)
                            .help(trouble.failure)
                        Button("Retry") { browser.refresh() }.buttonStyle(.quiet).fixedSize()
                    }
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(Color.raised)
            }
        }
    }

    private struct Survey: Equatable {
        let section: Browser.Section
        let trees: [Worktree]?
        let branches: [Branch]?
    }

    private var survey: Survey {
        Survey(section: browser.section, trees: browser.worktrees.value, branches: browser.branches.value)
    }

    private var controls: some View {
        HStack(spacing: 6) {
            FilterField(prompt: prompt, text: Bindable(browser).filter) { command in
                switch command {
                case #selector(NSResponder.moveDown): browser.move(1)
                case #selector(NSResponder.moveUp): browser.move(-1)
                default: return false
                }
                return true
            }
            .frame(minWidth: 146)
            if browser.repo == nil {
                let sources = library.sources
                let shown = sources.filter { !library.isMuted($0) }.count
                Menu {
                    ForEach(sources) { repo in
                        let isShown = Binding {
                            !library.isMuted(repo)
                        } set: { _ in
                            library.toggleMuted(repo)
                        }
                        Toggle("\(library.title(of: repo))  \(library.openCount(repo))", isOn: isShown)
                    }
                } label: {
                    PickerLabel(
                        title: shown == sources.count ? "All projects" : "\(shown) of \(sources.count) projects")
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            } else if let repo = browser.repo {
                switch browser.section {
                case .pulls:
                    Menu {
                        Picker("State", selection: Bindable(browser).pullState) {
                            ForEach(Browser.PullState.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    } label: {
                        PickerLabel(title: browser.pullState.rawValue)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                case .commits, .files:
                    BranchPicker(
                        repo: repo, title: browser.refTitle(for: repo), selection: browser.refChoice(for: repo),
                        includesHead: true
                    ) { browser.setRef($0, for: repo) }
                    .layoutPriority(1)
                case .branches, .worktrees: EmptyView()
                }
            }
        }
    }

    private var prompt: String {
        guard browser.repo != nil else { return "Filter" }
        return browser.section == .commits ? "Search commits" : "Filter \(browser.section.rawValue.lowercased())"
    }

    @ViewBuilder private var content: some View {
        let status = browser.status
        if status == .loading {
            RowBones()
        } else if case .failed(let failure) = status {
            let name = browser.repo == nil ? "pull requests" : browser.section.rawValue.lowercased()
            Message(Trouble(failure), title: "Could not load \(name)", retry: browser.refresh)
        } else if let repo = browser.repo, browser.section == .files {
            FileTree(repo: repo)
        } else if library.isEmpty {
            Message(
                title: "No projects yet", detail: "Choose the repositories you want to read.",
                action: ("Choose Projects…", { browser.showsProjects = true }))
        } else if status != .waiting {
            Entries(entries: browser.entries)
        }
    }
}

private struct Activity: View {
    @Environment(Browser.self) private var browser
    @Environment(Library.self) private var library

    private var isBusy: Bool { browser.repo == nil ? library.isRefreshing : browser.isListing }

    var body: some View {
        Lingering(isActive: isBusy) { ProgressView().controlSize(.small).accessibilityLabel("Refreshing") }
    }
}

private struct Entries: View {
    @Environment(Browser.self) private var browser
    @Environment(Library.self) private var library
    let entries: [Subject]

    var body: some View {
        Group {
            if entries.isEmpty {
                Message(title: emptyText)
            } else {
                EntryList(entries: entries, rows: browser.repo != nil && browser.section == .branches ? branches : rows)
            }
        }
        .onChange(of: entries, initial: true) {
            browser.reconcile(entries)
            browser.adoptFirst(entries)
        }
    }

    private var rows: [Row] {
        let footprint = library.footprint
        let largest = footprint.largest(of: browser.worktrees.value ?? [])
        return entries.map { subject in
            switch subject.kind {
            case .pull(let pr, _):
                .pull(
                    subject, pr, project: browser.repo == nil ? library.title(of: subject.repo) : nil,
                    reviewed: library.reviewed[pr.id], face: library.faces.face(of: pr.author, at: pr.avatarURL),
                    remark: library.remarks[pr])
            case .commit(let commit): .commit(subject.item, commit)
            case .worktree(let tree, _):
                .worktree(subject, tree, browser.worktreeStats[tree.path], footprint.usage[tree.path], largest: largest)
            case .branch(let name, _), .file(let name, _), .saved(let name, _):
                .branch(subject, name, isCurrent: false, size: nil)
            case .span: .branch(subject, subject.title, isCurrent: false, size: nil)
            }
        }
    }

    // The branches of this Mac under their true count, then the ones that exist only on the remote.
    private var branches: [Row] {
        let all = browser.branches.value ?? []
        let known = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let footprint = library.footprint
        let isCounted = browser.filter.isEmpty
        var rows: [Row] = []
        var remotes = 0
        for subject in entries {
            guard case .branch(let name, _) = subject.kind else { continue }
            let branch = known[name]
            if rows.isEmpty, branch?.remote != true {
                let count = all.filter { !$0.remote }.count
                rows.append(.caption(isCounted ? "Local · \(count)" : "Local", above: "local"))
            }
            if branch?.remote == true {
                if remotes == 0 { rows.append(.caption("Remote", above: "remote")) }
                remotes += 1
            }
            rows.append(
                .branch(subject, name, isCurrent: branch?.current == true, size: branch.flatMap(footprint.size)))
        }
        if isCounted, remotes > 0, let index = rows.firstIndex(where: { $0.id == "above:remote" }) {
            rows[index] = .caption("Remote · \(remotes)", above: "remote")
        }
        return rows
    }

    private var emptyText: String {
        if !browser.filter.isEmpty { return "No matches" }
        guard let repo = browser.repo else { return "No open pull requests" }
        switch browser.section {
        case .pulls:
            if repo.slug == nil { return "This project is not on GitHub" }
            return browser.pullState == .all
                ? "No pull requests" : "No \(browser.pullState.rawValue.lowercased()) pull requests"
        case .commits: return "No commits"
        case .branches: return "No other branches"
        case .worktrees: return "No worktrees"
        case .files: return "No files"
        }
    }
}

private struct EntryList: View {
    @Environment(Browser.self) private var browser
    @Environment(Library.self) private var library
    let entries: [Subject]
    let rows: [Row]

    var body: some View {
        RowList(
            key: browser.listKey, rows: rows, selection: browser.selection?.item,
            marked: Set(browser.picks.map(\.item)), menu: menu, onEnd: browser.loadMore,
            onPick: { id, pick in if let subject = subject(id) { browser.pick(subject, pick) } })
    }

    private func subject(_ id: String) -> Subject? { entries.first { $0.item == id } }

    private func menu(_ id: String) -> NSMenu? {
        guard let subject = subject(id) else { return nil }
        let menu = NSMenu()
        let browser = browser
        let library = library
        if let pr = subject.pull {
            menu.append(library.remarks, on: pr)
            menu.addItem(.separator())
        }
        if let url = subject.webURL {
            menu.append("Open on GitHub") { NSWorkspace.shared.open(url) }
            menu.append("Copy Link") { NSPasteboard.general.copy(url.absoluteString) }
        }
        switch subject.kind {
        case .pull(let pr, _):
            menu.append("Copy Branch Name") { NSPasteboard.general.copy(pr.headBranch) }
            if browser.repo == nil {
                menu.addItem(.separator())
                menu.append("Hide \(library.title(of: subject.repo)) from Inbox") { library.toggleMuted(subject.repo) }
            }
        case .commit(let commit): menu.append("Copy Commit Hash") { NSPasteboard.general.copy(commit.sha) }
        case .branch(let name, _): menu.append("Copy Branch Name") { NSPasteboard.general.copy(name) }
        case .worktree(let tree, _):
            menu.appendTools(for: URL(fileURLWithPath: tree.path))
            menu.append("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: tree.path)])
            }
            menu.append("Copy Path") { NSPasteboard.general.copy(tree.path) }
        case .span, .file, .saved: return nil
        }
        return menu
    }
}

@MainActor extension Row {
    static let strong = NSFont.systemFont(ofSize: 13.5, weight: .medium)
    fileprivate static let plain = NSFont.systemFont(ofSize: 13.5)
    static let small = NSFont.systemFont(ofSize: 12.5)
    fileprivate static let hash = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    // Who, which and when. The author is their picture, and the name is there for the pointer.
    static func pull(
        _ subject: Subject, _ pr: PullRequest, project: String?, reviewed: String?, face: Face, remark: Remark = .empty
    ) -> Row {
        var details = [Piece.avatar(pr.author, face)]
        if let project { details.append(Piece(text: project, font: small)) }
        // The number can go where there is little room. The reader names it too.
        details.append(Piece(text: "#\(pr.number)", color: Theme.faint, font: small, isOptional: true))
        details.append(Piece.time(pr.updated))
        if reviewed == pr.head {
            details.append(Piece(symbol: "checkmark", font: .systemFont(ofSize: 10, weight: .semibold)))
        } else if reviewed != nil {
            details.append(
                Piece(
                    text: "Updated", color: Theme.attention, font: small, substitute: "arrow.trianglehead.clockwise",
                    help: "Updated since your last review"))
        }
        return Row(
            id: subject.item, title: Piece(text: pr.title, color: Theme.text, font: strong), lines: 2,
            icon: Piece(glyph: pr.glyph, color: pr.color),
            remark: remark, details: details, trailing: delta(pr.additions, pr.deletions), help: pr.title
        )
    }

    static func commit(_ id: String, _ commit: Commit, number: Int? = nil) -> Row {
        Row(
            id: id, title: Piece(text: commit.subject, color: Theme.text, font: strong), lines: 2,
            icon: number.map {
                Piece(
                    text: String($0), color: Theme.faint,
                    font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium))
            }, iconWidth: 14,
            details: [Piece(text: commit.author, font: small), Piece.time(commit.date)],
            trailing: [Piece(text: String(commit.sha.prefix(7)), color: Theme.faint, font: hash)], help: commit.subject
        )
    }

    // The bar is there before the folder is measured, so the row keeps its height when the size arrives.
    fileprivate static func worktree(
        _ subject: Subject, _ tree: Worktree, _ stats: Stats?, _ usage: StorageUsage?, largest: Int64
    ) -> Row {
        let path = URL(fileURLWithPath: tree.path).abbreviated
        return Row(
            id: subject.item, title: Piece(text: tree.title, color: Theme.text, font: strong), truncation: .middle,
            details: [Piece(text: tree.isDetached ? "Detached at \(tree.sha.prefix(7))" : path, font: small)],
            trailing: stats.map {
                $0.files == 0
                    ? [Piece(text: "Clean", color: Theme.faint, font: small)] : delta($0.additions, $0.deletions)
            } ?? [], meter: Meter(usage, largest: largest), help: usage.map { "\(path)\n\($0.summary)" } ?? path
        )
    }

    fileprivate static func branch(_ subject: Subject, _ name: String, isCurrent: Bool, size: Int64?) -> Row {
        var trailing = isCurrent ? [Piece(text: "Current", font: small)] : []
        if let size {
            trailing.append(
                Piece(
                    text: size.size, color: Theme.faint, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
            )
        }
        let note = "The files at its tip take \(size?.size ?? ""). Branches share most files, so sizes do not add up."
        return Row(
            id: subject.item, title: Piece(text: name, color: Theme.text, font: plain), truncation: .middle,
            trailing: trailing, height: 34, help: size == nil ? name : "\(name)\n\(note)")
    }

    fileprivate static func node(_ node: Tree.Node, depth: Int, isExpanded: Bool) -> Row {
        let isFolder = node.children != nil
        let color = isFolder ? Theme.secondary : Theme.text
        let chevron = Piece(
            symbol: isExpanded ? "chevron.down" : "chevron.right", color: Theme.faint,
            font: .systemFont(ofSize: 9, weight: .semibold))
        return Row(
            id: node.path, title: Piece(text: node.name, color: color, font: .systemFont(ofSize: 13)),
            truncation: .middle, icon: isFolder ? chevron : nil, iconWidth: 10,
            indent: CGFloat(depth) * 14 + (isFolder ? 0 : 18), isSelectable: !isFolder, help: node.path
        )
    }

    fileprivate static func found(_ path: String) -> Row {
        Row(
            id: path, title: Piece(text: path, color: Theme.text, font: .systemFont(ofSize: 13)), truncation: .start,
            help: path)
    }
}

private struct FileTree: View {
    @Environment(Browser.self) private var browser
    @State private var found: [String]?
    let repo: Repository

    var body: some View {
        let ref = browser.ref(for: repo)
        let tree = browser.trees.value
        let expanded = browser.expanded[repo] ?? []
        Group {
            if found?.isEmpty == true {
                Message(title: "No matches")
            } else {
                Files(
                    repo: repo, ref: ref,
                    rows: found.map { $0.map(Row.found) } ?? tree?.rows(expanded: expanded).map {
                        .node($0.node, depth: $0.depth, isExpanded: expanded.contains($0.node.path))
                    } ?? [])
            }
        }
        .task(id: Lookup(query: browser.filter, count: tree?.paths.count ?? 0)) {
            let matcher = Matcher(browser.filter)
            guard !matcher.isEmpty, let paths = tree?.paths else {
                found = nil
                return
            }
            let result = await matcher.rank(paths, limit: 200)
            if !Task.isCancelled { found = result }
        }
    }

    private struct Lookup: Equatable {
        let query: String
        let count: Int
    }

    private struct Files: View {
        @Environment(Browser.self) private var browser
        let repo: Repository
        let ref: String
        let rows: [Row]

        var body: some View {
            let selection: String? = if case .file(let path, _)? = browser.selection?.kind { path } else { nil }
            RowList(key: browser.listKey, rows: rows, selection: selection) { path in
                if rows.first(where: { $0.id == path })?.isSelectable == true {
                    browser.open(Subject(repo: repo, kind: .file(path, ref: ref)))
                } else {
                    browser.expanded[repo, default: []].formSymmetricDifference([path])
                }
            }
        }
    }
}

struct PickerLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 5) {
            Text(title).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .semibold))
        }
        .foregroundStyle(Color.muted)
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 7, style: .continuous))
        .contentShape(.rect)
    }
}

struct BranchPicker: View {
    @Environment(Browser.self) private var browser
    @State private var isOpen = false
    @State private var filter = ""
    let repo: Repository
    let title, selection: String
    var includesHead = false
    let onSelect: (String) -> Void

    var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            PickerLabel(title: title)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { list }
    }

    private var list: some View {
        let matcher = Matcher(filter)
        let names = (includesHead ? ["HEAD"] : []) + (browser.branches.cached(repo) ?? []).map(\.name)
        let choices = matcher.rank(names, limit: 500) { matcher.score(label($0)) }
        return VStack(spacing: 8) {
            FilterField(prompt: "Find a branch", text: $filter, takesFocus: true) { command in
                guard command == #selector(NSResponder.insertNewline), let first = choices.first else { return false }
                choose(first)
                return true
            }
            .padding([.horizontal, .top], 10)
            RowList(key: filter, rows: choices.map(row), selection: selection, onSelect: choose)
        }
        .frame(width: 320, height: 360)
        .onAppear { filter = "" }
    }

    private func label(_ name: String) -> String { name == "HEAD" ? "Current checkout" : name }

    private func row(_ name: String) -> Row {
        Row(
            id: name, title: .init(text: label(name), color: Theme.text, font: .systemFont(ofSize: 13)),
            truncation: .middle,
            trailing: name == selection
                ? [.init(symbol: "checkmark", font: .systemFont(ofSize: 11, weight: .semibold))] : [], help: name
        )
    }

    private func choose(_ name: String) {
        isOpen = false
        onSelect(name)
    }
}
