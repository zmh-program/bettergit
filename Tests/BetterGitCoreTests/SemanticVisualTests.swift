import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import BetterGitCore

struct SemanticVisualTests {
    private func image(width: Int, _ bytes: [UInt8]) throws -> CGImage {
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let layout = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
        return try #require(
            CGImage(
                width: width, height: bytes.count / (4 * width), bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: 4 * width, space: space, bitmapInfo: layout, provider: provider, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent))
    }

    private func pixels(_ image: CGImage) throws -> [UInt8] {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmap = try #require(
            CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: 4 * image.width, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(bitmap.data)
        return Array(UnsafeRawBufferPointer(start: data, count: image.width * image.height * 4))
    }

    @Test func resizeKeepsTopLeftAndBothExposedEdges() async throws {
        let wide = try image(width: 2, [255, 0, 0, 255, 0, 0, 255, 255])
        let tall = try image(width: 1, [255, 0, 0, 255, 0, 255, 0, 255])
        let result = try await SemanticVisual.compare(wide, tall)
        #expect(result.overlay.width == 2)
        #expect(result.overlay.height == 2)
        #expect(result.changedFraction == 0.5)
        #expect(try pixels(result.overlay) == [0, 0, 0, 0, 0, 0, 255, 255, 0, 255, 0, 255, 0, 0, 0, 0])
    }

    @Test func opacityChangesMatterButHiddenColorsDoNot() async throws {
        let before = try image(width: 3, [0, 0, 0, 255, 255, 255, 255, 0, 255, 0, 0, 127])
        let after = try image(width: 3, [0, 0, 0, 128, 0, 255, 255, 0, 0, 0, 0, 0])
        let result = try await SemanticVisual.compare(before, after)
        #expect(result.changedFraction == 2.0 / 3.0)
        #expect(try pixels(result.overlay) == [0, 0, 0, 128, 0, 0, 0, 0, 127, 0, 0, 127])
    }

    @Test func cameraRotationIsAppliedExactlyOnce() async throws {
        let bytes: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255]
        let encoded = NSMutableData()
        let encoder = try #require(CGImageDestinationCreateWithData(encoded, "public.tiff" as CFString, 1, nil))
        CGImageDestinationAddImage(
            encoder, try image(width: 2, bytes), [kCGImagePropertyOrientation: 6] as CFDictionary)
        try #require(CGImageDestinationFinalize(encoder))
        let png = try PreviewImage.png(encoded as Data, svg: false)
        let data = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let rotated = try #require(CGImageSourceCreateImageAtIndex(data, 0, nil))
        let result = try await SemanticVisual.compare(rotated, image(width: 1, bytes))
        #expect(result.overlay.width == 1)
        #expect(result.overlay.height == 2)
        #expect(result.changedFraction == 0)
        #expect(try pixels(result.overlay) == [UInt8](repeating: 0, count: 8))
    }

    @Test func svgColorChangeRetainsOnlyTheChangedQuarter() async throws {
        func svg(_ color: String) throws -> CGImage {
            let source = """
                <svg xmlns="http://www.w3.org/2000/svg" width="32" height="32" viewBox="0 0 32 32">
                  <rect width="32" height="32" fill="white"/>
                  <rect width="16" height="16" fill="\(color)"/>
                </svg>
                """
            let png = try PreviewImage.png(Data(source.utf8), svg: true)
            let data = try #require(CGImageSourceCreateWithData(png as CFData, nil))
            return try #require(CGImageSourceCreateImageAtIndex(data, 0, nil))
        }
        let old = try svg("red")
        let same = try await SemanticVisual.compare(old, svg("#ff0000"))
        #expect(same.changedFraction == 0)
        let different = try await SemanticVisual.compare(old, svg("blue"))
        #expect(different.changedFraction == 0.25)
        let output = try pixels(different.overlay)
        #expect(Array(output.prefix(4)) == [0, 0, 255, 255])
        #expect(Array(output.suffix(4)) == [0, 0, 0, 0])
    }

    @Test func cancellationAndOversizedCanvasesFailBeforeRasterization() async throws {
        let square = try image(width: 1, [0, 0, 0, 255])
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SemanticVisual.compare(square, square)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        let wide = try image(width: 4096, [UInt8](repeating: 255, count: 4 * 4096))
        let tall = try image(width: 1, [UInt8](repeating: 255, count: 4 * 4096))
        await #expect(throws: ReaderError.self) { try await SemanticVisual.compare(wide, tall) }
    }
}
