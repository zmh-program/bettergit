import SwiftUI

@main
struct BetterGitApp: App {
    @State private var pocket = Pocket()

    var body: some Scene {
        WindowGroup {
            Home()
                .environment(pocket)
                .task { pocket.start() }
        }
    }
}
