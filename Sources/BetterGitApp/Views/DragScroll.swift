import AppKit

struct DragScroll {
    var point: NSPoint
    private var remainder: CGFloat = 0

    init(_ point: NSPoint) { self.point = point }

    // Keep subpixel movement between display frames so a slow drag scrolls at the same rate on 60 and 120 Hz screens.
    @MainActor mutating func next(
        in view: NSView, by time: Double, from lower: CGFloat, to bottom: CGFloat, pinned: CGFloat = 0
    ) -> CGFloat? {
        guard let area = view.enclosingScrollView?.documentVisibleRect else { return nil }
        let height = area.height - pinned
        guard height > 0 else { return nil }
        let y = view.convert(point, from: nil).y
        let edge = min(44, height / 4)
        let depth = max(0, y - area.maxY + edge) - max(0, area.minY + pinned + edge - y)
        let upper = min(bottom, view.frame.height) - area.height
        guard depth != 0, depth > 0 ? area.minY < upper : area.minY > lower else { return nil }
        let speed = min(2.5, pow(abs(depth) / edge, 2)) * min(height, 900)
        let distance = (depth > 0 ? speed : -speed) * min(time, 0.05) + remainder
        let scale = view.window?.backingScaleFactor ?? 1
        let step = (distance * scale).rounded(.towardZero) / scale
        remainder = distance - step
        let target = area.minY + step
        return depth > 0 ? min(upper, target) : max(lower, target)
    }
}
