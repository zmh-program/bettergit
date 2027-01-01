import Foundation
import Synchronization
import Testing

@testable import PocketCore

// Answers in the given order, on a clock that only goes on while somebody sleeps.
private final class Script: Sendable {
    struct State {
        var now = Date(timeIntervalSince1970: 1_000_000)
        var answers: [Result<String, ReaderError>]
        var pauses: [TimeInterval] = []
        var asked: [(path: String, values: [String: String])] = []
    }

    static let device =
        #"{"device_code":"d1","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#
    static let pending = #"{"error":"authorization_pending","error_description":"Wait"}"#

    let state: Mutex<State>

    init(_ answers: [Result<String, ReaderError>]) { state = Mutex(State(answers: answers)) }

    convenience init(_ answers: String...) { self.init(answers.map { .success($0) }) }

    var pauses: [TimeInterval] { state.withLock { $0.pauses } }
    var asked: [(path: String, values: [String: String])] { state.withLock { $0.asked } }

    var flow: DeviceFlow {
        DeviceFlow(client: "Iv1.app") { [self] path, values in
            let answer = state.withLock { state in
                state.asked.append((path, values))
                return state.answers.isEmpty ? .success(Self.pending) : state.answers.removeFirst()
            }
            return Data(try answer.get().utf8)
        } now: { [self] in
            state.withLock { $0.now }
        } sleep: { [self] time in
            try Task.checkCancellation()
            state.withLock { state in
                state.pauses.append(time)
                state.now += time
            }
        }
    }

    // What came of a code that is worth the given time.
    func outcome(_ lifetime: TimeInterval = 900) async -> Result<DeviceFlow.Grant, any Error> {
        let code = DeviceFlow.Code(
            user: "WDJB-MJHT", device: "d1", page: URL(string: "https://github.com/login/device")!,
            expires: state.withLock { $0.now + lifetime }, interval: 5)
        do { return .success(try await flow.grant(for: code)) } catch { return .failure(error) }
    }
}

@Suite struct DeviceFlowTests {
    @Test func aCodeIsAskedForWithNothingButTheApp() async throws {
        let script = Script(Script.device)
        let code = try await script.flow.code()
        #expect(code.user == "WDJB-MJHT" && code.device == "d1" && code.interval == 5)
        #expect(code.page.absoluteString == "https://github.com/login/device")
        #expect(code.expires == Date(timeIntervalSince1970: 1_000_900))
        #expect(script.asked.map(\.path) == ["device/code"] && script.asked[0].values == ["client_id": "Iv1.app"])
    }

