import AppKit
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let address = "https://avatars.githubusercontent.com/u/1?v=4"

@MainActor private func picture(_ color: NSColor = .systemTeal) throws -> Data {
    let bitmap = try #require(
        NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    for x in 0..<8 { for y in 0..<8 { bitmap.setColor(color, atX: x, y: y) } }
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

private actor Tally {
    private(set) var asked: [String] = []
    func note(_ login: String, _ url: String?) { asked.append("\(login) \(url ?? "-")") }
}

@MainActor private func isShown(_ face: Face) -> Bool { if case .image = face { true } else { false } }

@Test @MainActor func savedAvatarArrivesWithoutALetterStandingInFirst() async throws {
    let data = try picture()
    let tally = Tally()
    let faces = Faces(
        backend: Fixture(portrait: { login, url in
            await tally.note(login, url)
            return data
        }))
    // Until it is known that there is no picture, nothing stands in for it.
    #expect(faces.face(of: "Reader", at: address) == .pending)
    try await reach { isShown(faces.face(of: "reader", at: address)) }
    // Logins differ by case only in how they are written, and one question is enough for all who ask.
    for _ in 0..<20 { _ = faces.face(of: "READER", at: address) }
    try await Task.sleep(for: .milliseconds(20))
    #expect(await tally.asked == ["Reader \(address)"])
}

@Test @MainActor func slowAvatarLeavesItsPlaceEmptyAndAMissingOneGetsALetter() async throws {
    let data = try picture()
    let faces = Faces(
        backend: Fixture(portrait: { login, _ in
            try? await Task.sleep(for: .milliseconds(login == "slow" ? 250 : 5))
            return login == "nobody" ? nil : login == "broken" ? Data("not a picture".utf8) : data
        }))
    #expect(faces.face(of: "slow", at: address) == .pending)
    #expect(faces.face(of: "nobody", at: nil) == .pending)
    #expect(faces.face(of: "broken", at: address) == .pending)
    try await reach {
        faces.face(of: "nobody", at: nil) == .missing && faces.face(of: "broken", at: address) == .missing
    }
    #expect(faces.face(of: "slow", at: address) == .pending)
    try await reach { isShown(faces.face(of: "slow", at: address)) }
}

@Test @MainActor func avatarsAskedForInTurnsAreEachAskedForOnce() async throws {
    let data = try picture()
    let tally = Tally()
    let faces = Faces(
        backend: Fixture(portrait: { login, url in
            await tally.note(login, url)
            try? await Task.sleep(for: .milliseconds(30))
            return data
        }))
    for _ in 0..<10 {
        for login in ["one", "two", "three"] { _ = faces.face(of: login, at: address) }
        try await Task.sleep(for: .milliseconds(2))
    }
    try await reach { ["one", "two", "three"].allSatisfy { isShown(faces.face(of: $0, at: address)) } }
    #expect(await tally.asked.sorted() == ["one", "three", "two"].map { "\($0) \(address)" })
}

// Pages saved at different times can give one account different addresses, row after row of the same list.
@Test(arguments: [false, true]) @MainActor func accountSeenAtTwoAddressesIsAskedOnceForEach(
    isSavedOneLast: Bool
) async throws {
    let data = try picture()
    let tally = Tally()
    let other = "https://avatars.githubusercontent.com/u/1?v=5"
    let faces = Faces(
        backend: Fixture(portrait: { login, url in
            await tally.note(login, url)
            return url == other ? data : nil
        }))
    let addresses = isSavedOneLast ? [address, other] : [other, address]
    for _ in 0..<40 {
        for url in addresses { _ = faces.face(of: "reader", at: url) }
        try await Task.sleep(for: .milliseconds(2))
    }
    // The picture that one of them has is shown, whichever was asked about last.
    #expect(isShown(faces.face(of: "reader", at: address)))
    #expect(await tally.asked.sorted() == ["reader \(address)", "reader \(other)"])
}

@Test @MainActor func knownAvatarStaysWhileANewerOneIsFetchedAndAMissingOneIsAskedForAgain() async throws {
    let (old, new) = (try picture(.systemRed), try picture(.systemBlue))
    let newer = "https://avatars.githubusercontent.com/u/1?v=5"
    let gate = Gate()
    let faces = Faces(
        backend: Fixture(portrait: { login, url in
            if login == "away" { return await gate.isOpen ? new : nil }
            if url == newer { try? await Task.sleep(for: .milliseconds(120)) }
            return url == newer ? new : old
        }))
    try await reach { isShown(faces.face(of: "reader", at: address)) }
    let first = faces.face(of: "reader", at: address)
    // A comment that does not know the address makes do with what is there.
    #expect(faces.face(of: "reader", at: nil) == first)
    #expect(faces.face(of: "reader", at: newer) == first)
    try await reach { faces.face(of: "reader", at: newer) != first }
    #expect(isShown(faces.face(of: "reader", at: newer)))

    try await reach { faces.face(of: "away", at: address) == .missing }
    await gate.open()
    #expect(faces.face(of: "away", at: address) == .missing)
    faces.retry()
    // The letter stays until the picture is there.
    #expect(faces.face(of: "away", at: address) == .missing)
    try await reach { isShown(faces.face(of: "away", at: address)) }
}

private actor Gate {
    private(set) var isOpen = false
    func open() { isOpen = true }
}

@Test @MainActor func pullRequestShowsWhoAndWhenWithoutSpellingTheNameOut() throws {
    var pull = PullRequest.fixture(7)
    pull.avatarURL = address
    let subject = Subject(repo: .fixture("one"), kind: .pull(pull, .all))
    let row = Row.pull(subject, pull, project: nil, reviewed: nil, face: .missing)
    #expect(!row.details.contains { $0.text == pull.author })
    let avatar = try #require(row.details.first)
    #expect(avatar.face == .missing && avatar.help == "reader" && avatar.text == "R")
    #expect(row.details.map(\.label) == ["reader", "#7", pull.updated.age])
    let time = try #require(row.details.last)
    #expect(time.help == pull.updated.formatted(date: .long, time: .shortened))

    // In the inbox the project stands between who and which.
    let listed = Row.pull(subject, pull, project: "One", reviewed: nil, face: .pending)
    #expect(listed.details.map(\.label) == ["reader", "One", "#7", pull.updated.age])
    #expect(listed.details[0].text.isEmpty)
}

// The time says the most about a row after its title, so it is the strongest of the details, and stronger still
// for what happened within a day.
@Test @MainActor func timeIsBoldAndOutranksTheDetailsAroundIt() throws {
    let old = Row.commit("c1", .fixture(1)).details
    let author = try #require(old.first)
    let date = try #require(old.last)
    #expect(author.color == Theme.secondary && date.color == Theme.text)
    let fresh = Commit(sha: "c2", subject: "Fresh", author: "reader", body: "", date: .now)
    let recent = try #require(Row.commit("c2", fresh).details.last)
    #expect(recent.color == Theme.text && !recent.help.isEmpty)
    for time in [date, recent] {
        #expect(NSFontManager.shared.traits(of: time.font).contains(.boldFontMask) && time.font.pointSize == 12.5)
    }
    #expect(!NSFontManager.shared.traits(of: author.font).contains(.boldFontMask))
    var pull = PullRequest.fixture(7)
    pull.avatarURL = address
    let number = Row.pull(.pull(7), pull, project: nil, reviewed: nil, face: .missing).details[1]
    #expect(number.text == "#7" && number.color == Theme.faint)
}

@Test @MainActor func avatarAndTimeExplainThemselvesUnderThePointer() throws {
    let pull = PullRequest.fixture(7)
    let subject = Subject(repo: .fixture("one"), kind: .pull(pull, .all))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    let scroll = ListScrollView()
    window.contentView = scroll
    scroll.tile()
    let list = scroll.list
    list.show([Row.pull(subject, pull, project: nil, reviewed: nil, face: .missing)], key: "pulls", selection: nil)
    func tip(_ x: CGFloat, _ y: CGFloat) -> String {
        list.view(list, stringForToolTip: 0, point: NSPoint(x: x, y: y), userData: nil)
    }
    // The details stand on the lower line of the row, the avatar first, where the text of the row begins.
    #expect(tip(50, 39) == "reader")
    #expect(tip(50, 14) == pull.title)
    let date = pull.updated.formatted(date: .long, time: .shortened)
    #expect((60...200).contains { tip(CGFloat($0), 39) == date })
    #expect(tip(280, 39) == pull.title)

    let labels = (list.accessibilityChildren() ?? []).compactMap {
        ($0 as? NSAccessibilityElement)?.accessibilityLabel()
    }
    #expect(labels.first?.contains("reader") == true)
}
