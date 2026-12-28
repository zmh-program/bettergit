import AppKit
import BetterGitCore
import SwiftUI

enum ReaderMark: Hashable {
    case change(ChangeKind)
    case bell(Tier)

    var label: String {
        switch self {
        case .bell(let tier): tier.tag
        case .change(.added), .change(.untracked): "New"
        case .change(.deleted): "Deleted"
        case .change(.modified): "Modified"
        case .change(.renamed): "Renamed"
        case .change(.copied): "Copied"
        case .change(.typeChanged): "Type changed"
        case .change(.conflicted): "Conflict"
        }
    }

    var color: NSColor {
        switch self {
        case .bell(.focus): NSColor(light: 0xCE293C, dark: 0xFF626D)
        case .bell(.normal): NSColor(light: 0xAD7600, dark: 0xF4C74E)
        case .bell(.routine): Theme.secondary
        case .change(.added), .change(.untracked): Theme.added
        case .change(.deleted): Theme.removed
        case .change(.conflicted): Theme.warning
        case .change(.modified): NSColor(light: 0x5276A5, dark: 0x93B2D5)
        case .change: Theme.attention
        }
    }

    func draw(in box: CGRect, _ context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: box.minX, y: box.minY)
        context.scaleBy(x: box.width / 16, y: box.height / 16)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(1.4)
        context.setStrokeColor(color.cgColor)
        func line(_ points: (CGFloat, CGFloat)...) {
            context.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            context.strokePath()
        }
        func outlineBox(_ rect: CGRect, _ radius: CGFloat) {
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.strokePath()
        }
        switch self {
        case .bell(let tier):
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 8, y: 1.95))
            path.addCurve(
                to: CGPoint(x: 3.8, y: 6.35), control1: CGPoint(x: 5.45, y: 1.95), control2: CGPoint(x: 3.8, y: 3.75))
            path.addCurve(
                to: CGPoint(x: 2.55, y: 10.15), control1: CGPoint(x: 3.8, y: 8.6), control2: CGPoint(x: 2.55, y: 9.05))
            path.addQuadCurve(to: CGPoint(x: 3.9, y: 11.4), control: CGPoint(x: 2.55, y: 11.4))
            path.addLine(to: CGPoint(x: 12.1, y: 11.4))
            path.addQuadCurve(to: CGPoint(x: 13.45, y: 10.15), control: CGPoint(x: 13.45, y: 11.4))
            path.addCurve(
                to: CGPoint(x: 12.2, y: 6.35), control1: CGPoint(x: 13.45, y: 9.05), control2: CGPoint(x: 12.2, y: 8.6))
            path.addCurve(
                to: CGPoint(x: 8, y: 1.95), control1: CGPoint(x: 12.2, y: 3.75), control2: CGPoint(x: 10.55, y: 1.95))
            path.closeSubpath()
            path.move(to: CGPoint(x: 6.35, y: 13.55))
            path.addQuadCurve(to: CGPoint(x: 9.65, y: 13.55), control: CGPoint(x: 8, y: 14.95))
            if tier == .focus {
                path.move(to: CGPoint(x: 1.05, y: 5.9))
                path.addQuadCurve(to: CGPoint(x: 2.9, y: 1.85), control: CGPoint(x: 1.25, y: 3.45))
                path.move(to: CGPoint(x: 14.95, y: 5.9))
                path.addQuadCurve(to: CGPoint(x: 13.1, y: 1.85), control: CGPoint(x: 14.75, y: 3.45))
            }
            context.addPath(path)
            context.strokePath()
        case .change(.added), .change(.untracked), .change(.deleted):
            context.setLineWidth(1.3)
            outlineBox(CGRect(x: 2, y: 2, width: 12, height: 12), 3.5)
            context.setLineWidth(1.5)
            line((5.4, 8), (10.6, 8))
            if self != .change(.deleted) { line((8, 5.4), (8, 10.6)) }
        case .change(.modified):
            context.setLineWidth(1.35)
            context.move(to: CGPoint(x: 2.15, y: 13.85))
            context.addLine(to: CGPoint(x: 2.9, y: 10.05))
            context.addLine(to: CGPoint(x: 10.5, y: 2.45))
            context.addQuadCurve(to: CGPoint(x: 13.55, y: 5.5), control: CGPoint(x: 14.7, y: 1.3))
            context.addLine(to: CGPoint(x: 5.95, y: 13.1))
            context.closePath()
            context.strokePath()
            line((9.05, 3.9), (12.1, 6.95))
        case .change(.renamed):
            line((2, 8), (14, 8))
            line((9.5, 3.5), (14, 8), (9.5, 12.5))
        case .change(.copied):
            outlineBox(CGRect(x: 5.7, y: 5.7, width: 8, height: 8), 2)
            line((3, 10), (2, 10), (2, 2), (10, 2), (10, 3))
        case .change(.conflicted):
            context.strokeEllipse(in: CGRect(x: 1.8, y: 1.8, width: 12.4, height: 12.4))
            line((8, 4.8), (8, 8.35))
            line((8, 11), (8, 11.15))
        case .change(.typeChanged):
            line((2.5, 5.2), (13.5, 5.2), (10.6, 2.3))
            line((13.5, 10.8), (2.5, 10.8), (5.4, 13.7))
        }
    }
}

struct AttentionBell: View {
    let tier: Tier

    var body: some View {
        SwiftUI.Canvas { context, size in
            context.withCGContext { ReaderMark.bell(tier).draw(in: CGRect(origin: .zero, size: size), $0) }
        }
        .frame(width: 15, height: 15)
        .accessibilityLabel(tier.tag)
        .help(tier.heading)
    }
}
