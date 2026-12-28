import AppKit
import BetterGitCore
import SwiftUI

// Marks drawn for this app where a symbol of the system does not say it well. Each is a set of strokes on a grid of
// 16 points, so it is sharp at any size and takes any colour.
enum Glyph: CaseIterable {
    case open, draft, merged, closed

    static let stroke: CGFloat = 1.5

    func path(in box: CGRect) -> CGPath {
        let path = CGMutablePath()
        func commit(_ x: CGFloat, _ y: CGFloat) {
            path.addEllipse(in: CGRect(x: x - 1.75, y: y - 1.75, width: 3.5, height: 3.5))
        }
        func line(_ points: (x: CGFloat, y: CGFloat)...) {
            path.addLines(between: points.map { CGPoint(x: $0.x, y: $0.y) })
        }
        // Every state starts from the branch it is asked into: two commits and the line between them.
        commit(3.75, 3.75)
        commit(3.75, 12.25)
        line((3.75, 6.25), (3.75, 9.75))
        switch self {
        case .open:
            commit(12.25, 12.25)
            path.move(to: CGPoint(x: 12.25, y: 9.75))
            path.addLine(to: CGPoint(x: 12.25, y: 5.5))
            path.addArc(tangent1End: CGPoint(x: 12.25, y: 3.75), tangent2End: CGPoint(x: 10.5, y: 3.75), radius: 1.75)
            path.addLine(to: CGPoint(x: 8, y: 3.75))
            line((9.75, 2), (8, 3.75), (9.75, 5.5))
        case .draft:
            commit(12.25, 12.25)
            line((12.25, 6.75), (12.25, 7.75))
            line((12.25, 3), (12.25, 4))
        case .merged:
            commit(12.25, 8.75)
            path.move(to: CGPoint(x: 3.75, y: 6.25))
            path.addCurve(
                to: CGPoint(x: 9.75, y: 8.75), control1: CGPoint(x: 3.75, y: 8), control2: CGPoint(x: 6, y: 8.75))
        case .closed:
            commit(12.25, 12.25)
            line((12.25, 7.75), (12.25, 9.75))
            line((10.5, 2), (14, 5.5))
            line((14, 2), (10.5, 5.5))
        }
        var fit = CGAffineTransform(translationX: box.minX, y: box.minY)
            .scaledBy(x: box.width / 16, y: box.height / 16)
        return path.copy(using: &fit) ?? path
    }

    func draw(in box: CGRect, color: NSColor, _ context: CGContext) {
        context.saveGState()
        context.addPath(path(in: box))
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(Self.stroke * box.width / 16)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()
    }
}

// Takes the colour of the text around it.
struct GlyphMark: View {
    let glyph: Glyph
    var size: CGFloat = 16

    var body: some View {
        Strokes(glyph: glyph)
            .stroke(style: StrokeStyle(lineWidth: Glyph.stroke * size / 16, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }

    private struct Strokes: Shape {
        let glyph: Glyph
        func path(in rect: CGRect) -> Path { Path(glyph.path(in: rect)) }
    }
}

extension PullRequest {
    var status: String {
        switch state {
        case "MERGED": "Merged"
        case "CLOSED": "Closed"
        default: draft ? "Draft" : "Open"
        }
    }

    var glyph: Glyph {
        switch state {
        case "MERGED": .merged
        case "CLOSED": .closed
        default: draft ? .draft : .open
        }
    }

    var color: NSColor {
        switch state {
        case "MERGED": Theme.merged
        case "CLOSED": Theme.removed
        default: draft ? Theme.secondary : Theme.added
        }
    }
}
