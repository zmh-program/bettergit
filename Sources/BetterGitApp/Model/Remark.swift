import AppKit
import BetterGitCore
import Observation

// A personal mark, never a review submitted to GitHub.
enum Remark: String, CaseIterable {
    case empty, reviewed, doubted, important, later, skipped

    var title: String { rawValue.capitalized }
    // What it says to the pointer and to those who listen.
    var note: String { self == .empty ? "" : title }

    private var symbol: String {
        switch self {
        case .empty: "circle.fill"
        case .reviewed: "checkmark.circle.fill"
        case .doubted: "questionmark.circle.fill"
        case .important: "exclamationmark.circle.fill"
        case .later: "clock.circle.fill"
        case .skipped: "minus.circle.fill"
        }
    }

    // One for light and dark, as it stands out from rows of either as well as from the white sign on it.
    private var color: UInt32? {
        switch self {
        case .empty: nil
        case .reviewed: 0x28924F
        case .doubted: 0xCC6A0A
        case .important: 0xE2474D
        case .later: 0x3C7DE8
        case .skipped: 0x7F7F88
        }
    }

    // An empty remark has a picture too, a clear one. A menu gives it the room of the others, and the names line up.
    @MainActor var picture: NSImage? { Self.pictures[self] }
    @MainActor private static let pictures = Dictionary(
        uniqueKeysWithValues: allCases.compactMap { remark -> (Remark, NSImage)? in
            let colors = remark.color.map { [.white, NSColor(light: $0, dark: $0)] } ?? [NSColor.clear]
            return NSImage(systemSymbolName: remark.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(
                    .init(pointSize: 13, weight: .regular).applying(.init(paletteColors: colors))
                )
                .map { (remark, $0) }
        })
}

// The remarks of the reader, kept on this Mac. Each belongs to its pull request, whatever is pushed to that later.
@MainActor @Observable final class Remarks {
    private var kept: [String: String]
    @ObservationIgnored private let store: UserDefaults

    init(store: UserDefaults = .standard) {
        self.store = store
        kept = store.dictionary(forKey: "remarks") as? [String: String] ?? [:]
    }

    subscript(pr: PullRequest) -> Remark { kept[pr.id].flatMap(Remark.init) ?? .empty }

    func set(_ remark: Remark, on pr: PullRequest) {
        // An explicit Empty must win over a checkpoint from before the two controls shared a mark.
        guard kept[pr.id] != remark.rawValue else { return }
        kept[pr.id] = remark.rawValue
        store.set(kept, forKey: "remarks")
    }

    func restoreReview(on pr: PullRequest) {
        if kept[pr.id] == nil { set(.reviewed, on: pr) }
    }
}

extension NSMenu {
    // Names every remark and checks the one the pull request has. What tells them apart is the picture, so it is there
    // even where menus leave pictures out.
    @MainActor func append(_ library: Library, on pr: PullRequest) {
        addItem(.sectionHeader(title: "Mark"))
        for remark in Remark.allCases {
            let item = append(remark.title) { library.mark(pr, as: remark) }
            item.image = remark.picture
            item.state = library.remarks[pr] == remark ? .on : .off
            #if compiler(>=6.4)
                if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
            #endif
        }
    }
}
