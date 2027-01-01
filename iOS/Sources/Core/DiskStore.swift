import CryptoKit
import Foundation

actor DiskStore {
    private struct Entry {
        let name: String
        let bytes: Int
        var used: Date
    }

    private enum Failure: Error { case unexpectedItem, tooLarge }

    private let root: URL
    private let byteLimit: Int
    private let files = FileManager.default
    private var retired: Set<String> = []
    private var inventory: [URL: [String: Entry]] = [:]

    // A Mac guards such files as well, so tests and the simulator would fail whenever its screen is locked.
    #if os(iOS) && !targetEnvironment(simulator)
        private static let protection = Data.WritingOptions.completeFileProtection
    #else
        private static let protection = Data.WritingOptions.completeFileProtectionUntilFirstUserAuthentication
    #endif

    init(root: URL? = nil, byteLimit: Int = 256 * 1_024 * 1_024) {
        self.root =
            root ?? URL.applicationSupportDirectory.appending(path: "BetterGit/Offline-v1", directoryHint: .isDirectory)
        self.byteLimit = byteLimit
    }

    func load<T: Codable & Sendable>(_ type: T.Type, key: String, scope: String) -> T? {
        let folder = directory(scope)
        let name = digest(key)
        let file = folder.appending(path: name)
        guard
            !Task.isCancelled, !retired.contains(scope),
            isDirectory(root), isDirectory(folder),
            let entry = try? metadata(file), entry.bytes <= byteLimit,
            let data = try? Data(contentsOf: file, options: .mappedIfSafe),
            let value = try? JSONDecoder().decode(type, from: data),
            !Task.isCancelled
        else { return nil }

        let now = Date()
        inventory[folder]?[name]?.used = now
        // Keep the durable eviction order approximate without writing on every cache hit.
        if inventory[folder] == nil || now.timeIntervalSince(entry.used) >= 60 {
            try? files.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        }
        return value
    }

    func save<T: Codable & Sendable>(_ value: T, key: String, scope: String) throws {
        try Task.checkCancellation()
        guard !retired.contains(scope) else { throw CancellationError() }
        let data = try JSONEncoder().encode(value)
        guard data.count <= byteLimit else { throw Failure.tooLarge }
        let folder = directory(scope)
        let name = digest(key)
        let file = folder.appending(path: name)

        if inventory[folder] == nil || !isDirectory(folder) {
            try prepare(folder)
            inventory[folder] = try index(folder)
        }
        guard isDirectory(root), isDirectory(folder) else { throw Failure.unexpectedItem }
        try Task.checkCancellation()
        do {
            try data.write(to: file, options: [.atomic, Self.protection])
        } catch CocoaError.fileWriteNoPermission {
            // The phone was locked in the meantime. What is not saved now is loaded again.
            throw CancellationError()
        }
        inventory[folder]?[name] = Entry(name: name, bytes: data.count, used: Date())
        try trim(folder, keeping: name)
    }

    func contains(key: String, scope: String) -> Bool {
        let folder = directory(scope)
        return !retired.contains(scope) && isDirectory(root) && isDirectory(folder)
            && (try? metadata(folder.appending(path: digest(key)))) != nil
    }

    func usage(scope: String) -> Int {
        let folder = directory(scope)
        guard isDirectory(root), isDirectory(folder) else { return 0 }
        let entries = inventory[folder] ?? (try? index(folder)) ?? [:]
        return entries.values.reduce(0) { $0 + $1.bytes }
    }

    // Files are cloned where the disk can, so a second copy takes no room.
    func copy(from scope: String, to next: String) throws {
        let (old, new) = (directory(scope), directory(next))
        guard isDirectory(root), isDirectory(old), !files.fileExists(atPath: new.path) else { return }
        try files.copyItem(at: old, to: new)
    }

    // Login scopes are unique. Outstanding source requests must not recreate a signed-out cache.
    func retire(scope: String) throws {
        retired.insert(scope)
        try clear(scope: scope)
    }

    func clear(scope: String) throws {
        let folder = directory(scope)
        inventory[folder] = nil
        guard files.fileExists(atPath: folder.path) else { return }
        guard isDirectory(root), isDirectory(folder) else { throw Failure.unexpectedItem }
        try files.removeItem(at: folder)
    }

    private func digest(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func directory(_ scope: String) -> URL {
        root.appending(path: digest(scope), directoryHint: .isDirectory)
    }

    private func isDirectory(_ url: URL) -> Bool {
        let attributes = try? files.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType == .typeDirectory
    }

    private func prepare(_ folder: URL) throws {
        let mode: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: mode)
        guard isDirectory(root) else { throw Failure.unexpectedItem }

        var destination = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try destination.setResourceValues(values)
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: mode)
        guard isDirectory(folder) else { throw Failure.unexpectedItem }
    }

    private func metadata(_ file: URL) throws -> Entry {
        let attributes = try files.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular, let bytes = attributes[.size] as? Int else {
            throw Failure.unexpectedItem
        }
        return Entry(
            name: file.lastPathComponent, bytes: bytes, used: attributes[.modificationDate] as? Date ?? .distantPast)
    }

    // Opening cached content requires only that file. Enumerate the account on its first write.
    private func index(_ folder: URL) throws -> [String: Entry] {
        var entries: [String: Entry] = [:]
        for file in try files.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        {
            if let entry = try? metadata(file) { entries[entry.name] = entry }
        }
        return entries
    }

    private func trim(_ folder: URL, keeping name: String) throws {
        guard let entries = inventory[folder] else { return }
        var excess = entries.values.reduce(-byteLimit) { $0 + $1.bytes }
        var count = entries.count
        guard excess > 0 || count > 2_048 else { return }
        for entry in entries.values.sorted(by: { $0.used < $1.used }) where entry.name != name {
            let file = folder.appending(path: entry.name)
            if files.fileExists(atPath: file.path) { try files.removeItem(at: file) }
            inventory[folder]?[entry.name] = nil
            excess -= entry.bytes
            count -= 1
            if excess <= 0 && count <= 2_048 { break }
        }
    }
}
