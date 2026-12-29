import BetterGitCore
import Foundation
import Observation

@MainActor @Observable
final class Page: Identifiable {
    enum Update {
        case blocks
        case block(Block)
        case threads
    }

    enum Phase: Equatable {
        case waiting, ready
        case failed(String)
    }

    let subject: Subject
    let cover: Block?
    private(set) var phase = Phase.waiting
    private(set) var changes: [Change] = []
    private(set) var blocks: [Block] = []
    private(set) var warning: String?
    private(set) var discussion: Discussion?
    private(set) var discussionFailure: String?
    private(set) var strays = 0
    private(set) var toggled: Set<String> = []

    @ObservationIgnored var onUpdate: ((Update) -> Void)?
    @ObservationIgnored var focus = 0
    @ObservationIgnored private let backend: any Backend
    @ObservationIgnored private var bands: [Part: Block] = [:]
    private(set) var set: ChangeSet?
    @ObservationIgnored private var opener: Task<Void, Never>?
    @ObservationIgnored private var loader: Task<Void, Never>?
    @ObservationIgnored private var refresher: Task<Void, Never>?
    @ObservationIgnored private var talk: Task<Void, Never>?
    @ObservationIgnored private var census: Task<Void, Never>?
    @ObservationIgnored private var watcher: Watcher?
    @ObservationIgnored private var developers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var students: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var paths: Set<String> = []
    // How many files are worked on at once to tell what their changes mean, and how long their lines wait for it.
    private static let desks = 4
    private static let patience = Duration.milliseconds(150)
    // What images and pages may take up before they are only read as they come into sight.
    private static let allowance = 64 * 1024 * 1024
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var isStale = false
    @ObservationIgnored private var talks = true
    @ObservationIgnored private var isTalking = false

    init(_ subject: Subject, backend: any Backend) {
        self.subject = subject
        self.backend = backend
        if case .file = subject.kind {
            cover = nil
        } else {
            cover = Block(path: "", owner: subject.id, content: .cover)
        }
    }

    static func open(_ subject: Subject, backend: any Backend) async throws -> Page {
        let page = Page(subject, backend: backend)
        try await page.open()
        return page
    }

    var threads: [ReviewThread] { discussion?.threads ?? [] }

    func files(_ sieve: Sieve) -> [Block] { blocks.filter { sieve.admits($0, in: subject.repo) } }

    // The files as they are read: every part after the code opens with its title.
    func flow(_ sieve: Sieve) -> [Block] {
        var flow: [Block] = []
        var last = Part.code
        for block in files(sieve) {
            if block.part != last {
                last = block.part
                flow.append(band(of: last))
            }
            flow.append(block)
        }
        return flow
    }

    func band(of part: Part) -> Block {
        if let band = bands[part] { return band }
        let band = Block(band: part, owner: subject.id)
        bands[part] = band
        return band
    }

    func isOpen(_ thread: ReviewThread) -> Bool { thread.resolved == toggled.contains(thread.id) }
    func toggle(_ thread: ReviewThread) { toggled.formSymmetricDifference([thread.id]) }

    func open() async throws {
        guard phase != .ready else { return }
        do {
            try await prepare()
            phase = .ready
        } catch {
            dismiss()
            if !Task.isCancelled, !(error is CancellationError) { phase = .failed(error.localizedDescription) }
            throw error
        }
    }

    // A part of a stack keeps to its own code. The discussion belongs to the pull request as a whole.
    func resume(talks: Bool = true) {
        guard !isActive else { return }
        isActive = true
        self.talks = talks
        if phase == .ready { proceed() } else if phase == .waiting { begin() }
    }

    func suspend() {
        isActive = false
        for task in [opener, loader, refresher, talk, census] { task?.cancel() }
        (opener, loader, refresher, talk, census, watcher) = (nil, nil, nil, nil, nil, nil)
        isTalking = false
        onUpdate = nil
        for task in developers.values { task.cancel() }
        developers = [:]
        dismiss()
        for block in blocks {
            if case .loading = block.content { block.isRequested = false }
            if block.isDeveloping { (block.isDeveloping, block.isRequested) = (false, false) }
        }
        guard weight > Self.allowance / 4 else { return }
        for block in blocks where block.preview?.isHeavy == true { block.show(nil) }
    }

