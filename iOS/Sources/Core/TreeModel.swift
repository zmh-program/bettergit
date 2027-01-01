import Foundation
import Observation

// All files of a repository, with its folders opened in place.
@MainActor @Observable
final class TreeModel {
    struct Row: Hashable, Identifiable, Sendable {
        let path: String
        // Folders that hold nothing but another one share a row.
        let name: String
        let depth: Int
        // A folder has none.
        var file: Tree.File?
        var count = 0
        var isOpen = false
        var id: String { path }
    }

    let project: Project
    let branch: String?
    private(set) var tree: Tree?
    private(set) var rows: [Row] = []
    private(set) var opened: Set<String> = []
    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }

    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader
    @ObservationIgnored private var isAsking = false
    @ObservationIgnored private var index = TreeIndex()
    @ObservationIgnored private var finder = Finder([])

    init(_ project: Project, branch: String? = nil, in pocket: Pocket) {
        (self.project, self.branch, self.pocket, loader) = (project, branch, pocket, Loader(pocket))
    }

    // Gets ready what is saved, while a finger still rests on what leads here.
    func warm() {
        guard tree == nil, !isLoading else { return }
        loader.begin(hasContent: true) { [self] turn in _ = try await recall(turn) }
    }

    private func recall(_ turn: Loader.Turn) async throws -> Tree? {
        let reader = turn.reader
        let key = Reading.treeKey(project, branch)
        guard let saved = await reader.disk.load(Tree.self, key: key, scope: reader.scope) else { return nil }
        try await present(saved, turn)
        return saved
    }

    // The list of a large repository takes a while, so one that is saved is only asked for again when there is another
    // commit. While that is still to be found out, what is saved has to do.
    func start(newest: String? = nil, waits: Bool = false) {
        if let tree {
            let isNew = newest.map { tree.sha == $0 } ?? (waits || -tree.fetched.timeIntervalSinceNow < 300)
            if isNew { return }
        }
        if isLoading, isAsking { return }
        begin(newest, waits: waits)
    }

    func stop() { loader.stop() }

    func refresh() async {
        begin(nil, waits: false)
        await loader.finish()
    }

    private func begin(_ newest: String?, waits: Bool) {
        isAsking = false
        loader.begin(hasContent: self.tree != nil) { [self, project, branch] turn in
            let reader = turn.reader
            let key = Reading.treeKey(project, branch)
            if tree == nil, let saved = try await recall(turn) {
                if saved.sha == newest || (newest == nil && waits) { return }
            }
            isAsking = true
            let next = try await reader.service.tree(project, at: branch)
            try loader.check(turn)
            pocket.answered()
            try await present(next, turn)
            try await reader.disk.save(next, key: key, scope: reader.scope)
        }
    }

    private func present(_ next: Tree, _ turn: Loader.Turn) async throws {
        if tree?.files != next.files {
            let (index, finder) = await TreeIndex.make(next)
            try loader.check(turn)
            (self.index, self.finder) = (index, finder)
            tree = next
            rows = index.rows(opened)
        } else {
            tree = next
        }
    }

    func toggle(_ folder: String) {
        if opened.remove(folder) == nil { opened.insert(folder) }
        rows = index.rows(opened)
    }

    func closeAll() {
        opened = []
        rows = index.rows(opened)
    }

    // Opens the way to a file.
    func reveal(_ path: String) {
        var folder = path
        while let slash = folder.lastIndex(of: "/") {
            folder = String(folder[..<slash])
            opened.insert(folder)
        }
        rows = index.rows(opened)
    }

    func find(_ text: String) async -> [Tree.File] { await finder.find(text) }
}

extension Reading {
    static func treeKey(_ project: Project, _ branch: String?) -> String { "tree/\(project.id)/\(branch ?? "")" }

    // A file by its path alone.
    func data(_ place: FileModel.Place) async throws -> Data {
        let tree = try await tree(place.project, at: place.commit)
        guard let file = tree.files.first(where: { $0.path == place.path }) else {
            throw ReaderError.message("This file is not there any more.")
        }
        return try await data(place.project, sha: file.sha)
    }

    // The tree of a version, from this phone if it was read before.
    func tree(_ project: Project, at commit: String?) async throws -> Tree {
        let key = Self.treeKey(project, commit)
        let saved = await disk.load(Tree.self, key: key, scope: scope)
        let isFixed = commit.map { $0.count >= 40 && $0.allSatisfy(\.isHexDigit) } ?? false
        if let saved, isFixed || -saved.fetched.timeIntervalSinceNow < 300 { return saved }
        do {
            let tree = try await service.tree(project, at: commit)
            try? await disk.save(tree, key: key, scope: scope)
            return tree
        } catch {
            guard let saved, !(error is CancellationError) else { throw error }
            return saved
        }
    }
}

struct TreeIndex: Sendable {
    private struct Folder: Sendable {
        var folders: [String] = []
        var files: [Int] = []
        var count = 0
    }

    private var folders: [String: Folder] = ["": Folder()]
    private var files: [Tree.File] = []

    init() {}

    init(_ tree: Tree) {
        files = tree.files
        for (index, file) in files.enumerated() {
            let folder = file.folder
            enter(folder)
            folders[folder]?.files.append(index)
        }
        _ = count("")
    }

    @concurrent static func make(_ tree: Tree) async -> (TreeIndex, Finder) { (TreeIndex(tree), Finder(tree.files)) }

    private mutating func enter(_ folder: String) {
        guard folders[folder] == nil else { return }
        folders[folder] = Folder()
        let parent = folder.lastIndex(of: "/").map { String(folder[..<$0]) } ?? ""
        enter(parent)
        folders[parent]?.folders.append(folder)
    }

    private mutating func count(_ folder: String) -> Int {
        guard let item = folders[folder] else { return 0 }
        let count = item.folders.reduce(item.files.count) { $0 + count($1) }
        folders[folder]?.count = count
        return count
    }

    func rows(_ opened: Set<String>) -> [TreeModel.Row] {
        var rows: [TreeModel.Row] = []
        add("", 0, opened, to: &rows)
        return rows
    }

    private func add(_ folder: String, _ depth: Int, _ opened: Set<String>, to rows: inout [TreeModel.Row]) {
        guard let item = folders[folder] else { return }
        let start = folder.isEmpty ? 0 : folder.count + 1
        for child in item.folders {
            var end = child
            while let next = folders[end], next.files.isEmpty, next.folders.count == 1 { end = next.folders[0] }
            let isOpen = opened.contains(end)
            rows.append(
                TreeModel.Row(
                    path: end, name: String(end.dropFirst(start)), depth: depth, count: folders[end]?.count ?? 0,
                    isOpen: isOpen))
            if isOpen { add(end, depth + 1, opened, to: &rows) }
        }
        for index in item.files {
            rows.append(
                TreeModel.Row(path: files[index].path, name: files[index].name, depth: depth, file: files[index]))
        }
    }
}
