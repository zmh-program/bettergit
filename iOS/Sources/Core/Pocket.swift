import Foundation
import Network
import Observation

// What the screens share: the account, its service, what is saved on this phone and whether GitHub can be reached.
// What a single screen shows is kept by a model of its own.
@MainActor @Observable
final class Pocket {
    private(set) var account: Account?
    // The Keychain was read, so it is known who is asking.
    private(set) var isReady = false
    private(set) var trouble: String?
    // GitHub turned the token down. What is saved can still be read.
    private(set) var isRejected = false
    private(set) var offline = false
    // Low Data Mode is on.
    private(set) var isConstrained = false
    private(set) var reconnections = 0
    private(set) var pinned: [Project] = []
    // What was opened on this phone, the last one first.
    private(set) var visited: [Project] = []
    private(set) var ledger: Ledger
    // Another account is another session. A new token for the same one is not.
    private(set) var session = UUID()
    private(set) var renewals = 0
    // Counts how often the person was where GitHub asks what the app may read.
    private(set) var choices = 0
    // The Inbox is saved before it is read. Whoever is signed in, this is a choice for the phone.
    var downloadsInbox: Bool {
        didSet {
            defaults.set(downloadsInbox, forKey: "downloadsInbox")
            if !downloadsInbox { downloads.stop() }
        }
    }

    let disk: DiskStore
    // nil when only a token can sign in.
    let flow: DeviceFlow?
    private let installation: URL?
    @ObservationIgnored let downloads = Downloads()
    @ObservationIgnored private(set) var reading: Reading
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keyring: any Keyring
    @ObservationIgnored private let connect: @Sendable (Login?, GitHub.Renewal?) -> any Service
    @ObservationIgnored private let watchesNetwork: Bool
    @ObservationIgnored private var login: Login?
    // The Keychain has what is known here. It refuses while the phone is locked.
    @ObservationIgnored private var isStored = true
    @ObservationIgnored private var exchange: (scope: String, task: Task<String, any Error>)?
    @ObservationIgnored private var boot: Task<Void, Never>?
    // Reads what the last start left behind.
    @ObservationIgnored private var warming: Task<Void, Never>?
    @ObservationIgnored private var connection: Connection?
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var isAuthenticating = false
    @ObservationIgnored private var lists: [String: [Pull]] = [:]
    private var known: [PullID: Pull] = [:]
    private var opened: [PullID] = []
    private var addressed: Set<PullID> = []
    // Since when each project is followed.
    private var followed: [String: Date] = [:]
    private var hidden: Set<String> = []

    static let guest = "public"

    // Everything that is kept beside an account, by the name it is saved under.
    private enum Key: String, CaseIterable {
        // The only list of an earlier version. It is read once and stays where it is.
        case library
        case positions, pinned, visited, followed, ledger, filters, hidden, place

        func of(_ scope: String) -> String { "\(rawValue).\(scope)" }
    }

    init(
        keyring: any Keyring = Vault(), disk: DiskStore = DiskStore(), defaults: UserDefaults = .standard,
        watchesNetwork: Bool = true, flow: DeviceFlow? = .registered, installation: URL? = DeviceFlow.installation,
        connect: @escaping @Sendable (Login?, GitHub.Renewal?) -> any Service = {
            GitHub(token: $0?.token, expires: $0?.expires, renewal: $1)
        }
    ) {
        (self.keyring, self.disk, self.defaults) = (keyring, disk, defaults)
        (self.watchesNetwork, self.flow, self.connect) = (watchesNetwork, flow, connect)
        self.installation = installation
        downloadsInbox = defaults.object(forKey: "downloadsInbox") as? Bool ?? true
        reading = Reading(service: connect(nil, nil), disk: disk, scope: Self.guest)
        ledger = Ledger(defaults, key: Key.ledger.of(Self.guest))
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        if watchesNetwork, connection == nil {
            connection = Connection { [weak self] in self?.reach($0, isConstrained: $1) }
        }
        trouble = nil
        boot = Task {
            do {
                let login = try await Login.read(keyring)
                restore(login)
            } catch {
                // A locked Keychain must not silently send private project names as a guest.
                isStarted = false
                trouble = error.localizedDescription
            }
        }
    }

