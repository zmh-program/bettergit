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
    #expect(time.date == pull.updated && time.note == full)

    // In the inbox the project stands between who and which.
    let listed = Row.pull(subject, pull, project: "One", reviewed: nil, face: .pending)
    #expect(listed.details.map(\.label) == ["reader", "One", "#7", full])
    #expect(listed.details[0].text.isEmpty)
}

// A time says the most about a row after its title, so it is the strongest of the details.
@Test @MainActor func timeIsBoldAndOutranksTheDetailsAroundIt() throws {
    let details = Row.commit("c1", .fixture(1)).details
    let (author, time) = (try #require(details.first), try #require(details.last))
    #expect(details.count == 2 && author.color == Theme.secondary && time.color == Theme.text)
    #expect(NSFontManager.shared.traits(of: time.font).contains(.boldFontMask) && time.font.pointSize == 12.5)
    #expect(!NSFontManager.shared.traits(of: author.font).contains(.boldFontMask))
    // Little of it is seen, but all of it is said.
    let recent = Row.Piece.time(.now)
    #expect(!recent.note.isEmpty && recent.label == "\(recent.note), just now")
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
    #expect(labels.first?.contains("reader") == true && labels.first?.contains(date) == true)
}

// Read at noon on December 29, 2026.
@MainActor private func timekeeper(_ locale: String = "en_US") throws -> Timekeeper {
    let place = try Place("GMT", locale: locale)
    return place.timekeeper(Watch(try place.date(2026, 12, 29)))
}

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 9, _ minute: Int = 0) throws -> Date {
    try Place("GMT").date(year, month, day, hour, minute)
}

@MainActor private func row(
    _ date: Date, project: String? = "better-git-app", reviewed: String? = "earlier", counts: (Int, Int)? = nil
) -> Row {
    var row = Row.pull(.pull(7), .fixture(7, updated: date), project: project, reviewed: reviewed, face: .missing)
    row.trailing = counts.map { Row.delta($0.0, $0.1) } ?? []
    return row
}

private func line(_ width: CGFloat) -> NSRect { NSRect(x: 18, y: 0, width: width, height: 56) }

@Test @MainActor func whatSaysTheLeastGivesWayFirst() throws {
    let list = ListView(frame: .zero)
    list.timekeeper = try timekeeper()
    let long = try row(date(2026, 12, 17), project: "A project with a long name")
    func texts(_ row: Row, _ width: CGFloat) -> [String] {
        list.foot(of: row, in: line(width)).details.map(\.piece.text)
    }
    #expect(texts(long, 600) == ["R", "A project with a long name", "#7", "12d", "Updated"])
    // The icon of the row takes 24 of the width.
    for width in stride(from: CGFloat(420), through: 144, by: -6) {
        let details = list.foot(of: long, in: line(width)).details
        // The word is a symbol before the number goes, and the number goes before the name can no longer be told.
        let last = try #require(details.last)
        let isWord = last.piece.text == "Updated"
        #expect(isWord || last.piece.symbol != nil && last.piece.help == "Updated since your last review")
        let hasNumber = details.contains { $0.piece.text == "#7" }
        #expect(hasNumber || !isWord)
        #expect(!hasNumber || details[1].room > 39)
    }
    #expect(texts(long, 144) == ["R", "A project with a long name", "12d", ""])

    // In the list of one project there is no name to shorten.
    let plain = try row(date(2026, 12, 17), project: nil, reviewed: nil)
    #expect(texts(plain, 240) == ["R", "#7", "12d"])
    #expect(texts(plain, 80) == ["R", "12d"])
}

@Test @MainActor func aRowShowsOneValueForItsTime() throws {
    let list = ListView(frame: .zero)
    list.timekeeper = try timekeeper()
    let times = [
        (try date(2026, 12, 29, 12), "now"), (try date(2026, 12, 29, 11, 22), "38m"), (try date(2026, 12, 29), "3h"),
        (try date(2026, 12, 28), "1d"), (try date(2026, 12, 17), "12d"), (try date(2026, 11, 23), "Nov 23"),
        (try date(2025, 11, 23), "Nov 23, 2025"),
    ]
    for (date, text) in times {
        let details = list.foot(of: row(date), in: line(600)).details
        #expect(details.map(\.piece.text) == ["R", "better-git-app", "#7", text, "Updated"])
        #expect(zip(details, details.dropFirst()).allSatisfy { abs($1.x - $0.end - 7) < 0.01 }, "\(text)")
    }
}

