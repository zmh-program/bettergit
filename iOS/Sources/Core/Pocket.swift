import Foundation
import Network
import Observation

@MainActor @Observable
final class Pocket {
    private(set) var projects: [Project] = []
    private(set) var selected: Project?
    private(set) var pulls: [Pull] = []
    private(set) var canLoadMore = false
    private(set) var isLoadingList = false
    private(set) var listError: String?
    private(set) var account: String?
    private(set) var offline = false

    private(set) var active: PullID?
    private(set) var preview: Pull?
    private(set) var review: Review?
    private(set) var isLoadingReview = false
    private(set) var reviewError: String?
    private(set) var focusPath: String?
    private(set) var focusLine: Int?

    private let defaults: UserDefaults
    private let disk: DiskStore
    @ObservationIgnored private var reader: Reading
    @ObservationIgnored private var boot: Task<Void, Never>?
    @ObservationIgnored private var listJob: Task<Void, Never>?
    @ObservationIgnored private var reviewJob: Task<Void, Never>?
    @ObservationIgnored private var listStamp = UUID()
    @ObservationIgnored private var reviewStamp = UUID()
    @ObservationIgnored private var status: Connection?
    @ObservationIgnored private var pending: ReviewLink?
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var authenticating = false
    @ObservationIgnored private var page = 1
    @ObservationIgnored private var lastEdition: Edition?
    private let injected: Bool

    private var collectionKey: String { "library." + reader.scope }
    private var positionKey: String { "positions." + reader.scope }

    init(service: (any Service)? = nil, disk: DiskStore = DiskStore(), defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.disk = disk
        injected = service != nil
        reader = Reading(service: service ?? GitHub(), disk: disk, scope: "public")
    }

    func start() {
        guard !started else { return }
        started = true
        if injected {
            restore()
            return
        }
        status = Connection { [weak self] online in
            guard let self else { return }
            if !online {
                self.offline = true
            } else if self.offline {
                self.offline = false
                if self.ready {
                    self.beginList()
                    if let id = self.active { self.beginReview(id) }
                }
            }
        }
        boot = Task {
            do {
                if let credentials = try await Login.read() {
                    reader = Reading(service: GitHub(token: credentials.token), disk: disk, scope: credentials.scope)
                    account = credentials.name
                }
                restore()
            } catch {
                // A locked Keychain must not silently send private project names as a guest.
                started = false
                listError = error.localizedDescription
            }
        }
    }

    private func restore() {
        ready = true
        projects = (defaults.stringArray(forKey: collectionKey) ?? []).compactMap(Project.init)
        selected = projects.first
        if let pending {
            self.pending = nil
            navigate(pending)
        } else {
            beginList()
        }
    }

    func open(_ input: String) throws {
        let link = try ReviewLink(input)
        guard ready else {
            pending = link
            start()
            return
        }
        navigate(link)
    }

    private func navigate(_ link: ReviewLink) {
        let project = projects.first { $0.id == link.project.id } ?? link.project
        if selected != project || link.pull == nil || listJob == nil { select(project) }
        if let requested = link.pull {
            let id = PullID(project: project, number: requested.number)
            beginReview(id, seed: pulls.first { $0.id == id })
        }
    }

    func select(_ project: Project) {
        closeReview()
        projects.removeAll { $0.id == project.id }
        projects.insert(project, at: 0)
        defaults.set(projects.map(\.slug), forKey: collectionKey)
        if selected != project { pulls = [] }
        selected = project
        beginList()
    }

    func remove(_ project: Project) {
        projects.removeAll { $0.id == project.id }
        defaults.set(projects.map(\.slug), forKey: collectionKey)
        if selected?.id == project.id {
            closeReview()
            selected = projects.first
            pulls = []
            beginList()
        }
    }

    func refreshList() async {
        if !started { start() }
        if !ready { await boot?.value }
        guard ready else { return }
        beginList()
        await listJob?.value
    }

    func loadMore() {
        guard canLoadMore && !isLoadingList else { return }
        beginList(next: page + 1)
    }

    private func beginList(next: Int = 1) {
        listJob?.cancel()
        listStamp = UUID()
        listError = nil
        if next == 1 {
            page = 1
            canLoadMore = false
        }
        guard let selected else {
            isLoadingList = false
            return
        }
        isLoadingList = true
        listJob = Task { [reader, listStamp] in
            defer { if listStamp == self.listStamp { isLoadingList = false } }
            let key = Reading.listKey(selected)
            do {
                async let request = reader.service.pulls(selected, page: next)
                if next == 1 && pulls.isEmpty,
                    let saved = await disk.load([Pull].self, key: key, scope: reader.scope),
                    listStamp == self.listStamp
                {
                    pulls = saved
                }
                let values = try await request
                try Task.checkCancellation()
                guard listStamp == self.listStamp else { return }
                offline = false
                var seen = Set<PullID>()
                pulls = ((next == 1 ? [] : pulls) + values).filter { seen.insert($0.id).inserted }
                page = next
                canLoadMore = values.count == 30
                try await disk.save(pulls, key: key, scope: reader.scope)
            } catch {
                guard listStamp == self.listStamp, !Task.isCancelled else { return }
                if error as? ReaderError == .offline {
                    let readable = await disk.recentReviews(selected, scope: reader.scope)
                    guard listStamp == self.listStamp, !Task.isCancelled else { return }
                    var seen = Set<PullID>()
                    pulls = (readable + pulls).filter { seen.insert($0.id).inserted }
                    canLoadMore = false
                }
                listError = message(error, hasContent: !pulls.isEmpty)
            }
        }
    }

    func show(_ pull: Pull) {
        if selected != pull.id.project { select(pull.id.project) }
        beginReview(pull.id, seed: pull)
    }

