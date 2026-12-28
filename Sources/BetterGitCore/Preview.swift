import CoreGraphics
import CryptoKit
import Foundation

package enum PreviewKind: Sendable, Hashable {
    case image, svg, pdf, word, richText, markdown

    package static func detect(_ path: String) -> PreviewKind? {
        switch (path as NSString).pathExtension.lowercased() {
        case "png", "apng", "jpg", "jpeg", "jpe", "jfif", "gif", "tif", "tiff", "bmp", "ico", "icns",
            "heic", "heif", "webp", "avif", "jp2", "jxl":
            .image
        case "svg": .svg
        case "pdf": .pdf
        case "doc", "docx", "odt": .word
        case "rtf": .richText
        case "md", "markdown", "mdown", "mkdn", "mkd", "mdwn", "mdx", "mdtxt", "mdtext": .markdown
        default: nil
        }
    }

    var limit: Int {
        switch self {
        case .image, .pdf: 32 * 1024 * 1024
        case .word, .richText: 16 * 1024 * 1024
        case .markdown, .svg: Command.limit
        }
    }

    func checkSize(_ bytes: Int) throws {
        guard bytes <= limit else {
            throw ReaderError("This file exceeds the \(limit / 1_048_576) MiB preview limit.")
        }
    }
}

package struct PreviewFile: Sendable {
    package let path: String
    package let kind: PreviewKind
    package let data: Data
    package let text: String?
    package let byteCount: Int

    package init(path: String, kind: PreviewKind, data: Data, text: String?, byteCount: Int) {
        self.path = path
        self.kind = kind
        self.data = data
        self.text = text
        self.byteCount = byteCount
    }

    private static func source(_ data: Data) -> String? {
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            return String(data: data, encoding: .utf16)
        }
        guard !data.contains(0) else { return nil }
        let offset = data.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
        return String(data: data.dropFirst(offset), encoding: .utf8)
    }

    private static func resolvePointer(_ bytes: Data, in dir: String, kind: PreviewKind) async throws -> Data {
        guard bytes.count <= 1024, bytes.starts(with: "version https://git-lfs.github.com/spec/v1".utf8) else {
            return bytes
        }
        let lines = String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.contains(where: { $0.hasPrefix("oid sha256:") }) else { return bytes }
        let missing = ReaderError("The matching Git LFS object is unavailable locally.")
        guard lines.count == 3, lines[1].hasPrefix("oid sha256:"), lines[2].hasPrefix("size "),
            let size = Int(lines[2].dropFirst(5)), size >= 0
        else { throw missing }
        try kind.checkSize(size)
        let oid = lines[1].dropFirst("oid sha256:".count)
        guard oid.count == 64, oid.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw missing }
        let root = try await Command.git(dir, ["rev-parse", "--path-format=absolute", "--git-common-dir"]).value
        let object = "lfs/objects/\(oid.prefix(2))/\(oid.dropFirst(2).prefix(2))/\(oid)"
        do {
            let payload = try disk(root, path: object, kind: kind)
            guard payload.count == size, SHA256.hash(data: payload).map({ String(format: "%02x", $0) }).joined() == oid
            else { throw missing }
            return payload
        } catch {
            try Task.checkCancellation()
            throw missing
        }
    }

    @concurrent static func decode(_ raw: Data, in dir: String, path: String, kind: PreviewKind) async throws
        -> PreviewFile
    {
        try Task.checkCancellation()
        let bytes = try await resolvePointer(raw, in: dir, kind: kind)
        let data: Data
        let text: String?
        switch kind {
        case .markdown:
            guard let source = source(bytes), !source.utf8.contains(0) else {
                throw ReaderError("Markdown preview requires UTF-8 or UTF-16 text.")
            }
            text = source
            data = bytes
        case .svg, .image:
            data = try PreviewImage.png(bytes, svg: kind == .svg)
            text = kind == .svg ? source(bytes) : nil
        case .word, .richText:
            (data, text) = try await PreviewWord.render(bytes, path: path)
        case .pdf:
            guard bytes.starts(with: "%PDF-".utf8), let provider = CGDataProvider(data: bytes as CFData),
                let pdf = CGPDFDocument(provider)
            else { throw ReaderError("This PDF could not be opened.") }
            guard pdf.isUnlocked else { throw ReaderError("This PDF requires a password.") }
            guard pdf.numberOfPages > 0 else { throw ReaderError("This PDF has no readable pages.") }
            guard pdf.numberOfPages <= 4096 else { throw ReaderError("This PDF exceeds the 4,096-page preview limit.") }
            for index in 1...pdf.numberOfPages {
                try Task.checkCancellation()
                guard let page = pdf.page(at: index) else { throw ReaderError("This PDF has an unreadable page.") }
                let bounds = page.getBoxRect(.cropBox)
                guard bounds.width.isFinite, bounds.height.isFinite, !bounds.isEmpty,
                    max(bounds.width, bounds.height) <= 16 * min(bounds.width, bounds.height)
                else { throw ReaderError("Page \(index) has unsupported dimensions.") }
            }
            data = bytes
            text = nil
        }
        try Task.checkCancellation()
        return PreviewFile(path: path, kind: kind, data: data, text: text, byteCount: bytes.count)
    }

    static func format(_ path: String) throws -> PreviewKind {
        guard !path.utf8.contains(0),
            path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git"
            }), let kind = PreviewKind.detect(path)
        else { throw ReaderError("This file cannot be previewed.") }
        return kind
    }

    @concurrent static func working(_ dir: String, path: String, kind: PreviewKind) async throws -> PreviewFile {
        try Task.checkCancellation()
        let bytes = try disk(dir, path: path, kind: kind)
        return try await decode(bytes, in: dir, path: path, kind: kind)
    }

    private static func disk(_ dir: String, path: String, kind: PreviewKind) throws -> Data {
        let root = open(dir, O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { throw ReaderError("Working tree unavailable.") }
        defer { close(root) }
        let fd = openat(root, path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw ReaderError("This file is unavailable or is a symbolic link.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw ReaderError("Only regular files can be previewed.")
        }
        let size = Int(info.st_size)
        try kind.checkSize(size)
        var data = Data(capacity: size)
        while data.count < size {
            try Task.checkCancellation()
            guard let chunk = try file.read(upToCount: min(1_048_576, size - data.count)), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        var after = stat()
        guard data.count == size, fstat(fd, &after) == 0, after.st_size == info.st_size,
            after.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
            after.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec
        else { throw ReaderError("This file changed while it was being read.") }
        return data
    }
}

extension Reader {
    package func preview(_ repo: Repository, ref: String = "HEAD", path: String) async throws -> PreviewFile {
        let kind = try PreviewFile.format(path)
        guard !ref.contains(":") else { throw ReaderError("Choose a branch or commit.") }
        return try await readRevision(repo, ref: ref) { dir in
            let sha =
                [40, 64].contains(ref.utf8.count) && ref.allSatisfy(\.isHexDigit)
                ? ref : try await LocalGit.sha(dir, ref)
            return try await previewBlob(dir, sha, path, kind)
        }
    }

    package func preview(_ set: ChangeSet, _ change: Change, side: Side = .right) async throws -> PreviewFile {
        let old = side == .left
        guard old ? ![.added, .untracked].contains(change.kind) : change.kind != .deleted else {
            throw ReaderError("This file does not exist on this side of the comparison.")
        }
        let path = old ? change.oldPath ?? change.path : change.path
        let kind = try PreviewFile.format(path)
        if set.working && !old {
            return try await PreviewFile.working(set.directory, path: path, kind: kind)
        }
        return try await previewBlob(set.directory, old ? set.base : set.head, path, kind)
    }

    private func previewBlob(_ dir: String, _ sha: String, _ path: String, _ kind: PreviewKind) async throws
        -> PreviewFile
    {
        let key = [dir, sha, path].joined(separator: "\0")
        return try await previews.value(key) {
            let listing = try await Command.git(dir, ["ls-tree", "-zl", "--full-tree", sha, "--", path], cap: 65536)
            let fields = listing.string.prefix(while: { $0 != "\t" }).split(separator: " ")
            guard !listing.truncated, fields.count == 4, fields[0].hasPrefix("100"), fields[1] == "blob",
                let count = Int(fields[3])
            else { throw ReaderError("A regular file is required for preview.") }
            try kind.checkSize(count)
            try Task.checkCancellation()
            let bytes = try await Command.git(dir, ["cat-file", "blob", String(fields[2])], cap: count)
            guard !bytes.truncated, bytes.data.count == count else { throw ReaderError("Incomplete file data.") }
            return try await PreviewFile.decode(bytes.data, in: dir, path: path, kind: kind)
        }
    }
}