@Test(arguments: ["en_US", "zh_CN", "de_DE"])
@MainActor func theDetailsOfARowNeverReachItsCounts(_ locale: String) throws {
    let list = ListView(frame: .zero)
    list.timekeeper = try timekeeper(locale)
    let dates = [
        try date(2026, 12, 29, 11, 22), try date(2026, 12, 17), try date(2026, 5, 14), try date(2025, 5, 14),
    ]
    let projects: [String?] = [nil, "api", "better-git-app", "A project with a long name"]
    let states: [String?] = [nil, "head-7", "earlier"]
    let sizes: [(Int, Int)] = [(1, 1), (1_234, 987), (10_697, 10_077), (1_234_567, 987_654)]
    for date in dates {
        for project in projects {
            for state in states {
                for size in sizes {
                    let row = row(date, project: project, reviewed: state, counts: size)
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
    let place = "\(whole.map(\.piece.text) + row.trailing.map(\.text)) in \(width)"
    let (last, first) = (try #require(details.last), try #require(trailing.first))
    #expect(last.end + 10 <= first.x + 0.01, "\(place)")
    #expect(zip(details, details.dropFirst()).allSatisfy { $0.end + 7 <= $1.x + 0.01 }, "\(place)")
    #expect(trailing.count == 2 && abs(trailing[1].end - line(width).maxX) < 0.01, "\(place)")
    // The time is whole, and who it is from and whether it was read are there.
    let (times, all) = (details.filter { $0.piece.isFirm }, whole.filter { $0.piece.isFirm })
    #expect(times.count == 1 && times.map(\.piece.text) == all.map(\.piece.text), "\(place)")
    #expect(times.map(\.room) == all.map(\.room), "\(place)")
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
    list.timekeeper = try timekeeper(locale)
    let exact = ["+\(10_697.grouped)", "−\(10_077.grouped)"]
    // Next to a count of days there is room for every digit, and next to a date with its year there is not.
    let cases: [(Date, [String]?)] = [
        (try date(2026, 12, 17), exact), (try date(2026, 5, 14), nil), (try date(2025, 5, 14), ["+11k", "−10k"]),
    ]
    for (date, counts) in cases {
        let row = row(date, counts: (10_697, 10_077))
        let text = list.timekeeper.moment(of: date).text
        list.show([row], key: text, selection: nil)
        let (details, trailing) = list.foot(of: row, in: line(268))
        let (last, first) = (try #require(details.last), try #require(trailing.first))
        #expect(last.piece.symbol != nil && details.contains { $0.piece.text == text })
        #expect(counts == nil || trailing.map(\.piece.text) == counts)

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

        // Every digit is there, if not in the row then for the pointer, and always for those who listen.
        let tip = list.view(list, stringForToolTip: 0, point: NSPoint(x: first.x + 4, y: 39), userData: nil)
        #expect(first.piece.text == exact[0] || tip == exact[0])
        let element = try #require(list.accessibilityChildren()?.first as? NSAccessibilityElement)
        #expect(element.accessibilityLabel()?.contains(exact[0]) == true)
    }
}

@Test @MainActor func onlyTheRowsInViewAreToldTheTime() async throws {
    let place = try Place("GMT")
    let (center, watch) = (NotificationCenter(), Watch(try place.date(2026, 12, 29)))
    let start = watch.time
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
    let scroll = ListScrollView()
    window.contentView = scroll
    scroll.tile()
    let list = scroll.list
    list.timekeeper = place.timekeeper(watch, center)
    func rows() -> [Row] {
        (0..<5_000).map { number in
            let pull = PullRequest.fixture(number, updated: start.addingTimeInterval(Double(-number) * 60))
            return Row.pull(.pull(number), pull, project: nil, reviewed: nil, face: .missing)
        }
    }
    list.show(rows(), key: "pulls", selection: nil)
    #expect(list.accessibilityChildren()?.count == 5_000 && watch.looks == 0 && !list.isFollowingTime)

    let area = NSRect(x: 0, y: 0, width: 320, height: 400)
    let bitmap = try #require(list.bitmapImageRepForCachingDisplay(in: area))
    let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    func draw() {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        list.draw(area)
        NSGraphicsContext.restoreGraphicsState()
    }
    draw()
    // Rows are 56 high, so eight of them are in view.
    #expect(watch.looks == 8 && list.isFollowingTime)

    // The list is told when the times read differently, and its rows are still the same.
    watch.time = start.addingTimeInterval(60)
    center.post(name: .NSSystemClockDidChange, object: nil)
    try await reach { !list.isFollowingTime }
    #expect(list.rows == rows() && watch.looks == 8)
    draw()
    #expect(watch.looks == 16 && list.isFollowingTime)
    let time = list.foot(of: list.rows[0], in: line(300)).details.last?.piece
    #expect(time?.text == "1m" && time?.date == start)
}

@Test func roughCountsKeepWhatMatters() {
    let counts = [0, 999, 1_000, 10_077, 10_697, 999_499, 999_500, 12_345_678]
    #expect(counts.map(\.rough) == ["0", "999", "1k", "10k", "11k", "999k", "1M", "12M"])
    #expect(1_234.rough == "\(1.2.formatted())k")
}
