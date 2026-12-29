import CoreGraphics

package struct SemanticVisual: Sendable {
    package let overlay: CGImage
    package let changedFraction: Double

    @concurrent package static func compare(_ before: CGImage, _ after: CGImage) async throws -> SemanticVisual {
        try Task.checkCancellation()
        let width = max(before.width, after.width)
        let height = max(before.height, after.height)
        // PreviewImage limits each edge. Check the combined canvas too, before allocating two pixel buffers.
        guard (1...2560).contains(width), (1...2560).contains(height) else {
            throw ReaderError("These images are too large to compare.")
        }
        let failure = ReaderError("The visual difference could not be rendered.")
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw failure }
        func canvas(_ image: CGImage) throws -> CGContext {
            try Task.checkCancellation()
            let layout = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: space, bitmapInfo: layout)
            else { throw failure }
            if image.width != width || image.height != height {
                context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: height - image.height, width: image.width, height: image.height))
            return context
        }
        let old = try canvas(before)
        let result = try canvas(after)
        guard let previous = old.data?.assumingMemoryBound(to: UInt32.self),
            let pixels = result.data?.assumingMemoryBound(to: UInt32.self)
        else { throw failure }

        var changed = 0
        try withExtendedLifetime(old) {
            for row in 0..<height {
                if row.isMultiple(of: 16) { try Task.checkCancellation() }
                let start = row * width
                for i in start..<(start + width) {
                    let left = previous[i]
                    let right = pixels[i]
                    if left == right {
                        pixels[i] = 0
                    } else {
                        // A disappearing pixel has no new color to show. Keep its original color and coverage.
                        if right == 0 { pixels[i] = left }
                        changed += 1
                    }
                }
            }
        }
        try Task.checkCancellation()
        guard let overlay = result.makeImage() else { throw failure }
        return SemanticVisual(overlay: overlay, changedFraction: Double(changed) / Double(width * height))
    }
}
