import Testing

@testable import PocketCore

@Suite struct ReviewLinkTests {
    @Test(arguments: [
        "Acme/ios.dev",
        "  Acme/ios.dev\n",
        "github.com/Acme/ios.dev/",
        "HTTPS://GITHUB.COM/Acme/ios.dev?tab=readme-ov-file#install",
        "bettergit://github.com/Acme/ios.dev",
    ])
    func opensProject(_ input: String) throws {
        let link = try ReviewLink(input)
        #expect(link.project.slug == "Acme/ios.dev")
        #expect(link.pull == nil)
    }

    @Test(arguments: [
        "Acme/ios.dev#42",
        "github.com/Acme/ios.dev/pull/42",
        "https://github.com/Acme/ios.dev/pull/42#discussion_r987",
        "https://github.com/Acme/ios.dev/pull/42/files?diff=split#diff-abcR5",
        "https://github.com/Acme/ios.dev/pull/42/commits/",
        "https://github.com/Acme/ios.dev/pull/42/changes",
        "bettergit://github.com/Acme/ios.dev/pull/42",
        "BETTERGIT://GitHub.com/Acme/ios%2Edev/pull/42/files/",
    ])
    func opensPull(_ input: String) throws {
        let link = try ReviewLink(input)
        let pull = try #require(link.pull)
        #expect(pull.project == link.project)
        #expect(pull.url.absoluteString == "https://github.com/Acme/ios.dev/pull/42")
    }

    @Test(arguments: [
        "", "owner", "owner/", "owner/name#", "owner/name#0", "owner/name#+2", "owner/name#3#4",
        "owner/name#invalid", "owner/name#999999999999999999999999", "owner/name#4\nother/project",
        "github.com/owner", "example.com/repo", "http://github.com/a/b", "file://github.com/a/b",
        "bettergit://other.com/a/b", "https://github.com.example.org/a/b",
        "https://github.com@other.com/a/b", "https://user@github.com/a/b", "https://github.com:443/a/b",
        "https://github.com/a/%2E%2E", "https://github.com/a/../b", "https://github.com/a%2Fb/c",
        "https://github.com/a/b%0A", "https://github.com//a/b", "https://github.com/a/b//",
        "https://github.com/a/b/issues/42", "https://github.com/a/b/pull", "github.com/a/b/pull/0",
        "github.com/a/b/pull/-3", "github.com/a/b/pull/23%2Ffiles", "github.com/a/b/pull/1/files/extra",
        "bettergit://github.com/a/b/pull/%ZZ", "bettergit://github.com/a/b/pull/4/../9",
    ])
    func rejectsInvalidInput(_ input: String) {
        #expect(throws: ReaderError.self) { try ReviewLink(input) }
    }
}
