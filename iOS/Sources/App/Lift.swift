import SwiftUI
import UIKit

// Takes a row to another place of its list. The list moves it below the rows it passes and below the titles that stay
// on top, where it is lost on the way, so it is lifted above them first. It only sets out once nothing else moves it: a
// swipe has closed, a menu is out of sight.
@MainActor @Observable
final class Lift {
    // What has to be over before the row can move.
    enum Wait {
        case nothing
        // The row slides back from under the finger that swiped it.
        case swipe
        // The menu shrinks back into the row it was opened on.
        case menu
    }

    // How long a menu takes to go out of sight. The system does not tell, and it holds the row for a second more.
    static let menuTime: Duration = .milliseconds(200)
    // Longer than the list takes for any move.
    private static let time: TimeInterval = 0.7

    // Whether the row has yet to set out. It can show by then what it is about to be.
    private(set) var isWaiting = false
    @ObservationIgnored fileprivate weak var probe: UIView?
    @ObservationIgnored private var watch: Watch?
    @ObservationIgnored private var waiting: Task<Void, Never>?

    // A new change takes the place of one that still waits.
    func carry(after wait: Wait = .nothing, _ change: @escaping () -> Void) {
        waiting?.cancel()
        watch?.stop()
        watch = nil
        withAnimation { isWaiting = wait != .nothing }
        switch wait {
        case .nothing: move(change)
        case .menu:
            waiting = Task {
                guard (try? await Task.sleep(for: Self.menuTime)) != nil else { return }
                move(change, from: .menu)
            }
        case .swipe:
            guard let row = probe?.enclosing(UICollectionViewCell.self) else { return move(change) }
            watch = Watch(row) { [weak self] in
                self?.watch = nil
                self?.move(change)
            }
        }
    }

    private func move(_ change: () -> Void, from wait: Wait = .nothing) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            // Nothing travels. The list goes over into what it is next.
            let fade = CATransition()
            fade.duration = 0.2
            probe?.enclosing(UIScrollView.self)?.layer.add(fade, forKey: "fade")
            var still = Transaction()
            still.disablesAnimations = true
            return withTransaction(still) { arrive(change) }
        }
        if let row = probe?.enclosing(UICollectionViewCell.self) {
            // It holds for the way and is gone by itself, whatever the list sets in the meantime.
            let lift = CABasicAnimation(keyPath: "zPosition")
            (lift.fromValue, lift.toValue, lift.duration) = (1_000, 1_000, Self.time)
            row.layer.add(lift, forKey: "lift")
            // A menu that has just closed still shows the row by a view of its own, which it has put right above it.
            if wait == .menu, let views = row.superview?.subviews, let index = views.firstIndex(of: row) {
                for view in views[(index + 1)...].prefix(while: { !($0 is UICollectionReusableView) }) {
                    view.layer.add(lift, forKey: "lift")
                }
            }
        }
        withAnimation { arrive(change) }
    }

    private func arrive(_ change: () -> Void) {
        change()
        isWaiting = false
    }

    // Tells when a swiped row is back. The spring that closes a swipe holds on to the row long after it looks closed,
    // and throws it off the page for a moment if the list moves it before the spring has let go. Nothing ends the
    // spring sooner, and nothing else says when it is over.
    @MainActor
    private final class Watch: NSObject {
        private let row: UIView
        private let then: () -> Void
        private let start = CACurrentMediaTime()
        private var last: CGFloat
        private var hasLeft = false
        private var link: CADisplayLink?

        init(_ row: UIView, then: @escaping () -> Void) {
            (self.row, self.then) = (row, then)
            last = row.frame.minX
            super.init()
            link = CADisplayLink(target: self, selector: #selector(look))
            link?.add(to: .main, forMode: .common)
        }

        // The display link holds on to it until then.
        func stop() {
            link?.invalidate()
            link = nil
        }

        @objc private func look() {
            let time = CACurrentMediaTime() - start
            let goal = row.frame.minX
            let shown = row.layer.presentation()?.frame.minX ?? goal
            let isSteady = abs(goal - last) < 0.25
            if !isSteady { hasLeft = true }
            last = goal
            // One that was not swiped at all has nothing to wait for.
            let isBack = isSteady && abs(shown - goal) < 0.01 && (hasLeft || time > 0.15)
            guard isBack || time > 1.2 else { return }
            stop()
            then()
        }
    }
}

private struct LiftProbe: UIViewRepresentable {
    let lift: Lift

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { lift.probe = view }
}

extension View {
    // The row that a lift moves.
    func lifted(by lift: Lift) -> some View { background(LiftProbe(lift: lift)) }
}

extension UIView {
    fileprivate func enclosing<Kind: UIView>(_ kind: Kind.Type) -> Kind? {
        var view = superview
        while let next = view {
            if let found = next as? Kind { return found }
            view = next.superview
        }
        return nil
    }
}
