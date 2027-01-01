import SwiftUI
import UIKit

// Something that can be done, for the menus of SwiftUI and those of UIKit.
struct Act: Identifiable {
    let title, symbol: String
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
    convenience init(_ groups: [[Act]]) {
        self.init(
            children: groups.filter { !$0.isEmpty }.map { group in
                UIMenu(
                    options: .displayInline,
                    children: group.map { act in
                        UIAction(title: act.title, image: UIImage(systemName: act.symbol)) { _ in act.run() }
                    })
            })
    }
}
