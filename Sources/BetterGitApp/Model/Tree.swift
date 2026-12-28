import Foundation

struct Tree: Sendable {
    struct Node: Sendable {
        let name, path: String
        let children: [Node]?
    }

    struct Row: Identifiable, Sendable {
        let node: Node
        let depth: Int
        var id: String { node.path }
    }

    let paths: [String]
    let root: [Node]

    init(_ paths: [String]) {
        self.paths = paths
        root = Self.nodes(paths[...], offset: 0)
    }

    @concurrent static func read(_ paths: [String]) async -> Tree { Tree(paths) }

    // Git lists paths in byte order, which keeps everything below a folder next to each other.
    private static func nodes(_ paths: ArraySlice<String>, offset: Int) -> [Node] {
        var folders: [Node] = []
        var files: [Node] = []
        var index = paths.startIndex
        while index < paths.endIndex {
            let path = paths[index]
            let rest = path.utf8.dropFirst(offset)
            guard let slash = rest.firstIndex(of: UInt8(ascii: "/")) else {
                files.append(Node(name: String(decoding: rest, as: UTF8.self), path: path, children: nil))
                index += 1
                continue
            }
            let prefix = path.utf8[...slash]
            let end = paths[index...].firstIndex { !$0.utf8.starts(with: prefix) } ?? paths.endIndex
            let name = String(decoding: rest[..<slash], as: UTF8.self)
            let children = nodes(paths[index..<end], offset: prefix.count)
            if children.count == 1, let nested = children[0].children {
                folders.append(Node(name: "\(name)/\(children[0].name)", path: children[0].path, children: nested))
            } else {
                folders.append(Node(name: name, path: String(path[..<slash]), children: children))
            }
            index = end
        }
        return folders + files
    }

    // Every folder on the way down to a file. Opening them all brings the file into the tree.
    static func folders(above path: String) -> [String] {
        var folders: [String] = []
        for part in path.split(separator: "/").dropLast() {
            folders.append((folders.last.map { $0 + "/" } ?? "") + part)
        }
        return folders
    }

    func rows(expanded: Set<String>) -> [Row] {
        var rows: [Row] = []
        func visit(_ nodes: [Node], depth: Int) {
            for node in nodes {
                rows.append(Row(node: node, depth: depth))
                if let children = node.children, expanded.contains(node.path) { visit(children, depth: depth + 1) }
            }
        }
        visit(root, depth: 0)
        return rows
    }
}

struct Matcher: Sendable {
    private let terms: [[UInt8]]

    init(_ query: String) { terms = query.lowercased().split(separator: " ").map { Array($0.utf8) } }

    var isEmpty: Bool { terms.isEmpty }

    func score(_ text: String) -> Int? {
        let bytes = text.utf8.map { $0 >= 65 && $0 <= 90 ? $0 | 32 : $0 }
        let name = bytes.lastIndex(of: UInt8(ascii: "/")).map { bytes[($0 + 1)...] } ?? bytes[...]
        var total = 0
        for term in terms {
            let score =
                if name.starts(with: term) { 1000 } else if Self.contains(name, term) {
                    800
                } else if Self.contains(bytes[...], term) { 600 } else if Self.scatters(name, term) {
                    400
                } else if Self.scatters(bytes[...], term) { 200 } else { 0 }
            guard score > 0 else { return nil }
            total += score
        }
        return total - min(bytes.count, 190)
    }

    func matches(_ text: String) -> Bool {
        let bytes = Array(text.lowercased().utf8)
        return terms.allSatisfy { Self.contains(bytes[...], $0) }
    }

    func rank<Item>(_ items: [Item], limit: Int, by score: (Item) -> Int?) -> [Item] {
        guard !isEmpty else { return Array(items.prefix(limit)) }
        return items.compactMap { item in score(item).map { (item, $0) } }.enumerated()
            .sorted { $0.element.1 == $1.element.1 ? $0.offset < $1.offset : $0.element.1 > $1.element.1 }
            .prefix(limit).map(\.element.0)
    }

    @concurrent func rank(_ paths: [String], limit: Int) async -> [String] { rank(paths, limit: limit) { score($0) } }

    private static func contains(_ text: ArraySlice<UInt8>, _ term: [UInt8]) -> Bool {
        guard text.count >= term.count else { return false }
        return (text.startIndex...(text.endIndex - term.count)).contains {
            text[$0] == term[0] && text[$0...].starts(with: term)
        }
    }

    private static func scatters(_ text: ArraySlice<UInt8>, _ term: [UInt8]) -> Bool {
        var index = 0
        for byte in text where byte == term[index] {
            index += 1
            if index == term.count { return true }
        }
        return false
    }
}