    // Nothing is asked of GitHub before it is known who is asking.
    func ready() async -> Bool {
        start()
        await boot?.value
        if !isStored, let login { keep(login) }
        return isReady
    }

    private func restore(_ login: Login?) {
        self.login = login
        account = login.map(Account.init)
        let scope = login?.scope ?? Self.guest
        reading = Reading(service: service(for: login), disk: disk, scope: scope)
        downloads.stop()
        (lists, known, opened, addressed) = ([:], [:], [], [])
        (isRejected, trouble) = (false, nil)

        func projects(_ key: Key) -> [Project]? {
            defaults.stringArray(forKey: key.of(scope))?.compactMap(Project.init)
        }
        visited = projects(.visited) ?? []
        if let pinned = projects(.pinned) {
            self.pinned = pinned
        } else {
            pinned = (projects(.library) ?? []).sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
            if !pinned.isEmpty { save(pinned, .pinned) }
        }
        followed = defaults.dictionary(forKey: Key.followed.of(scope)) as? [String: Date] ?? [:]
        follow(pinned + visited)
        hidden = Set(defaults.stringArray(forKey: Key.hidden.of(scope)) ?? [])
        let isFirst = defaults.object(forKey: Key.ledger.of(scope)) == nil
        ledger = Ledger(defaults, key: Key.ledger.of(scope))
        if isFirst { ledger.adopt(positions.mapValues(\.saved)) }
        isReady = true
        warming?.cancel()
        warming = Task { await warm() }
    }

    // Lists that were read before are at hand when their project is opened.
    private func warm() async {
        let scope = reading.scope
        let projects = pinned + visited
        for project in projects {
            let key = Reading.listKey(project)
            guard let saved = await disk.load([Pull].self, key: key, scope: scope) else { continue }
            guard !Task.isCancelled else { return }
            if lists[key] == nil { lists[key] = saved }
            meet(saved, areSaved: true)
        }
        let saved = await disk.load([Pull].self, key: Reading.openedKey, scope: scope)
        var opened = saved ?? []
        if saved == nil {
            // An earlier version kept what was read with each project.
            for project in projects { opened += await disk.recentReviews(project, scope: scope) }
            func date(_ pull: Pull) -> Date { ledger[pull.id]?.opened ?? .distantPast }
            opened.sort { date($0) > date($1) }
        }
        guard !Task.isCancelled else { return }
        meet(opened, areSaved: true)
        var seen = Set(self.opened)
        self.opened += opened.map(\.id).filter { seen.insert($0).inserted }
    }

    // MARK: Connection

    func reach(_ isOnline: Bool, isConstrained: Bool = false) {
        self.isConstrained = isConstrained
        if !isOnline || isConstrained { downloads.stop() }
        if !isOnline {
            offline = true
        } else if offline {
            offline = false
            reconnections += 1
        }
    }

    // Notes what a failure says about the connection and the token, and returns what there is to tell about it.
    func explain(_ error: any Error, hasContent: Bool) -> String? {
        if error as? ReaderError == .offline {
            offline = true
            if hasContent { return nil }
        }
        if error as? ReaderError == .rejected { isRejected = true }
        return error.localizedDescription
    }

    func answered() { if offline { offline = false } }

    // MARK: Projects

    func isPinned(_ project: Project) -> Bool { pinned.contains(project) }

    func pin(_ project: Project) {
        guard !isPinned(project) else { return }
        pinned.append(project)
        save(pinned, .pinned)
        follow([project])
    }

    func unpin(_ project: Project) {
        guard isPinned(project) else { return }
        pinned.removeAll { $0 == project }
        save(pinned, .pinned)
    }

    func movePinned(from offsets: IndexSet, to destination: Int) {
        let moved = offsets.map { pinned[$0] }
        let place = destination - offsets.count { $0 < destination }
        pinned = pinned.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        pinned.insert(contentsOf: moved, at: place)
        save(pinned, .pinned)
    }