    private var weight: Int { blocks.reduce(0) { $0 + ($1.preview?.bytes ?? 0) } }

    // Reads how a file looks once it is about to be seen, when that was left out before.
    func develop(_ block: Block) {
        guard isActive, block.isRendered, block.preview == nil, !block.isDeveloping else { return }
        if case .loading = block.content { return }
        block.isDeveloping = true
        block.isRequested = true
        developers[block.id] = Task {
            let preview = await preview(of: block)
            guard !Task.isCancelled else { return }
            developers[block.id] = nil
            block.isDeveloping = false
            block.show(preview)
            onUpdate?(.block(block))
        }
    }

    // Works out what a change means while its lines are read, so that both can come up together.
    @discardableResult private func study(_ block: Block) -> Task<Void, Never>? {
        if let student = students[block.id] { return student }
        guard !block.isStudied, students.count < Self.desks, let set, let change = block.change else { return nil }
        block.isStudied = true
        let student = Task { [backend] in
            var report = block.report
            // When the answer fails to come, the last one is still the best there is.
            do { report = try await backend.semantics(set, change) } catch {}
            guard !Task.isCancelled else { return }
            students[block.id] = nil
            receive(report, for: block)
            studyOn()
        }
        students[block.id] = student
        return student
    }

    // Goes on with the files nearest to what is being read.
    private func studyOn() {
        while isActive, students.count < Self.desks, let block = nearest({ $0.isRequested && !$0.isStudied }) {
            guard study(block) != nil else { return }
        }
    }

    private func receive(_ report: SemanticReport?, for block: Block) {
        // Without anything to say about it, a file is read as it is written.
        let report = report?.items.isEmpty == false ? report : nil
        let reached = Set(report?.items.flatMap { $0.related.map(\.path) } ?? [])
        // A file that is still being read comes up with it.
        guard block.receive(report, touched: reached.intersection(paths)), !block.isPending else { return }
        onUpdate?(.block(block))
    }

    // Lets go of what nobody waits for any more. It is asked for again when the page is.
    private func dismiss() {
        for (id, student) in students {
            student.cancel()
            blocks.first { $0.id == id }?.restudy()
        }
        students = [:]
    }

    private func preview(of block: Block) async -> Preview? {
        if case .file(let path, let ref) = subject.kind {
            return await Self.preview(path, ref: ref, content: block.content, repo: subject.repo, backend: backend)
        }
        guard let set, let change = block.change else { return nil }
        return await Self.preview(change, in: set, content: block.content, repo: subject.repo, backend: backend)
    }

    func settled() async {
        await opener?.value
        await loader?.value
    }

    // Asks again for what a missing connection held back, unless it is being asked for already.
    func recover() {
        if case .failed(let failure) = phase, Trouble(failure).isOffline { return retry() }
        if let failure = discussionFailure, Trouble(failure).isOffline, !isTalking { retryDiscussion() }
    }

    func retry() {
        guard case .failed = phase else { return }
        phase = .waiting
        if isActive { begin() }
    }

    func refresh() {
        switch phase {
        case .waiting: return
        case .failed: retry()
        case .ready:
            invalidate()
            if subject.pull != nil, talks { retryDiscussion() }
        }
    }

    func invalidate() {
        guard phase == .ready else { return }
        isStale = true
        guard refresher == nil else { return }
        refresher = Task {
            while isStale, !Task.isCancelled {
                isStale = false
                await reload()
            }
            if !Task.isCancelled { refresher = nil }
        }
    }

    func retryDiscussion() {
        talk?.cancel()
        isTalking = true
        talk = Task {
            await refreshDiscussion()
            if !Task.isCancelled { isTalking = false }
        }
    }

    private func begin() {
        guard opener == nil else { return }
        opener = Task {
            try? await open()
            guard !Task.isCancelled else { return }
            opener = nil
            onUpdate?(.blocks)
            if phase == .ready { proceed() }
        }
    }

    private func proceed() {
        loadRemaining()
        studyOn()
        if subject.pull != nil, talks { retryDiscussion() }
        if subject.commits.count > 1, census == nil { census = Task { await countStrays() } }
        if !subject.isImmutable { invalidate() }
        if case .worktree(let tree, nil) = subject.kind {
            watcher = Watcher(tree.path) { [weak self] in self?.invalidate() }
        }
    }

