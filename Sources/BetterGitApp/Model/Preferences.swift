import BetterGitCore
import Foundation
import Observation

struct Panes: Equatable {
    var sidebar = true, list = true, files = true
}

// What stays out of the reader.
struct Sieve: Equatable {
    var categories: Set<BetterGitCore.Category> = []
    var folders: [String: [String]] = [:]

    func admits(_ block: Block, in repo: Repository) -> Bool {
        guard block.categories.isDisjoint(with: categories) else { return false }
        guard let hidden = folders[repo.path], !hidden.isEmpty else { return true }
        return !hidden.contains { block.path.hasPrefix($0 + "/") }
    }
}

@MainActor @Observable
final class Preferences {
    var fontSize: CGFloat { didSet { store.set(Double(fontSize), forKey: "fontSize") } }
    var isSplit: Bool { didSet { store.set(isSplit, forKey: "split") } }
    var rendersDocuments: Bool { didSet { store.set(!rendersDocuments, forKey: "sources") } }
    var readsMeaning: Bool { didSet { store.set(!readsMeaning, forKey: "plainDiffs") } }
    var highlightsChanges: Bool { didSet { store.set(!highlightsChanges, forKey: "plainImages") } }
    var rules: Rules {
        didSet {
            store.set(!rules.isOn, forKey: "exact")
            store.set(rules.saved, forKey: "rules")
        }
    }
    var comparison: Contrast { didSet { store.set(comparison.rawValue, forKey: "comparison") } }
    var excluded: Set<BetterGitCore.Category> { didSet { store.set(excluded.map(\.rawValue), forKey: "excluded") } }
    var hidesExcluded: Bool { didSet { store.set(hidesExcluded, forKey: "hidesExcluded") } }
    var combines: Bool { didSet { store.set(!combines, forKey: "separates") } }
    var language: InsightLanguage { didSet { store.set(language.rawValue, forKey: "language") } }
    var profile: AgentProfile { didSet { profile.save(in: store) } }

    func selectAgent(_ agent: ReviewAgent) {
        guard agent.canRun, agent != profile.agent else { return }
        profile = .saved(in: store, agent: agent)
    }
    private(set) var concealed: [String: [String]] { didSet { store.set(concealed, forKey: "concealed") } }

    @ObservationIgnored var panes: Panes {
        didSet { store.set([panes.sidebar, panes.list, panes.files], forKey: "panes") }
    }
    @ObservationIgnored private let store: UserDefaults

    init(store: UserDefaults = .standard) {
        self.store = store
        profile = .saved(in: store)
        let size = store.double(forKey: "fontSize")
        fontSize = size > 0 ? size : 14
        isSplit = store.bool(forKey: "split")
        rendersDocuments = !store.bool(forKey: "sources")
        readsMeaning = !store.bool(forKey: "plainDiffs")
        highlightsChanges = !store.bool(forKey: "plainImages")
        rules = Rules(
            isOn: !store.bool(forKey: "exact"), saved: store.dictionary(forKey: "rules") as? [String: Int] ?? [:])
        comparison = store.string(forKey: "comparison").flatMap(Contrast.init) ?? .beside
        excluded =
            store.stringArray(forKey: "excluded").map { Set($0.compactMap(BetterGitCore.Category.init)) }
            ?? Set(BetterGitCore.Category.allCases)
        hidesExcluded = store.bool(forKey: "hidesExcluded")
        combines = !store.bool(forKey: "separates")
        language = store.string(forKey: "language").flatMap(InsightLanguage.init) ?? .simplifiedChinese
        concealed = store.dictionary(forKey: "concealed") as? [String: [String]] ?? [:]
        let saved = store.array(forKey: "panes") as? [Bool] ?? []
        panes = saved.count == 3 ? Panes(sidebar: saved[0], list: saved[1], files: saved[2]) : Panes()
    }

    var style: Style {
        Style(
            size: fontSize, isSplit: isSplit, rendersDocuments: rendersDocuments, readsMeaning: readsMeaning,
            comparison: comparison, rules: rules)
    }
    var hidden: Set<BetterGitCore.Category> { hidesExcluded ? excluded : [] }
    var sieve: Sieve { Sieve(categories: hidden, folders: concealed) }
    var production: Sieve { Sieve(categories: excluded, folders: concealed) }

    func zoom(_ delta: CGFloat) { fontSize = min(24, max(11, fontSize + delta)) }

    func toggle(_ category: BetterGitCore.Category) {
        if excluded.remove(category) == nil { excluded.insert(category) }
    }

    func concealed(in repo: Repository) -> [String] { concealed[repo.path] ?? [] }

    func conceal(_ folder: String, in repo: Repository) {
        guard !folder.isEmpty else { return }
        let kept = concealed(in: repo).filter { !$0.hasPrefix(folder + "/") && $0 != folder }
        concealed[repo.path] = (kept + [folder]).sorted()
    }

    func reveal(_ folder: String?, in repo: Repository) {
        let kept = folder.map { name in concealed(in: repo).filter { $0 != name } } ?? []
        concealed[repo.path] = kept.isEmpty ? nil : kept
    }
}
