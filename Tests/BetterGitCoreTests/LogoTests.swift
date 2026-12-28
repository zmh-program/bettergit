import Foundation
import ImageIO
import Testing

@testable import BetterGitCore

private let logoSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20">
    <defs><linearGradient id="g"><stop stop-color="blue"/></linearGradient></defs>
    <circle cx="10" cy="10" r="9" fill="url(#g)"/>
    </svg>
    """

@Test func localLogoPatternsAndInvalidation() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let repo = Repository(path: f.url.path, slug: nil)
    try f.put("node_modules/pkg/favicon.svg", logoSVG)
    try f.put("tests/favicon.svg", logoSVG)
    try f.put("public/logo.png", "invalid")
    #expect(await ProjectLogos.detected(in: repo) == nil)
    let monorepo = "apps/web/public/images/product-gradient-mark.svg"
    try f.put(monorepo, logoSVG)
    let found = try #require(await ProjectLogos.detected(in: repo))
    #expect(found.path.hasSuffix(monorepo))
    let custom = try await ProjectLogos.custom(from: URL(fileURLWithPath: found.path))
    #expect(custom == found.data)
    let source = try #require(CGImageSourceCreateWithData(custom as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect((16...128).contains(image.width))
    #expect(String(decoding: custom[1...3], as: UTF8.self) == "PNG")
    try f.put("public/favicon.svg", logoSVG)
    #expect(await ProjectLogos.detected(in: repo)?.path.hasSuffix("/public/favicon.svg") == true)
    try f.put("public/favicon.svg", "wrong")
    #expect(await ProjectLogos.detected(in: repo)?.path == found.path)
    try f.put(monorepo, "invalid")
    #expect(await ProjectLogos.detected(in: repo) == nil)
}

@Test func respectExplicitBrandingAndRejectUnsafeSources() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let repo = Repository(path: f.url.path, slug: nil)
    try f.put("public/icon.svg", "<svg><image href='https://example.org/image.png'/></svg>")
    try f.put("public/logo.svg", "<svg><script>alert(1)</script></svg>")
    try f.put("public/manifest.json", #"{"icons":[{"src":"../../outside.svg"}]}"#)
    let external = f.root.appending(path: "outside.svg")
    try logoSVG.write(to: external, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: f.url.appending(path: "favicon.svg"), withDestinationURL: external)
    try FileManager.default.createSymbolicLink(at: f.url.appending(path: "assets"), withDestinationURL: f.root)
    #expect(await ProjectLogos.detected(in: repo) == nil)
    await #expect(throws: (any Error).self) {
        try await ProjectLogos.custom(from: f.url.appending(path: "public/logo.svg"))
    }
    await #expect(throws: (any Error).self) { try await ProjectLogos.custom(from: URL(string: "https://example.org")!) }
    try f.put("public/manifest.json", #"{"icons":[{"src":"/branding/mark-one.svg"}]}"#)
    try f.put("public/branding/mark-one.svg", logoSVG)
    #expect(await ProjectLogos.detected(in: repo)?.path.hasSuffix("branding/mark-one.svg") == true)
    try f.put("index.html", #"<link href="/product-small.svg?v=1" rel="icon">"#)
    try f.put("public/product-small.svg", logoSVG)
    #expect(await ProjectLogos.detected(in: repo)?.path.hasSuffix("product-small.svg") == true)
}

@Test func appCatalogAndAndroidLauncher() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let repo = Repository(path: f.url.path, slug: nil)
    let launcher = "android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.svg"
    try f.put(launcher, logoSVG)
    #expect(await ProjectLogos.detected(in: repo)?.path.hasSuffix(launcher) == true)
    try FileManager.default.removeItem(at: f.url.appending(path: launcher))
    let catalog = "Demo/Assets.xcassets/AppIcon.appiconset/Example.svg"
    try f.put(catalog, logoSVG)
    #expect(await ProjectLogos.detected(in: repo)?.path.hasSuffix(catalog) == true)
}

@Test func versionedBrandDirectory() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let repo = Repository(path: f.url.path, slug: nil)
    try f.put("public/brand/v1/app-icon.svg", logoSVG)
    try f.put("public/brand/v2/app-icon.svg", logoSVG)
    try f.put("public/brand/v10/app-icon.svg", logoSVG)
    #expect(await ProjectLogos.detected(in: repo)?.path.hasSuffix("/v10/app-icon.svg") == true)
}

@Test func customImageIsBounded() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let svg = logoSVG.replacingOccurrences(of: "0 0 20 20", with: "0 0 512 256")
    try f.put("different.svg", svg)
    let data = try await ProjectLogos.custom(from: f.url.appendingPathComponent("different.svg"))
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == 128)
    #expect(image.height == 64)
    let file = f.url.appendingPathComponent("large.png")
    try Data(repeating: 1, count: 8 * 1024 * 1024 + 1).write(to: file)
    await #expect(throws: ReaderError.self) { try await ProjectLogos.custom(from: file) }
}

@Test func declaredDesktopMobileAndWebIcons() async throws {
    let inputs = [
        ("apps/mobile/app.json", #"{"expo":{"icon":"./media/face.svg"}}"#),
        ("apps/client/package.json", #"{"build":{"icon":"./media/face.svg"}}"#),
        ("apps/desktop/src-tauri/tauri.conf.json", #"{"bundle":{"icon":["media/face.svg"]}}"#),
        ("apps/site/public/app.webmanifest", #"{"icons":[{"src":"media/face.svg"}]}"#),
    ]
    for (manifest, content) in inputs {
        let f = try Fixture()
        defer { f.remove() }
        let repo = Repository(path: f.url.path, slug: nil)
        let path = (manifest as NSString).deletingLastPathComponent + "/media/face.svg"
        try f.put(path, logoSVG)
        try f.put(manifest, content)
        #expect(await ProjectLogos.detected(in: repo)?.path.hasSuffix(path) == true)
    }
}

@Test func navigationIconsAreNotProjectBranding() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("src/assets/icon-back.svg", logoSVG)
    try f.put("src/assets/icons/icon-user.png", "invalid")
    let repo = Repository(path: f.url.path, slug: nil)
    #expect(await ProjectLogos.detected(in: repo) == nil)
    try f.put("public/icons/icon-192x192.svg", logoSVG)
    #expect(await ProjectLogos.detected(in: repo)?.path.hasSuffix("icon-192x192.svg") == true)
}