    private func prepare() async throws {
        if case .file(let path, let ref) = subject.kind {
            let content = try await Self.content(path, ref: ref, repo: subject.repo, backend: backend)
            let block = Block(path: path, owner: subject.id, content: content)
            block.show(await Self.preview(path, ref: ref, content: content, repo: subject.repo, backend: backend))
            try Task.checkCancellation()
            blocks = [block]
            return
        }
        guard let comparison = subject.comparison else { return }
        async let set = backend.changes(subject.repo, comparison)
        if let pr = subject.pull { discussion = await backend.cachedDiscussion(pr) }
        apply(try await set)
        attachThreads()
        var lines = 0
        let first = blocks.prefix(8).prefix { block in
            defer { lines += block.expected }
            return lines < 160
        }
        await withTaskGroup(of: Void.self) { group in
            for block in first {
                // How an image or a page looks can take a while. The page does not wait for it.
                if let set = self.set, block.change?.binary == true {
                    place(block, in: set)
                    block.show(.note("Binary file"))
                    continue
                }
                block.isRequested = true
                group.addTask { await self.load(block) }
            }
        }
        try Task.checkCancellation()
    }

    private func apply(_ set: ChangeSet) {
        self.set = set
        warning = set.warning
        let known = Dictionary(blocks.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let hasCode = set.changes.contains { Part($0.categories) == .code }
        blocks = Self.sorted(set.changes).map { change in
            guard let block = known[change.path] else {
                return Block(change, owner: subject.id, isAfterCode: hasCode)
            }
            block.update(change)
            return block
        }
        if changes != set.changes { changes = set.changes }
        paths = Set(set.changes.map(\.path))
    }

    // The code comes first, then the other parts in the order they ask for attention. Within a part every folder
    // appears once, files before subfolders, and files at the root, mostly configuration, come last.
    private static func sorted(_ changes: [Change]) -> [Change] {
        let keyed = changes.map { change in
            let folder = (change.path as NSString).deletingLastPathComponent
            return (
                key: (Part(change.categories).rawValue, folder.isEmpty ? 1 : 0, folder, change.path), change: change
            )
        }
        return keyed.sorted { $0.key < $1.key }.map(\.change)
    }

    private func loadRemaining() {
        guard loader == nil else { return }
        loader = Task {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<5 { group.addTask { await self.drain() } }
            }
            if !Task.isCancelled { loader = nil }
        }
    }

    private func drain() async {
        while !Task.isCancelled, let block = next() {
            await load(block)
            guard !Task.isCancelled else { return }
            onUpdate?(.block(block))
        }
    }

    private func next() -> Block? {
        let block = nearest { !$0.isRequested && !$0.isDeveloping }
        block?.isRequested = true
        return block
    }

    private func nearest(_ isDue: (Block) -> Bool) -> Block? {
        var best: (block: Block, distance: Int)?
        for (index, block) in blocks.enumerated() where isDue(block) {
            let distance = index >= focus ? index - focus : 2 * (focus - index)
            if distance < best?.distance ?? .max { best = (block, distance) }
        }
        return best?.block
    }

    private func load(_ block: Block) async {
        guard let set, let change = block.change else { return }
        block.isDeveloping = true
        let student = study(block)
        let content = await Self.content(change, in: set, backend: backend)
        var preview: Preview?
        if !block.isCollapsed, block.preview != nil || weight < Self.allowance {
            preview = await Self.preview(change, in: set, content: content, repo: subject.repo, backend: backend)
        }
        if let student { await Patience.wait(for: student, atMost: Self.patience) }
        // Leaving the page has already given the block back, and it may be read again by now.
        guard !Task.isCancelled else { return }
        block.isDeveloping = false
        place(block, in: set)
        block.show(content, preview)
    }

    // Notes where the content of a block comes from: the two sides that were compared, and in a worktree the moment
    // the file was saved.
    private func place(_ block: Block, in set: ChangeSet) {
        block.stamp = stamp(block.path)
        block.origin = "\(set.base) \(set.head) \(block.stamp?.timeIntervalSince1970 ?? 0)"
    }