    @Test func itAsksUntilTheCodeWasEntered() async throws {
        let script = Script(
            Script.pending, Script.pending, #"{"error":"slow_down","interval":12}"#, Script.pending,
            #"{"error":"slow_down"}"#,
            #"{"access_token":"ghu_a","token_type":"bearer","scope":"","expires_in":28800,"refresh_token":"ghr_a","refresh_token_expires_in":15897600}"#
        )
        let grant = try await script.outcome().get()
        #expect(script.pauses == [5, 5, 5, 12, 12, 17])
        let now = Date(timeIntervalSince1970: 1_000_056)
        #expect(
            grant
                == DeviceFlow.Grant(
                    token: "ghu_a", expires: now + 28_800, refresh: "ghr_a", refreshExpires: now + 15_897_600))
        #expect(
            script.asked.allSatisfy {
                $0.path == "oauth/access_token"
                    && $0.values == [
                        "client_id": "Iv1.app", "device_code": "d1",
                        "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                    ]
            })
    }

    @Test func aTokenThatNeverRunsOutComesAlone() async throws {
        let grant = try await Script(#"{"access_token":"ghu_a","token_type":"bearer","scope":""}"#).outcome().get()
        #expect(grant == DeviceFlow.Grant(token: "ghu_a"))
    }

    @Test func aLostConnectionDoesNotEndIt() async throws {
        let script = Script([
            .failure(.offline), .failure(.message("HTTP 502")), .success("<html>"), .success(Script.pending),
            .success(#"{"access_token":"ghu_a"}"#),
        ])
        #expect(try await script.outcome().get().token == "ghu_a")
        #expect(script.pauses == [5, 10, 20, 40, 5])
    }

    @Test func aCodeEndsByTheClockOrByGitHub() async {
        let script = Script()
        await #expect(throws: DeviceFlow.Failure.expired) { try await script.outcome(12).get() }
        #expect(script.pauses == [5, 5, 5] && script.asked.count == 2)
        for (error, failure) in [
            ("expired_token", DeviceFlow.Failure.expired), ("access_denied", .denied),
            ("device_flow_disabled", .unavailable), ("incorrect_client_credentials", .unavailable),
        ] {
            let script = Script(Script.pending, #"{"error":"\#(error)"}"#)
            await #expect(throws: failure) { try await script.outcome().get() }
            #expect(script.asked.count == 2)
        }
    }

    @Test func aPageElsewhereIsNotOpened() async {
        for answer in [
            Script.device.replacing("https://github.com", with: "https://github.com.example.org"),
            Script.device.replacing("https:", with: "http:"), #"{"error":"unsupported"}"#, "{}",
        ] {
            await #expect(throws: DeviceFlow.Failure.unavailable) { try await Script(answer).flow.code() }
        }
    }

    @Test func whatIsWrongWithAnAppIsTold() async {
        await #expect(throws: DeviceFlow.Failure.disabled) {
            try await Script(#"{"error":"device_flow_disabled"}"#).flow.code()
        }
        // GitHub has no page for an app that it doesn't know.
        await #expect(throws: DeviceFlow.Failure.unknown) { try await Script([.failure(.missing)]).flow.code() }
        await #expect(throws: ReaderError.offline) { try await Script([.failure(.offline)]).flow.code() }
    }

    @Test func nobodyIsAskedAfterThePageWasLeft() async {
        let script = Script()
        let job = Task {
            try? await Task.sleep(for: .seconds(9))
            return await script.outcome()
        }
        job.cancel()
        let outcome = await job.value
        #expect(throws: CancellationError.self) { try outcome.get() }
        #expect(script.asked.isEmpty)
    }

    // MARK: How it is asked

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return URLSession(configuration: configuration)
    }()

    @Test func signingInGoesToGitHubWithoutAToken() async throws {
        let data = try await GitHub.authorize(
            "oauth/access_token", ["grant_type": "urn:a-b_c:d", "client_id": "a&b"], session: Self.session)
        #expect(String(decoding: data, as: UTF8.self) == "client_id=a%26b&grant_type=urn%3Aa-b_c%3Ad")
        await #expect(throws: ReaderError.self) {
            try await GitHub.authorize("elsewhere", [:], session: Self.session)
        }
    }

    // GitHub turns these down with a failure, and only what comes with that says what to do.
    @Test func whyAnAppIsTurnedDownIsRead() async {
        func flow(_ client: String) -> DeviceFlow {
            DeviceFlow(client: client) { try await GitHub.authorize($0, $1, session: Self.session) }
        }
        await #expect(throws: DeviceFlow.Failure.disabled) { try await flow("Iv1.off").code() }
        await #expect(throws: DeviceFlow.Failure.unknown) { try await flow("Iv1.gone").code() }
        await #expect(throws: ReaderError.rejected) { try await flow("Iv1.gone").renewed("ghr_a") }
    }

    @Test func aTokenThatRanOutIsExchangedAndNeverSent() async throws {
        let asked = Mutex<[String]>([])
        func client(_ token: String, expires: TimeInterval?, next: String = "good") -> GitHub {
            GitHub(
                token: token, expires: expires.map { Date(timeIntervalSinceNow: $0) }, session: Self.session,
                offline: false
            ) { used in
                asked.withLock { $0.append(used) }
                return next
            }
        }
        #expect(try await client("sent", expires: -10).profile().login == "good")
        #expect(try await client("good", expires: 3_600).profile().login == "good")
        #expect(asked.withLock { $0 } == ["sent"])
        // It can end before its time as well, and then the request is made once more.
        #expect(try await client("spent", expires: 3_600).profile().login == "good")
        #expect(try await client("spent", expires: nil).profile().login == "good")
        await #expect(throws: ReaderError.rejected) {
            try await client("spent", expires: nil, next: "spent").profile()
        }
        #expect(asked.withLock { $0 } == ["sent", "spent", "spent", "spent"])
    }

    private final class Stub: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            let url = request.url!
            func finish(_ body: String, status: Int = 200, headers: [String: String] = [:]) {
                let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            let auth = request.value(forHTTPHeaderField: "Authorization")
            if url.host() == "api.github.com" {
                switch auth {
                case "Bearer good": return finish(#"{"login":"good"}"#)
                case "Bearer spent": return finish("", status: 401)
                default: return finish("", status: 418)
                }
            }
            guard url.host() == "github.com", request.httpMethod == "POST", auth == nil,
                request.value(forHTTPHeaderField: "Accept") == "application/json",
                request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded"
            else { return finish("", status: 418) }
            guard ["/login/oauth/access_token", "/login/device/code"].contains(url.path()) else {
                return finish("", status: 302, headers: ["Location": "https://example.org"])
            }
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 1_024)
                while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                    body.append(contentsOf: buffer[..<count])
                }
            }
            let text = String(decoding: body, as: UTF8.self)
            if text.contains("Iv1.off") { return finish(#"{"error":"device_flow_disabled"}"#, status: 400) }
            if text.contains("Iv1.gone") { return finish(#"{"error":"Not Found"}"#, status: 404) }
            finish(text)
        }
    }
}

// GitHub as an account sees it whose token runs out. It accepts the newest one and takes each refresh token once.
private actor Counter {
    private(set) var exchanges: [String] = []
    // The apps that asked.
    private(set) var clients: [String] = []
    private(set) var refused = 0
    private var isHeld = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func note(_ client: String) { clients.append(client) }
    func hold() { isHeld = true }
    func release() {
        isHeld = false
        for item in waiting { item.resume() }
        waiting = []
    }

    func exchange(_ refresh: String) async -> String {
        let isUsed = exchanges.contains(refresh)
        exchanges.append(refresh)
        if isHeld { await withCheckedContinuation { waiting.append($0) } }
        guard !isUsed, refresh != "ghr_bad" else { return #"{"error":"bad_refresh_token"}"# }
        let number = exchanges.count
        return
            #"{"access_token":"ghu_\#(number)","expires_in":28800,"refresh_token":"ghr_\#(number)","refresh_token_expires_in":15897600}"#
    }

    func check(_ token: String) throws {
        guard exchanges.isEmpty ? false : token == "ghu_\(exchanges.count)" else {
            refused += 1
            throw ReaderError.rejected
        }
    }
}

// Behaves as the client does when a token is refused.
private struct Gate: Service {
    let token: String
    let renewal: GitHub.Renewal?
    let counter: Counter

    private func pass() async throws {
        do { try await counter.check(token) } catch {
            guard let renewal else { throw error }
            try await counter.check(try await renewal(token))
        }
    }

    func viewer() async throws -> String {
        try await pass()
        return "reader"
    }
    func inbox(_ projects: [Project], closedSince: Date) async throws -> Feed {
        try await pass()
        return Feed(requested: [example(1)], authored: [])
    }
    func pulls(_ project: Project, page: Int) async throws -> [Pull] {
        try await pass()
        return [example(2, in: project)]
    }
    func pull(_ id: PullID) async throws -> Pull { throw ReaderError.offline }
    func files(_ id: PullID) async throws -> Batch<ChangedFile> { throw ReaderError.offline }
    func comments(_ id: PullID) async throws -> Batch<ReviewComment> { throw ReaderError.offline }
    func blob(_ project: Project, sha: String) async throws -> Data { throw ReaderError.offline }
}

@Suite @MainActor struct RenewalTests {
    private func launch(_ phone: Phone, _ counter: Counter) -> Pocket {
        phone.launch(app: Registration(client: "Iv1.app")) { app in
            DeviceFlow(client: app.client) { _, values in
                await counter.note(values["client_id"] ?? "")
                return Data(await counter.exchange(values["refresh_token"] ?? "").utf8)
            }
        } _: { login, renewal in
            Gate(token: login?.token ?? "", renewal: renewal, counter: counter)
        }
    }

    private static func login(_ refresh: String = "ghr_first") -> String {
        #"{"name":"reader","token":"ghu_0","scope":"one","avatar":"https://example.org/a.png","refresh":"\#(refresh)"}"#
    }

    @Test func everyoneSharesOneExchangeAndTheNewTokenIsSaved() async throws {
        try await exercise(Self.login()) { phone in
            let counter = Counter()
            let pocket = launch(phone, counter)
            #expect(await pocket.ready())
            let session = pocket.session
            let (inbox, list) = (InboxModel(pocket), ProjectModel(repo, in: pocket))
            await counter.hold()
            inbox.start()
            list.start()
            while await counter.refused < 2 { try await Task.sleep(for: .milliseconds(5)) }
            while await counter.exchanges.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            // One of them leaves, and the exchange goes on for the other.
            list.stop()
            await counter.release()
            try await until { !inbox.isLoading }
            #expect(inbox.error == nil && inbox.sections.count == 1)
            #expect(await counter.exchanges == ["ghr_first"])
            #expect(pocket.session == session && pocket.renewals == 0 && !pocket.isRejected)

            let saved = try #require(await Login.read(phone.keyring))
            #expect(saved.token == "ghu_1" && saved.refresh == "ghr_1" && saved.scope == "one")
            #expect(try #require(pocket.account?.expires).timeIntervalSinceNow > 180 * 86_400)
            // The next launch comes with the new one.
            let relaunched = launch(phone, counter)
            await InboxModel(relaunched).refresh()
            #expect(await counter.exchanges == ["ghr_first"])
        }
    }

    @Test func anExchangeDoesNotBringASignedOutAccountBack() async throws {
        try await exercise(Self.login()) { phone in
            let counter = Counter()
            let pocket = launch(phone, counter)
            #expect(await pocket.ready())
            let inbox = InboxModel(pocket)
            await counter.hold()
            inbox.start()
            while await counter.exchanges.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            try await pocket.signOut()
            await counter.release()
            try await until { !inbox.isLoading }
            try await Task.sleep(for: .milliseconds(20))
            let saved = try phone.keyring.read()
            #expect(saved == nil && pocket.account == nil && inbox.feed == nil && !pocket.isRejected)
        }
    }

    @Test func whatCannotBeExchangedAsksToSignInAgain() async throws {
        try await exercise(Self.login("ghr_bad")) { phone in
            let counter = Counter()
            let pocket = launch(phone, counter)
            await InboxModel(pocket).refresh()
            #expect(pocket.isRejected && pocket.account?.name == "reader")
            let saved = try await Login.read(phone.keyring)
            #expect(saved?.refresh == "ghr_bad")
        }
    }

    @Test func aTokenThatALockedPhoneCannotSaveIsSavedLater() async throws {
        try await exercise(Self.login()) { phone in
            let counter = Counter()
            let pocket = launch(phone, counter)
            #expect(await pocket.ready())
            phone.keyring.setLocked(true)
            let inbox = InboxModel(pocket)
            await inbox.refresh()
            #expect(inbox.sections.count == 1)
            phone.keyring.setLocked(false)
            let before = try await Login.read(phone.keyring)
            #expect(before?.token == "ghu_0")
            await inbox.refresh()
            let after = try await Login.read(phone.keyring)
            #expect(after?.token == "ghu_1" && after?.refresh == "ghr_1")
        }
    }

    @Test func aSignInWithACodeKeepsWhatRenewsIt() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            let end = Date(timeIntervalSinceNow: 90 * 86_400)
            let grant = DeviceFlow.Grant(
                token: "ghu_a", expires: Date(timeIntervalSinceNow: 28_800), refresh: "ghr_a", refreshExpires: end)
            let app = Registration(client: "Iv1.app", slug: "better-git")
            try await pocket.signIn(grant, through: app)
            #expect(pocket.account?.kind == .app && pocket.account?.expires == end && pocket.account?.app == app)
            let saved = try #require(await Login.read(phone.keyring))
            #expect(saved.token == "ghu_a" && saved.refresh == "ghr_a" && saved.name == "reader" && saved.app == app)
        }
    }

    // The one that this copy was built with counts for what an earlier version signed in, which did not say.
    @Test func onlyTheAppOfASignInRenewsIt() async throws {
        let through = #","app":{"client":"Iv1.other","slug":"other"}}"#
        for (more, client) in [("}", "Iv1.app"), (through, "Iv1.other")] {
            try await exercise(String(Self.login().dropLast()) + more) { phone in
                let counter = Counter()
                let pocket = launch(phone, counter)
                await InboxModel(pocket).refresh()
                #expect(await counter.clients == [client] && !pocket.isRejected)
                let saved = try #require(await Login.read(phone.keyring))
                #expect(saved.token == "ghu_1" && saved.app?.client == (client == "Iv1.app" ? nil : client))
            }
        }
    }
}
