import Foundation

// Signs in without a password. GitHub hands out a short code, the person enters it there, and this phone asks until that
// is done. It takes the ID of an app that is registered with GitHub, which is public, and no secret.
struct DeviceFlow: Sendable {
    struct Code: Equatable, Sendable {
        // What the person enters, and what this phone asks with.
        let user, device: String
        let page: URL
        let expires: Date
        let interval: TimeInterval
    }

    // One that runs out comes with what the next one is exchanged for.
    struct Grant: Equatable, Sendable {
        let token: String
        var expires: Date?
        var refresh: String?
        var refreshExpires: Date?
    }

    enum Failure: Error, LocalizedError, Equatable {
        case expired, denied, unavailable

        var errorDescription: String? {
            switch self {
            case .expired: "This code has expired. Get a new one to continue."
            case .denied: "The request was cancelled on GitHub. Get a new code to try again."
            case .unavailable: "GitHub doesn’t offer this sign-in right now. Use a token instead."
            }
        }
    }

    let client: String
    var send: @Sendable (_ path: String, _ values: [String: String]) async throws -> Data = {
        try await GitHub.authorize($0, $1)
    }
    var now: @Sendable () -> Date = { .now }
    var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    // nil until the app is registered.
    static let registered: DeviceFlow? = {
        let client = setting("GitHubClientID")
        return client.isEmpty ? nil : DeviceFlow(client: client)
    }()

    // Where the person chooses which repositories the app may read. It sees private ones only after that.
    static let installation = installation(of: setting("GitHubAppSlug"))

    static func installation(of slug: String) -> URL? {
        guard slug.wholeMatch(of: /[A-Za-z0-9\-]+/) != nil else { return nil }
        return URL(string: "https://github.com/apps/\(slug)/installations/new")
    }

    private static func setting(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }

    func code() async throws -> Code {
        let asked = now()
        let answer = try await ask("device/code", [:])
        guard answer.error == nil, let user = answer.userCode, let device = answer.deviceCode,
            let page = answer.verificationUri.flatMap(URL.init), page.scheme == "https", page.host() == "github.com"
        else { throw Failure.unavailable }
        return Code(
            user: user, device: device, page: page, expires: asked + (answer.expiresIn ?? 900),
            interval: answer.interval ?? 5)
    }

    func grant(for code: Code) async throws -> Grant {
        var interval = code.interval
        var pause = interval
        while true {
            try await sleep(pause)
            guard now() < code.expires else { throw Failure.expired }
            let answer: Answer
            do {
                answer = try await ask(
                    "oauth/access_token",
                    ["device_code": code.device, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
            } catch is ReaderError {
                // The connection comes back, and the code still counts until then.
                pause = min(pause * 2, 60)
                continue
            }
            switch answer.error {
            case nil: return try answer.grant(now())
            case "authorization_pending": break
            case "slow_down": interval = max(interval + 5, answer.interval ?? 0)
            case "expired_token": throw Failure.expired
            case "access_denied": throw Failure.denied
            default: throw Failure.unavailable
            }
            pause = interval
        }
    }

    // What it takes works once. GitHub hands out another with the new token.
    func renewed(_ refresh: String) async throws -> Grant {
        let answer = try await ask("oauth/access_token", ["grant_type": "refresh_token", "refresh_token": refresh])
        guard answer.error == nil else { throw ReaderError.rejected }
        return try answer.grant(now())
    }

    private func ask(_ path: String, _ values: [String: String]) async throws -> Answer {
        let data = try await send(path, values.merging(["client_id": client]) { $1 })
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(Answer.self, from: data) } catch {
            throw ReaderError.message("GitHub returned an unreadable response.")
        }
    }

    // GitHub answers what went wrong as a success, too.
    private struct Answer: Decodable {
        let userCode, deviceCode, verificationUri: String?
        let accessToken, refreshToken: String?
        let expiresIn, refreshTokenExpiresIn, interval: TimeInterval?
        let error: String?

        func grant(_ now: Date) throws -> Grant {
            guard let accessToken else { throw ReaderError.message("GitHub returned an unreadable response.") }
            return Grant(
                token: accessToken, expires: expiresIn.map { now + $0 }, refresh: refreshToken,
                refreshExpires: refreshTokenExpiresIn.map { now + $0 })
        }
    }
}