    func visit(_ project: Project) {
        guard visited.first != project else { return }
        visited.removeAll { $0 == project }
        visited.insert(project, at: 0)
        save(visited, .visited)
        follow([project])
    }

    func forget(_ project: Project) {
        visited.removeAll { $0 == project }
        save(visited, .visited)
    }

    private func save(_ projects: [Project], _ key: Key) {
        defaults.set(projects.map(\.slug), forKey: key.of(reading.scope))
    }

    // It starts when a project is first pinned or opened here. What was there before would all be unread otherwise.
    private func follow(_ projects: [Project], from date: Date = .now) {
        let new = projects.filter { followed[$0.id] == nil }
        guard !new.isEmpty else { return }
        followed.merge(new.map { ($0.id, date) }) { old, _ in old }
        defaults.set(followed, forKey: Key.followed.of(reading.scope))
    }

    // Lists of projects do not say who may see them, so what is learned elsewhere is kept.
    func isPrivate(_ project: Project) -> Bool { hidden.contains(project.id) }

    func learn(_ repositories: [Repository]) {
        var next = hidden
        for repository in repositories {
            if repository.isPrivate { next.insert(repository.id) } else { next.remove(repository.id) }
        }
        guard next != hidden else { return }
        hidden = next
        defaults.set(next.sorted(), forKey: Key.hidden.of(reading.scope))
    }

    func filter(of project: Project) -> PullFilter {
        let saved = defaults.dictionary(forKey: Key.filters.of(reading.scope)) as? [String: String]
        return saved?[project.id].flatMap(PullFilter.init) ?? .all
    }

    func setFilter(_ filter: PullFilter, of project: Project) {
        let key = Key.filters.of(reading.scope)
        var saved = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        saved[project.id] = filter == .all ? nil : filter.rawValue
        defaults.set(saved, forKey: key)
    }

    // MARK: Pull requests

    // The last list of a project, so coming back to it takes no time.
    func list(_ key: String) -> [Pull]? { lists[key] }

    func keep(_ pulls: [Pull], as key: String, areSaved: Bool = false) {
        lists[key] = pulls
        meet(pulls, areSaved: areSaved)
    }

    // What any list told about a pull request, for the moment before it has loaded.
    func pull(_ id: PullID) -> Pull? { known[id] }

    // How a list shows one of its own. Each source leaves something out, and all lists are to say the same.
    func current(_ pull: Pull) -> Pull { known[pull.id] ?? pull }

    var knownPulls: [Pull] { Array(known.values) }

    // What was saved is behind what GitHub said since then.
    func meet(_ pulls: [Pull], areSaved: Bool = false) {
        var next = known
        for pull in pulls {
            let old = next[pull.id]
            next[pull.id] = areSaved ? old?.joined(with: pull) ?? pull : pull.joined(with: old)
        }
        if next != known { known = next }
    }

    func meet(_ feed: Feed, isSaved: Bool = false) {
        meet(feed.pulls, areSaved: isSaved)
        addressed = feed.addressed
    }

    // What was opened on this phone, the last one first.
    var recentPulls: [Pull] { opened.compactMap { known[$0] } }

    func noteOpened(_ pull: Pull) {
        let before = recentPulls
        meet([pull])
        opened = [pull.id] + opened.filter { $0 != pull.id }.prefix(99)
        guard recentPulls != before else { return }
        Task { [session, warming] in
            // A start inside a reader gets here before the earlier ones were read. Saving without them would lose them.
            await warming?.value
            guard session == self.session else { return }
            try? await disk.save(recentPulls, key: Reading.openedKey, scope: reading.scope)
        }
    }

    // One that was opened is read until it changes. Any other asks for attention when it is meant for the person, or
    // when it changed since its project is followed.
    func isUnread(_ pull: Pull) -> Bool {
        if let isRead = ledger.isRead(pull) { return !isRead }
        return addressed.contains(pull.id) || followed[pull.id.project.id].map { pull.updated > $0 } ?? false
    }

