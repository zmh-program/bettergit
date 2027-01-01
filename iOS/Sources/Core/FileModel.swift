import Foundation
import Observation

// One file of a repository at one commit, with what is declared in it and who wrote it.
@MainActor @Observable
final class FileModel {
    struct Place: Codable, Hashable, Sendable {
        let project: Project
        let path: String
        // The commit or branch it is read at. Without one it is the newest on the main branch.
        var commit: String?
        // What is in it, where that is known already.
        var sha: String?
        var line: Int?
        // What was looked for, where its line is not known.
        var words: String?

        var name: String { String(path[(path.lastIndex(of: "/").map(path.index(after:)) ?? path.startIndex)...]) }
        var folder: String { path.lastIndex(of: "/").map { String(path[..<$0]) } ?? "" }
        var url: URL {
            let page = project.url.appending(path: "blob/\(commit ?? "HEAD")/\(path)")
            return line.map { URL(string: "\(page.absoluteString)#L\($0)") ?? page } ?? page
        }
    }

    enum Content: Sendable {
        case text(SourceFile)
        // A picture, or something that can only be told how large it is.
        case bytes(Data)
    }

    let place: Place
    private(set) var content: Content?
    private(set) var symbols: [Symbol] = []
    private(set) var sha: String?
    // The commit it was found at, which leads to the same lines later as well.
    private(set) var commit: String?
    private(set) var blame: [Blame]?
    // The lines that the change it was opened from has added.
    var added: Set<Int> = []
    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }
    var isAsking: Bool { asker.isLoading }

    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader
    @ObservationIgnored private let asker: Loader

    init(_ place: Place, in pocket: Pocket) {
        (self.place, self.pocket) = (place, pocket)
        (loader, asker) = (Loader(pocket, goesFirst: true), Loader(pocket))
        (sha, commit) = (place.sha, place.commit)
    }

    var source: SourceFile? { if case .text(let source) = content { source } else { nil } }

    // Gets ready what is saved, while a finger still rests on what leads here.
    func warm() {
        guard content == nil, !isLoading, let sha else { return }
        loader.begin(hasContent: true) { [self, place] turn in
            guard let bytes = await turn.reader.saved(place.project, sha: sha) else { return }
            let (content, symbols) = try await turn.reader.content(place, bytes)
            try loader.check(turn)
            (self.content, self.symbols) = (content, symbols)
        }
    }

    func start() {
        guard content == nil else { return }
        loader.begin(hasContent: false) { [self, place] turn in
            let reader = turn.reader
            let sha: String
            if let known = self.sha {
                sha = known
            } else {
                let tree = try await reader.tree(place.project, at: place.commit)
                guard let file = tree.files.first(where: { $0.path == place.path }) else {
                    throw ReaderError.message("This file is not there any more.")
                }
                guard file.size != nil else { throw ReaderError.message("This is a link to another repository.") }
                try loader.check(turn)
                (sha, commit) = (file.sha, tree.sha)
            }
            let (content, symbols) = try await reader.content(place, reader.data(place.project, sha: sha))
            try loader.check(turn)
            pocket.answered()
            (self.sha, self.content, self.symbols) = (sha, content, symbols)
        }
    }

    func stop() {
        loader.stop()
        asker.stop()
    }

    func retry() {
        content = nil
        start()
    }

    // Who wrote it is only asked for when somebody wants to know.
    func ask() {
        guard blame == nil, !isAsking else { return }
        asker.begin(hasContent: false) { [self, place] turn in
            guard pocket.account != nil else {
                throw ReaderError.message("GitHub only tells who wrote a line after signing in.")
            }
            let found = try await turn.reader.blame(place, sha: sha ?? "")
            try asker.check(turn)
            pocket.meet(found.map(\.commit))
            blame = found
        }
    }

    var question: String? { asker.error }

    func url(at line: Int? = nil) -> URL {
        var place = place
        (place.commit, place.line) = (commit, line)
        return place.url
    }

    func blame(at line: Int) -> Blame? { blame?.first { ($0.first...$0.last).contains(line) } }
}

extension Reading {
    fileprivate func content(
        _ place: FileModel.Place, _ bytes: Data
    ) async throws -> (FileModel.Content, [Symbol]) {
        try Task.checkCancellation()
        guard !bytes.prefix(8_192).contains(0), let source = try? SourceFile(path: place.path, bytes: bytes) else {
            return (.bytes(bytes), [])
        }
        return (.text(source), Symbol.all(in: source))
    }

    // The same content at the same path has the same history only on the same commit, so it is kept for that.
    fileprivate func blame(_ place: FileModel.Place, sha: String) async throws -> [Blame] {
        let key = "blame/\(place.project.id)/\(place.commit ?? "")/\(sha)/\(place.path)"
        let isFixed = place.commit != nil
        if isFixed, let saved = await disk.load([Blame].self, key: key, scope: scope) { return saved }
        let found = try await service.blame(place.path, in: place.project, at: place.commit ?? "HEAD")
        if isFixed { try? await disk.save(found, key: key, scope: scope) }
        return found
    }
}
