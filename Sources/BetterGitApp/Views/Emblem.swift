import AppKit

// A decoded project logo. One that is all dark or all light with see-through parts needs a backing to stay visible.
@MainActor final class Emblem: Hashable {
    enum Tone { case light, dark }

    let image: NSImage
    let tone: Tone?

    private static var known: [Data: Emblem] = [:]

    private init(image: NSImage, tone: Tone?) {
        self.image = image
        self.tone = tone
    }

    static func of(_ data: Data) -> Emblem? {
        if let emblem = known[data] { return emblem }
        guard let image = NSImage(data: data), image.isValid, image.size.width > 0, image.size.height > 0 else {
            return nil
        }
        if known.count > 200 { known = [:] }
        let emblem = Emblem(image: image, tone: tone(of: image))
        known[data] = emblem
        return emblem
    }

    private static func tone(of image: NSImage) -> Tone? {
        let side = 16
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let pixels = context.data?.bindMemory(to: UInt8.self, capacity: side * side * 4) else { return nil }
        var (clear, light, weight) = (0, 0.0, 0.0)
        for index in stride(from: 0, to: side * side * 4, by: 4) {
            let alpha = Double(pixels[index + 3])
            if alpha < 128 { clear += 1 }
            light +=
                0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1])
                + 0.0722 * Double(pixels[index + 2])
            weight += alpha
        }
        guard clear * 12 > side * side, weight > 0 else { return nil }
        let luminance = light / weight
        return luminance < 0.25 ? .dark : luminance > 0.82 ? .light : nil
    }

    nonisolated static func == (lhs: Emblem, rhs: Emblem) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
