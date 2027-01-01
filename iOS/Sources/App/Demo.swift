#if DEBUG
    import Synchronization
    import UIKit

    // Fills the app without a network or an account, to look at every state of it. Started with `-demo <scene>`, with
    // `-demoReset YES` to begin anew and with `-demoOpen <link>` to go somewhere. Nobody and nothing in it is real.
    @MainActor
    enum Demo {
        // The app is a sign-in through an app that was not given any repository.
        enum Scene: String {
            case welcome, guest, visitor, account, app, empty, expiring, rejected, offline, slow, locked
        }

        static var link: Destination? {
            guard let text = UserDefaults.standard.string(forKey: "demoOpen") else { return nil }
            if let destination = URL(string: text).flatMap(Destination.init) { return destination }
            guard let link = try? ReviewLink(text) else { return nil }
            return link.pull.map { .pull($0, comment: nil) } ?? .project(link.project)
        }

        static func pocket() -> Pocket? {
            guard let name = UserDefaults.standard.string(forKey: "demo"), let scene = Scene(rawValue: name) else {
                return nil
            }
            setenv("BETTERGIT_OFFLINE", "1", 1)
            let suite = "demo"
            let defaults = UserDefaults(suiteName: suite)!
            let root = URL.temporaryDirectory.appending(path: "Demo", directoryHint: .isDirectory)
            if UserDefaults.standard.bool(forKey: "demoReset") {
                defaults.removePersistentDomain(forName: suite)
                UserDefaults.standard.removeObject(forKey: "welcomed")
                try? FileManager.default.removeItem(at: root)
            }
            if !defaults.bool(forKey: "isFilled") { fill(defaults, scene) }
            for person in DemoData.people + DemoData.owners { seed(person) }
            let pocket = Pocket(
                keyring: DemoKeyring(suite: suite, isLocked: scene == .locked), disk: DiskStore(root: root),
                defaults: defaults,
                watchesNetwork: false, app: UserDefaults.standard.bool(forKey: "demoDevice") ? app : nil,
                flow: flow
            ) { login, _ in
                DemoService(scene: scene, isSignedIn: login != nil, isOther: login?.token == "github_pat_other")
            }
            if scene == .offline { pocket.reach(false) }
            return pocket
        }

        nonisolated private static let app = Registration(client: "Iv23demo", slug: "better-git-demo")

        // A sign-in with a code that is entered a few seconds after it came. Offered with `-demoDevice YES`, or by an
        // app of one's own. One with an ID that ends in "off" has no codes the first time.
        nonisolated private static func flow(_ app: Registration) -> DeviceFlow {
            DeviceFlow(client: app.client, send: { try await answer($0, $1) })
        }

        nonisolated private static let refused = Mutex(false)

        nonisolated private static func answer(_ path: String, _ values: [String: String]) async throws -> Data {
            try await Task.sleep(for: .milliseconds(300))
            if path == "device/code" {
                let isOff =
                    values["client_id"]?.hasSuffix("off") == true
                    && refused.withLock { wasRefused in
                        defer { wasRefused = true }
                        return !wasRefused
                    }
                if isOff { return Data(#"{"error":"device_flow_disabled"}"#.utf8) }
                started.withLock { $0 = .now }
                return Data(
                    """
                    {"device_code":"demo","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device",
                    "expires_in":900,"interval":2}
                    """.utf8)
            }
            let isEntered = started.withLock { $0.timeIntervalSinceNow < -12 }
            return Data((isEntered ? #"{"access_token":"ghu_demo"}"# : #"{"error":"authorization_pending"}"#).utf8)
        }

        nonisolated private static let started = Mutex(Date.now)

        private static func fill(_ defaults: UserDefaults, _ scene: Scene) {
            defaults.set(true, forKey: "isFilled")
            defaults.set(Date(), forKey: "started")
            let isGuest = [.welcome, .guest, .visitor].contains(scene)
            let scope = isGuest ? Pocket.guest : "demo"
            if !isGuest {
                let login = Login(
                    name: "sam-rivera", token: scene == .app ? "ghu_demo" : "github_pat_demo", scope: scope,
                    fullName: "Sam Rivera",
                    avatar: DemoData.picture("sam-rivera"),
                    expires: Date(timeIntervalSinceNow: (scene == .expiring ? 5 : 74) * 86_400),
                    app: scene == .app ? app : nil)
                try? Login.write(login, to: DemoKeyring(suite: "demo"))
            }
            if scene != .welcome, scene != .visitor {
                let pinned = ["lumen/atlas-ios", "lumen/gateway", "harborworks/tide"]
                let visited = ["fieldnotes/markdown-kit", "sam-rivera/dotfiles"]
                defaults.set(pinned, forKey: "pinned.\(scope)")
                defaults.set(visited, forKey: "visited.\(scope)")
                let since = Date(timeIntervalSinceNow: -5 * 86_400)
                defaults.set(
                    Dictionary(uniqueKeysWithValues: (pinned + visited).map { ($0, since) }),
                    forKey: "followed.\(scope)")
            }
            defaults.set(
                ["fieldnotes/markdown-kit#88": Remark.later.rawValue, "lumen/gateway#1201": Remark.doubted.rawValue],
                forKey: "remarks.\(scope)")
            let ledger = Ledger(defaults, key: "ledger.\(scope)")
            for pull in DemoData.feed.pulls where DemoData.read.contains(pull.id.number) { ledger.markRead([pull]) }
            // Read yesterday, before the last two commits and three comments came.
            let before = Date(timeIntervalSinceNow: -26 * 3_600)
            let main = DemoData.main
            ledger.see(
                DemoData.copy(main, updated: before, head: DemoData.read482), comments: (main.commentCount ?? 0) - 3,
                asOf: before)
            let project = main.id.project
            ledger.see(project, head: DemoData.commits(project)[6].sha, now: before)
        }

        private static func seed(_ name: String) {
            let size = CGSize(width: 96, height: 96)
            let hue = CGFloat(name.unicodeScalars.reduce(7) { ($0 * 31 + Int($1.value)) % 360 }) / 360
            let image = UIGraphicsImageRenderer(size: size).image { context in
                let colors = [
                    UIColor(hue: hue, saturation: 0.5, brightness: 0.86, alpha: 1).cgColor,
                    UIColor(
                        hue: (hue + 0.09).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.6, alpha: 1
                    )
                    .cgColor,
                ]
                let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!
                context.cgContext.drawLinearGradient(
                    gradient, start: .zero, end: CGPoint(x: 96, y: 96), options: [])
                let text = NSAttributedString(
                    string: name.prefix(1).uppercased(),
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 46, weight: .semibold), .foregroundColor: UIColor.white,
                    ])
                let box = text.size()
                text.draw(at: CGPoint(x: (96 - box.width) / 2, y: (96 - box.height) / 2))
            }
            for url in [DemoData.picture(name), URL(string: "https://github.com/\(name).png?size=96")!] {
                ReviewImages.shared.seed(image, for: url)
            }
        }
    }

    private struct DemoKeyring: Keyring {
        let suite: String
        // Turns down the first two who ask.
        var isLocked = false
        private static let asked = Mutex(0)

        func read() throws -> String? {
            let count = Self.asked.withLock { count in
                count += 1
                return count
            }
            guard !isLocked || count > 2 else {
                throw ReaderError.message("Unlock this iPhone and try again.")
            }
            return UserDefaults(suiteName: suite)?.string(forKey: "login")
        }
        func write(_ value: String?) throws { UserDefaults(suiteName: suite)?.set(value, forKey: "login") }
    }

    private struct DemoService: Service {
        let scene: Demo.Scene
        let isSignedIn: Bool
        // The token of somebody else.
        let isOther: Bool

        private func wait() async throws {
            try await Task.sleep(for: .milliseconds(scene == .slow ? 4_000 : 120))
            if scene == .offline { throw ReaderError.offline }
            if scene == .rejected { throw ReaderError.rejected }
        }

        func viewer() async throws -> String { try await profile().login }

        func profile() async throws -> Profile {
            try await Task.sleep(for: .milliseconds(600))
            if isOther {
                return Profile(login: "mia-okafor", name: "Mia Okafor", avatar: DemoData.picture("mia-okafor"))
            }
            return Profile(
                login: "sam-rivera", name: "Sam Rivera", avatar: DemoData.picture("sam-rivera"),
                expires: Date(timeIntervalSinceNow: 90 * 86_400))
        }

        func inbox(_ projects: [Project], closedSince: Date) async throws -> Feed {
            try await wait()
            guard scene != .empty else {
                return Feed(requested: [], authored: [], projects: [], closedAuthored: [], closedProjects: [])
            }
            var feed = DemoData.feed
            if !isSignedIn { (feed.requested, feed.authored, feed.closedAuthored) = ([], [], []) }
            let all = listed { projects.contains($0.id.project) }
            feed.projects = all.filter { PullFilter.open.includes($0.state) }
            feed.closedProjects = all.filter { !PullFilter.open.includes($0.state) && $0.updated > closedSince }
            feed.fetched = Date()
            return feed
        }

        func repositories(page: Int) async throws -> Page<Repository> {
            try await wait()
            return Page(items: scene == .app ? [] : DemoData.repositories)
        }

        func repositories(matching text: String) async throws -> [Repository] {
            try await wait()
            return (DemoData.repositories + DemoData.others).filter { $0.matches(text) }
        }

        // GitHub tells a guest less.
        private func listed(_ isWanted: (Pull) -> Bool) -> [Pull] {
            DemoData.pulls.filter(isWanted).map { isSignedIn ? $0 : DemoData.plain($0) }
        }

        func pulls(matching text: String, in projects: [Project]) async throws -> [Pull] {
            try await wait()
            return listed { $0.matches(text, withProject: true) }
        }

        func pulls(matching text: String, only project: Project) async throws -> [Pull] {
            try await wait()
            return listed { $0.id.project == project && $0.matches(text) }
        }

        func pulls(_ project: Project, page: Int) async throws -> [Pull] {
            try await wait()
            return listed { $0.id.project == project }.sorted { $0.updated > $1.updated }
        }

        func pull(_ id: PullID) async throws -> Pull {
            try await wait()
            guard let pull = DemoData.pulls.first(where: { $0.id == id }) else { throw ReaderError.missing }
            let files = DemoData.files(id)
            return DemoData.copy(pull, body: DemoData.description, files: files)
        }

        func issue(_ id: PullID) async throws -> Edition {
            try await wait()
            guard let issue = DemoData.issue(id) else { throw ReaderError.missing }
            return issue
        }

        func files(_ id: PullID) async throws -> Batch<ChangedFile> {
            try await wait()
            return Batch(items: DemoData.files(id), warnings: [])
        }

        // They come a little after the files, as they do from GitHub.
        func comments(_ id: PullID) async throws -> Batch<ReviewComment> {
            try await wait()
            try await Task.sleep(for: .milliseconds(160))
            return Batch(items: DemoData.comments(id), warnings: [])
        }

        func blob(_ project: Project, sha: String) async throws -> Data {
            try await wait()
            return DemoData.blob(sha) ?? Data()
        }

        func headway(_ id: PullID) async throws -> Headway {
            try await wait()
            return id == DemoData.main.id ? Headway(threads: ["inline-1": true]) : Headway()
        }

        func history(
            _ project: Project, of branch: String?, path: String?, after cursor: String?
        ) async throws -> Log {
            try await wait()
            let commits = DemoData.commits(project).enumerated().filter { path == nil || $0.offset % 5 == 1 }.map(
                \.element)
            let start = cursor.flatMap { Int($0) } ?? 0
            let end = min(start + 30, commits.count)
            return Log(
                commits: Array(commits[start..<end]), next: end < commits.count ? String(end) : nil, branch: "main")
        }

        func commits(_ id: PullID) async throws -> Batch<Commit> {
            try await wait()
            return Batch(items: DemoData.series(id), warnings: [])
        }

        func commit(_ project: Project, _ sha: String) async throws -> Change {
            try await wait()
            guard let change = DemoData.change(project, sha) else { throw ReaderError.missing }
            return change
        }

        func compare(_ project: Project, _ base: String, _ head: String) async throws -> Change {
            try await wait()
            guard let change = DemoData.comparison(project, base, head) else { throw ReaderError.missing }
            return change
        }

        func tree(_ project: Project, at commit: String?) async throws -> Tree {
            try await wait()
            return DemoData.tree(project)
        }

        func branches(_ project: Project) async throws -> [String] {
            try await wait()
            return [
                "main", "mia-okafor/timeline-ruler", "noor-h/keep-the-scroll-position", "release/4.1", "release/4.2",
            ]
        }

        func code(matching text: String, in project: Project) async throws -> [Finding] {
            try await wait()
            return DemoData.findings(text)
        }

        func blame(_ path: String, in project: Project, at commit: String) async throws -> [Blame] {
            try await wait()
            return DemoData.blame(path, project)
        }

        func app(_ slug: String) async throws -> Registration {
            try await wait()
            guard slug != "nobody", let app = Registration(client: "Iv23\(slug)", slug: slug, name: slug.capitalized)
            else { throw ReaderError.missing }
            return app
        }

        func isInstalled() async throws -> Bool { false }

        func checks(_ project: Project, _ sha: String) async throws -> Batch<Check> {
            try await wait()
            // The app was not given this one.
            if scene == .app { throw ReaderError.denied }
            return Batch(items: DemoData.checks(sha), warnings: [])
        }

        func person(_ login: String) async throws -> Person {
            try await wait()
            guard let person = DemoData.person(login) else { throw ReaderError.missing }
            return person
        }

        func people(matching text: String) async throws -> [Person] {
            try await wait()
            return (DemoData.people + DemoData.owners).filter { $0.localizedCaseInsensitiveContains(text) }
                .compactMap(DemoData.person)
        }

        func work(of login: String) async throws -> Work {
            try await wait()
            return DemoData.work(login)
        }
    }
#endif
