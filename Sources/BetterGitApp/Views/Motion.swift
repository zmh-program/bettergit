import AppKit
import SwiftUI

// A value that moves to its target as if held by a damped spring. It can be sent somewhere else at any moment and
// carries its speed along, so nothing jumps when a movement is interrupted.
struct Spring {
    var value: CGFloat
    var velocity: CGFloat = 0
    var target: CGFloat
    // How long the movement takes to feel done, in seconds.
    var response = 0.28
    // 1 settles without passing the target. Less passes it a little, for something that was thrown.
    var damping = 1.0
    // How close to the target counts as there. Smaller for a value that runs from 0 to 1 than for points.
    var tolerance = 0.05

    var isSettled: Bool { value == target && velocity == 0 }

    // The exact position after the time passed, whatever the size of the step.
    mutating func advance(by time: Double) {
        guard !isSettled, time > 0 else { return }
        let rate = 2 * Double.pi / response
        let away = Double(value - target)
        let speed = Double(velocity)
        let position: Double
        let moving: Double
        if damping >= 1 {
            let slope = speed + rate * away
            let decay = exp(-rate * time)
            position = (away + slope * time) * decay
            moving = (slope - rate * (away + slope * time)) * decay
        } else {
            let swing = rate * (1 - damping * damping).squareRoot()
            let slope = (speed + damping * rate * away) / swing
            let decay = exp(-damping * rate * time)
            let (cosine, sine) = (cos(swing * time), sin(swing * time))
            position = decay * (away * cosine + slope * sine)
            moving =
                decay
                * ((slope * swing - damping * rate * away) * cosine - (away * swing + damping * rate * slope) * sine)
        }
        if abs(position) < tolerance, abs(moving) < tolerance * 40 {
            (value, velocity) = (target, 0)
        } else {
            (value, velocity) = (target + CGFloat(position), CGFloat(moving))
        }
    }
}

// Calls back once for every frame of the display a view is on, with the time since the frame before.
@MainActor
final class Ticker: NSObject {
    private weak var view: NSView?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private let step: (Double) -> Bool

    // The step says whether there is more to come. The ticking stops when there is not.
    init(_ view: NSView, step: @escaping (Double) -> Bool) {
        self.view = view
        self.step = step
    }

    func start() {
        guard link == nil, let view else { return }
        let link = view.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        (self.link, last) = (link, 0)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let time = last == 0 ? link.targetTimestamp - link.timestamp : link.targetTimestamp - last
        last = link.targetTimestamp
        if !step(min(max(time, 0), 1.0 / 20)) { stop() }
    }
}

enum Motion {
    static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // Panes and anything else that changes place without having been thrown. It can be turned around half way.
    static var glide: Animation? { isReduced ? nil : .spring(response: 0.3, dampingFraction: 1) }
    // Something small that follows a choice: the mark of the chosen tab.
    static var snap: Animation? { isReduced ? nil : .spring(response: 0.22, dampingFraction: 1) }
    // Light that comes and goes: a highlight, a hint.
    static let fade = Animation.easeOut(duration: 0.14)

    // How little of a glide is left when it counts as having arrived. A press that stops it sooner is the catch and
    // nothing else, as what passed under the pointer was not aimed at.
    static let arrival: CGFloat = 8

    // Past the end of where something can go, the hand is followed less and less.
    static func resisted(_ excess: CGFloat, within limit: CGFloat = 48) -> CGFloat {
        excess * limit * 0.55 / (limit + 0.55 * abs(excess))
    }
}
