import AppKit
import Darwin

enum PreviewWord {
    private static let invalid = ReaderError("This document is damaged, protected, or unsupported.")
    private static let tooLarge = ReaderError("This document expands beyond the preview limit.")
    private static let outputLimit = 4 * 1024 * 1024

    @concurrent
    static func render(_ data: Data, path: String) async throws -> (rtf: Data, text: String) {
        try Task.checkCancellation()
        let format = (path as NSString).pathExtension.lowercased()
        switch format {
        case "docx", "odt":
            guard data.starts(with: [0x50, 0x4b, 3, 4]) else { throw invalid }
        case "doc":
            guard data.starts(with: [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]) else { throw invalid }
        case "rtf":
            guard data.starts(with: #"{\rtf1"#.utf8) else { throw invalid }
        default:
            throw invalid
        }

        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try manager.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: folder) }
            let file = folder.appendingPathComponent("preview." + format)
            try data.write(to: file, options: .withoutOverwriting)
            guard let resolved = realpath(file.path, nil) else { throw invalid }
            defer { free(resolved) }
            let input = String(cString: resolved)
            let structure = format == "docx" || format == "odt" ? try await checkArchive(input, format: format) : nil
            let formatted = try await convert(
                "/usr/bin/textutil",
                ["-convert", "rtf", "-format", format, "-strip", "-stdout", "-noload", "-nostore"],
                input, limit: outputLimit)
            let result = try cleaned(formatted, structure: structure)
            try Task.checkCancellation()
            return result
        } catch let error as ReaderError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw invalid
        }
    }

    private static func checkArchive(_ file: String, format: String) async throws -> PreviewWordStructure? {
        let archive = "/usr/bin/bsdtar"
        let listing = try await convert(archive, ["-tf"], file, limit: 256 * 1024)
        let files = String(decoding: listing, as: UTF8.self).split(separator: "\n")
        let body = format == "docx" ? "word/document.xml" : "content.xml"
        guard files.count <= 4096, files.filter({ $0 == body }).count == 1,
            !files.contains(where: {
                let path = $0.lowercased()
                return path.hasSuffix("vbaproject.bin") || path.hasPrefix("scripts/") || path.hasPrefix("basic/")
            })
        else { throw invalid }
        // Bound the actual inflated bytes before the document importer sees the package.
        let payload = try await convert(archive, ["-xOf"], file, limit: 24 * 1024 * 1024)
        for encoding in [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian] {
            if let entity = "<!ENTITY".data(using: encoding), payload.range(of: entity) != nil { throw invalid }
        }
        guard format == "docx",
            payload.range(of: Data("<w:pStyle".utf8)) != nil || payload.range(of: Data("<w:numPr".utf8)) != nil,
            let document = try? await convert(archive, ["-xOf"], file, limit: Command.limit, part: body)
        else { return nil }
        var numbering: Data?
        if files.contains("word/numbering.xml"), document.range(of: Data("<w:numPr".utf8)) != nil {
            numbering = try? await convert(archive, ["-xOf"], file, limit: 256 * 1024, part: "word/numbering.xml")
        }
        return PreviewWordStructure(document: document, numbering: numbering)
    }

    private static func cleaned(_ data: Data, structure: PreviewWordStructure?) throws -> (rtf: Data, text: String) {
        guard data.starts(with: #"{\rtf1"#.utf8),
            let value = NSMutableAttributedString(rtf: data, documentAttributes: nil)
        else { throw invalid }
        guard value.length <= 1_000_000 else { throw tooLarge }
        try structure?.restore(in: value)
        let range = NSRange(location: 0, length: value.length)
        value.removeAttribute(.link, range: range)
        value.removeAttribute(.attachment, range: range)
        let text = value.string
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let rtf = value.rtf(from: range, documentAttributes: [:])
        else { throw invalid }
        guard rtf.count <= outputLimit else { throw tooLarge }
        return (rtf, text)
    }

    private static func convert(_ tool: String, _ flags: [String], _ file: String, limit: Int, part: String? = nil)
        async throws -> Data
    {
        try Task.checkCancellation()
        let result: Output
        do {
            result = try await Command.run(
                "/usr/bin/sandbox-exec",
                ["-p", profile, "-D", "INPUT=" + file, "-D", "TOOL=" + tool, tool] + flags + [file]
                    + [part].compactMap { $0 }, cap: limit)
        } catch {
            try Task.checkCancellation()
            throw invalid
        }
        guard !result.truncated else { throw tooLarge }
        try Task.checkCancellation()
        return result.data
    }

    // Converters can read the supplied file and system resources, with no network, writes, or child processes.
    private static let profile = """
        (version 1)
        (deny default)
        (allow process-exec (literal (param "TOOL")))
        (allow file-read*
            (literal "/") (literal (param "TOOL")) (literal (param "INPUT"))
            (subpath "/System/Library") (subpath "/System/Volumes/Preboot") (subpath "/System/Cryptexes")
            (subpath "/Library/Fonts") (subpath "/usr/lib") (subpath "/usr/share"))
        (allow file-read-metadata mach-lookup sysctl-read)
        """
}
