import Foundation

enum SemanticLock {
    private struct Slot: Hashable {
        let workspace, alias: String
    }

    private struct Release: Hashable {
        let name, version: String

        // pnpm 5 used /name/version_peer@version. Newer locks use name@version(peer@version).
        init?(_ raw: String, alias: String? = nil) {
            guard !raw.isEmpty, !raw.hasPrefix("{"), !raw.hasPrefix("[") else { return nil }
            let ref = raw.hasPrefix("npm:") ? raw.dropFirst(4) : raw[...]
            if let alias,
                ref.first?.isNumber == true && ref.drop(while: { $0.isNumber }).first == "." || ref.contains(":")
            {
                name = alias
                version = Self.version(ref)
                return
            }
            let key = ref.hasPrefix("/") ? ref.dropFirst() : ref
            let unscoped = key.hasPrefix("@") ? key.drop(while: { $0 != "/" }).dropFirst() : key
            if let split = unscoped.firstIndex(where: { $0 == "@" || $0 == "/" }),
                split != unscoped.startIndex, key.index(after: split) != key.endIndex
            {
                name = String(key[..<split])
                version = Self.version(key[key.index(after: split)...])
            } else if let alias {
                name = alias
                version = raw
            } else {
                return nil
            }
        }

        private static func version(_ ref: Substring) -> String {
            guard ref.first?.isNumber == true else { return String(ref) }
            return String(ref.prefix { $0 != "(" && $0 != "_" })
        }

        func label(_ alias: String) -> String { name == alias ? version : "\(name)@\(version)" }
    }

    private struct Entry {
        let section: String
        var release: Release?
        var line: Int
        var range: String?
        var rangeLine: Int?

        var kind: String {
            switch section {
            case "devDependencies": "Dev"
            case "optionalDependencies": "Optional"
            default: "Runtime"
            }
        }
    }

    private struct Stamp {
        let value: String
        let line: Int
    }

    private struct Lock {
        var patches: [Release: Stamp] = [:]
        var checksums: [Release: Stamp] = [:]
        var direct: [Slot: Entry] = [:]
        var packages: [Release: Int] = [:]
        var partial = false
        private var parents: [Release: Set<String>] = [:]

