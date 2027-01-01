import SwiftUI

@main
struct BetterGitApp: App {
    @State private var pocket: Pocket = {
        #if DEBUG
            if let demo = Demo.pocket() { return demo }
        #endif
        return Pocket()
    }()

    var body: some Scene {
        WindowGroup { Root(pocket).environment(pocket) }
    }
}
