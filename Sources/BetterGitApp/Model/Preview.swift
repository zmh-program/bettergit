import AppKit
import BetterGitCore

// A file as it looks instead of as it is written.
enum Preview: Sendable {
    case prose(Manuscript)
    case picture(Exhibit)
    case paper(Booklet)
    case failed(String)

    typealias Load = @Sendable () async throws -> PreviewFile
    typealias Lookup = @Sendable (_ path: String, _ side: Side) async -> PreviewFile?

    // Longer sources are quicker to read as they are written.
    static let longest = 400_000

    // Git keeps some files elsewhere and holds a few lines in their place that say where.
    static func isPointer(_ text: String) -> Bool { text.hasPrefix("version https://git-lfs.github.com/spec/v1") }

    var isHeavy: Bool {
        switch self {
        case .picture, .paper: true
        case .prose, .failed: false
        }
    }

    var bytes: Int {
        switch self {
        case .picture(let exhibit): [exhibit.old, exhibit.new].compactMap { $0?.data.count }.reduce(0, +)
        case .paper(let booklet): booklet.bytes
        case .prose, .failed: 0
        }
    }

    // Reads the sides that exist. One that cannot be read leaves the other to be shown with a word about it.
    static func read(_ kind: PreviewKind, old: Load?, new: Load?) async -> Preview {
        async let left = attempt(old)
        async let right = attempt(new)
        let (before, after) = await (left, right)
        let failure = after.failure ?? before.failure
        guard before.file != nil || after.file != nil else { return .failed(failure ?? "Nothing to show") }
        let isUnchanged = before.file?.data == after.file?.data
        let (first, second) = (isUnchanged ? nil : before.file, after.file)
        let remark = failure.map {
            (after.failure != nil ? "The new version is not shown. " : "The old version is not shown. ") + $0
        }
        switch kind {
        case .image, .svg: return await Exhibit.read(first, second, remark: remark)
        case .pdf: return await Booklet.read(first, second, remark: remark)
        case .word, .richText:
            if let failure { return .failed(failure) }
            return await prose(first, second) { try Writing.rich($0.data) }
        case .markdown: return .failed(failure ?? "Nothing to show")
        }
    }

    @concurrent static func markdown(
        old: String?, new: String?, path: String, oldPath: String?, _ find: @escaping Lookup
    )
        async -> Preview
    {
        guard max(old?.utf8.count ?? 0, new?.utf8.count ?? 0) <= longest else {
            return .failed("This document is too long.")
        }
        async let before = leaves(old, path: oldPath ?? path, side: .left, find)
        async let after = leaves(new, path: path, side: .right, find)
        let script = Manuscript(old: await before, new: await after)
        return script.entries.isEmpty ? .failed("Empty file") : .prose(script)
    }

    private static func leaves(_ source: String?, path: String, side: Side, _ find: @escaping Lookup) async -> [Leaf]? {
        guard let source else { return nil }
        let found = await withTaskGroup(of: (String, CGImage?).self) { group in
            for address in Writing.pictures(in: source).prefix(24) {
                guard let place = Writing.resolve(address, from: path),
                    [.image, .svg].contains(PreviewKind.detect(place))
                else { continue }
                group.addTask { (address, await find(place, side).flatMap { Shot($0)?.decoded(1600) }) }
            }
            var found: [String: CGImage] = [:]
            for await (address, image) in group { found[address] = image }
            return found
        }
        return Writing.markdown(source, pictures: found)
    }

