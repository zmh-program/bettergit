import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let one = Repository.fixture("one")
private let two = Repository.fixture("two")
private let three = Repository.fixture("three")

@MainActor private func library(_ store: UserDefaults, _ backend: Fixture = Fixture()) -> Library {
    Library(backend: backend, store: store, folders: [])
}

@Test @MainActor func chosenProjectsKeepTheirOrder() async throws {
    try await withStore { store in
        let library = library(store)
        library.choose([two])
        library.keep(one)
        #expect(library.repositories == [two, one])
        library.keep(three)
        library.keep(two)
        #expect(library.repositories == [two, one, three])
        #expect(BetterGitAppTests.library(store).repositories == [two, one, three])

        library.choose([three, one, .fixture("four"), .fixture("alpha")])
        #expect(library.repositories.map(\.name) == ["one", "three", "alpha", "four"])
    }
}

@Test @MainActor func projectMovesToWhereItIsDropped() async throws {
    try await withStore { store in
        let library = library(store)
        library.choose([one, two, three])
        library.move(three, before: one)
        #expect(library.repositories == [three, one, two])
        library.move(three, before: nil)
        #expect(library.repositories == [one, two, three])
        library.move(one, before: three)
        #expect(library.repositories == [two, one, three])
        library.move(two, before: two)
        library.move(.fixture("stranger"), before: two)
        #expect(library.repositories == [two, one, three])
        #expect(BetterGitAppTests.library(store).repositories == [two, one, three])
    }
}

@Test @MainActor func projectDroppedAgainStaysWhereItWas() async throws {
    try await withStore { store in
        let library = library(store, Fixture(repositories: [one, two]))
        library.choose([one, two])
        #expect(await library.add(URL(fileURLWithPath: one.path)) == .project(one))
        #expect(library.repositories == [one, two])
    }
}

@Test @MainActor func logoFoundInAProjectIsThereAtTheNextLaunch() async throws {
    try await withStore { store in
        let backend = Fixture(logo: { repo in
            repo == one ? ProjectLogo(data: Data("mark".utf8), path: "/fixture/one/public/favicon.png") : nil
        })
        let library = library(store, backend)
        library.choose([one, two])
        #expect(library.logo(of: one) == nil)
        await library.findLogos()
        #expect(library.logo(of: one) == Data("mark".utf8) && library.logo(of: two) == nil)
        #expect(library.logoPath(of: one) == "public/favicon.png")

        let next = BetterGitAppTests.library(store)
        #expect(next.logo(of: one) == Data("mark".utf8))
    }
}

@Test @MainActor func logosArriveTogether() async throws {
    try await withStore { store in
        let backend = Fixture(logo: { repo in
            try? await Task.sleep(for: .milliseconds(repo == one ? 5 : repo == two ? 30 : 60))
            return ProjectLogo(data: Data(repo.name.utf8), path: "logo.png")
        })
        let library = library(store, backend)
        library.choose([one, two, three])
        let search = Task { await library.findLogos() }
        var counts: [Int] = []
        while !search.isCancelled, counts.last != 3 {
            let count = [one, two, three].filter { library.logo(of: $0) != nil }.count
            if counts.last != count { counts.append(count) }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(counts == [0, 3])
    }
}

@Test @MainActor func nameAndLogoOfAProjectCanBeReplaced() async throws {
    try await withStore { store in
        let backend = Fixture(logo: { _ in ProjectLogo(data: Data("found".utf8), path: "logo.svg") })
        let library = library(store, backend)
        library.choose([one])
        await library.findLogos()
        #expect(library.title(of: one) == "one" && library.look(of: one) == Library.Look())

        library.rename(one, to: "  Alpha ")
        #expect(library.title(of: one) == "Alpha")
        try await library.setImage(URL(fileURLWithPath: "/pictures/mine.png"), for: one)
        #expect(library.logo(of: one) == Data("mine.png".utf8))
        await #expect(throws: Fixture.Failure.self) {
            try await library.setImage(URL(fileURLWithPath: "/pictures/notes.txt"), for: one)
        }
        #expect(library.logo(of: one) == Data("mine.png".utf8))

        let next = BetterGitAppTests.library(store)
        #expect(next.title(of: one) == "Alpha" && next.logo(of: one) == Data("mine.png".utf8))

        library.setMark(.letters, for: one)
        #expect(library.logo(of: one) == nil)
        library.setMark(.found, for: one)
        #expect(library.logo(of: one) == Data("found".utf8))
        library.rename(one, to: " ")
        #expect(library.title(of: one) == "one" && library.look(of: one) == Library.Look())
        #expect(BetterGitAppTests.library(store).looks.isEmpty)
    }
}

@Test @MainActor func lettersStandForAProjectWithoutALogo() {
    #expect(Library.letters(of: "acme-monorepo") == "AM")
    #expect(Library.letters(of: "bettergit") == "B")
    #expect(Library.letters(of: "Better Git") == "BG")
    #expect(Library.letters(of: "map_atlas.web") == "MA")
    #expect(Library.letters(of: "") == "")
}