    // Asks for the whole file as context, so unchanged lines expand instantly and highlighting starts from line one.
    private static func content(_ change: Change, in set: ChangeSet, backend: any Backend) async -> Block.Content {
        if change.binary { return .note("Binary file") }
        do {
            var document = try await backend.diff(set, change, context: 10_000)
            if document.truncated { document = try await backend.diff(set, change, context: 5) }
            let diff = await Diff.read(patch: document.text, path: change.path, isTruncated: document.truncated)
            guard diff.lines.isEmpty else { return .ready(diff) }
            return .note(
                change.kind == .renamed
                    ? "Renamed without changes"
                    : change.additions + change.deletions == 0 ? "No text changes" : "Nothing to show")
        } catch {
            return .note(error.localizedDescription)
        }
    }

    private static func preview(
        _ change: Change, in set: ChangeSet, content: Block.Content, repo: Repository, backend: any Backend
    ) async -> Preview? {
        guard let kind = PreviewKind.detect(change.path) else { return nil }
        let diff: Diff? = if case .ready(let diff) = content { diff } else { nil }
        guard diff != nil || change.binary else { return nil }
        let hasOld = ![.added, .untracked].contains(change.kind)
        let hasNew = change.kind != .deleted
        let left: Preview.Load? = hasOld ? { @Sendable in try await backend.preview(set, change, side: .left) } : nil
        let right: Preview.Load? = hasNew ? { @Sendable in try await backend.preview(set, change, side: .right) } : nil
        guard kind == .markdown else { return await Preview.read(kind, old: left, new: right) }
        var sides = (hasOld ? diff?.source(.left) : nil, hasNew ? diff?.source(.right) : nil)
        if diff?.isWhole != true || [sides.0, sides.1].contains(where: { $0.map(Preview.isPointer) ?? false }) {
            do {
                async let old = left?().text
                async let new = right?().text
                sides = try await (old, new)
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        let changes = Dictionary(set.changes.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return await Preview.markdown(old: sides.0, new: sides.1, path: change.path, oldPath: change.oldPath) {
            path, side in
            // A picture that is not part of the change is the same on both sides.
            if let other = changes[path] { return try? await backend.preview(set, other, side: side) }
            return try? await backend.preview(repo, ref: set.base, path: path)
        }
    }

    private static func preview(
        _ path: String, ref: String, content: Block.Content, repo: Repository, backend: any Backend
    ) async -> Preview? {
        guard let kind = PreviewKind.detect(path) else { return nil }
        guard kind == .markdown else {
            return await Preview.read(kind, old: nil) { try await backend.preview(repo, ref: ref, path: path) }
        }
        var source: String?
        if case .ready(let diff) = content, diff.isWhole { source = diff.source(.right) }
        if source.map(Preview.isPointer) ?? true {
            do {
                source = try await backend.preview(repo, ref: ref, path: path).text
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        guard let source else { return .failed("This document could not be read.") }
        return await Preview.markdown(old: nil, new: source, path: path, oldPath: nil) { path, _ in
            try? await backend.preview(repo, ref: ref, path: path)
        }
    }

    // Words that Git takes for bytes, or keeps elsewhere, are read the way the preview reads them.
    private static func content(_ path: String, ref: String, repo: Repository, backend: any Backend) async throws
        -> Block.Content
    {
        let document = try await backend.file(repo, ref: ref, path: path)
        var text = document.binary ? nil : document.text
        if let kind = PreviewKind.detect(path), kind == .markdown || kind == .svg, text.map(Preview.isPointer) ?? true,
            let found = try? await backend.preview(repo, ref: ref, path: path).text
        {
            text = found
        }
        guard let text else { return .note("Binary file") }
        let diff = await Diff.read(file: text, path: path, isTruncated: document.truncated)
        return diff.lines.isEmpty ? .note("Empty file") : .ready(diff)
    }

    private func reload() async {
        if case .file(let path, let ref) = subject.kind {
            guard let content = try? await Self.content(path, ref: ref, repo: subject.repo, backend: backend) else {
                return
            }
            guard !Task.isCancelled, let block = blocks.first else { return }
            if case .ready(let fresh) = content, let shown = block.diff,
                fresh.lines.map(\.text) == shown.lines.map(\.text)
            {
                return
            }
            let preview = await Self.preview(path, ref: ref, content: content, repo: subject.repo, backend: backend)
            guard !Task.isCancelled else { return }
            block.show(content, preview)
            onUpdate?(.block(block))
            return
        }
        guard let comparison = subject.comparison, let shown = set,
            let fresh = try? await backend.changes(subject.repo, comparison), !Task.isCancelled
        else { return }
        let isMoved = fresh.base != shown.base || fresh.head != shown.head
        let known = Dictionary(blocks.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let stale = fresh.changes.filter { change in
            guard let block = known[change.path], block.isRequested else { return false }
            return isMoved || block.change != change || block.stamp != stamp(change.path)
        }
        guard isMoved || !stale.isEmpty || fresh.changes != shown.changes else { return }
        let seen = Set(stale.filter { known[$0.path]?.preview != nil }.map(\.path))
        let contents = await withTaskGroup(of: (String, Block.Content, Preview?).self) { [backend, subject] group in
            for change in stale {
                group.addTask {
                    let content = await Self.content(change, in: fresh, backend: backend)
                    guard seen.contains(change.path) else { return (change.path, content, nil) }
                    let preview = await Self.preview(
                        change, in: fresh, content: content, repo: subject.repo, backend: backend)
                    return (change.path, content, preview)
                }
            }
            var result: [String: (Block.Content, Preview?)] = [:]
            for await (path, content, preview) in group { result[path] = (content, preview) }
            return result
        }
        guard !Task.isCancelled else { return }
        apply(fresh)
        for block in blocks {
            guard let (content, preview) = contents[block.path] else { continue }
            place(block, in: fresh)
            block.show(content, preview)
        }
        // What was said about the lines stands until it is known whether it still holds. That can hang on other files.
        for block in blocks
        where contents[block.path] != nil || students[block.id] != nil || block.report?.kind.reachesOthers == true {
            students.removeValue(forKey: block.id)?.cancel()
            block.restudy()
        }
        onUpdate?(.blocks)
        loadRemaining()
        studyOn()
    }

    private func stamp(_ path: String) -> Date? {
        guard case .worktree(_, nil) = subject.kind else { return nil }
        let url = subject.repo.location(of: path, in: subject)
        return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func refreshDiscussion() async {
        guard let pr = subject.pull else { return }
        do {
            let fresh = try await backend.discussion(pr)
            guard !Task.isCancelled else { return }
            discussionFailure = nil
            let isChanged = fresh.threads != discussion?.threads
            discussion = fresh
            if isChanged {
                attachThreads()
                onUpdate?(.threads)
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            discussionFailure = error.localizedDescription
        }
    }

    // Review comments point at lines of the whole pull request, which a single commit does not have.
    private func attachThreads() {
        guard let scope = subject.scope else { return }
        let isPartial: Bool
        switch scope {
        case .all: isPartial = false
        case .since: isPartial = true
        case .commit, .span: return
        }
        let threads = Dictionary(grouping: discussion?.threads ?? [], by: \.path)
        for block in blocks { block.attach((threads[block.path] ?? []).filter { !isPartial || $0.side == .right }) }
    }

    // History with merges can place other commits between two neighbours of the list.
    private func countStrays() async {
        let chosen = subject.commits
        guard let first = chosen.first, let last = chosen.last,
            let range = try? await backend.commits(
                subject.repo, ref: "\(first.sha)^..\(last.sha)", skip: 0, limit: chosen.count + 200, search: ""),
            !Task.isCancelled
        else { return }
        let known = Set(chosen.map(\.sha))
        let count = range.filter { !known.contains($0.sha) }.count
        if count != strays { strays = count }
    }
}

// Waits for some work, but no longer than it is worth. The work goes on by itself.
@MainActor private final class Patience {
    private var continuation: CheckedContinuation<Void, Never>?

    static func wait(for work: Task<Void, Never>, atMost time: Duration) async {
        let patience = Patience()
        await withCheckedContinuation { continuation in
            patience.continuation = continuation
            Task {
                await work.value
                patience.end()
            }
            Task {
                try? await Task.sleep(for: time)
                patience.end()
            }
        }
    }

    private func end() {
        continuation?.resume()
        continuation = nil
    }
}