        // Read only the fixed-depth mappings emitted by pnpm. Treat an unreadable side as unknown, not empty.
        init?(_ source: String?) {
            guard let source else { return }
            var root = ""
            var workspace = "."
            var section = ""
            var current: Slot?
            var parent: Release?
            var hasPackage = false
            var inDependencies = false
            var inResolution = false
            var patchTarget: Release?
            var legacyRanges: [Slot: (String, Int)] = [:]
            var recognized = false
            let bytes = source.utf8
            var start = bytes.startIndex
            var number = 0
            while start != bytes.endIndex {
                if number.isMultiple(of: 256), Task.isCancelled { return nil }
                let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
                let line = bytes[start..<end]
                start = end == bytes.endIndex ? end : bytes.index(after: end)
                number += 1
                let content = line.drop(while: { $0 == 32 })
                guard let first = content.first, first != 35, first != 13 else { continue }
                let depth = line.count - content.count
                if first == 9 || (depth == 0 && (first == 60 || first == 61 || first == 62)) { return nil }
                let catalog = root == "packages" || root == "snapshots"
                if depth > 2 && catalog {
                    guard hasPackage else { return nil }
                    guard let parent else { continue }
                    if depth == 4 {
                        inDependencies =
                            content.starts(with: "dependencies:".utf8)
                            || content.starts(with: "optionalDependencies:".utf8)
                        inResolution = content.starts(with: "resolution:".utf8)
                        if inResolution, let value = Self.inline("integrity:", in: content) {
                            recordChecksum(value, for: parent, line: number)
                        }
                    } else if depth == 6, inResolution, let (key, value) = Self.field(content), key == "integrity" {
                        recordChecksum(value, for: parent, line: number)
                    } else if depth == 6, inDependencies,
                        let (key, value) = Self.field(content),
                        let child = Release(value, alias: key)
                    {
                        parents[child, default: []].insert(parent.name)
                        recordSuffix(value, for: child, line: number)
                    }
                    continue
                }
                if depth > 0, !catalog, root != "importers", root != "patchedDependencies", section.isEmpty { continue }
                if depth > 8 { continue }
                guard let (key, value) = Self.field(content) else { return nil }
                if depth == 0 {
                    hasPackage = false
                    root = key
                    workspace = "."
                    current = nil
                    section = Self.directSection(root)
                    if root == "importers" || root == "packages" || root == "snapshots" || !section.isEmpty {
                        guard value.isEmpty || value == "{}" else { return nil }
                        recognized = true
                    }
                    if root == "patchedDependencies" {
                        recognized = true
                        if !value.isEmpty && value != "{}" { partial = true }
                    }
                    if root == "lockfileVersion" { recognized = true }
                    continue
                }
                if root == "patchedDependencies" {
                    if depth == 2 {
                        patchTarget = Release(key)
                        guard let target = patchTarget, Version(target.version) != nil else {
                            patchTarget = nil
                            partial = true
                            continue
                        }
                        if let hash = Self.inline("hash:", in: value[...].utf8) {
                            recordPatch(hash, for: target, line: number)
                        } else if !value.isEmpty {
                            partial = true
                        }
                    } else if depth == 4, let target = patchTarget, key == "hash" {
                        recordPatch(value, for: target, line: number)
                    }
                    continue
                }
                if catalog {
                    guard depth == 2 else { return nil }
                    hasPackage = true
                    parent = Release(key)
                    inDependencies = false
                    inResolution = false
                    if let parent {
                        if packages[parent] == nil { packages[parent] = number }
                        recordSuffix(key, for: parent, line: number)
                        if value.hasPrefix("{resolution:"), let hash = Self.inline("integrity:", in: value[...].utf8) {
                            recordChecksum(hash, for: parent, line: number)
                        }
                    } else {
                        partial = true
                    }
                    continue
                }
                if root == "importers" {
                    if depth == 2 {
                        guard value.isEmpty || value == "{}" else { return nil }
                        workspace = key
                        section = ""
                        current = nil
                        continue
                    }
                    if depth == 4 {
                        section = Self.directSection(key)
                        guard section.isEmpty || value.isEmpty || value == "{}" else { return nil }
                        current = nil
                        continue
                    }
                }
                guard !section.isEmpty else { continue }
                let slotDepth = root == "importers" ? 6 : 2
                if depth == slotDepth {
                    let slot = Slot(workspace: workspace, alias: key)
                    if section == "specifiers" {
                        legacyRanges[slot] = (value, number)
                        continue
                    }
                    guard direct[slot] == nil else { return nil }
                    current = slot
                    var raw = value
                    var entry = Entry(section: section, line: number)
                    if value.first == "{", value.last == "}" {
                        for component in value.dropFirst().dropLast().split(separator: ",") {
                            guard let (name, scalar) = Self.field(component.drop(while: \.isWhitespace).utf8)
                            else { return nil }
                            if name == "version" { raw = scalar }
                            if name == "specifier" { entry.range = scalar }
                        }
                    }
                    entry.release = Release(raw, alias: key)
                    recordSuffix(raw, for: entry.release, line: number)
                    direct[slot] = entry
                } else if depth == slotDepth + 2, let current {
                    if key == "version" {
                        direct[current]?.release = Release(value, alias: current.alias)
                        direct[current]?.line = number
                        recordSuffix(value, for: direct[current]?.release, line: number)
                    } else if key == "specifier" {
                        direct[current]?.range = value
                        direct[current]?.rangeLine = number
                    }
                } else {
                    return nil
                }
            }
            for (slot, range) in legacyRanges where direct[slot]?.range == nil {
                direct[slot]?.range = range.0
                direct[slot]?.rangeLine = range.1
            }
            guard recognized, direct.values.allSatisfy({ $0.release != nil }) else { return nil }
        }

        private mutating func recordChecksum(_ hash: String, for release: Release, line: Int) {
            let old = checksums.updateValue(Stamp(value: hash, line: line), forKey: release)
            if let old, old.value != hash {
                partial = true
                checksums[release] = old
            }
        }

        private mutating func recordPatch(_ hash: String, for release: Release, line: Int) {
            if let previous = patches[release] {
                if previous.value != hash { partial = true }
            } else {
                patches[release] = Stamp(value: hash, line: line)
            }
        }

