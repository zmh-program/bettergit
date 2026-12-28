import AppKit
import BetterGitCore
import SwiftUI

@main
struct BetterGitApp: App {
    @State private var library = Library(
        backend: Reader.shared, autoWarm: .production, warmFile: WarmConfiguration.file)
    @State private var preferences = Preferences()

    init() { NSApplication.shared.setActivationPolicy(.regular) }

    var body: some Scene {
        WindowGroup {
            Shell(library: library, preferences: preferences)
                .onChange(of: preferences.language) { library.warmLanguageChanged(preferences.language) }
                .onChange(of: preferences.profile, initial: true) { library.insights.configure(preferences.profile) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    library.stopAutoWarm()
                }
        }
        .defaultSize(width: 1500, height: 940)
        .windowStyle(.hiddenTitleBar)
        .commands { ReaderCommands(preferences: preferences) }
        Settings { AgentSettings(preferences: preferences) }
    }
}
