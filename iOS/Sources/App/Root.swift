import SwiftUI
import UIKit

struct Root: View {
    @Environment(Pocket.self) private var pocket
    @State private var stage: Stage
    @State private var isReady = false
    // Whether what was open the last time stands in its place.
    @State private var isSettled = false
    // Counts how often the Keychain was asked.
    @State private var attempt = 0
    @State private var showsWelcome = false
    @Environment(\.scenePhase) private var phase
    // A guest who went on without an account is not asked again.
    @AppStorage("welcomed") private var isWelcomed = false
    @AppStorage(Appearance.key) private var appearance = Appearance.system

    init(_ pocket: Pocket) { _stage = State(initialValue: Stage(pocket)) }

    var body: some View {
        Group {
            if isReady {
                Panes(pocket).id(pocket.session)
                    .overlay {
                        // The tabs would show for a moment before a page that stands above them hides them.
                        if !isSettled { Color(.systemBackground).ignoresSafeArea() }
                    }
                    .task { isSettled = true }
            } else if let trouble = pocket.trouble {
                // Without the account it would look as if everything was lost.
                ContentUnavailableView {
                    Label("Couldn’t Read Your Sign-In", systemImage: "lock")
                } description: {
                    Text("\(trouble) Everything saved is still here.")
                } actions: {
                    Button("Try Again") { attempt += 1 }.buttonStyle(.bordered)
                }
            } else {
                // It takes a moment to read who is signed in, and what they had open comes back in one step.
                Color(.systemBackground).ignoresSafeArea()
            }
        }
        .sheet(item: $stage.sheet) { sheet in
            switch sheet {
            case .settings: SettingsScreen()
            case .signIn: SignInSheet()
            case .picker: PickerScreen()
            }
        }
        .fullScreenCover(isPresented: $showsWelcome) {
            Welcome {
                isWelcomed = pocket.account == nil
                showsWelcome = false
            }
        }
        .alert("Couldn’t Open the Link", isPresented: isTroubled) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(stage.trouble ?? "")
        }
        .environment(stage)
        .sensoryFeedback(.selection, trigger: stage.ticks)
        .onOpenURL { url in
            showsWelcome = false
            stage.open(url)
        }
        .onChange(of: appearance, initial: true) { appearance.apply() }
        .onChange(of: phase) {
            if phase == .active, pocket.trouble != nil { attempt += 1 }
            if phase == .background, isReady { pocket.place = stage.record }
        }
        .task(id: attempt) { await begin() }
        .task(id: isReady ? stage.record : nil) {
            guard isReady, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            pocket.place = stage.record
        }
    }

    private func begin() async {
        guard !isReady, await pocket.ready() else { return }
        #if DEBUG
            if let link = Demo.link { stage.open(link) }
        #endif
        stage.restore(pocket.place)
        // It is kept again once it was shown for a while. A page that ends the app would end every start.
        pocket.place = nil
        let isAtStart = stage.path(stage.pane).isEmpty
        let isNew = pocket.account == nil && pocket.pinned.isEmpty && pocket.visited.isEmpty
        // In one step, so nothing else is seen before the welcome.
        var change = Transaction()
        change.disablesAnimations = true
        withTransaction(change) {
            (isReady, isSettled) = (true, isAtStart)
            showsWelcome = isNew && !isWelcomed && isAtStart
        }
        await pocket.completeAccount()
    }

    private var isTroubled: Binding<Bool> {
        Binding(get: { stage.trouble != nil }, set: { if !$0 { stage.trouble = nil } })
    }
}

enum Appearance: String, CaseIterable {
    case system, light, dark

    static let key = "appearance"

    var title: String { rawValue.capitalized }

    // Set on the window, so it also reaches the sheets and pages that are made without SwiftUI.
    @MainActor func apply() {
        let style: UIUserInterfaceStyle =
            switch self {
            case .system: .unspecified
            case .light: .light
            case .dark: .dark
            }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }
}

// The tabs of one account.
private struct Panes: View {
    @Environment(Pocket.self) private var pocket
    @Environment(Stage.self) private var stage
    @Environment(\.scenePhase) private var phase
    @State private var inbox: InboxModel
    @State private var library: RepositoriesModel

    init(_ pocket: Pocket) {
        _inbox = State(initialValue: InboxModel(pocket))
        _library = State(initialValue: RepositoriesModel(pocket))
    }

    var body: some View {
        @Bindable var stage = stage
        TabView(selection: $stage.pane) {
            Tab("Inbox", systemImage: "tray", value: Pane.inbox) { stack(.inbox) { InboxScreen() } }
                .badge(inbox.unread.count)
            Tab("Projects", systemImage: "folder", value: Pane.projects) { stack(.projects) { ProjectsScreen() } }
            Tab(value: Pane.search, role: .search) { stack(.search) { SearchScreen(pocket, library) } }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .environment(inbox)
        .environment(library)
        .task { inbox.start() }
        .onChange(of: Set(pocket.pinned)) { old, new in if !new.isSubset(of: old) { inbox.reload() } }
        .onChange(of: pocket.renewals) { inbox.reload() }
        .onChange(of: pocket.choices) {
            inbox.reload()
            library.reload()
        }
        .onChange(of: pocket.downloadsInbox) { if pocket.downloadsInbox { inbox.reload() } }
        .onChange(of: pocket.reconnections) { inbox.reload() }
        .onChange(of: phase) { if phase == .active { inbox.refreshIfStale() } }
    }

    private func stack(_ pane: Pane, @ViewBuilder _ root: @escaping () -> some View) -> some View {
        NavigationStack(path: Binding(get: { stage.path(pane) }, set: { stage.setPath($0, of: pane) })) {
            root().navigationDestination(for: Route.self) { route in
                switch route {
                case .project(let project): ProjectScreen(project, in: pocket, library: library).id(project)
                case .pull(let id): ReaderScreen(id, in: pocket).id(id)
                case .repositories: RepositoriesScreen()
                }
            }
        }
    }
}
