import SwiftUI
import UIKit

// Something that can be done, for the menus of SwiftUI and those of UIKit.
struct Act: Identifiable {
    let title, symbol: String
    // What it is called when read out, where the title is too short to tell.
    var spoken: String?
    let run: @MainActor () -> Void
    var id: String { title }

    init(_ title: String, _ symbol: String, run: @escaping @MainActor () -> Void) {
        (self.title, self.symbol, self.run) = (title, symbol, run)
    }

    @MainActor static func copy(_ title: String, _ text: String) -> Act {
        Act(title, "doc.on.doc") { UIPasteboard.general.string = text }
    }

    @MainActor static func web(_ url: URL) -> Act {
        Act("Open on GitHub", "arrow.up.right") { UIApplication.shared.open(url) }
    }

    // What every page of GitHub offers, for a menu of UIKit.
    @MainActor static func page(_ url: URL) -> [Act] {
        var web = Act("GitHub", "arrow.up.right") { UIApplication.shared.open(url) }
        web.spoken = "Open on GitHub"
        return [
            web,
            Act("Share…", "square.and.arrow.up") {
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                guard var top = scenes.compactMap(\.keyWindow).first?.rootViewController else { return }
                while let next = top.presentedViewController { top = next }
                let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                sheet.popoverPresentationController?.sourceView = top.view
                top.present(sheet, animated: true)
            },
            Act("Copy Link", "link") { UIPasteboard.general.url = url },
        ]
    }

    @MainActor var action: UIAction {
        let action = UIAction(title: title, image: UIImage(systemName: symbol)) { _ in run() }
        action.accessibilityLabel = spoken
        return action
    }
}

struct ActList: View {
    let groups: [[Act]]

    var body: some View {
        ForEach(groups.indices, id: \.self) { index in
            Section {
                ForEach(groups[index]) { Button($0.title, systemImage: $0.symbol, action: $0.run) }
            }
        }
    }
}

extension UIMenu {
    // The last group can stand side by side, which leaves a menu the room of two lines for what it is about.
    convenience init(_ groups: [[Act]], row: [Act] = []) {
        let side = UIMenu(options: .displayInline, children: row.map(\.action))
        side.preferredElementSize = .medium
        self.init(
            children: groups.filter { !$0.isEmpty }.map { group in
                UIMenu(options: .displayInline, children: group.map(\.action))
            } + (row.isEmpty ? [] : [side]))
    }
}
