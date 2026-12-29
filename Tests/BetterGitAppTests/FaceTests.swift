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
    let full = pull.updated.formatted(date: .long, time: .shortened)
    #expect(row.details.map(\.label) == ["reader", "#7", full])
    let time = try #require(row.details.last)
    #expect(time.text == pull.updated.moment.day && time.help == full)

    // In the inbox the project stands between who and which.
    let listed = Row.pull(subject, pull, project: "One", reviewed: nil, face: .pending)
    #expect(listed.details.map(\.label) == ["reader", "One", "#7", full])
    #expect(listed.details[0].text.isEmpty)
}

// The day says the most about a row after its title, so it is the strongest of the details.
@Test @MainActor func timeIsBoldAndOutranksTheDetailsAroundIt() throws {
    let old = Row.commit("c1", .fixture(1)).details
    let author = try #require(old.first)
    let date = try #require(old.last)
    #expect(author.color == Theme.secondary && date.color == Theme.text)
    let fresh = Commit(sha: "c2", subject: "Fresh", author: "reader", body: "", date: .now)
    let details = Row.commit("c2", fresh).details
    #expect(old.count == 2 && details.count == 3)
    let (recent, age) = (details[1], details[2])
    #expect(recent.color == Theme.text && !recent.help.isEmpty)
    // How long ago that was stands next to it, and explains itself in the same way.
    #expect(age.text == "0d" && age.label == "today" && age.color == Theme.secondary && age.help == recent.help)
    #expect(!NSFontManager.shared.traits(of: age.font).contains(.boldFontMask))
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

// Read on December 29, 2026.
private func moment(_ year: Int, _ month: Int, _ day: Int, _ locale: String = "en_US") throws -> Moment {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 12)))
    let date = try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
    return Moment(date, now: now, calendar: calendar, locale: Locale(identifier: locale))
}

@MainActor private func row(
    _ moment: Moment, project: String? = "better-git-app", reviewed: String? = "earlier", counts: (Int, Int)? = nil
) throws -> Row {
    var row = Row.pull(.pull(7), .fixture(7), project: project, reviewed: reviewed, face: .missing)
    let index = try #require(row.details.firstIndex { $0.isFirm })
    row.details.removeAll { $0.isFirm }
    row.details.insert(contentsOf: Row.Piece.time(moment), at: index)
    row.trailing = counts.map { Row.delta($0.0, $0.1) } ?? []
    return row
}

private func line(_ width: CGFloat) -> NSRect { NSRect(x: 18, y: 0, width: width, height: 56) }

@Test @MainActor func whatSaysTheLeastGivesWayFirst() throws {
    let list = ListView(frame: .zero)
    let long = try row(moment(2026, 12, 17), project: "A project with a long name")
    func texts(_ row: Row, _ width: CGFloat) -> [String] {
        list.foot(of: row, in: line(width)).details.map(\.piece.text)
    }
    #expect(texts(long, 600) == ["R", "A project with a long name", "#7", "Dec 17", "12d", "Updated"])
    for width in stride(from: CGFloat(420), through: 180, by: -10) {
        let details = list.foot(of: long, in: line(width)).details
        // The word is a symbol before the number goes, and the number goes before the name can no longer be told.
        let last = try #require(details.last)
        let isWord = last.piece.text == "Updated"
        #expect(isWord || last.piece.symbol != nil && last.piece.help == "Updated since your last review")
        let hasNumber = details.contains { $0.piece.text == "#7" }
        #expect(hasNumber || !isWord)
        #expect(!hasNumber || details[1].room > 39)
    }
    #expect(texts(long, 180) == ["R", "A project with a long name", "Dec 17", "12d", ""])

    // In the list of one project there is no name to shorten.
    let plain = try row(moment(2026, 12, 17), project: nil, reviewed: nil)
    #expect(texts(plain, 240) == ["R", "#7", "Dec 17", "12d"])
    #expect(texts(plain, 130) == ["R", "Dec 17", "12d"])
}

