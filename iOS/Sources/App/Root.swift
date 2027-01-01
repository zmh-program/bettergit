import SwiftUI
import UIKit

struct Root: View {
    @Environment(Pocket.self) private var pocket
    @State private var stage: Stage
    @State private var isReady = false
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
                Stack(pocket).id(pocket.session)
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
            case .picture(let media): PictureSheet(media)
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
        .environment(\.openURL, OpenURLAction { [stage] in stage.follow($0) })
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
        .task(id: isReady ? stage.path : nil) {
            guard isReady, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            pocket.place = stage.record
        }
    }

    private func begin() async {
        guard !isReady, await pocket.ready() else { return }
        #if DEBUG
            if let link = Demo.link { stage.go(to: link) }
        #endif
        stage.restore(pocket.place)
        // It is kept again once it was shown for a while. A page that ends the app would end every start.
        pocket.place = nil
        let isAtStart = stage.path.isEmpty
        let isNew = pocket.account == nil && pocket.pinned.isEmpty && pocket.visited.isEmpty
        // In one step, so nothing else is seen before the welcome.
        var change = Transaction()
        change.disablesAnimations = true
        withTransaction(change) {
            isReady = true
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

// Everything one account opens, one page on top of the other.
private struct Stack: View {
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
        NavigationStack(path: $stage.path) {
            HomeScreen(pocket, library).navigationDestination(for: Route.self, destination: page)
        }
        .environment(inbox)
        .environment(library)
        .task { begin() }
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

    private func begin() {
        inbox.start()
        // Here already when the projects are opened, and for what is searched.
        library.start()
        let reading = pocket.reading
        ReviewImages.shared.files = nil
        if pocket.account != nil { ReviewImages.shared.files = { try await reading.data($0) } }
    }

    @ViewBuilder private func page(_ route: Route) -> some View {
        switch route {
        case .project(let project): ProjectScreen(project, in: pocket, library: library).id(project)
        case .pull(let id): ReaderScreen(id, in: pocket).id(id)
        case .projects: ProjectsScreen(pocket, library)
        case .diff(let source): ReaderScreen(source, in: pocket).id(source)
        case .file(let place): FileScreen(place, in: pocket).id(place)
        case .person(let login): PersonScreen(login, in: pocket).id(login)
        case .history(let place): HistoryScreen(place, in: pocket).id(place)
        case .word(let word, let project): WordScreen(word, project, in: pocket, library: library).id(route)
        }
    }
}
