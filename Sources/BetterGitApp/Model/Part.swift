import BetterGitCore

// What a change is made of, in the order it asks for attention: the code first, then what goes with it, and last
// what a tool wrote.
enum Part: Int, CaseIterable, Comparable {
    case code, tests, migrations, docs, generated, lockfiles

    // A file of two kinds belongs with the one that asks for less.
    init(_ categories: Set<BetterGitCore.Category>) {
        self = categories.map(Part.init).max() ?? .code
    }

    private init(_ category: BetterGitCore.Category) {
        self =
            switch category {
            case .tests: .tests
            case .migrations: .migrations
            case .docs: .docs
            case .generated: .generated
            case .lockfiles: .lockfiles
            }
    }

    var title: String {
        switch self {
        case .code: "Code"
        case .tests: "Tests"
        case .migrations: "Migrations"
        case .docs: "Docs"
        case .generated: "Generated"
        case .lockfiles: "Lockfiles"
        }
    }

    // What a file of the part is called where it is read. The code needs no name.
    var tag: String? {
        switch self {
        case .code: nil
        case .tests: "Test"
        case .migrations: "Migration"
        case .docs: "Docs"
        case .generated: "Generated"
        case .lockfiles: "Lockfile"
        }
    }

    static func < (lhs: Part, rhs: Part) -> Bool { lhs.rawValue < rhs.rawValue }
}
