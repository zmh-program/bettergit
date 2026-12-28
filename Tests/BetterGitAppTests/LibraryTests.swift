import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let one = Repository.fixture("one")
private let two = Repository.fixture("two")
private let three = Repository(path: "/elsewhere/three", slug: nil)

@Test @MainActor func nothingIsListedUntilItIsChosen() async throws {
    try await withStore { store in
        let backend = Fixture(repositories: [one, two], fetch: { [.fixture(1, in: $0.slug ?? "")] })
        let library = Library(backend: backend, store: store, folders: ["/fixture"])
        #expect(!library.isSetUp)
        await library.start()
        try await reach { !library.isRefreshing }
        #expect(library.repositories.isEmpty && library.inbox.isEmpty)
        #expect(library.candidates.map(\.repo) == [one, two])

        library.choose([two])
        #expect(library.repositories == [two] && library.isSetUp)
        try await reach { library.inbox.map(\.repo) == [two] }
        let next = Library(backend: backend, store: store, folders: ["/fixture"])
        #expect(next.repositories == [two] && next.isSetUp)
    }
}

@Test @MainActor func openedProjectsStayOutOfTheChosenOnes() async throws {
    try await withStore { store in
        let library = Library(backend: Fixture(repositories: [one, two]), store: store, folders: [])
        library.choose([one])
        library.visit(two)
        library.visit(two)
        library.visit(one)
        #expect(library.visitors == [two] && library.isVisiting(two))
        #expect(library.projects == [one, two])
        #expect(Library(backend: Fixture(), store: store, folders: []).repositories == [one])

        library.keep(two)
        #expect(library.repositories == [one, two] && library.visitors.isEmpty)
        library.remove(one)
        #expect(Library(backend: Fixture(), store: store, folders: []).repositories == [two])
    }
}

@Test @MainActor func foldersDecideWhereProjectsAreLookedFor() async throws {
    try await withStore { store in
        let backend = Fixture(repositories: [one, two, three])
        let library = Library(backend: backend, store: store, folders: ["/fixture"])
        await library.discover()
        #expect(library.candidates.map(\.repo) == [one, two])
        #expect(library.candidates.allSatisfy { $0.folder == "/fixture" })

        await library.addFolder("/elsewhere")
        #expect(library.candidates.map(\.repo) == [one, two, three])
        #expect(Library(backend: backend, store: store).folders == ["/fixture", "/elsewhere"])

        library.choose([one])
        await library.removeFolder("/fixture")
        #expect(library.candidates.map(\.repo) == [three, one])
        #expect(library.repositories == [one])
    }
}

@Test @MainActor func addedFolderIsAProjectOrAPlaceToLook() async throws {
    try await withStore { store in
        let library = Library(backend: Fixture(repositories: [one, two, three]), store: store, folders: [])
        #expect(await library.add(URL(fileURLWithPath: "/elsewhere/three")) == .project(three))
        #expect(library.repositories == [three])
        #expect(await library.add(URL(fileURLWithPath: "/fixture")) == .folder("/fixture"))
        #expect(library.folders == ["/fixture"] && library.repositories == [three])
        #expect(library.candidates.map(\.repo) == [one, two, three])
        #expect(await library.add(URL(fileURLWithPath: "/nowhere")) == .nothing)
        #expect(library.failure == "Not available")
    }
}
