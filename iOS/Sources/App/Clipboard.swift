import Observation
import SwiftUI
import UIKit

// Whether something was copied that is of use here. Only what kind of text there is gets asked for, which the system
// allows without a word. A paste button hands over the text itself.
@MainActor @Observable
final class Clipboard {
    private(set) var hasText = false
    private(set) var hasLink = false

    func look() {
        hasText = UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs
        Task {
            let patterns = try? await UIPasteboard.general.detectedPatterns(for: [\.probableWebURL])
            hasLink = patterns?.isEmpty == false
        }
    }
}

extension View {
    func watches(_ clipboard: Clipboard) -> some View { modifier(Watch(clipboard: clipboard)) }
}

private struct Watch: ViewModifier {
    let clipboard: Clipboard
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .onChange(of: phase, initial: true) { if phase == .active { clipboard.look() } }
            .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
                clipboard.look()
            }
    }
}

// A link that was copied needs no typing.
struct PasteRow: View {
    let onOpen: (ReviewLink) -> Void
    @State private var trouble: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Copied Link", systemImage: "link")
                Spacer(minLength: 8)
                PasteButton(supportedContentTypes: [.url, .plainText]) { providers in
                    providers.first?.loadAddress { open($0) }
                }
                .buttonBorderShape(.capsule).tint(Color.filled)
            }
            if let trouble { Text(trouble).font(.footnote).foregroundStyle(.secondary) }
        }
        .listRowSeparator(.hidden, edges: .top)
    }

    private func open(_ text: String?) {
        do {
            onOpen(try ReviewLink(text ?? ""))
            trouble = nil
        } catch {
            trouble = "This link doesn’t lead to a repository or a pull request on GitHub."
        }
    }
}

extension NSItemProvider {
    fileprivate func loadAddress(_ take: @escaping @MainActor @Sendable (String?) -> Void) {
        if canLoadObject(ofClass: URL.self) {
            _ = loadObject(ofClass: URL.self) { url, _ in Task { await take(url?.absoluteString) } }
        } else {
            _ = loadObject(ofClass: String.self) { text, _ in Task { await take(text) } }
        }
    }
}