@Test(arguments: ["en_US", "zh_CN", "de_DE"])
@MainActor func theDetailsOfARowNeverReachItsCounts(_ locale: String) throws {
    let list = ListView(frame: .zero)
    let moments = [
        try moment(2026, 12, 29, locale), try moment(2026, 5, 14, locale), try moment(2025, 5, 14, locale),
    ]
    let projects: [String?] = [nil, "api", "better-git-app", "A project with a long name"]
    let states: [String?] = [nil, "head-7", "earlier"]
    let sizes: [(Int, Int)] = [(1, 1), (1_234, 987), (10_697, 10_077), (1_234_567, 987_654)]
    for moment in moments {
        for project in projects {
            for state in states {
                for size in sizes {
                    let row = try row(moment, project: project, reviewed: state, counts: size)
                    // The narrowest list, the usual one, and a wide one.
                    for width in [CGFloat(268), 280, 400] { try expectRoom(for: row, width, on: list) }
                }
            }
        }
    }
}

@MainActor private func expectRoom(for row: Row, _ width: CGFloat, on list: ListView) throws {
    let whole = list.foot(of: row, in: line(2_000)).details
    let (details, trailing) = list.foot(of: row, in: line(width))
    let place = "\((row.details + row.trailing).map(\.text)) in \(width)"
    let (last, first) = (try #require(details.last), try #require(trailing.first))
    #expect(last.end + 10 <= first.x + 0.01, "\(place)")
    #expect(zip(details, details.dropFirst()).allSatisfy { $0.end + 7 <= $1.x + 0.01 }, "\(place)")
    #expect(trailing.count == 2 && abs(trailing[1].end - line(width).maxX) < 0.01, "\(place)")
    // The day and its age are whole, and who it is from and whether it was read are there.
    let (times, all) = (details.filter { $0.piece.isFirm }, whole.filter { $0.piece.isFirm })
    #expect(times.map(\.piece.text) == all.map(\.piece.text) && times.map(\.room) == all.map(\.room), "\(place)")
    #expect(details[0].piece.face != nil && last.piece.isFirm == whole.last?.piece.isFirm, "\(place)")
    // A name is worth reading, or it is not there.
    if whole[1].piece.canShorten, let name = details.first(where: { $0.piece.text == whole[1].piece.text }) {
        #expect(name.room > 23.9 || name.room == whole[1].room, "\(place)")
    }
}

@Test(arguments: ["en_US", "zh_CN"])
@MainActor func aNarrowRowIsDrawnWithoutTouchingItsCounts(_ locale: String) throws {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 304, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    let scroll = ListScrollView()
    window.contentView = scroll
    scroll.tile()
    let list = scroll.list
    let recent = try moment(2026, 5, 14, locale)
    for moment in [recent, try moment(2025, 5, 14, locale)] {
        let row = try row(moment, counts: (10_697, 10_077))
        list.show([row], key: moment.day, selection: nil)
        let (details, trailing) = list.foot(of: row, in: line(268))
        let (last, first) = (try #require(details.last), try #require(trailing.first))
        if moment == recent {
            #expect(details.map(\.piece.text) == ["R", "better-git-app", moment.day, "229d", ""])
        }
        #expect(last.piece.symbol != nil && trailing.map(\.piece.text) == ["+11k", "−10k"])

        let bitmap = try #require(list.bitmapImageRepForCachingDisplay(in: list.bounds))
        list.cacheDisplay(in: list.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / list.bounds.width
        func ink(from start: CGFloat, to end: CGFloat) -> CGFloat {
            var most: CGFloat = 0
            for x in Int((start * scale).rounded(.up))..<Int(end * scale) {
                for y in Int(29 * scale)..<Int(49 * scale) {
                    most = max(most, bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0)
                }
            }
            return most
        }
        #expect(ink(from: last.x, to: last.end) > 0.3 && ink(from: first.x, to: first.end) > 0.3)
        #expect(ink(from: last.end + 1, to: first.x - 1) < 0.05)

        // Every digit is there for the pointer and for those who listen.
        let exact = "+\(10_697.grouped)"
        let point = NSPoint(x: first.x + 4, y: 39)
        #expect(list.view(list, stringForToolTip: 0, point: point, userData: nil) == exact)
        let element = try #require(list.accessibilityChildren()?.first as? NSAccessibilityElement)
        #expect(element.accessibilityLabel()?.contains(exact) == true)
    }
}

@Test func roughCountsKeepWhatMatters() {
    let counts = [0, 999, 1_000, 10_077, 10_697, 999_499, 999_500, 12_345_678]
    #expect(counts.map(\.rough) == ["0", "999", "1k", "10k", "11k", "999k", "1M", "12M"])
    #expect(1_234.rough == "\(1.2.formatted())k")
}
