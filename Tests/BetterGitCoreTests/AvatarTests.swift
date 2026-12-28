import Foundation
import ImageIO
import Testing

@testable import BetterGitCore

private let portrait = "https://avatars.githubusercontent.com/u/1234?s=64&v=4"
private let robot = "https://avatars.githubusercontent.com/in/4321?s=64&v=4"

@Test func githubIdentitiesIncludeSmallPortraits() throws {
    let response = """
        {
            "number": 23, "title": "Review", "state":"OPEN", "body": "", "isDraft": false,
            "author": {"login":"author", "avatarUrl":"\(portrait)"},
            "updatedAt":"2026-01-02T03:04:05Z", "baseRefOid":"aa", "headRefOid":"bb",
            "baseRefName":"main", "headRefName":"dev", "additions":0, "deletions":0,
            "changedFiles":0, "totalCommentsCount":1,
            "comments":{"nodes":[{"id":"id","body":"Review","createdAt":"2026-01-02T03:04:05Z","url":"",
                "author":{"login":"reader-bot","avatarUrl":"\(robot)"}}],"pageInfo":{"hasNextPage":false}}
        }
        """
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let item = try decoder.decode(GitHub.Item.self, from: Data(response.utf8))
    func json<T: Encodable>(_ value: T) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }
    let pull = item.model("sample/Reader")
    let comment = try #require(item.comments?.nodes.first?.model("COMMENTED"))
    var older = try json(pull)
    #expect(older.removeValue(forKey: "avatarURL") as? String == portrait)
    #expect(try json(comment)["avatarURL"] as? String == robot)
    #expect(GitHub.fields.contains("avatarUrl(size:64)"))
    #expect(GitHub.message.contains("avatarUrl(size:64)"))
    let cached = try JSONDecoder().decode(PullRequest.self, from: JSONSerialization.data(withJSONObject: older))
    #expect(cached.author == pull.author)
}

private actor PortraitSource {
    var requests: [URL] = []

    func load(_ url: URL) async throws -> Data {
        requests.append(url)
        try await Task.sleep(for: .milliseconds(15))
        return Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        )!
    }
}

@Test func portraitsShareWorkAndSurviveRelaunch() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let source = PortraitSource()
    let reader = Reader(root: f.root)
    async let first = reader.avatar(for: "Reader", url: portrait, download: source.load)
    async let second = reader.avatar(for: "reader", url: portrait, download: source.load)
    let (left, right) = await (first, second)
    let actual = try #require(left)
    #expect(actual == right)
    #expect(await source.requests.count == 1)
    let reopened = Reader(root: f.root)
    #expect(await reopened.avatar(for: "Reader", url: portrait, download: source.load) == actual)
    #expect(await reopened.avatar(for: "Reader", url: nil) == actual)
    #expect(await reopened.avatar(for: "Other", url: nil) == nil)
    #expect(await source.requests.count == 1)
    let replacement = portrait + "&u=updated"
    #expect(await reopened.avatar(for: "reader", url: replacement, download: source.load) != nil)
    #expect(await source.requests.count == 2)
}

@Test func brokenPortraitsCanRecoverAndOnlyUseTheSameIdentity() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let source = PortraitSource()
    let reader = Reader(root: f.root)
    let invalid = await reader.avatar(for: "Reviewer", url: robot) { _ in Data("bad".utf8) }
    #expect(invalid == nil)
    let icon = try #require(await reader.avatar(for: "Reviewer", url: robot, download: source.load))
    let retained = await reader.avatar(for: "Reviewer", url: robot + "&u=changed") { _ in
        throw ReaderError.network(.offline)
    }
    #expect(retained == icon)
    let different = await reader.avatar(for: "Reviewer", url: portrait) { _ in throw ReaderError.network(.offline) }
    #expect(different == nil)
    let oversized = await reader.avatar(for: "Huge", url: robot) { _ in icon + Data(count: 1024 * 1024) }
    #expect(oversized == nil)
}

@Test func portraitRequestsStayOnTheGitHubImageHost() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let reader = Reader(root: f.root)
    let source = PortraitSource()
    for url in [
        "file:///tmp/source", "http://avatars.githubusercontent.com/u/1234",
        "https://avatars.githubusercontent.com.evil.test/u/1", "https://evil.test@avatars.githubusercontent.com/u/1",
        "https://avatars.githubusercontent.com:8080/u/1", "https://avatars.githubusercontent.com/not/an/avatar",
    ] {
        #expect(await reader.avatar(for: "user", url: url, download: source.load) == nil)
    }
    #expect(await reader.avatar(for: "Jane Doe", url: portrait, download: source.load) == nil)
    #expect(await reader.avatar(for: "ghost", url: nil, download: source.load) == nil)
    #expect(await source.requests.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERGIT_LIVE"] == "1"))
func livePullAndReviewAvatars() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let repo = try await Projects.project(integrationProject())
    let reader = Reader(root: f.root)
    let pull = try await reader.pull(repo, number: 248)
    let discussion = try await reader.discussion(pull)
    let comment = try #require(discussion.threads.flatMap(\.comments).first)
    for (login, url) in [(pull.author, pull.avatarURL), (comment.author, comment.avatarURL)] {
        let address = try #require(url)
        let data = try #require(await reader.avatar(for: login, url: address))
        let image = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let frame = try #require(CGImageSourceCreateImageAtIndex(image, 0, nil))
        #expect((1...64).contains(frame.width) && frame.height == frame.width)
        #expect(await Reader(root: f.root).avatar(for: login, url: nil) == data)
    }
}

@Test func anOlderPortraitCannotOverwriteALaterRefresh() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let reader = Reader(root: f.root)
    let source = PortraitSource()
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    defer { release.continuation.finish() }
    let slow = Task {
        await reader.avatar(for: "Reviewer", url: robot) { url in
            started.continuation.finish()
            var gate = release.stream.makeAsyncIterator()
            _ = await gate.next()
            return try await source.load(url)
        }
    }
    var gate = started.stream.makeAsyncIterator()
    _ = await gate.next()
    let current = await reader.avatar(for: "Reviewer", url: portrait, download: source.load)
    release.continuation.finish()
    _ = await slow.value
    #expect(current != nil)
    #expect(await reader.avatar(for: "Reviewer", url: portrait, download: source.load) == current)
    #expect(await source.requests.count == 2)
}

@Test func stalePortraitAppearsBeforeRefreshFinishes() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let source = PortraitSource()
    let reader = Reader(root: f.root)
    let store = Store(root: f.root)
    let url = try #require(URL(string: portrait))
    let cached = Portrait(url: url, data: Data([1]), saved: .distantPast)
    try #require(store.put("avatar/user", cached))
    #expect(await reader.avatar(for: "user", url: portrait, download: source.load) == cached.data)
    let until = ContinuousClock.now + .seconds(2)
    var fresh: Portrait? = store.get("avatar/user")
    while fresh?.saved == cached.saved && ContinuousClock.now < until {
        try await Task.sleep(for: .milliseconds(5))
        fresh = store.get("avatar/user")
    }
    #expect(try #require(fresh).data != cached.data)
}