        // Only a top-level patch belongs to this release. Patches inside a peer belong to that peer.
        private mutating func recordSuffix(_ reference: String, for release: Release?, line: Int) {
            guard let release, reference.utf8.contains(61) else { return }
            var depth = 0
            for index in reference.indices {
                if reference[index] == "(" {
                    if depth == 0, reference[index...].hasPrefix("(patch_hash=") {
                        let hash = reference[index...].dropFirst("(patch_hash=".count).prefix { $0 != ")" }
                        recordPatch(String(hash), for: release, line: line)
                        return
                    }
                    depth += 1
                } else if reference[index] == ")" {
                    depth -= 1
                }
            }
        }

        private static func inline(_ key: String, in text: Substring.UTF8View) -> String? {
            guard let start = text.lastIndex(of: 123) else { return nil }
            var body = text[text.index(after: start)...]
            while !body.isEmpty {
                let content = body.drop(while: { $0 == 32 })
                if content.starts(with: key.utf8) {
                    let value = content.dropFirst(key.utf8.count).drop(while: { $0 == 32 })
                    return unquote(value.prefix { $0 != 125 && $0 != 44 && $0 != 32 && $0 != 13 })
                }
                guard let comma = content.firstIndex(of: 44) else { break }
                body = content[content.index(after: comma)...]
            }
            return nil
        }

        private static func directSection(_ key: String) -> String {
            switch key {
            case "dependencies", "devDependencies", "optionalDependencies", "specifiers": key
            default: ""
            }
        }

        func origin(of release: Release) -> String? {
            guard let names = parents[release] else { return nil }
            let first = names.sorted().prefix(2).joined(separator: ", ")
            return names.count > 2 ? "via \(first) +\(names.count - 2)" : "via \(first)"
        }

        private static func field(_ line: Substring.UTF8View) -> (String, String)? {
            var text = line
            while text.last == 32 || text.last == 13 || text.last == 9 { text.removeLast() }
            var rest = text
            while let colon = rest.firstIndex(of: 58) {
                rest = rest[rest.index(after: colon)...]
                if rest.isEmpty || rest.first == 32 || rest.first == 9 {
                    let key = unquote(text[..<colon])
                    var value = rest.drop(while: { $0 == 32 || $0 == 9 })
                    if value.first == 35 { return (key, "") }
                    if let comment = value.firstIndex(of: 35), comment != value.startIndex,
                        value[value.index(before: comment)] == 32
                    {
                        value = value[..<comment]
                        while value.last == 32 { value.removeLast() }
                    }
                    return (key, unquote(value))
                }
            }
            return nil
        }

        private static func unquote(_ raw: Substring.UTF8View) -> String {
            if raw.count >= 2, let first = raw.first, first == 39 || first == 34, raw.last == first {
                return String(decoding: raw.dropFirst().dropLast(), as: UTF8.self)
            }
            return String(decoding: raw, as: UTF8.self)
        }
    }

