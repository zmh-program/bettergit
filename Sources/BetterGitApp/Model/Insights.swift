import BetterGitCore
import Foundation
import Observation

struct Topic: Hashable {
    let action: InsightRequest.Action
    let language: InsightLanguage
    let subject: String
}

struct Question {
    let topic: Topic
    let request: InsightRequest
    var guide: Topic?
    var warmRevision: WarmRevision?

    // Only the words go out.
    static func translation(of text: String, into language: InsightLanguage, in repo: Repository) -> Question? {
        guard language != .original, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Question(
            topic: Topic(action: .translate, language: language, subject: repo.path + "\n" + text),
            request: InsightRequest(.translate, language: language, repository: repo.path, text: text))
    }
}

struct Passage {
    let page: Page
    let path: String
    let text: String?
    let title: String
    let place: NSRect
}

enum Tier: Int, CaseIterable {
    case focus = 1
    case normal, routine

    init(_ note: Insight.Note) { self = Tier(rawValue: note.tier) ?? .normal }

    var tag: String {
        switch self {
        case .focus: "Focus"
        case .normal: "Normal"
        case .routine: "Routine"
        }
    }

    var heading: String {
        switch self {
        case .focus: "Read first"
        case .normal: "Then"
        case .routine: "Routine"
        }
    }
}

@MainActor enum Guide {
    struct Section: Identifiable {
        let tier: Tier
        let notes: [Insight.Note]
        var id: Int { tier.rawValue }
    }

    static func notes(of insight: Insight, in page: Page) -> [Insight.Note] {
        let paths = Set(page.blocks.map(\.path))
        return insight.notes.filter { paths.contains($0.path) && Tier(rawValue: $0.tier) != nil }
    }

    static func sections(of insight: Insight, in page: Page) -> [Section] {
        let notes = notes(of: insight, in: page)
        return Tier.allCases.compactMap { tier in
            let ranked = notes.filter { Tier($0) == tier }
            return ranked.isEmpty ? nil : Section(tier: tier, notes: ranked)
        }
    }
}

extension Page {
    private var committed: ChangeSet? {
        switch subject.kind {
        case .worktree(_, nil), .file, .saved: nil
        default: set
        }
    }

    private func topic(_ action: InsightRequest.Action, _ language: InsightLanguage, _ rest: String = "") -> Topic {
        Topic(
            action: action, language: language,
            subject: [
                subject.repo.path, subject.id, subject.title, subject.pull?.body, subject.pull?.state,
                subject.pull?.base, subject.pull?.head, set?.base, set?.head, rest,
            ].map { $0 ?? "" }.joined(separator: "\0"))
    }

    func descriptionQuestion(in language: InsightLanguage) -> Question? {
        guard var question = Question.translation(of: subject.prose, into: language, in: subject.repo) else {
            return nil
        }
        if case .pull(_, .all) = subject.kind {
            question.guide = guide(in: language)?.topic
        }
        return question
    }

    func guide(in language: InsightLanguage) -> Question? {
        guard let committed else { return nil }
        var question = Question(
            topic: topic(.review, language),
            request: InsightRequest(
                .review, language: language, repository: subject.repo.path, title: subject.title, pull: subject.pull,
                changes: committed))
        if case .pull(let pull, .all) = subject.kind, pull.slug == subject.repo.slug {
            question.warmRevision = WarmRevision(pull, language)
        }
        return question
    }

    // Selected code goes as text. A whole file goes as its path in the committed change.
    func explanation(of path: String, text: String? = nil, in language: InsightLanguage) -> Question? {
        if let text {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Question(
                topic: topic(.explain, language, "\(path)\n\(text)"),
                request: InsightRequest(
                    .explain, language: language, repository: subject.repo.path, title: subject.title,
                    pull: subject.pull, path: path, text: text))
        }
        guard let committed else { return nil }
        return Question(
            topic: topic(.explain, language, path),
            request: InsightRequest(
                .explain, language: language, repository: subject.repo.path, title: subject.title, pull: subject.pull,
                changes: committed, path: path))
    }
}

@MainActor @Observable final class Insights {
    private var profile = AgentProfile()
    @ObservationIgnored private var epoch = UUID()
    @ObservationIgnored private var generation = [Topic: UUID]()
    @ObservationIgnored private var saved = [Topic: Insight]()
    @ObservationIgnored private var externalTopics = [String: Set<Topic>]()
    @ObservationIgnored private var changed = Set<Topic>()
    private var answers: [Topic: Insight] = [:]
    private var running: [Topic: Date] = [:]
    private var failures: [Topic: String] = [:]
    private var originals: Set<Topic> = []
    private var settled: Set<Topic> = []
    @ObservationIgnored private var tasks: [Topic: Task<Void, Never>] = [:]
    @ObservationIgnored private var recalled: Set<Topic> = []
    @ObservationIgnored private var waitingForWarm = [WarmRevision: Set<Topic>]()
    @ObservationIgnored private let backend: any Backend

    init(backend: any Backend) { self.backend = backend }

    func configure(_ profile: AgentProfile) {
        guard self.profile != profile else { return }
        self.profile = profile
        epoch = UUID()
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        generation.removeAll()
        saved.removeAll()
        externalTopics.removeAll()
        changed.removeAll()
        answers.removeAll()
        running.removeAll()
        failures.removeAll()
        settled.removeAll()
        recalled.removeAll()
        originals.removeAll()
        waitingForWarm.removeAll()
    }

    private func selected(_ question: Question) -> InsightRequest {
        var request = question.request
        request.profile = profile
        return request
    }