    func closeReview() {
        reviewJob?.cancel()
        reviewStamp = UUID()
        active = nil
        preview = nil
        review = nil
        lastEdition = nil
        focusPath = nil
        focusLine = nil
        isLoadingReview = false
        reviewError = nil
    }

    func refreshReview() async {
        guard let active else { return }
        beginReview(active, force: true)
        await reviewJob?.value
    }

    private func beginReview(_ id: PullID, seed: Pull? = nil, force: Bool = false) {
        if active != id {
            closeReview()
            active = id
            preview = seed
        }
        reviewJob?.cancel()
        reviewStamp = UUID()
        reviewError = nil
        isLoadingReview = true
        reviewJob = Task { [reviewStamp, reader] in
            defer { if self.reviewStamp == reviewStamp { isLoadingReview = false } }
            do {
                async let first = reader.service.pull(id)
                if review == nil, let edition = await reader.cached(id) {
                    let result = try await reader.render(edition)
                    guard reviewStamp == self.reviewStamp else { return }
                    present(result, edition: edition)
                }
                let metadata = try await first
                try Task.checkCancellation()
                guard reviewStamp == self.reviewStamp else { return }
                if review == nil { preview = metadata }
                if !force, lastEdition?.matches(metadata) == true {
                    offline = false
                    return
                }
                let next = try await reader.fetch(id, previous: lastEdition, metadata: metadata) { [self] early in
                    await self.displayEarly(early, stamp: reviewStamp)
                }
                try Task.checkCancellation()
                let result = try await reader.render(next)
                guard reviewStamp == self.reviewStamp else { return }
                offline = false
                present(result, edition: next)
                try await disk.saveReview(next, scope: reader.scope)
            } catch {
                guard reviewStamp == self.reviewStamp, !Task.isCancelled else { return }
                reviewError = message(error, hasContent: review != nil)
            }
        }
    }

    private func displayEarly(_ result: Review, stamp: UUID) {
        guard reviewStamp == stamp, !Task.isCancelled else { return }
        // Only the completed edition is eligible for offline storage.
        present(result, edition: nil)
    }

    private func present(_ result: Review, edition: Edition?) {
        if review?.pull.revision != result.pull.revision {
            let saved = positions[result.pull.id.id]
            let matches = saved?.revision == result.pull.revision
            focusPath = matches ? saved?.file : nil
            focusLine = matches ? saved?.line : nil
        }
        preview = result.pull
        lastEdition = edition
        review = result
    }

    private func message(_ error: Error, hasContent: Bool) -> String? {
        if error as? ReaderError == .offline {
            offline = true
            if hasContent { return nil }
        }
        return error.localizedDescription
    }

    func source(_ file: ChangedFile) async throws -> SourceFile {
        guard let active, let current = review?.files.first(where: { $0.file.path.utf8.elementsEqual(file.path.utf8) }),
            current.file.sha == file.sha
        else { throw ReaderError.changed }
        let revision = review?.pull.revision
        let session = reader.scope
        let result = try await reader.source(active.project, file: file)
        guard active == self.active, revision == review?.pull.revision, reader.scope == session else {
            throw CancellationError()
        }
        return result
    }

    private struct Position: Codable {
        let revision: String
        let file: String
        let line: Int?
        let saved: Date
    }

    private var positions: [String: Position] {
        guard let data = defaults.data(forKey: positionKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Position].self, from: data)) ?? [:]
    }

    func remember(file: String, line: Int?) {
        guard let pull = review?.pull else { return }
        var saved = positions
        saved[pull.id.id] = Position(revision: pull.revision, file: file, line: line, saved: Date())
        if saved.count > 100, let oldest = saved.min(by: { $0.value.saved < $1.value.saved }) {
            saved.removeValue(forKey: oldest.key)
        }
        defaults.set(try? JSONEncoder().encode(saved), forKey: positionKey)
    }

    func saveToken(_ token: String) async throws {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw ReaderError.message("Enter a GitHub token.") }
        try await switchAccount(value)
    }

    func signOut() async throws { try await switchAccount(nil) }

    private func switchAccount(_ token: String?) async throws {
        guard !authenticating else { throw ReaderError.message("Account change already in progress.") }
        authenticating = true
        defer { authenticating = false }
        await boot?.value
        let api = GitHub(token: token)
        let login: Login?
        if let token {
            login = Login(name: try await api.viewer(), token: token, scope: UUID().uuidString)
        } else {
            login = nil
        }
        try Task.checkCancellation()
        try await Login.persist(login)
        let old = reader.scope
        closeReview()
        listJob?.cancel()
        listStamp = UUID()
        listJob = nil
        pulls = []
        if old != "public" {
            defaults.removeObject(forKey: collectionKey)
            defaults.removeObject(forKey: positionKey)
        }
        account = login?.name
        reader = Reading(service: api, disk: disk, scope: login?.scope ?? "public")
        started = true
        restore()
        if old != "public" { try await disk.retire(scope: old) }
    }
}

private struct Login: Codable, Sendable {
    let name: String
    let token: String
    let scope: String

    static func read() async throws -> Self? {
        guard let raw = try Vault().read() else { return nil }
        return try JSONDecoder().decode(Self.self, from: Data(raw.utf8))
    }

    static func persist(_ credentials: Self?) async throws {
        let value = try credentials.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        try Vault().write(value)
    }
}

private final class Connection {
    private let monitor = NWPathMonitor()
    init(_ update: @escaping @MainActor @Sendable (Bool) -> Void) {
        monitor.pathUpdateHandler = { path in
            Task { @MainActor in update(path.status == .satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "bettergit.connection"))
    }
    deinit { monitor.cancel() }
}