    static func analyze(_ input: SemanticInput) -> SemanticReport? {
        guard !Task.isCancelled, let old = Lock(input.before), let new = Lock(input.after) else { return nil }
        var items: [SemanticItem] = []
        let slots = Set(old.direct.keys).union(new.direct.keys).sorted {
            ($0.workspace, $0.alias) < ($1.workspace, $1.alias)
        }
        for key in slots {
            if Task.isCancelled { return nil }
            let left = old.direct[key]
            let right = new.direct[key]
            let before = left?.release
            let after = right?.release
            let moved = left?.section != right?.section
            let rangeOnly = before == after && !moved
            if rangeOnly && left?.range == right?.range { continue }
            guard let entry = right ?? left else { continue }
            let line = rangeOnly ? entry.rangeLine ?? entry.line : entry.line
            let kind = if moved, let left, let right { "\(left.kind) → \(right.kind)" } else { entry.kind }
            let workspace = key.workspace == "." ? "Root" : key.workspace
            let location = SemanticLocation(
                right == nil ? input.oldPath : input.path, right == nil ? .left : .right, line)
            let action = action(before, after)
            items.append(
                SemanticItem(
                    key.alias, group: "Direct", action: action, level: action == .downgraded ? .attention : .normal,
                    before: rangeOnly ? left?.range : before?.label(key.alias),
                    after: rangeOnly ? right?.range : after?.label(key.alias),
                    detail: "\(workspace) · \(kind)", location: location
                )
            )
        }

        // Compare installed versions first, then exclude the exact releases already explained by importers.
        let previous = Set(old.packages.keys)
        let current = Set(new.packages.keys)
        let wasDirect = Set(old.direct.values.compactMap(\.release))
        let isDirect = Set(new.direct.values.compactMap(\.release))
        let removed = previous.subtracting(current).subtracting(wasDirect)
        let added = current.subtracting(previous).subtracting(isDirect)
        // A normal upgrade changes the checksum too. Flag only metadata changes for retained releases.
        func compare(_ before: [Release: Stamp], _ after: [Release: Stamp], label: String, level: SemanticLevel) {
            let changed = Set(before.keys).union(after.keys).filter { release in
                guard before[release]?.value != after[release]?.value else { return false }
                return (before[release] != nil || previous.contains(release) || wasDirect.contains(release))
                    && (after[release] != nil || current.contains(release) || isDirect.contains(release))
            }
            for release in changed.sorted(by: { ($0.name, $0.version) < ($1.name, $1.version) }) {
                let left = before[release]
                let right = after[release]
                guard let stamp = right ?? left else { continue }
                let location = SemanticLocation(
                    right == nil ? input.oldPath : input.path, right == nil ? .left : .right, stamp.line)
                let direct = wasDirect.contains(release) || isDirect.contains(release)
                items.append(
                    SemanticItem(
                        release.name, group: direct ? "Direct" : "Transitive", action: .changed, level: level,
                        before: left?.value, after: right?.value,
                        detail: "\(label) · \(release.version)", location: location))
            }
        }
        compare(old.checksums, new.checksums, label: "Integrity", level: .critical)
        compare(old.patches, new.patches, label: "Patch", level: .attention)
        if Task.isCancelled { return nil }
        let losses = Dictionary(grouping: removed, by: \.name)
        let gains = Dictionary(grouping: added, by: \.name)
        for name in Set(losses.keys).union(gains.keys).sorted() {
            if Task.isCancelled { return nil }
            let left = losses[name] ?? []
            let right = gains[name] ?? []
            func append(_ before: Release?, _ after: Release?) {
                let action = action(before, after)
                let origin = if let after { new.origin(of: after) } else { before.flatMap(old.origin) }
                let location =
                    after.flatMap { new.packages[$0] }.map { SemanticLocation(input.path, .right, $0) }
                    ?? before.flatMap { old.packages[$0] }.map { SemanticLocation(input.oldPath, .left, $0) }
                items.append(
                    SemanticItem(
                        name, group: "Transitive", action: action, level: action == .downgraded ? .attention : .normal,
                        before: before?.version, after: after?.version,
                        detail: origin ?? "", location: location
                    )
                )
            }
            if left.count == 1 && right.count == 1 {
                append(left.first, right.first)
            } else {
                for version in left.sorted(by: { $0.version < $1.version }) { append(version, nil) }
                for version in right.sorted(by: { $0.version < $1.version }) { append(nil, version) }
            }
        }
        guard !items.isEmpty else { return nil }
        return SemanticReport(.dependencies, items: items, partial: old.partial || new.partial || input.partial)
    }

    private static func action(_ before: Release?, _ after: Release?) -> SemanticAction {
        guard let before else { return .added }
        guard let after else { return .removed }
        guard before.name == after.name, let left = Version(before.version), let right = Version(after.version)
        else { return .changed }
        if left < right { return .upgraded }
        if right < left { return .downgraded }
        return .changed
    }

    private struct Version: Comparable {
        let numbers: [Int]
        let prerelease: [Substring]

        init?(_ value: String) {
            let version = value.prefix { $0 != "+" }.split(
                separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let parts = version[0].split(separator: ".", omittingEmptySubsequences: false)
            numbers = parts.compactMap { Int($0) }
            guard parts.count == 3, numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }) else { return nil }
            prerelease = version.count == 2 ? version[1].split(separator: ".", omittingEmptySubsequences: false) : []
            guard
                prerelease.allSatisfy({
                    !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                })
            else { return nil }
        }

        static func < (left: Version, right: Version) -> Bool {
            if left.numbers != right.numbers { return left.numbers.lexicographicallyPrecedes(right.numbers) }
            if left.prerelease.isEmpty || right.prerelease.isEmpty { return !left.prerelease.isEmpty }
            for (a, b) in zip(left.prerelease, right.prerelease) where a != b {
                let numericA = a.allSatisfy(\.isNumber)
                let numericB = b.allSatisfy(\.isNumber)
                if numericA != numericB { return numericA }
                if numericA && a.count != b.count { return a.count < b.count }
                return a < b
            }
            return left.prerelease.count < right.prerelease.count
        }
    }
}
