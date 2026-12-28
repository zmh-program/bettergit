import BetterGitCore
import SwiftUI

extension View {
    @MainActor func readerLaunches(in browser: Browser) -> some View {
        modifier(LaunchBridge(browser: browser))
    }
}

private struct LaunchBridge: ViewModifier {
    let browser: Browser
    @State private var task: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .onOpenURL { url in
                guard let ticket = LaunchTicket(receiving: url) else { return }
                task?.cancel()
                task = Task { @MainActor in
                    do {
                        let request = try await Reader.shared.resolve(
                            ticket.consume(), projects: browser.library.projects)
                        try Task.checkCancellation()
                        try await browser.openFromCLI(request)
                        try Task.checkCancellation()
                        try ticket.finish(error: nil)
                    } catch {
                        let cancelled = Task.isCancelled || error is CancellationError
                        try? ticket.finish(
                            error: cancelled ? "Opening the request was cancelled." : error.localizedDescription)
                    }
                }
            }
            .onDisappear { task?.cancel() }
    }
}
