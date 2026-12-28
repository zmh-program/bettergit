import BetterGitCore
import Foundation
import Observation

// Pages that are ready to show again, whichever reading they appear in next.
@MainActor
final class Shelf {
    private var pages: [Subject: Page] = [:]
    private var recent: [Subject] = []
    private let capacity: Int

    init(capacity: Int = 48) { self.capacity = capacity }

    func page(for subject: Subject) -> Page? { pages[subject] }

    func keep(_ page: Page) {
        guard page.phase == .ready else { return }
        pages[page.subject] = page
        recent.removeAll { $0 == page.subject }
        recent.append(page.subject)
        if recent.count > capacity { pages[recent.removeFirst()] = nil }
    }
}

// What a reading shows: one page, or several read one after another as chapters.
@MainActor @Observable
final class Book: Identifiable {
    let reading: Reading
    let chapters: [Page]
    var current: String?
    private(set) var chapter = 0
    // Told once every file is there, so the number does not run while they arrive.
    private(set) var tally = Tally(isComplete: false)

    @ObservationIgnored private let shelf: Shelf
    @ObservationIgnored private let owners: [String: Int]
    @ObservationIgnored private var sweep: Task<Void, Never>?
    @ObservationIgnored private var isActive = false

    init(_ reading: Reading, chapters: [Page], shelf: Shelf) {
        self.reading = reading
        self.chapters = chapters
        self.shelf = shelf
        owners = Dictionary(chapters.enumerated().map { ($1.subject.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // The first chapter arrives complete. The others follow while it is being read.
    static func open(_ reading: Reading, backend: any Backend, shelf: Shelf) async throws -> Book {
        let chapters = reading.subjects.map { shelf.page(for: $0) ?? Page($0, backend: backend) }
        if let first = chapters.first {
            do {
                try await first.open()
            } catch {
                if chapters.count == 1 || Task.isCancelled || error is CancellationError { throw error }
            }
            shelf.keep(first)
        }
        return Book(reading, chapters: chapters, shelf: shelf)
    }

    var page: Page? { chapters.count == 1 ? chapters[0] : nil }
    var isStack: Bool { chapters.count > 1 }

    // The discussion belongs to the pull request as a whole, so the first chapter carries it for all of them.
    var speaker: Page? { reading.pull == nil ? nil : chapters.first }

    func index(owning block: Block) -> Int? { owners[block.owner] }
    func page(owning block: Block) -> Page? { owners[block.owner].map { chapters[$0] } }

    func flow(_ sieve: Sieve) -> [Block] {
        chapters.flatMap { page in (page.cover.map { [$0] } ?? []) + page.flow(sieve) }
    }

    func files(_ sieve: Sieve) -> [Block] { chapters.flatMap { $0.files(sieve) } }

    func stats(_ sieve: Sieve) -> Stats { Stats(files(sieve).compactMap(\.change)) }

    func reckon(_ rules: Rules, counting sieve: Sieve) {
        guard !chapters.contains(where: { $0.phase == .waiting }) else { return }
        var sum = Tally()
        for block in files(sieve) { sum.add(block.tally(rules)) }
        if sum.isComplete, sum != tally { tally = sum }
    }

    func resume(onUpdate: @escaping (Page.Update) -> Void) {
        for page in chapters { page.onUpdate = onUpdate }
        guard !isActive else { return }
        isActive = true
        chapters.first.map(start)
        guard isStack else { return }
        sweep = Task {
            await Array(chapters.dropFirst()).forEach(atOnce: 2) { page in
                self.start(page)
                await page.settled()
                self.shelf.keep(page)
            }
        }
    }

    func suspend() {
        isActive = false
        sweep?.cancel()
        sweep = nil
        for page in chapters { page.suspend() }
    }

    func invalidate() { for page in chapters { page.invalidate() } }
    func refresh() { for page in chapters { page.refresh() } }
    func recover() { for page in chapters { page.recover() } }

    // Reading ahead of the sweep starts that chapter at once.
    func attend(_ index: Int) {
        guard chapters.indices.contains(index) else { return }
        if chapter != index { chapter = index }
        if isActive { start(chapters[index]) }
    }

    private func start(_ page: Page) {
        let isWhole =
            switch page.subject.scope {
            case .all?, .since?: true
            case .commit?, .span?, nil: false
            }
        page.resume(talks: isWhole || page === chapters.first)
    }
}
