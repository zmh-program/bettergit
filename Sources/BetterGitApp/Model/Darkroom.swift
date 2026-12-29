import AppKit
import BetterGitCore

// Images and pages decoded for the size they are shown at. The ones that were not seen for a while are let go.
@MainActor
final class Darkroom {
    static let shared = Darkroom()

    private final class Print {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private final class Finding {
        let visual: SemanticVisual
        init(_ visual: SemanticVisual) { self.visual = visual }
    }

    private let prints = NSCache<NSString, Print>()
    private let findings = NSCache<NSNumber, Finding>()

    init(limit: Int = 192 * 1024 * 1024) {
        prints.totalCostLimit = limit
        findings.totalCostLimit = limit / 4
    }

    // Sizes go up in steps, so a pane that is being resized does not ask for a new image on every frame.
    private static func step(_ edge: Int) -> Int { max(64, (edge + 255) / 256 * 256) }

    func image(_ shot: Shot, _ edge: Int) -> CGImage? { print("shot \(shot.id) \(Self.step(edge))") }

    func develop(_ shot: Shot, _ edge: Int) async -> CGImage? {
        let edge = Self.step(edge)
        return await develop("shot \(shot.id) \(edge)") { await Self.decode(shot, edge) }
    }

    func page(_ booklet: Booklet, _ side: Side, _ index: Int, _ width: Int) -> CGImage? {
        print("page \(booklet.id) \(side) \(index) \(Self.step(width))")
    }

    func develop(_ booklet: Booklet, _ side: Side, _ index: Int, _ width: Int) async -> CGImage? {
        let width = Self.step(width)
        return await develop("page \(booklet.id) \(side) \(index) \(width)") {
            await booklet.press.image(side, index, width: width)
        }
    }

    // What is known already of how the two versions of an image differ.
    func differences(in exhibit: Exhibit) -> SemanticVisual? {
        findings.object(forKey: exhibit.id as NSNumber)?.visual
    }

    func compare(_ exhibit: Exhibit) async -> SemanticVisual? {
        if let visual = differences(in: exhibit) { return visual }
        guard let old = exhibit.old, let new = exhibit.new, !Task.isCancelled,
            let visual = await Self.compare(old, new), !Task.isCancelled
        else { return nil }
        let cost = visual.overlay.bytesPerRow * visual.overlay.height
        findings.setObject(Finding(visual), forKey: exhibit.id as NSNumber, cost: cost)
        return visual
    }

    // The two are held against each other at one scale, so a change of size shows as one. It is as fine as the
    // coarser of them allows, up to what can be told apart on the screen.
    @concurrent private static func compare(_ old: Shot, _ new: Shot) async -> SemanticVisual? {
        func longest(_ size: CGSize) -> CGFloat { max(size.width, size.height, 1) }
        let scale = min(
            longest(old.pixels) / longest(old.size), longest(new.pixels) / longest(new.size),
            1280 / max(longest(old.size), longest(new.size)))
        func decoded(_ shot: Shot) -> CGImage? {
            Task.isCancelled ? nil : shot.decoded(Int((longest(shot.size) * scale).rounded()))
        }
        guard let before = decoded(old), let after = decoded(new), !Task.isCancelled else { return nil }
        return try? await SemanticVisual.compare(before, after)
    }

    private func print(_ key: String) -> CGImage? { prints.object(forKey: key as NSString)?.image }

    private func develop(_ key: String, _ make: () async -> CGImage?) async -> CGImage? {
        if let image = print(key) { return image }
        guard !Task.isCancelled, let image = await make() else { return nil }
        prints.setObject(Print(image), forKey: key as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    @concurrent private static func decode(_ shot: Shot, _ edge: Int) async -> CGImage? {
        Task.isCancelled ? nil : shot.decoded(edge)
    }
}