    @concurrent private static func prose(
        _ old: PreviewFile?, _ new: PreviewFile?, _ read: @Sendable (PreviewFile) throws -> [Leaf]
    ) async -> Preview {
        do {
            return .prose(Manuscript(old: try old.map(read), new: try new.map(read)))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private static func attempt(_ load: Load?) async -> (file: PreviewFile?, failure: String?) {
        guard let load else { return (nil, nil) }
        do { return (try await load(), nil) } catch { return (nil, error.localizedDescription) }
    }
}

// One version of an image, kept as it was handed over and decoded for the size it is shown at.
struct Shot: Sendable {
    let id = Diff.nextID()
    let data: Data
    let pixels: CGSize
    // The size it asks for, in points.
    let size: CGSize
    let byteCount: Int
    let isExact: Bool
    let isClear: Bool
    let isLight: Bool

    init?(_ file: PreviewFile) {
        guard let source = CGImageSourceCreateWithData(file.data as CFData, nil),
            let details = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = details[kCGImagePropertyPixelWidth] as? Double,
            let height = details[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0
        else { return nil }
        data = file.data
        byteCount = file.byteCount
        pixels = CGSize(width: width, height: height)
        // The backend sends large images smaller than they are, so what it sent does not tell their size.
        isExact = file.kind == .image && max(width, height) < 2560
        if file.kind == .svg {
            let edge = Self.edge(of: file.text ?? "") ?? 240
            let scale = min(max(edge, 160), 1024) / max(width, height)
            size = CGSize(width: width * scale, height: height * scale)
        } else {
            let name = (file.path as NSString).lastPathComponent
            let density = name.contains("@3x.") ? 3.0 : name.contains("@2x.") ? 2.0 : 1.0
            size = CGSize(width: width / density, height: height / density)
        }
        (isClear, isLight) = Self.tone(of: source)
    }

    func decoded(_ edge: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(edge, Int(max(pixels.width, pixels.height)))),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func edge(of svg: String) -> Double? {
        guard let head = svg.firstMatch(of: /<svg\b[^>]*>/)?.output else { return nil }
        let sizes = [
            head.firstMatch(of: /\swidth\s*=\s*["']\s*([0-9.]+)(?:px)?\s*["']/),
            head.firstMatch(of: /\sheight\s*=\s*["']\s*([0-9.]+)(?:px)?\s*["']/),
        ]
        .compactMap { $0.flatMap { Double($0.output.1) } }
        if let largest = sizes.max(), largest > 0 { return largest }
        let box = head.firstMatch(of: /viewBox\s*=\s*["']([^"']+)["']/)?.output.1
        let numbers = box?.split { $0 == " " || $0 == "," }.compactMap { Double($0) } ?? []
        return numbers.count == 4 ? max(numbers[2], numbers[3]) : nil
    }

    // Whether something shows through, and whether what is drawn is light and needs a dark ground.
    private static func tone(of source: CGImageSource) -> (isClear: Bool, isLight: Bool) {
        let edge = 32
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: edge,
            ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return (false, false) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else { return (false, false) }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var (light, cover) = (0.0, 0.0)
        for index in 0..<(image.width * image.height) {
            let pixel = bytes + index * 4
            light += 0.299 * Double(pixel[0]) + 0.587 * Double(pixel[1]) + 0.114 * Double(pixel[2])
            cover += Double(pixel[3])
        }
        let share = cover / Double(image.width * image.height * 255)
        return (share < 0.995, cover > 0 && light / cover > 0.72)
    }
}

struct Exhibit: Sendable {
    let id = Diff.nextID()
    let old, new: Shot?
    let remark: String?

    var isCompared: Bool { old != nil && new != nil }

    @concurrent static func read(_ old: PreviewFile?, _ new: PreviewFile?, remark: String?) async -> Preview {
        let (before, after) = (old.flatMap(Shot.init), new.flatMap(Shot.init))
        guard before != nil || after != nil else { return .failed("This image could not be read.") }
        return .picture(Exhibit(old: before, new: after, remark: remark))
    }
}

// The pages of two versions, each next to the one it became.
struct Booklet: Sendable {
    struct Spread: Sendable {
        let old, new: Int?
        let oldSize, newSize: CGSize
        let isChanged: Bool
        // Where the pages differ, in shares of their size counted from the top left.
        var oldMarks: [CGRect] = [], newMarks: [CGRect] = []
    }

    let id = Diff.nextID()
    let press: Press
    let spreads: [Spread]
    let texts: [String]
    let isCompared: Bool
    let bytes: Int
    let remark: String?

    static func read(_ old: PreviewFile?, _ new: PreviewFile?, remark: String?) async -> Preview {
        let press = Press(old: old?.data, new: new?.data)
        let spreads = await press.spreads()
        guard !spreads.isEmpty else { return .failed("This PDF has no readable pages.") }
        return .paper(
            Booklet(
                press: press, spreads: spreads, texts: await press.texts(of: spreads),
                isCompared: old != nil && new != nil,
                bytes: (old?.data.count ?? 0) + (new?.data.count ?? 0), remark: remark))
    }

    func stretches(revealed: IndexSet) -> [Manuscript.Stretch] {
        guard isCompared, spreads.contains(where: \.isChanged) else { return [.shown(spreads.indices)] }
        var result: [Manuscript.Stretch] = []
        var start = 0
        func isShown(_ index: Int) -> Bool { spreads[index].isChanged || revealed.contains(index) }
        while start < spreads.count {
            let end = (start..<spreads.count).first { isShown($0) != isShown(start) } ?? spreads.count
            result.append(isShown(start) ? .shown(start..<end) : .gap(start..<end))
            start = end
        }
        return result
    }
}
