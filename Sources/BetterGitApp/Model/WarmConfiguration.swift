import Foundation

struct WarmConfiguration: Codable, Equatable {
    static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/bettergit/auto-warm.json")
    }

    var projects: [String] = []
    var lookbackDays = 90
    var pollSeconds = 120

    init() {}

    private enum CodingKeys: String, CodingKey {
        case projects, lookbackDays, pollSeconds
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let names = try values.decode([String].self, forKey: .projects)
        projects = Set(names.map { $0.lowercased() }).sorted()
        if values.contains(.lookbackDays) { lookbackDays = try values.decode(Int.self, forKey: .lookbackDays) }
        if values.contains(.pollSeconds) { pollSeconds = try values.decode(Int.self, forKey: .pollSeconds) }
        guard lookbackDays > 0, pollSeconds > 0,
            projects.allSatisfy({ $0.wholeMatch(of: /[a-z0-9._-]+\/[a-z0-9._-]+/) != nil })
        else { throw CocoaError(.fileReadCorruptFile) }
    }

    static func read(_ file: URL) throws -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return Self()
        }
    }

    func save(to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
    }
}