    // What was open, for the next start. The system forgets what it keeps for a scene when the app ends in front.
    var place: Data? {
        get { defaults.data(forKey: Key.place.of(reading.scope)) }
        set { defaults.set(newValue, forKey: Key.place.of(reading.scope)) }
    }

    struct Position: Codable {
        let revision: String
        let file: String
        let line: Int?
        let saved: Date
    }

    private var positions: [String: Position] {
        guard let data = defaults.data(forKey: Key.positions.of(reading.scope)) else { return [:] }
        return (try? JSONDecoder().decode([String: Position].self, from: data)) ?? [:]
    }

    func position(in id: PullID) -> Position? { positions[id.id] }

    func remember(_ pull: Pull, file: String, line: Int?) {
        var saved = positions
        saved[pull.id.id] = Position(revision: pull.revision, file: file, line: line, saved: Date())
        if saved.count > 100, let oldest = saved.min(by: { $0.value.saved < $1.value.saved }) {
            saved.removeValue(forKey: oldest.key)
        }
        defaults.set(try? JSONEncoder().encode(saved), forKey: Key.positions.of(reading.scope))
    }

    // MARK: Saved content

    func savedBytes() async -> Int { await disk.usage(scope: reading.scope) }

    // What is read and done, the projects and the reading positions stay.
    func clearSaved() async throws {
        downloads.stop()
        // Nothing that is still being read or saved brings it back.
        warming?.cancel()
        (lists, opened) = ([:], [])
        try await disk.clear(scope: reading.scope)
    }

    // MARK: Account

