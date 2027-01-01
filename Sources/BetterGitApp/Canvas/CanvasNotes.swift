import AppKit
import BetterGitCore

// What Agent wrote about the code: how a note is gone to, how two of them lead to each other, and how they fold.
extension Canvas {
    // Where the other end of a connection is from here.
    enum Reach: Hashable { case above, below, hidden }

    // Code that is gone to comes to stand a little under the header of its file, with what leads up to it in sight.
    private static let lead: CGFloat = 56

    // MARK: Going to a note

    func follow(_ segment: ReviewSegment, in id: String) {
        guard let index = blocks.firstIndex(where: { $0.id == id }) else { return }
        let block = blocks[index]
        clearReviewLocation()
        endSelectionDrag()
        block.foldAnnotation(segment, folded: false)
        block.isHeld = true
        block.isCollapsed = false
        if block.isRendered { block.turn() }
        relayout(keeping: position())
        pendingSegment = (id, segment)
        resolveSegment()
        // Until its lines are there, or when they are not the ones it is about, the file is what there is to see.
        if reviewLocation == nil { scroll(toY: tops[index]) }
    }

    func resolveSegment() {
        guard let (id, segment) = pendingSegment,
            let index = blocks.firstIndex(where: { $0.id == id })
        else { return }
        let block = blocks[index]
        guard !block.isPending else { return }
        pendingSegment = nil
        guard var target = block.diff?.location(of: segment) else { return }
        target.note = NoteID(block: id, place: segment.place)
        block.uncover(target.first..<(target.last + 1))
        relayout(keeping: position())
        reviewLocation = target
        needsDisplay = true
        func start() -> CGFloat { (top(of: target, in: index) ?? tops[index]) - Metrics.header - Self.lead }
        // The eye can follow a short way. A long one would only rush past.
        let isNear = abs(start() - visible.minY) < visible.height
        scroll(toY: start(), isAnimated: isNear)
        guard !isGliding else { return }
        // The notes around it have their true height once they are near.
        arrange()
        scroll(toY: start())
    }

    private func top(of location: ReviewLocation, in index: Int) -> CGFloat? {
        guard let diff = blocks[index].diff, let layout = blocks[index].layout(metrics),
            let row = layout.row(of: location.first)
        else { return nil }
        let start = location.ranges[location.first]?.lowerBound ?? 0
        let wrap = pieces(diff, location.first).lastIndex { $0.start <= start } ?? 0
        return tops[index] + Metrics.header + layout.top(of: row) + CGFloat(wrap) * metrics.lineHeight
    }

    // Opens a file at the first thing that is said about it.
    func openNotes(of id: String) {
        guard let block = blocks.first(where: { $0.id == id }), let first = block.notes.first else {
            return open(block: id)
        }
        follow(first, in: id)
    }

    // Goes on from the note that was gone to last, or else from what is being read.
    func stepNote(_ direction: Int) {
        var stops: [(index: Int, note: ReviewSegment, y: CGFloat)] = []
        for (index, block) in blocks.enumerated() where notes[block.id] != nil {
            // A file that was viewed and folded away is done with.
            if block.isCollapsed, viewed?.contains(block) == true { continue }
            for note in block.notes {
                let location = block.isCollapsed ? nil : block.diff?.location(of: note)
                stops.append((index, note, location.flatMap { top(of: $0, in: index) } ?? tops[index]))
            }
        }
        let next: Int?
        if let current = currentNote,
            let index = stops.firstIndex(where: {
                blocks[$0.index].id == current.block && $0.note.place == current.place
            })
        {
            next = index + direction
        } else {
            let line = destination + Metrics.header + Self.lead
            next = direction > 0 ? stops.firstIndex { $0.y > line + 1 } : stops.lastIndex { $0.y < line - 1 }
        }
        guard let next, let stop = stops[safe: next] else { return }
        follow(stop.note, in: blocks[stop.index].id)
    }

    // The note that was gone to last, until the reader has moved on from its code.
    private var currentNote: NoteID? {
        if let (block, segment) = pendingSegment { return NoteID(block: block, place: segment.place) }
        guard let location = reviewLocation, let note = location.note,
            let index = blocks.firstIndex(where: { $0.id == note.block }), !blocks[index].isCollapsed,
            let y = top(of: location, in: index), y >= destination, y < destination + visible.height
        else { return nil }
        return note
    }

    // MARK: Connections

    // Nothing when the other end is not there, or not yet.
    func reach(from segment: ReviewSegment, in index: Int) -> Reach? {
        guard let link = segment.related, let other = target(of: link, from: blocks[index]) else { return nil }
        guard let place = blocks.firstIndex(where: { $0.id == other.block }) else { return .hidden }
        guard place == index else { return place > index ? .below : .above }
        func line(_ place: ReviewSegment.Place) -> Int? {
            blocks[index].annotations.first { $0.segment.place == place }?.location.first
        }
        guard let from = line(segment.place), let to = line(link.place) else { return nil }
        return to > from ? .below : .above
    }

    private func target(of link: ReviewLink, from block: Block) -> (block: String, segment: ReviewSegment)? {
        let id = "\(block.owner)\n\(link.path)"
        return notes[id]?.segments.first { $0.place == link.place }.map { (id, $0) }
    }

    func follow(linkOf segment: ReviewSegment, in block: Block) {
        guard let link = segment.related, let target = target(of: link, from: block) else { return }
        follow(target.segment, in: target.block)
    }

    // From a note to what it is connected to. That note leads back, so the same key does as well.
    func followLink() {
        func open(_ index: Int, _ note: ReviewSegment) -> Bool {
            guard let reach = reach(from: note, in: index), reach != .hidden else { return false }
            follow(linkOf: note, in: blocks[index])
            return true
        }
        if let current = currentNote, let index = blocks.firstIndex(where: { $0.id == current.block }),
            let note = blocks[index].notes.first(where: { $0.place == current.place }), open(index, note)
        {
            return
        }
        for (index, note) in notesInSight where open(index, note) { return }
    }

    private var notesInSight: [(index: Int, note: ReviewSegment)] {
        let area = NSRect(
            x: 0, y: visible.minY + Metrics.header, width: metrics.width,
            height: max(visible.height - Metrics.header, 0))
        var found: [(index: Int, note: ReviewSegment)] = []
        for index in blocks(in: area) where !blocks[index].isCollapsed {
            let origin = tops[index] + Metrics.header
            let near = slots(of: blocks[index], from: max(area.minY - origin, 0), to: area.maxY - origin)
            for case .annotation(let item) in near.slots.map(\.item) {
                found.append((index, blocks[index].annotations[item].segment))
            }
        }
        return found
    }

    // MARK: Folding all of them

    // The note stays under the pointer, so the same click undoes it.
    func foldNotes(_ isFolded: Bool, around note: ReviewSegment, in block: Block) {
        guard let index = blocks.firstIndex(where: { $0 === block }), let layout = block.layout(metrics),
            let line = block.annotations.first(where: { $0.segment.place == note.place })?.location.last,
            let row = layout.row(of: line)
        else { return foldNotes(isFolded, keeping: position()) }
        let y = tops[index] + Metrics.header + layout.top(of: row)
        foldNotes(isFolded, keeping: Position(block: block.id, line: line, offset: visible.minY - y))
    }

    // Folds all notes, and opens them when all of them are folded.
    func toggleNotes() {
        let isFolding = blocks.contains { block in block.notes.contains { !block.isFolded($0) } }
        foldNotes(isFolding, keeping: position())
    }
}
