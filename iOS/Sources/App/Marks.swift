import SwiftUI
import UIKit

// Marks drawn for Better Git where a symbol of the system does not say it well, as strokes on a grid of 16 points.
enum Mark {
    static let stroke: CGFloat = 1.5

    static func path(_ state: PullState, in box: CGRect) -> CGPath {
        let path = CGMutablePath()
        func commit(_ x: CGFloat, _ y: CGFloat) {
            path.addEllipse(in: CGRect(x: x - 1.75, y: y - 1.75, width: 3.5, height: 3.5))
        }
        // Every state starts from the branch it is asked into: two commits and the line between them.
        commit(3.75, 3.75)
        commit(3.75, 12.25)
        path.line((3.75, 6.25), (3.75, 9.75))
        switch state {
        case .open:
            commit(12.25, 12.25)
            path.move(to: CGPoint(x: 12.25, y: 9.75))
            path.addLine(to: CGPoint(x: 12.25, y: 5.5))
            path.addArc(tangent1End: CGPoint(x: 12.25, y: 3.75), tangent2End: CGPoint(x: 10.5, y: 3.75), radius: 1.75)
            path.addLine(to: CGPoint(x: 8, y: 3.75))
            path.line((9.75, 2), (8, 3.75), (9.75, 5.5))
        case .draft:
            commit(12.25, 12.25)
            path.line((12.25, 6.75), (12.25, 7.75))
            path.line((12.25, 3), (12.25, 4))
        case .merged:
            commit(12.25, 8.75)
            path.move(to: CGPoint(x: 3.75, y: 6.25))
            path.addCurve(
                to: CGPoint(x: 9.75, y: 8.75), control1: CGPoint(x: 3.75, y: 8), control2: CGPoint(x: 6, y: 8.75))
        case .closed:
            commit(12.25, 12.25)
            path.line((12.25, 7.75), (12.25, 9.75))
            path.line((10.5, 2), (14, 5.5))
            path.line((14, 2), (10.5, 5.5))
        }
        return path.fitted(to: box)
    }

    static func path(_ status: FileStatus, in box: CGRect) -> CGPath {
        let path = CGMutablePath()
        func plate(_ rect: CGRect, _ radius: CGFloat) {
            path.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
        }
        switch status {
        case .added, .removed:
            plate(CGRect(x: 2, y: 2, width: 12, height: 12), 3.5)
            path.line((5.4, 8), (10.6, 8))
            if status == .added { path.line((8, 5.4), (8, 10.6)) }
        case .modified, .changed, .unchanged:
            path.move(to: CGPoint(x: 2.15, y: 13.85))
            path.addLine(to: CGPoint(x: 2.9, y: 10.05))
            path.addLine(to: CGPoint(x: 10.5, y: 2.45))
            path.addQuadCurve(to: CGPoint(x: 13.55, y: 5.5), control: CGPoint(x: 14.7, y: 1.3))
            path.addLine(to: CGPoint(x: 5.95, y: 13.1))
            path.closeSubpath()
            path.line((9.05, 3.9), (12.1, 6.95))
        case .renamed:
            path.line((2, 8), (14, 8))
            path.line((9.5, 3.5), (14, 8), (9.5, 12.5))
        case .copied:
            plate(CGRect(x: 5.7, y: 5.7, width: 8, height: 8), 2)
            path.line((3, 10), (2, 10), (2, 2), (10, 2), (10, 3))
        }
        return path.fitted(to: box)
    }
}

extension CGMutablePath {
    fileprivate func line(_ points: (x: CGFloat, y: CGFloat)...) {
        addLines(between: points.map { CGPoint(x: $0.x, y: $0.y) })
    }

    fileprivate func fitted(to box: CGRect) -> CGPath {
        var fit = CGAffineTransform(translationX: box.minX, y: box.minY).scaledBy(
            x: box.width / 16, y: box.height / 16)
        return copy(using: &fit) ?? self
    }
}

// Takes the colour of the text around it.
struct MarkView: View {
    private struct Strokes: Shape {
        let draw: @Sendable (CGRect) -> CGPath
        func path(in rect: CGRect) -> Path { Path(draw(rect)) }
    }

    private let strokes: Strokes
    @ScaledMetric(relativeTo: .subheadline) private var size = 16

    init(_ state: PullState) { strokes = Strokes { Mark.path(state, in: $0) } }
    init(_ status: FileStatus) { strokes = Strokes { Mark.path(status, in: $0) } }

    var body: some View {
        let size = min(size, 28)
        strokes.stroke(style: StrokeStyle(lineWidth: Mark.stroke * size / 16, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

final class MarkImageView: UIView {
    override class var layerClass: AnyClass { CAShapeLayer.self }

    var status = FileStatus.modified { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.setNeedsLayout() }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let layer = layer as? CAShapeLayer else { return }
        layer.path = Mark.path(status, in: bounds)
        layer.fillColor = nil
        layer.strokeColor = status.color.resolvedColor(with: traitCollection).cgColor
        layer.lineWidth = Mark.stroke * bounds.width / 16
        (layer.lineCap, layer.lineJoin) = (.round, .round)
    }
}

extension PullState {
    var title: String {
        switch self {
        case .draft: "Draft"
        case .open: "Open"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }

    var color: Color {
        switch self {
        case .draft: .muted
        case .open: .added
        case .merged: Color(uiColor: Theme.merged)
        case .closed: .removed
        }
    }
}

extension FileStatus {
    var title: String {
        switch self {
        case .added: "New"
        case .removed: "Deleted"
        case .modified, .changed: "Modified"
        case .renamed: "Renamed"
        case .copied: "Copied"
        case .unchanged: "Unchanged"
        }
    }

    var color: UIColor {
        switch self {
        case .added: Theme.added
        case .removed: Theme.removed
        case .modified, .changed: Theme.modified
        case .renamed, .copied: Theme.attention
        case .unchanged: Theme.faint
        }
    }
}
