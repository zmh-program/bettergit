import BetterGitCore
import SwiftUI

// Chooses which of the repositories found on this Mac are kept in the sidebar.
struct ProjectChooser: View {
    @Environment(Library.self) private var library
    @Environment(Browser.self) private var browser
    @State private var chosen: Set<String> = []
    @State private var isEdited = false
    @State private var filter = ""
    @State private var isAdding = false

    private static let recency: TimeInterval = 30 * 86_400

    var body: some View {
        let groups = groups
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Projects").font(.system(size: 19, weight: .semibold)).foregroundStyle(Color.ink)
                Text("Choose the repositories to keep in the sidebar. The others stay one search away.")
                    .font(.system(size: 13)).foregroundStyle(Color.muted)
            }
            .padding(.horizontal, 22).padding(.top, 22).padding(.bottom, 14)
            HStack(spacing: 6) {
                FilterField(prompt: "Filter repositories", text: $filter, takesFocus: true)
                preset("Recent", recent)
                preset("All", Set(library.candidates.map(\.id)))
                preset("None", [])
            }
            .padding(.horizontal, 18).padding(.bottom, 10)
            Rectangle().fill(Color.hairline).frame(height: 1)
            if groups.isEmpty {
                empty
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groups, id: \.folder) { group in
                            caption(group.folder, count: group.items.count)
                            ForEach(group.items) { item in row(item) }
                        }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 10)
                    .background { FloatingScroller() }
                }
            }
            Rectangle().fill(Color.hairline).frame(height: 1)
            HStack(spacing: 10) {
                Button("Add Folder…") { isAdding = true }
                Lingering(isActive: library.isDiscovering) { ProgressView().controlSize(.small) }
                Spacer()
                Text(Subject.count(chosen.count, "project")).font(.system(size: 12.5)).monospacedDigit()
                    .foregroundStyle(Color.muted)
                Button("Cancel", role: .cancel) { browser.showsProjects = false }.keyboardShortcut(.cancelAction)
                Button("Done", action: finish).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .frame(height: 56)
        }
        .frame(width: 580, height: 660)
        .background(Color.surface)
        .fileImporter(isPresented: $isAdding, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { add(url) }
        }
        .onChange(of: library.candidates, initial: true) { if !isEdited { chosen = initial } }
    }

    private var initial: Set<String> { library.isSetUp ? Set(library.repositories.map(\.path)) : recent }

    // What was worked on lately, or the latest few when nothing was.
    private var recent: Set<String> {
        let active = library.candidates.filter { $0.active.map { -$0.timeIntervalSinceNow < Self.recency } ?? false }
        let latest = library.candidates.sorted { $0.active ?? .distantPast > $1.active ?? .distantPast }.prefix(6)
        return Set((active.isEmpty ? Array(latest) : active).map(\.id))
    }

    private var groups: [(folder: String, items: [Library.Candidate])] {
        let matcher = Matcher(filter)
        let shown = library.candidates.filter {
            matcher.isEmpty || matcher.matches("\($0.repo.name) \($0.repo.slug ?? "")")
        }
        return Dictionary(grouping: shown, by: \.folder)
            .map { folder, items in (folder, items.sorted { $0.active ?? .distantPast > $1.active ?? .distantPast }) }
            .sorted { ($0.folder.isEmpty ? 1 : 0, $0.folder) < ($1.folder.isEmpty ? 1 : 0, $1.folder) }
    }

    private var empty: some View {
        Group {
            if library.isDiscovering {
                RowBones()
            } else if library.candidates.isEmpty {
                Message(
                    title: "No repositories found", detail: "Add a folder that holds your Git repositories.",
                    action: ("Add Folder…", { isAdding = true }))
            } else {
                Message(title: "No matches")
            }
        }
    }

    private func preset(_ title: String, _ items: Set<String>) -> some View {
        Button {
            (chosen, isEdited) = (items, true)
        } label: {
            Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.muted)
                .padding(.horizontal, 10).frame(height: 30)
                .background(Color.primary.opacity(chosen == items ? 0.09 : 0.05), in: .rect(cornerRadius: 8))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func caption(_ folder: String, count: Int) -> some View {
        HStack(spacing: 8) {
            Text(folder.isEmpty ? "Elsewhere" : URL(fileURLWithPath: folder).abbreviated)
                .lineLimit(1).truncationMode(.head)
            Text(String(count)).monospacedDigit().foregroundStyle(Color.faint)
            Spacer(minLength: 0)
            if !folder.isEmpty {
                Button("Stop Looking Here") { Task { await library.removeFolder(folder) } }
                    .buttonStyle(.plain).foregroundStyle(Color.faint)
                    .help("Leave this folder out. Projects you keep stay in the sidebar.")
            }
        }
        .font(.system(size: 12)).foregroundStyle(Color.muted)
        .padding(.horizontal, 12)
        .frame(height: 34, alignment: .bottom)
        .padding(.bottom, 6)
    }

    private func row(_ item: Library.Candidate) -> some View {
        let isOn = chosen.contains(item.id)
        return Button {
            chosen.formSymmetricDifference([item.id])
            isEdited = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15)).foregroundStyle(isOn ? Color.ink : Color.faint)
                Text(item.repo.name).font(.system(size: 13.5, weight: isOn ? .medium : .regular))
                    .foregroundStyle(Color.ink).lineLimit(1)
                if let slug = item.repo.slug {
                    Text(slug).font(.system(size: 12.5)).foregroundStyle(Color.faint).lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if let active = item.active {
                    Text(active.age).time().font(.system(size: 12.5)).monospacedDigit()
                        .help("Last activity \(active.formatted(date: .abbreviated, time: .shortened))")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Color.primary.opacity(isOn ? 0.05 : 0), in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(URL(fileURLWithPath: item.repo.path).abbreviated)
    }

    private func add(_ url: URL) {
        Task {
            if case .project(let repo) = await library.add(url) {
                chosen.insert(repo.path)
                isEdited = true
            }
        }
    }

    private func finish() {
        let kept = library.candidates.filter { chosen.contains($0.id) }.map(\.repo)
        library.choose(kept)
        if let repo = browser.repo, !library.projects.contains(repo) { browser.go(.inbox) }
        browser.showsProjects = false
    }
}
