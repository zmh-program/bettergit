import Observation
import SwiftUI

// Holds what is read, set and ready, also while its page is closed. Going back to it takes no time.
@MainActor @Observable
final class Lectern {
    let review: any Readable
    private(set) var folio: Folio?

    // The comment a link points at, until the page went there.
    var target: String?
    @ObservationIgnored private var preparation: Task<Void, Never>?
    // How many pages show it now, as the same one can be open twice on the way.
    @ObservationIgnored private var readers = 0
    @ObservationIgnored private var wasRead = false

    init(_ review: any Readable) {
        self.review = review
        follow()
    }

    private func follow() {
        let content = withObservationTracking {
            review.content
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        guard let content else { return }
        let review = review
        preparation?.cancel()
        preparation = Task { [weak self] in
            let folio = await Folio.make(content, review.project)
            guard !Task.isCancelled, let self, folio.edition != self.folio?.edition else { return }
            self.folio = folio
        }
    }

    // A page comes into view. One that is new starts where it was left, and counts as another visit.
    func enter(isNew: Bool) {
        if isNew, wasRead { review.reopen() }
        wasRead = true
        readers += 1
        review.start()
    }

    func leave() {
        readers = max(readers - 1, 0)
        if readers == 0 { review.stop() }
    }
}

extension Pocket {
    func lectern(_ id: PullID) -> Lectern { shelf.take(id) { Lectern(ReviewModel(id, in: self)) } }

    func lectern(_ source: DiffModel.Source) -> Lectern { shelf.take(source) { Lectern(DiffModel(source, in: self)) } }

    // Gets a page ready while a finger still rests on the row that leads to it. Only what is saved is read for that.
    func warm(_ route: Route) {
        switch route {
        case .pull(let id): lectern(id).review.warm()
        case .diff(let source): lectern(source).review.warm()
        case .project(let project):
            switch pane(of: project).flatMap(ProjectScreen.Side.init) ?? .pulls {
            case .pulls: shelf.take(project) { ProjectModel(project, in: self) }.warm()
            case .commits: commits(CommitsModel.Place(project: project)).warm()
            case .code: tree(project, branch: nil).warm()
            }
        case .file(let place): script(place).file.warm()
        case .history(let place): commits(place).warm()
        case .person, .word, .projects: break
        }
    }
}

// Tells when a finger comes down on a view, and leaves everything else to those who listen as well.
private struct TouchDown: UIGestureRecognizerRepresentable {
    let action: () -> Void

    final class Recognizer: UIGestureRecognizer {
        var action: () -> Void = {}

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            action()
            state = .failed
        }
    }

    func makeUIGestureRecognizer(context: Context) -> Recognizer {
        let recognizer = Recognizer()
        (recognizer.cancelsTouchesInView, recognizer.delaysTouchesEnded) = (false, false)
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: Recognizer, context: Context) { recognizer.action = action }
}

private struct Warming: ViewModifier {
    let route: Route
    @Environment(Pocket.self) private var pocket

    func body(content: Content) -> some View { content.gesture(TouchDown { pocket.warm(route) }) }
}

extension View {
    func warms(_ route: Route) -> some View { modifier(Warming(route: route)) }
}
