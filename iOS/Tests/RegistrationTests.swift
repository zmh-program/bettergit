import Foundation
import Testing

@testable import PocketCore

// GitHub as someone sees it who registers an app. Only public apps can be looked up.
private struct Directory: Service {
    var apps: [Registration] = []
    var installed = true

    func viewer() async throws -> String { "reader" }
    func app(_ slug: String) async throws -> Registration {
        guard let app = apps.first(where: { $0.slug == slug }) else { throw ReaderError.missing }
        return app
    }
    func isInstalled() async throws -> Bool { installed }
    func pulls(_ project: Project, page: Int) async throws -> [Pull] { [] }
    func pull(_ id: PullID) async throws -> Pull { throw ReaderError.offline }
    func files(_ id: PullID) async throws -> Batch<ChangedFile> { throw ReaderError.offline }
    func comments(_ id: PullID) async throws -> Batch<ReviewComment> { throw ReaderError.offline }
    func blob(_ project: Project, sha: String) async throws -> Data { throw ReaderError.offline }
}

@Suite @MainActor struct RegistrationTests {
    private static let built = Registration(client: "Iv1.built", slug: "built")

    // One with an ID that ends in "off" hands out no codes.
    nonisolated private static func flow(_ app: Registration) -> DeviceFlow {
        DeviceFlow(client: app.client) { _, values in
            if values["client_id"]?.hasSuffix("off") == true { return Data(#"{"error":"device_flow_disabled"}"#.utf8) }
            return Data(
                #"{"device_code":"d","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device"}"#
                    .utf8)
        }
    }

    private func launch(_ phone: Phone, _ app: Registration? = nil, _ directory: Directory = Directory()) -> Pocket {
        phone.launch(app: app, flow: Self.flow) { _, _ in directory }
    }

    @Test func anAppIsNamedByItsLinkItsNameOrItsID() throws {
        for text in [
            "https://github.com/apps/better-git-7k4q", "github.com/apps/Better-Git-7K4Q/installations/new",
            " https://www.github.com/settings/apps/better-git-7k4q/permissions?a=b ", "Better Git 7K4Q",
            "https://github.com/organizations/team/settings/apps/better-git-7k4q", "better-git-7k4q",
        ] {
            #expect(try Registration.Mention(text) == .slug("better-git-7k4q"), "\(text)")
        }
        #expect(Registration.Mention.slug(of: "My APp Näme!") == "my-app-name")
        for text in ["Iv1.0123456789abcdef", "Iv23liABCDEFGHIJKLMN\n"] {
            #expect(try Registration.Mention(text) == .client(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
    }

    // The sample is no key. It only is as long as one.
    @Test func whatIsNoAppIsNotSentAnywhere() {
        for text in [
            "", "  ", "–", "https://github.com/settings/apps/new?name=Better+Git", "https://github.com/team/app",
            "https://example.org/apps/better-git", String(repeating: "0a", count: 20),
            "github_pat_" + String(repeating: "x", count: 40),
        ] {
            #expect(throws: ReaderError.self, "\(text)") { try Registration.Mention(text) }
        }
        #expect(throws: ReaderError.message("This is the App ID. Copy the Client ID below it, which starts with “Iv”."))
        {
            try Registration.Mention("1234567")
        }
    }

    @Test func aFormAsksForNothingButReading() throws {
        let name = Registration.proposal()
        #expect(name.count <= 34 && name != Registration.proposal())
        let items = try #require(
            URLComponents(url: Registration.form(named: name), resolvingAgainstBaseURL: false)?.queryItems)
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(values["name"] == name && values["webhook_active"] == "false" && values["public"] == "true")
        #expect(
            values.filter { $0.value == "read" }.keys.sorted() == ["contents", "issues", "metadata", "pull_requests"])
        #expect(!values.values.contains("write") && values["callback_urls[]"] == nil)
    }

    @Test func aSettingThatWasNeverFilledInIsNoApp() {
        for client in ["", "$(GITHUB_CLIENT_ID)", "two words"] { #expect(Registration(client: client) == nil) }
        for slug in ["", "two words", "../settings", "a/b", "a?b", "$(NAME)"] {
            #expect(Registration(client: "Iv1.a", slug: slug)?.installation == nil)
        }
        // There is none in the source.
        #expect(Registration.built == nil)
    }

    @Test func anAppOfOnesOwnTakesThePlaceOfTheBuiltOne() async throws {
        try await exercise { phone in
            let own = Registration(client: "Iv23liABCDEFGHIJKLMN", slug: "better-git-7k4q", name: "Better Git 7K4Q")!
            let pocket = launch(phone, nil, Directory(apps: [own]))
            #expect(await pocket.ready())
            #expect(pocket.app == nil)
            try await pocket.addApp(try await pocket.findApp(.slug("better-git-7k4q")))
            #expect(pocket.app == own)
            // It is for the phone, and stays when the app is launched again or somebody signs in and out.
            let next = launch(phone, Self.built)
            #expect(await next.ready())
            #expect(next.app == own)
            try await next.signIn(DeviceFlow.Grant(token: "ghu_a"), through: own)
            try await next.signOut()
            #expect(next.app == own && next.account == nil)
            next.removeApp()
            #expect(next.app == Self.built)
            #expect(launch(phone, Self.built).app == Self.built)
        }
    }

    @Test func anAppWithoutCodesIsNotUsed() async throws {
        try await exercise { phone in
            let pocket = launch(phone, Self.built)
            let app = try await pocket.findApp(.client("Iv23liABCDEFGHIJKoff"))
            await #expect(throws: DeviceFlow.Failure.disabled) { try await pocket.addApp(app) }
            #expect(pocket.app == Self.built && pocket.ownApp == nil)
            await #expect(throws: ReaderError.self) { try await pocket.findApp(.slug("nobody")) }
        }
    }

    @Test func aProposedAppIsFoundWheneverThePersonIsBack() async throws {
        try await exercise { phone in
            let form = launch(phone).appForm()
            let pocket = launch(phone)
            // Another look at the form keeps the name, as the app can be there already.
            #expect(pocket.appForm() == form)
            let name = try #require(pocket.proposedApp)
            let slug = try #require(Registration.Mention.slug(of: name))
            let app = Registration(client: "Iv23liABCDEFGHIJKLMN", slug: slug, name: name)!
            let later = launch(phone, nil, Directory(apps: [app]))
            // An ID alone does not tell what the app is called.
            #expect(try await later.findApp(.client(app.client)) == app)
            #expect(try await later.findApp(.client("Iv23liNMLKJIHGFEDCBA")).slug == nil)
            try await later.addApp(app)
            #expect(later.proposedApp == nil && later.appForm() != form)
        }
    }

    @Test func onlyASignInThroughAnAppChoosesRepositories() async throws {
        let page = Self.built?.installation
        for (token, expected) in [
            ("ghu_a", page), ("gho_a", nil), ("ghp_a", nil), ("github_pat_a", nil), (nil, nil),
        ] {
            try await exercise(token.map { #"{"name":"reader","token":"\#($0)","scope":"one"}"# }) { phone in
                let pocket = launch(phone, Self.built, Directory(installed: false))
                #expect(await pocket.ready())
                #expect(pocket.choicePage == expected && expected?.path() != "")
                #expect(await pocket.needsChoice() == (expected != nil))
                let other = launch(phone)
                #expect(await other.ready())
                #expect(other.choicePage == nil)
            }
        }
    }

    @Test func theAppOfASignInLeadsToItsRepositories() async throws {
        try await exercise { phone in
            let pocket = launch(phone, Self.built)
            let named = Registration(client: "Iv1.own", slug: "own")
            try await pocket.signIn(DeviceFlow.Grant(token: "ghu_a"), through: named)
            #expect(pocket.choicePage == named?.installation)
            #expect(await pocket.needsChoice() == false)
            // By its ID alone, it can only be found among the apps of its owner.
            try await pocket.signIn(DeviceFlow.Grant(token: "ghu_b"), through: Registration(client: "Iv1.own"))
            #expect(pocket.choicePage?.absoluteString == "https://github.com/settings/apps")
            try await pocket.signIn(token: "github_pat_a")
            #expect(pocket.choicePage == nil && pocket.account?.app == nil)
        }
    }
}

@Suite @MainActor struct RemarkTests {
    private let id = PullID(project: repo, number: 1)

    @Test func aRemarkStaysUntilItIsTakenBack() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            #expect(await pocket.ready())
            #expect(pocket.remark(on: id) == .empty)
            pocket.setRemark(.reviewed, on: id)
            pocket.setRemark(.later, on: PullID(project: repo, number: 2))
            let next = phone.launch()
            #expect(await next.ready())
            #expect(next.remark(on: id) == .reviewed)
            #expect(next.remark(on: PullID(project: repo, number: 2)) == .later)
            // It is a note and no more than that.
            next.meet([example(1)])
            #expect(next.isUnread(example(1)) == pocket.isUnread(example(1)) && !next.ledger.isDone(example(1)))
            next.setRemark(.empty, on: id)
            let last = phone.launch()
            #expect(await last.ready())
            #expect(last.remark(on: id) == .empty)
            #expect(phone.defaults.dictionary(forKey: "remarks.public")?.count == 1)
        }
    }

    // Both apps save the same names, so they can't change any more.
    @Test func theyAreTheSameOnTheMac() {
        #expect(Remark.allCases.map(\.rawValue) == ["empty", "reviewed", "doubted", "important", "later", "skipped"])
        #expect(Remark.allCases.map(\.title) == ["Empty", "Reviewed", "Doubted", "Important", "Later", "Skipped"])
    }

    @Test func oneOfALaterVersionIsLeftAlone() async throws {
        try await exercise { phone in
            phone.defaults.set([id.id: "blocked"], forKey: "remarks.public")
            let pocket = phone.launch()
            #expect(await pocket.ready())
            #expect(pocket.remark(on: id) == .empty)
            pocket.setRemark(.doubted, on: PullID(project: repo, number: 2))
            #expect(
                phone.defaults.dictionary(forKey: "remarks.public") as? [String: String] == [
                    id.id: "blocked", PullID(project: repo, number: 2).id: "doubted",
                ])
            pocket.setRemark(.important, on: id)
            #expect(pocket.remark(on: id) == .important)
        }
    }

    @Test func remarksOfAGuestComeAlongAndThoseOfAnAccountLeaveWithIt() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            #expect(await pocket.ready())
            pocket.setRemark(.important, on: id)
            try await pocket.signIn(token: "github_pat_a")
            #expect(pocket.remark(on: id) == .important)
            // The same person with another token.
            try await pocket.signIn(token: "github_pat_b")
            #expect(pocket.remark(on: id) == .important)
            try await pocket.signOut()
            #expect(
                !phone.defaults.dictionaryRepresentation().keys.contains { key in
                    key.hasPrefix("remarks.") && key != "remarks.public"
                })
        }
    }
}
