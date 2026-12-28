import AppKit
import Darwin
import Foundation
import ImageIO

package struct ProjectLogo: Sendable, Equatable {
    package let data: Data
    package let path: String
}

package enum ProjectLogos {
    private static let cache = LogoCache()

    @concurrent package static func detected(in repo: Repository) async -> ProjectLogo? {
        guard let root = canonical(repo.path) else { return nil }
        return await cache.find(root)
    }

    @concurrent package static func custom(from url: URL) async throws -> Data {
        try Task.checkCancellation()
        guard url.isFileURL, let file = canonical(url.path), let data = preview(file) else {
            throw ReaderError("Choose a valid local image up to 8 MB.")
        }
        return data
    }

    private static func canonical(_ path: String) -> URL? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }

    fileprivate static func read(_ file: URL, limit: Int) -> Data? {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, (1...limit).contains(Int(info.st_size)),
            let data = try? handle.read(upToCount: limit + 1), data.count <= limit
        else { return nil }
        return data
    }

    fileprivate static func preview(_ file: URL) -> Data? {
        autoreleasepool {
            guard let data = read(file, limit: 8 * 1024 * 1024) else { return nil }
            let image: CGImage?
            if file.pathExtension.lowercased() == "svg" {
                guard data.count <= 512 * 1024, let text = String(data: data, encoding: .utf8)?.lowercased(),
                    text.contains("<svg"),
                    !["<!entity", "<!doctype", "<script", "<image", "<foreignobject", "@import", "<?xml-stylesheet"]
                        .contains(where: text.contains),
                    text.range(of: #"(?:href\s*=\s*|url\s*\(\s*)["']?(?![#"' \t\n])"#, options: .regularExpression)
                        == nil,
                    let vector = NSImage(data: data)
                else { return nil }
                let size = vector.size
                guard size.width > 0, size.height > 0, max(size.width, size.height).isFinite else { return nil }
                let scale = 64 / max(size.width, size.height)
                var rect = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
                image = vector.cgImage(forProposedRect: &rect, context: nil, hints: nil)
            } else {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                    CGImageSourceGetCount(source) > 0
                else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 128,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ]
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }
            let result = NSMutableData()
            guard let image, let encoder = CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(encoder, image, nil)
            guard CGImageDestinationFinalize(encoder) else { return nil }
            return result as Data
        }
    }
}

private struct Stamp: Equatable {
    let inode: ino_t
    let modified: Int
    let nanoseconds: Int
    let size: off_t
    let directory: Bool

    init(_ path: String) {
        var info = stat()
        _ = lstat(path, &info)
        inode = info.st_ino
        modified = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
        size = info.st_size
        directory = info.st_mode & S_IFMT == S_IFDIR
    }
}

private actor LogoCache {
    private var entries: [String: (ProjectLogo?, [String: Stamp])] = [:]

    func find(_ root: URL) -> ProjectLogo? {
        if let entry = entries[root.path], entry.1.allSatisfy({ Stamp($0.key) == $0.value }) { return entry.0 }
        var scan = LogoSearch(root: root)
        let result = scan.best()
        if !Task.isCancelled {
            if entries.count >= 128 { entries.removeAll(keepingCapacity: true) }
            entries[root.path] = (result, scan.stamps)
        }
        return result
    }
}

private struct LogoSearch {
    let root: URL
    var stamps: [String: Stamp] = [:]
    private var candidates: [URL: Int] = [:]
    private var manifests = 0

    init(root: URL) { self.root = root }

