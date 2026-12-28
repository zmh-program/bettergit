import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import BetterGitCore

private func decodedPNG(_ data: Data) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    #expect(CGImageSourceGetType(source) as String? == "public.png")
    #expect(CGImageSourceGetCount(source) == 1)
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
}

@Test func previewImageRendersLocalSVGWithGradientAndAlpha() throws {
    let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 80 40">
          <defs>
            <linearGradient id="tint"><stop stop-color="#f00"/><stop offset="1" stop-color="#00f"/></linearGradient>
            <rect id="tile" x="10" y="5" width="60" height="30" fill="url(#tint)"/>
          </defs>
          <use xlink:href="#tile"/>
        </svg>
        """
    let image = try decodedPNG(PreviewImage.png(Data(svg.utf8), svg: true))
    #expect(image.width == image.height * 2)
    #expect(image.bitsPerComponent == 8)
    #expect((512...3072).contains(image.width))
    let bitmap = try #require(
        CGContext(
            data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 4))
    let rgba = try #require(bitmap.data).assumingMemoryBound(to: UInt8.self)
    #expect(rgba[3] < 24)
    #expect(rgba[40] > rgba[42] && rgba[52] < rgba[54])
}

@Test func previewImageBoundsBitmapWithoutUpscaling() throws {
    for width in [16, 5000] {
        let bitmap = try #require(
            CGContext(
                data: nil, width: width, height: width / 8, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let data = NSMutableData()
        let encoder = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, try #require(bitmap.makeImage()), nil)
        try #require(CGImageDestinationFinalize(encoder))
        let image = try decodedPNG(PreviewImage.png(data as Data, svg: false))
        #expect(image.width <= min(3072, width))
        #expect(image.width == image.height * 8)
    }
}

@Test func previewImageRejectsUnsafeAndBrokenInput() throws {
    for body in [
        "<script/>", "<foreignObject/>", "<g onload='run()'/>", "<image href='data:image/svg+xml,x'/>",
        "<use href='file:///tmp/test.svg'/>", "<use href='&#x68;ttps://example.com/x'/>",
        "<path fill='url(https://example.com/bad.svg)'/>", "<style>@import 'style.css';</style>",
        "<style>*{fill:u&#114;l(file:///x)}</style>", "<style>*{fill:u\\72l(file:///x)}</style>",
        "<g xml:base='https://example.com'><use href='#x'/></g>",
        "<svg/>", "<use id='loop' href='#loop'/>", "<g>", "<path",
    ] {
        let data = Data("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 1 1'>\(body)</svg>".utf8)
        #expect(throws: ReaderError.self) { try PreviewImage.png(data, svg: true) }
    }
    for svg in [
        "<!DOCTYPE svg><svg xmlns='http://www.w3.org/2000/svg' width='30' height='30'/>",
        "<svg xmlns='http://www.w3.org/2000/svg' width='100000000' height='100000000'/>",
        "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 9e16 9e16'/>",
        "<svg xmlns='http://www.w3.org/2000/svg' width='24' height='24' viewBox='0 0 9e16 9e16'/>",
        "<?xml-stylesheet href='file:///tmp/external.css'?><svg xmlns='http://www.w3.org/2000/svg'/>",
    ] {
        #expect(throws: ReaderError.self) { try PreviewImage.png(Data(svg.utf8), svg: true) }
    }
    #expect(throws: ReaderError.self) { try PreviewImage.png(Data("broken".utf8), svg: false) }
}

@Test func previewImageSupportsNegativeOriginAndThemeStyles() throws {
    let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="-4 -8 12 24">
          <style>path { fill: #111; } @media (prefers-color-scheme: dark) { path { fill: #fff; } }</style>
          <path d="M-4 -8 h12 v24 h-12 Z"/>
        </svg>
        """
    let image = try decodedPNG(PreviewImage.png(Data(svg.utf8), svg: true))
    #expect(image.width * 2 == image.height)
}

@Test func previewImageHonorsCameraOrientation() throws {
    let bitmap = try #require(
        CGContext(
            data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let data = NSMutableData()
    let encoder = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(
        encoder, try #require(bitmap.makeImage()), [kCGImagePropertyOrientation: 6] as CFDictionary)
    try #require(CGImageDestinationFinalize(encoder))
    let image = try decodedPNG(PreviewImage.png(data as Data, svg: false))
    #expect(image.width == 48 && image.height == 64)
}