    // Whatever else was copied is not sent anywhere.
    func signIn(token: String, replacing isWanted: (Profile) async -> Bool = { _ in true }) async throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.wholeMatch(of: /[A-Za-z0-9_.\-]{4,}/) != nil else {
            throw ReaderError.message("This isn’t a GitHub token. Copy the token again and paste it here.")
        }
        try await signIn(Login(name: "", token: token, scope: ""), isWanted)
    }

    func signIn(
        _ grant: DeviceFlow.Grant, replacing isWanted: (Profile) async -> Bool = { _ in true }
    ) async throws {
        var draft = Login(name: "", token: "", scope: "")
        draft.take(grant)
        try await signIn(draft, isWanted)
    }

    // Someone else takes the place of everything that is saved, which is only done when it is wanted.
    private func signIn(_ draft: Login, _ isWanted: (Profile) async -> Bool) async throws {
        try await change {
            let profile = try await connect(draft, nil).profile()
            // The same person keeps what is saved, whichever token they come with.
            let isSame = login?.name.lowercased() == profile.login.lowercased()
            if login != nil, !isSame { guard await isWanted(profile) else { throw CancellationError() } }
            return Login(
                name: profile.login, token: draft.token,
                scope: isSame ? login?.scope ?? UUID().uuidString : UUID().uuidString, fullName: profile.name,
                avatar: profile.avatar, expires: draft.expires ?? profile.expires, refresh: draft.refresh,
                refreshExpires: draft.refreshExpires)
        }
    }

    func signOut() async throws { try await change { nil } }

    // Where the person chooses the repositories that this sign-in reads. A token was told when it was made.
    var choicePage: URL? { account?.isInstalled == true ? installation : nil }

    func noteChoice() { choices += 1 }

    // An account of an earlier version has no picture, and how long its token lasts is not known.
    func completeAccount() async {
        guard await ready(), let old = login, old.avatar == nil,
            let profile = try? await reading.service.profile(), var next = login, next == old, !isAuthenticating,
            profile.login.lowercased() == old.name.lowercased()
        else { return }
        (next.fullName, next.avatar, next.expires) = (profile.name, profile.avatar, old.expires ?? profile.expires)
        if next != old { keep(next) }
    }

    private func keep(_ next: Login) {
        login = next
        account = Account(next)
        isStored = (try? Login.write(next, to: keyring)) != nil
    }

    private func service(for login: Login?) -> any Service {
        guard let login, login.refresh != nil else { return connect(login, nil) }
        return connect(login) { [weak self] used in
            guard let self else { throw CancellationError() }
            return try await renew(used, of: login.scope)
        }
    }

    // What a new token is exchanged for works once, so whoever finds the old one used up shares one exchange. It goes on
    // when nobody waits for it any more, as GitHub may have taken its price already.
    private func renew(_ used: String, of scope: String) async throws -> String {
        guard let login, login.scope == scope else { throw CancellationError() }
        guard login.token == used else { return login.token }
        if let exchange, exchange.scope == scope { return try await exchange.task.value }
        guard let flow, let refresh = login.refresh else { throw ReaderError.rejected }
        let task = Task {
            defer { if exchange?.scope == scope { exchange = nil } }
            let grant = try await flow.renewed(refresh)
            guard var next = self.login, next.scope == scope else { throw CancellationError() }
            // The same person signed in anew in the meantime.
            guard next.token == used else { return next.token }
            next.take(grant)
            keep(next)
            reading = Reading(service: service(for: next), disk: disk, scope: scope)
            isRejected = false
            return next.token
        }
        exchange = (scope, task)
        return try await task.value
    }

    private func change(_ make: () async throws -> Login?) async throws {
        guard !isAuthenticating else { throw ReaderError.message("Account change already in progress.") }
        isAuthenticating = true
        defer { isAuthenticating = false }
        // What the Keychain holds is only replaced once it was read.
        guard await ready() else { throw ReaderError.message(trouble ?? "Unlock this iPhone and try again.") }
        let next = try await make()
        try Task.checkCancellation()
        // Without a wait before the new account is in place, or an exchange could put the old one back.
        try Login.write(next, to: keyring)
        isStored = true
        let old = reading.scope
        if let next, next.scope == old {
            login = next
            account = Account(next)
            reading = Reading(service: service(for: next), disk: disk, scope: old)
            isRejected = false
            renewals += 1
            return
        }
        // What a guest gathered comes along. What belongs to an account stays with it.
        if old == Self.guest, let next {
            for key in Key.allCases where key != .library {
                if let value = defaults.object(forKey: key.of(old)) {
                    defaults.set(value, forKey: key.of(next.scope))
                }
            }
            try? await disk.copy(from: old, to: next.scope)
        }
        session = UUID()
        restore(next)
        guard old != Self.guest else { return }
        for key in Key.allCases { defaults.removeObject(forKey: key.of(old)) }
        try await disk.retire(scope: old)
    }
}

extension Pull {
    // How much of a pull request its source told. A search leaves out the branches, and a plain list the lines.
    private var detail: Int { head.isEmpty ? 0 : additions == nil ? 1 : 2 }

    // Every source leaves something out that another one told.
    fileprivate func joined(with known: Pull?) -> Pull {
        guard let known else { return self }
        guard updated != known.updated else {
            var pull = detail < known.detail ? known : self
            pull.checks = checks ?? known.checks
            pull.decision = decision ?? known.decision
            pull.commentCount = commentCount ?? known.commentCount
            return pull
        }
        // What was said may have changed it, so that number is only kept with what it was counted for.
        var (pull, old) = updated > known.updated ? (self, known) : (known, self)
        if pull.head == old.head {
            pull.checks = pull.checks ?? old.checks
            pull.decision = pull.decision ?? old.decision
        }
        if pull.revision == old.revision, pull.additions == nil {
            (pull.additions, pull.deletions, pull.fileCount) = (old.additions, old.deletions, old.fileCount)
        }
        return pull
    }
}

private final class Connection {
    private let monitor = NWPathMonitor()

    init(_ update: @escaping @MainActor @Sendable (Bool, Bool) -> Void) {
        monitor.pathUpdateHandler = { path in
            let (isOnline, isConstrained) = (path.status == .satisfied, path.isConstrained)
            Task { @MainActor in update(isOnline, isConstrained) }
        }
        monitor.start(queue: DispatchQueue(label: "bettergit.connection"))
    }

    deinit { monitor.cancel() }
}
