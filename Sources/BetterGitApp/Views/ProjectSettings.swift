import BetterGitCore
import SwiftUI

// How one project is shown, and what it takes on this Mac.
struct ProjectSettings: View {
    @Environment(Library.self) private var library
    @Environment(Browser.self) private var browser
    @State private var name = ""
    @State private var isChoosing = false
    @State private var problem: String?
    @State private var trees: [Worktree]?
    @State private var branches: [Branch]?
    let repo: Repository

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                ProjectMark(repo: repo, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(library.title(of: repo)).font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.ink).lineLimit(1)
                    Text(URL(fileURLWithPath: repo.path).abbreviated).font(.system(size: 12.5))
                        .foregroundStyle(Color.muted).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 22).padding(.top, 22).padding(.bottom, 18)
            Rectangle().fill(Color.hairline).frame(height: 1)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 16) {
                GridRow {
                    label("Name")
                    TextField(repo.name, text: $name)
                        .textFieldStyle(.plain).font(.system(size: 13.5)).foregroundStyle(Color.ink)
                        .padding(.horizontal, 9).frame(height: 28)
                        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 7, style: .continuous))
                        .accessibilityLabel("Name")
                }
                GridRow {
                    label("Logo")
                    logo
                }
                if repo.slug != nil, !library.isVisiting(repo) {
                    GridRow {
                        label("Inbox")
                        Toggle(
                            "Show its pull requests in Inbox",
                            isOn: Binding {
                                !library.isMuted(repo)
                            } set: { isShown in
                                if isShown == library.isMuted(repo) { library.toggleMuted(repo) }
                            }
                        )
                        .toggleStyle(.checkbox).font(.system(size: 13))
                    }
                }
                if library.canAutoWarm(repo) {
                    GridRow(alignment: .top) {
                        label("Review")
                        VStack(alignment: .leading, spacing: 5) {
                            Toggle(
                                "Prepare PR guides automatically",
                                isOn: Binding {
                                    library.isAutoWarming(repo)
                                } set: { enabled in
                                    library.setAutoWarm(enabled, for: repo)
                                }
                            )
                            .toggleStyle(.checkbox).font(.system(size: 13))
                            Text(
                                "Agent sends PR text and code excerpts to DeepSeek for PRs updated in the last \(library.warmLookbackDays) days. Uses API credits."
                            )
                            .fixedSize(horizontal: false, vertical: true)
                            Text(library.autoWarmStatus(repo)).fontWeight(.medium)
                        }
                        .font(.system(size: 12.5)).foregroundStyle(Color.muted)
                    }
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 18)
            Rectangle().fill(Color.hairline).frame(height: 1)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 16) {
                GridRow {
                    label("On disk")
                    StorageSummary(trees: trees ?? [], columns: 2)
                }
                GridRow {
                    label("Branches")
                    Text(branchCount).font(.system(size: 13)).monospacedDigit().foregroundStyle(Color.ink)
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 18)
            Rectangle().fill(Color.hairline).frame(height: 1)
            HStack {
                Button(library.isVisiting(repo) ? "Close Project" : "Remove from Sidebar", role: .destructive) {
                    if browser.repo == repo { browser.go(.inbox) }
                    library.remove(repo)
                    browser.settings = nil
                }
                Spacer()
                Button("Done") { browser.settings = nil }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .frame(height: 56)
        }
        .frame(width: 500)
        .background(Color.surface)
        .onAppear { name = library.look(of: repo).name ?? "" }
        .onChange(of: name) { library.rename(repo, to: name) }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result { choose(url) }
        }
        .task {
            let backend = library.backend
            async let found = try? backend.worktrees(repo)
            async let heads = try? backend.branches(repo)
            (trees, branches) = (await found ?? [], await heads ?? [])
            library.footprint.measure(trees ?? [], in: repo)
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Color.muted).frame(width: 64, alignment: .leading)
            .gridColumnAlignment(.leading)
    }

    private var logo: some View {
        let mark = library.look(of: repo).mark
        return VStack(alignment: .leading, spacing: 8) {
            Segments(
                items: [(Library.Look.Mark.found, "Detected"), (.image, "Image…"), (.letters, "Letters")],
                selection: mark, isCompact: true
            ) { choice in
                problem = nil
                if choice == .image { isChoosing = true } else { library.setMark(choice, for: repo) }
            }
            Text(problem ?? note(mark)).font(.system(size: 12.5))
                .foregroundStyle(problem == nil ? Color.muted : Color(nsColor: Theme.warning))
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func note(_ mark: Library.Look.Mark) -> String {
        switch mark {
        case .found:
            library.logoPath(of: repo).map { "Found at \($0)" }
                ?? "No logo was found in this repository, so its letters are shown."
        case .image: "Your own image is shown in place of what the repository holds."
        case .letters: "The first letters of the name are shown."
        }
    }

    private var branchCount: String {
        guard let branches else { return "–" }
        let local = branches.filter { !$0.remote }.count
        return "\(local) local · \(branches.count - local) remote"
    }

    private func choose(_ url: URL) {
        Task {
            do {
                try await library.setImage(url, for: repo)
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
