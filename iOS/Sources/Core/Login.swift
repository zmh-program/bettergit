import Foundation

// What the Keychain holds. An earlier version only wrote the first three, so everything after them is optional.
struct Login: Codable, Equatable, Sendable {
    let name: String
    var token: String
    let scope: String
    var fullName: String?
    var avatar: URL?
    var expires: Date?
    // A sign-in through an app comes with a way to exchange a token that has run out. Each one works once.
    var refresh: String?
    var refreshExpires: Date?
    // The app it came through, which is also the one that can renew it.
    var app: Registration?

    static func read(_ keyring: any Keyring) async throws -> Self? {
        guard let raw = try keyring.read() else { return nil }
        return try JSONDecoder().decode(Self.self, from: Data(raw.utf8))
    }

    static func write(_ login: Self?, to keyring: any Keyring) throws {
        try keyring.write(login.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) })
    }

    // Signed in or renewed through an app.
    mutating func take(_ grant: DeviceFlow.Grant) {
        (token, expires) = (grant.token, grant.expires)
        (refresh, refreshExpires) = (grant.refresh, grant.refreshExpires)
    }
}

// Who is signed in, without the token.
struct Account: Equatable, Sendable {
    enum Kind: Sendable { case fineGrained, classic, app }

    let name: String
    let fullName: String?
    let avatar: URL?
    let kind: Kind
    // When the person has to sign in again. A token that renews itself lasts as long as what renews it.
    let expires: Date?
    // It came from an app of the kind that is installed, and sees private repositories only where that was done.
    let isInstalled: Bool
    let app: Registration?

    init(_ login: Login) {
        (name, fullName, avatar, app) = (login.name, login.fullName, login.avatar, login.app)
        expires = login.refresh == nil ? login.expires : login.refreshExpires
        isInstalled = login.token.hasPrefix("ghu_")
        if login.token.hasPrefix("github_pat_") {
            kind = .fineGrained
        } else if login.token.hasPrefix("gho_") || login.token.hasPrefix("ghu_") {
            kind = .app
        } else {
            kind = .classic
        }
    }

    // The address of a picture by name leads to the same one.
    var picture: URL? { avatar ?? URL(string: "https://github.com/\(name).png") }

    func expiresSoon(_ now: Date = .now) -> Bool {
        expires.map { $0.timeIntervalSince(now) < 7 * 86_400 } ?? false
    }
}