    mutating func best() -> ProjectLogo? {
        var queue = [(root, 0)]
        var index = 0
        while index < min(queue.count, 120), !Task.isCancelled {
            let (dir, depth) = queue[index]
            index += 1
            let stamp = Stamp(dir.path)
            stamps[dir.path] = stamp
            guard stamp.directory, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
                continue
            }
            for name in names.prefix(3000).sorted() where !name.hasPrefix(".") {
                let lower = name.lowercased()
                let file = dir.appendingPathComponent(name)
                if let rank = rank(lower, in: dir) {
                    candidates[file] = min(candidates[file] ?? Int.max, rank + depth * 3)
                } else if manifests < 40,
                    lower.hasSuffix(".webmanifest")
                        || ["manifest.json", "index.html", "package.json", "app.json", "tauri.conf.json"].contains(
                            lower)
                {
                    manifests += 1
                    declaredIcons(file, rank: depth)
                } else if depth < 8, queue.count < 240, descend(lower, parent: dir) {
                    let state = Stamp(file.path)
                    if state.directory { queue.append((file, depth + 1)) }
                }
            }
        }
        let sorted = candidates.sorted {
            if $0.value != $1.value { return $0.value < $1.value }
            let a = version($0.key.deletingLastPathComponent().lastPathComponent)
            let b = version($1.key.deletingLastPathComponent().lastPathComponent)
            return a != b ? a > b : $0.key.path < $1.key.path
        }
        for (file, _) in sorted.prefix(32) {
            guard !Task.isCancelled else { break }
            stamps[file.path] = Stamp(file.path)
            if let png = ProjectLogos.preview(file) { return ProjectLogo(data: png, path: file.path) }
        }
        return nil
    }

    private func version(_ name: String) -> Int {
        guard name.first == "v", let number = Int(name.dropFirst()) else { return -1 }
        return number
    }

    private func descend(_ name: String, parent: URL) -> Bool {
        if [
            "test", "tests", "fixtures", "vendor", "node_modules", "dist", "build", "target", "out", "docs",
            "examples", "coverage", "scripts", "pods", "tools", "third_party",
        ].contains(name) {
            return false
        }
        if ["brand", "branding", "logos", "assets"].contains(parent.lastPathComponent.lowercased()),
            version(name) >= 0 || name == "latest"
        {
            return true
        }
        return parent.path == root.path
            || ["apps", "packages", "projects", "sites"].contains(parent.lastPathComponent.lowercased())
            || [
                "app", "apps", "web", "frontend", "client", "site", "desktop", "mobile", "public", "static", "android",
                "ios", "src", "main", "assets", "icons", "images", "img", "logo", "logos", "brand", "branding", "res",
                "resources", "drawable", "www", "wwwroot", "src-tauri", "packages",
            ].contains(name)
            || name.hasSuffix(".xcassets") || name.hasSuffix(".appiconset") || name.hasPrefix("mipmap")
    }

    private func rank(_ name: String, in dir: URL) -> Int? {
        guard let dot = name.lastIndex(of: ".") else { return nil }
        let ext = String(name[name.index(after: dot)...])
        guard ["png", "svg", "webp", "icns", "ico", "jpg", "jpeg", "avif", "gif"].contains(ext) else { return nil }
        let stem = name[..<dot].replacingOccurrences(of: "_", with: "-")
        let suffix = (ext == "ico" ? 3 : 0) + (stem.contains("dark") || stem.contains("light") ? 4 : 0)
        if dir.lastPathComponent.lowercased().hasSuffix(".appiconset") { return suffix }
        if ["appicon", "app-icon", "icon", "apple-touch-icon", "favicon", "ic-launcher"].contains(stem) {
            return suffix
        }
        if stem.hasPrefix("favicon-") || (stem.hasPrefix("icon-") && stem.dropFirst(5).first?.isNumber == true)
            || stem.hasPrefix("android-chrome-")
            || stem.hasSuffix("-touch-icon") || stem.hasSuffix("-app-icon")
        {
            return 4 + suffix
        }
        if stem == "logo" || stem == "brandmark" || stem == "logomark" || stem == "mark"
            || stem.hasSuffix("-logo") || stem.hasSuffix("-mark") || stem.hasPrefix("logo-")
        {
            return 9 + suffix
        }
        return nil
    }

    private mutating func declaredIcons(_ file: URL, rank: Int) {
        stamps[file.path] = Stamp(file.path)
        guard let data = ProjectLogos.read(file, limit: 256 * 1024) else { return }
        let html = file.pathExtension.lowercased() == "html"
        var sources: [String] = []
        if html {
            let text = String(decoding: data, as: UTF8.self)
            for tag in text.matches(of: /(?i)<link\s[^>]+>/).prefix(128) {
                guard tag.output.contains(/(?i)\brel\s*=\s*["'][^"']*\bicon["']/),
                    let href = tag.output.firstMatch(of: /(?i)\bhref\s*=\s*["']([^"']+)["']/)
                else { continue }
                sources.append(String(href.1))
            }
        } else if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let icons = json["icons"] as? [[String: Any]] {
                sources = icons.compactMap { $0["src"] as? String }
            }
            for key in ["expo", "build", "bundle"] {
                guard let section = json[key] as? [String: Any] else { continue }
                if let icon = section["icon"] as? String { sources.append(icon) }
                if let icons = section["icon"] as? [String] { sources += icons }
            }
        }
        let parent = file.deletingLastPathComponent()
        for source in sources.prefix(12) {
            guard let parts = URLComponents(string: source), parts.scheme == nil, parts.host == nil,
                !parts.path.isEmpty, !parts.path.contains("\0"), !parts.path.split(separator: "/").contains("..")
            else { continue }
            let path = parts.path.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
            guard !path.isEmpty else { continue }
            for folder in [parent, parent.appendingPathComponent("public"), root] {
                let icon = folder.appendingPathComponent(path)
                let score = (html ? -30 : -20) + rank
                candidates[icon] = min(candidates[icon] ?? Int.max, score)
            }
        }
    }
}
