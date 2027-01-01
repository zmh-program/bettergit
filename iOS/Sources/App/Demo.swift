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

        static var link: ReviewLink? {
            UserDefaults.standard.string(forKey: "demoOpen").flatMap { try? ReviewLink($0) }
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
                watchesNetwork: false, flow: UserDefaults.standard.bool(forKey: "demoDevice") ? flow : nil,
                installation: DeviceFlow.installation(of: "better-git")
            ) { login, _ in
                DemoService(scene: scene, isSignedIn: login != nil, isOther: login?.token == "github_pat_other")
            }
            if scene == .offline { pocket.reach(false) }
            return pocket
        }

        // A sign-in with a code that is entered a few seconds after it came. Offered with `-demoDevice YES`.
        private static let flow = DeviceFlow(client: "demo") { path, _ in
            try await Task.sleep(for: .milliseconds(300))
            if path == "device/code" {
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
                    expires: Date(timeIntervalSinceNow: (scene == .expiring ? 5 : 74) * 86_400))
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
            let ledger = Ledger(defaults, key: "ledger.\(scope)")
            for pull in DemoData.feed.pulls where DemoData.read.contains(pull.id.number) { ledger.markRead([pull]) }
            // Read yesterday, before the last three comments were written.
            let before = Date(timeIntervalSinceNow: -26 * 3_600)
            let main = DemoData.main
            ledger.see(DemoData.copy(main, updated: before), comments: (main.commentCount ?? 0) - 3, asOf: before)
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
            guard let pull = DemoData.pulls.first(where: { $0.id == id }) else {
                throw ReaderError.message("Not found. Check the link or your access to this repository.")
            }
            let files = DemoData.files(id)
            return DemoData.copy(pull, body: DemoData.description, files: files)
        }

        func files(_ id: PullID) async throws -> Batch<ChangedFile> {
            try await wait()
            return Batch(items: DemoData.files(id), warnings: [])
        }

        func comments(_ id: PullID) async throws -> Batch<ReviewComment> {
            try await wait()
            return Batch(items: DemoData.comments(id), warnings: [])
        }

        func blob(_ project: Project, sha: String) async throws -> Data {
            try await wait()
            return Data((DemoData.sources[sha] ?? "").utf8)
        }
    }
#endif
