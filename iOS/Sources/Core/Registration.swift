import Foundation

// An app that is registered with GitHub, by what everyone may know about it. None of this is a secret, and a sign-in
// needs none.
struct Registration: Codable, Equatable, Hashable, Sendable {
    // Asks for a sign-in.
    let client: String
    // Its name in addresses, which leads to where people choose their repositories.
    var slug: String?
    var name: String?
    // Whom it belongs to, if that is an organization.
    var organization: String?

    // The one this copy was built with. The source comes without one, and then there are tokens and apps of one's own.
    static let built = Registration(client: setting("GitHubClientID"), slug: setting("GitHubAppSlug"))

    init?(client: String, slug: String? = nil, name: String? = nil, organization: String? = nil) {
        // A setting that was never filled in still has the sign of a variable.
        guard client.wholeMatch(of: /[A-Za-z0-9._\-]+/) != nil else { return nil }
        self.client = client
        self.slug = slug.flatMap { Self.isSlug($0) ? $0 : nil }
        (self.name, self.organization) = (name, organization)
    }

    private static func setting(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }

    static func isSlug(_ text: String) -> Bool { text.wholeMatch(of: /[A-Za-z0-9\-]+/) != nil }

    var title: String { name ?? slug ?? client }

    // Where the person chooses which repositories it may read. It sees private ones only after that.
    var installation: URL? { slug.flatMap { URL(string: "https://github.com/apps/\($0)/installations/new") } }

    // Where its owner changes it.
    var settings: URL {
        let owner = organization.flatMap { Self.isSlug($0) ? "organizations/\($0)/" : nil } ?? ""
        return URL(string: "https://github.com/\(owner)settings/apps" + (slug.map { "/\($0)" } ?? ""))!
    }

    // MARK: A new one

    // GitHub wants a name that no other app has. It also is what the app is found by once it is registered.
    static func proposal() -> String {
        "Better Git " + String((0..<5).map { _ in "23456789ABCDEFGHJKMNPQRSTUVWXYZ".randomElement()! })
    }

    // The form for one, filled in. Only device flow can't be turned on by an address. It is public to be installed on
    // more than the account it belongs to.
    static func form(named name: String) -> URL {
        URL(string: "https://github.com/settings/apps/new")!.appending(
            queryItems: [
                URLQueryItem(name: "name", value: name),
                URLQueryItem(name: "description", value: "Reads code and reviews in Better Git. It can’t write."),
                URLQueryItem(name: "url", value: "https://github.com"),
                URLQueryItem(name: "public", value: "true"),
                URLQueryItem(name: "webhook_active", value: "false"),
            ] + permissions)
    }

    // All that is needed to read code and reviews, whether an app asks for it or a token.
    static let permissions = ["contents", "issues", "metadata", "pull_requests"].map {
        URLQueryItem(name: $0, value: "read")
    }

    // MARK: One that exists

    // How someone can name an app: by the address of its page, by its name or by its ID.
    enum Mention: Equatable {
        case slug(String)
        case client(String)

        init(_ text: String) throws {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let unknown = ReaderError.message(
                "Enter the link of the app’s page or its Client ID, which starts with “Iv”.")
            if text.wholeMatch(of: /Iv[0-9][A-Za-z0-9.]{8,60}/) != nil {
                self = .client(text)
            } else if text.wholeMatch(of: /[0-9]+/) != nil {
                throw ReaderError.message("This is the App ID. Copy the Client ID below it, which starts with “Iv”.")
            } else if text.contains("/") {
                let pattern =
                    /(?:https?:\/\/)?(?:www\.)?github\.com\/(?:(?:organizations\/[^\/]+\/)?settings\/)?apps\/([A-Za-z0-9\-]+).*/
                guard let slug = text.wholeMatch(of: pattern)?.1.lowercased(), slug != "new" else { throw unknown }
                self = .slug(slug)
            } else {
                // No name is longer, and keys and tokens are. They are not sent anywhere.
                guard text.count <= 34 else { throw unknown }
                self = .slug(try Self.slug(of: text) ?? { throw unknown }())
            }
        }

        // The way GitHub makes an address of a name.
        static func slug(of name: String) -> String? {
            let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
            return words.isEmpty ? nil : words.joined(separator: "-").lowercased()
        }
    }
}
