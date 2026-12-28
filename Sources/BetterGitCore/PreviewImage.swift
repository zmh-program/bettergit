import AppKit
import ImageIO

enum PreviewImage {
    private static let unreadable = ReaderError("This image cannot be previewed.")
    private static let formats: Set<String> = [
        "public.png", "public.jpeg", "public.jpeg-2000", "public.jpeg-xl", "public.tiff", "public.heic",
        "public.heics", "public.heif", "public.avif", "public.avis", "com.compuserve.gif", "com.microsoft.bmp",
        "com.microsoft.ico", "com.apple.icns", "org.webmproject.webp",
    ]

    static func png(_ data: Data, svg: Bool) throws -> Data {
        try autoreleasepool {
            try Task.checkCancellation()
            let image = try svg ? vector(data) : bitmap(data)
            try Task.checkCancellation()
            let result = NSMutableData()
            guard let encoder = CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil) else {
                throw unreadable
            }
            CGImageDestinationAddImage(encoder, image, nil)
            guard CGImageDestinationFinalize(encoder) else { throw unreadable }
            return result as Data
        }
    }

    private static func bitmap(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let type = CGImageSourceGetType(source) as String?, formats.contains(type),
            CGImageSourceGetCount(source) > 0,
            let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = metadata[kCGImagePropertyPixelWidth] as? Int,
            let height = metadata[kCGImagePropertyPixelHeight] as? Int
        else { throw unreadable }
        guard (1...32768).contains(width), (1...32768).contains(height), width * height <= 80_000_000 else {
            throw ReaderError("This image is too large to preview.")
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: min(2560, max(width, height)),
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw unreadable }
        return image
    }

    private static func vector(_ data: Data) throws -> CGImage {
        guard StaticSVG().accepts(data) else {
            throw ReaderError("This SVG is invalid or uses unsupported content.")
        }
        try Task.checkCancellation()
        guard let vector = NSImage(data: data) else { throw unreadable }
        let size = vector.size
        guard (0.001...32768).contains(size.width), (0.001...32768).contains(size.height) else { throw unreadable }
        let edge = max(size.width, size.height)
        let scale = min(2048, max(1024, edge)) / edge
        var bounds = CGRect(x: 0, y: 0, width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        // A reference context fixes the device scale and avoids a 16-bit PNG on wide-gamut displays.
        guard !bounds.isEmpty, let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let bitmap = CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let image = vector.cgImage(
                forProposedRect: &bounds, context: NSGraphicsContext(cgContext: bitmap, flipped: false), hints: nil)
        else { throw unreadable }
        return image
    }
}

private final class StaticSVG: NSObject, XMLParserDelegate {
    private static let elements: Set<String> = [
        "title", "desc", "defs", "g", "symbol", "use", "path", "rect", "circle", "ellipse", "line", "polygon",
        "polyline", "text", "tspan", "textPath", "style", "linearGradient", "radialGradient", "stop", "clipPath",
        "mask", "marker", "pattern",
    ]
    private var nodes = 0
    private var ancestors: [String?] = []
    private var style: String?
    private var uses: Set<String> = []
    private var containers: Set<String> = []

    func accepts(_ data: Data) -> Bool {
        guard data.count <= Command.limit, !data.contains(0), let xml = String(data: data, encoding: .utf8),
            !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY")
        else { return false }
        let parser = XMLParser(data: data)
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        return parser.parse() && parser.parserError == nil && nodes > 0 && ancestors.isEmpty
            && uses.isDisjoint(with: containers)
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        nodes += 1
        guard nodes <= 12_000, ancestors.count < 64, !Task.isCancelled, style == nil,
            nodes == 1 ? name == "svg" : Self.elements.contains(name)
        else { return parser.abortParsing() }

        if let box = attributes["viewBox"] {
            let values = box.split { $0.isWhitespace || $0 == "," }
            guard values.count == 4, let width = Double(values[2]), let height = Double(values[3]),
                (0.001...32768).contains(width), (0.001...32768).contains(height)
            else { return parser.abortParsing() }
        }
        ancestors.append(attributes["id"])
        if name == "style" { style = "" }
        for (key, value) in attributes {
            let local = key.split(separator: ":").last?.lowercased() ?? ""
            guard !local.hasPrefix("on"), local != "base", local != "src" else { return parser.abortParsing() }
            if local == "href" {
                guard value.first == "#", !value.contains("%"), !value.contains(where: { $0.isWhitespace }) else {
                    return parser.abortParsing()
                }
                if name == "use" {
                    uses.insert(String(value.dropFirst()))
                    containers.formUnion(ancestors.compactMap { $0 })
                }
            } else if key != "d" && !Self.localStyle(value) {
                return parser.abortParsing()
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { style?.append(string) }

    func parser(_ parser: XMLParser, foundCDATA data: Data) { style?.append(String(decoding: data, as: UTF8.self)) }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if let style, !Self.localStyle(style) { return parser.abortParsing() }
        style = nil
        _ = ancestors.popLast()
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        parser.abortParsing()
    }

    private static func localStyle(_ text: String) -> Bool {
        guard !text.contains("\\"), !text.contains("/*") else { return false }
        let lower = text.lowercased()
        guard !lower.contains("@") || !lower.replacingOccurrences(of: "@media", with: "").contains("@") else {
            return false
        }
        guard lower.contains("url") else { return true }
        return !lower.replacingOccurrences(
            of: #"url\s*\(\s*["']?#[a-z0-9_.:-]+["']?\s*\)"#, with: "", options: .regularExpression
        ).contains("url")
    }
}