    private func lookup(_ request: InsightRequest) async -> Insight? {
        if let reader = backend as? Reader { return await reader.visibleInsight(request) }
        return await backend.cachedInsight(request)
    }

    func answer(to topic: Topic) -> Insight? { answers[topic] }
    func since(_ topic: Topic) -> Date? { running[topic] }
    func isRunning(_ topic: Topic) -> Bool { running[topic] != nil }
    func failure(of topic: Topic) -> String? { failures[topic] }

    func isUnasked(_ topic: Topic) -> Bool {
        settled.contains(topic) && answers[topic] == nil && running[topic] == nil && failures[topic] == nil
    }

    // A client may publish while another project is on screen. Keep only topic
    // identifiers here so the corresponding large change sets can be released.
    func invalidateExternal(_ id: String) {
        if let topics = externalTopics[id] { changed.formUnion(topics) }
    }

    // Safe to call while a view is drawn: nothing observed changes before the cache has answered.
    func recall(_ question: Question) {
        let topic = question.topic
        let request = selected(question)
        if changed.remove(topic) != nil {
            Task { await readWarmSnapshot(question) }
            return
        }
        guard recalled.insert(topic).inserted else { return }
        if let id = request.notificationID { externalTopics[id, default: []].insert(topic) }
        guard answers[topic] == nil else { return }
        if profile == AgentProfile(), let revision = question.warmRevision {
            waitingForWarm[revision, default: []].insert(topic)
        }
        Task { [epoch] in
            let hit = await lookup(request)
            guard epoch == self.epoch else { return }
            if let hit, answers[topic] == nil, !isRunning(topic) {
                answers[topic] = hit
                if let revision = question.warmRevision { waitingForWarm[revision]?.remove(topic) }
            }
            settled.insert(topic)
        }
    }

    func deliver(_ answer: Insight, for revision: WarmRevision) {
        for topic in waitingForWarm.removeValue(forKey: revision) ?? [] where !isRunning(topic) && answers[topic] == nil
        {
            answers[topic] = answer
            settled.insert(topic)
            failures[topic] = nil
        }
    }

    func readWarmSnapshot(_ question: Question) async {
        let topic = question.topic
        changed.remove(topic)
        let token = epoch
        guard !isRunning(topic), let result = await lookup(selected(question)), !isRunning(topic), token == epoch else {
            return
        }
        if answers[topic] != result { answers[topic] = result }
        settled.insert(topic)
        failures[topic] = nil
    }

    func ask(_ question: Question, again: Bool = false) {
        let topic = question.topic
        guard running[topic] == nil else { return }
        if recalled.insert(topic).inserted, let key = question.request.notificationID {
            externalTopics[key, default: []].insert(topic)
        }
        settled.insert(topic)
        running[topic] = .now
        failures[topic] = nil
        let request = selected(question)
        let id = UUID()
        generation[topic] = id
        saved[topic] = answers[topic]
        let receive: @Sendable (Insight) async -> Void = { [weak self] update in
            await self?.preview(update, for: topic, id: id)
        }
        tasks[topic] = Task {
            do {
                let insight = try await ToolReview.$progress.withValue(receive) {
                    try await backend.insight(request, refresh: again)
                }
                guard !Task.isCancelled, generation[topic] == id else { return }
                answers[topic] = insight
            } catch {
                guard !Task.isCancelled, generation[topic] == id else { return }
                answers[topic] = saved[topic]
                failures[topic] = error is CancellationError ? nil : error.localizedDescription
            }
            saved[topic] = nil
            generation[topic] = nil
            running[topic] = nil
            tasks[topic] = nil
        }
    }

    private func preview(_ result: Insight, for topic: Topic, id: UUID) {
        guard generation[topic] == id else { return }
        var snapshot = result
        if let previous = saved[topic] {
            snapshot = Insight(
                summary: result.summary.isEmpty ? previous.summary : result.summary,
                translation: result.translation ?? previous.translation, notes: result.notes,
                sampledFiles: result.sampledFiles, totalFiles: result.totalFiles, partial: result.partial)
            snapshot.agent = result.agent
        }
        answers[topic] = snapshot
    }

    func stopOtherLanguages(keeping language: InsightLanguage) {
        for topic in running.keys where topic.language != language { stop(topic) }
    }

    func stop(_ topic: Topic) {
        guard generation.removeValue(forKey: topic) != nil else { return }
        answers[topic] = saved.removeValue(forKey: topic)
        tasks.removeValue(forKey: topic)?.cancel()
        running[topic] = nil
    }

    private func words(_ question: Question) -> String? {
        question.guide.flatMap { answers[$0]?.translation } ?? answers[question.topic]?.summary
    }

    func shown(_ question: Question) -> String? {
        guard !originals.contains(question.topic), let words = words(question), !words.isEmpty
        else { return nil }
        return words
    }

    func toggle(_ question: Question) {
        let topic = question.topic
        if words(question) == nil {
            originals.remove(topic)
            ask(question)
        } else if originals.remove(topic) == nil {
            originals.insert(topic)
        }
    }

    func notes(in book: Book, language: InsightLanguage) -> [String: Insight.Note] {
        var notes: [String: Insight.Note] = [:]
        for page in book.chapters {
            guard let topic = page.guide(in: language)?.topic, let insight = answers[topic] else { continue }
            for note in Guide.notes(of: insight, in: page) { notes["\(page.subject.id)\n\(note.path)"] = note }
        }
        return notes
    }
}
