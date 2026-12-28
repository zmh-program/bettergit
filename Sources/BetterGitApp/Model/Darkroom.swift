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

    private let prints = NSCache<NSString, Print>()

    init(limit: Int = 192 * 1024 * 1024) { prints.totalCostLimit = limit }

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
