import Foundation

package struct LaunchTicket: Sendable {
    package static let directory = URL.applicationSupportDirectory.appending(path: "bettergit/Requests")
    package let url: URL
    private var reply: URL { url.appendingPathExtension("reply") }

    package init(_ command: ReaderCommand, in directory: URL = Self.directory) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("bettergit")
        try JSONEncoder().encode(command).write(to: url, options: .atomic)
    }

    package init?(receiving url: URL, in directory: URL = Self.directory) {
        guard url.isFileURL, url.pathExtension == "bettergit",
            UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
            url.deletingLastPathComponent().resolvingSymlinksInPath().path == directory.resolvingSymlinksInPath().path,
            let info = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey,
            ]),
            info.isRegularFile == true, info.isSymbolicLink == false, let date = info.contentModificationDate,
            abs(date.timeIntervalSinceNow) < 90, let size = info.fileSize, size <= 1_048_576
        else { return nil }
        self.url = url
    }

    package func consume() throws -> ReaderCommand {
        let claimed = url.appendingPathExtension("active")
        try FileManager.default.moveItem(at: url, to: claimed)
        defer { try? FileManager.default.removeItem(at: claimed) }
        return try JSONDecoder().decode(ReaderCommand.self, from: Data(contentsOf: claimed))
    }
    package func finish(error: String?) throws {
        try Data((error ?? "").utf8).write(to: reply, options: .atomic)
    }
    package func response() throws -> String? {
        guard FileManager.default.fileExists(atPath: reply.path) else { return nil }
        return try String(contentsOf: reply, encoding: .utf8)
    }
    package func remove() {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: reply)
    }
}
