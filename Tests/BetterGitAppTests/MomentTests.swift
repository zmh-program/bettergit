import Foundation
import Observation
import Synchronization
import Testing

@testable import BetterGitApp

@Test func todayIsToldInMinutesAndHours() throws {
    let place = try Place()
    let now = try place.date(2026, 12, 29, 23, 30)
    let times: [(ago: Double, text: String, distance: String)] = [
        (0, "now", "just now"), (59, "now", "just now"), (60, "1m", "1 minute ago"),
        (38 * 60 + 59, "38m", "38 minutes ago"), (59 * 60 + 59, "59m", "59 minutes ago"), (3_600, "1h", "1 hour ago"),
        (3 * 3_600 - 1, "2h", "2 hours ago"), (23.5 * 3_600, "23h", "23 hours ago"),
    ]
    for time in times {
        let moment = place.moment(now.addingTimeInterval(-time.ago), at: now)
        #expect(moment.text == time.text && moment.distance == time.distance)
    }
    // A clock that runs ahead elsewhere can name a time that is still to come.
    #expect(try place.moment(place.date(2026, 12, 29, 23, 45), at: now).text == "now")
}

@Test func yesterdayIsADayAgoInAnyMonth() throws {
    let place = try Place()
    let days = [
        (try place.date(2026, 12, 28, 23, 59), try place.date(2026, 12, 29, 0, 1)),
        (try place.date(2026, 12, 28, 0, 1), try place.date(2026, 12, 29, 23, 59)),
        (try place.date(2026, 11, 30), try place.date(2026, 12, 1)),
        (try place.date(2027, 2, 28), try place.date(2027, 3, 1)),
        (try place.date(2026, 12, 31), try place.date(2027, 1, 1)),
    ]
    for (date, now) in days {
        let moment = place.moment(date, at: now)
        #expect(moment.text == "1d" && moment.distance == "1 day ago")
    }
}

@Test func daysAreCountedWithinTheMonth() throws {
    let place = try Place()
    let now = try place.date(2026, 12, 29, 9)
    #expect(try place.moment(place.date(2026, 12, 27, 23, 59), at: now).text == "2d")
    let moment = try place.moment(place.date(2026, 12, 17), at: now)
    #expect(moment.text == "12d" && moment.distance == "12 days ago")
    #expect(try place.moment(place.date(2026, 12, 1, 0), at: place.date(2026, 12, 31, 23, 59)).text == "30d")
}

@Test func anotherMonthIsADateWithoutACount() throws {
    let place = try Place()
    let now = try place.date(2026, 12, 29, 9)
    let moment = try place.moment(place.date(2026, 11, 23), at: now)
    #expect(moment.text == "Nov 23" && moment.distance == nil)
    #expect(try place.moment(place.date(2026, 1, 3), at: now).text == "Jan 3")
    // Two days ago is already enough.
    #expect(try place.moment(place.date(2026, 11, 29, 23, 59), at: place.date(2026, 12, 1, 0, 1)).text == "Nov 29")
    // The year is named when it is another one, however long ago that was.
    #expect(try place.moment(place.date(2025, 12, 29), at: now).text == "Dec 29, 2025")
    #expect(try place.moment(place.date(2026, 12, 30), at: place.date(2027, 1, 1)).text == "Dec 30, 2026")
    // A day that is still to come is not counted either.
    #expect(try place.moment(place.date(2026, 12, 30, 0, 1), at: now).text == "Dec 30")
    #expect(try place.moment(place.date(2027, 1, 1), at: now).text == "Jan 1, 2027")
}

@Test func daysAndMonthsAreThoseOfTheReader() throws {
    let (zurich, york, tokyo) = (try Place(), try Place("America/New_York"), try Place("Asia/Tokyo"))
    let late = try zurich.date(2026, 12, 28, 23, 59)
    #expect(zurich.moment(late, at: late.addingTimeInterval(30)).text == "now")
    let next = late.addingTimeInterval(120)
    #expect(zurich.moment(late, at: next).text == "1d")
    // At the same time it is still the afternoon in New York, and the morning after in Tokyo.
    #expect(york.moment(late, at: next).text == "2m" && tokyo.moment(late, at: next).text == "2m")

    let (first, now) = (try zurich.date(2026, 12, 1, 0, 30), try zurich.date(2026, 12, 3))
    #expect(zurich.moment(first, at: now).text == "2d" && york.moment(first, at: now).text == "Nov 30")
}

@Test func daysOfAnotherLengthCountAsOne() throws {
    let place = try Place()
    // One hour less in March, and one more in October.
    #expect(try place.moment(place.date(2026, 3, 28, 23), at: place.date(2026, 3, 30, 0, 10)).text == "2d")
    #expect(try place.moment(place.date(2026, 10, 24, 23), at: place.date(2026, 10, 26, 0, 10)).text == "2d")
    #expect(try place.moment(place.date(2026, 10, 25, 0, 10), at: place.date(2026, 10, 25, 23, 50)).text == "24h")
    // This day began at one o'clock.
    let coast = try Place("America/Sao_Paulo")
    #expect(try coast.moment(coast.date(2018, 11, 4), at: coast.date(2018, 11, 5)).text == "1d")
    #expect(try coast.moment(coast.date(2018, 11, 3), at: coast.date(2018, 11, 4)).text == "1d")
}

@Test func aTimeHoldsUntilItReadsDifferently() throws {
    let place = try Place()
    let date = try place.date(2026, 12, 29, 21, 58).addingTimeInterval(30)
    var now = date
    var texts: [String] = []
    for _ in 0..<65 {
        let moment = place.moment(date, at: now)
        texts.append(moment.text)
        try #require(moment.until > now)
        #expect(place.moment(date, at: moment.until.addingTimeInterval(-0.01)).text == moment.text)
        now = moment.until
    }
    // Midnight comes before three hours are full, and the new year before three days are counted.
    let minutes = (1...59).map { "\($0)m" }
    #expect(texts == ["now"] + minutes + ["1h", "2h", "1d", "2d", "Dec 29, 2026"])
}

private final class Bell: Sendable {
    private let rings = Mutex(0)
    var count: Int { rings.withLock { $0 } }
    func ring() { rings.withLock { $0 += 1 } }
}

@MainActor private func read(_ date: Date, from timekeeper: Timekeeper, _ bell: Bell) -> String {
    withObservationTracking {
        timekeeper.moment(of: date).text
    } onChange: {
        bell.ring()
    }
}

@Test(arguments: [
    Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
    NSLocale.currentLocaleDidChangeNotification,
])
@MainActor func whatIsKnownIsForgottenWhenTheClockIsAnother(_ name: Notification.Name) async throws {
    let place = try Place()
    let (center, bell, watch) = (NotificationCenter(), Bell(), Watch(try place.date(2026, 12, 29, 12)))
    let timekeeper = place.timekeeper(watch, center)
    let date = try place.date(2026, 12, 29, 11)
    #expect(read(date, from: timekeeper, bell) == "1h")
    // Every change is told anew, also when the clock is set back.
    for (round, minute) in [(1, 20), (2, 10)] {
        watch.time = try place.date(2026, 12, 29, 11, minute)
        #expect(bell.count == round - 1)
        center.post(name: name, object: nil)
        try await reach { bell.count == round }
        #expect(read(date, from: timekeeper, bell) == "\(minute)m")
    }
}

// The clock runs from half a second before the change. Other times that change later do not hold it up.
@MainActor private func expectChange(
    of date: Date, from old: String, to new: String, at change: Date, in place: Place
) async throws {
    let (start, bell) = (Date.now, Bell())
    let timekeeper = Timekeeper(NotificationCenter(), calendar: place.calendar, locale: place.locale) {
        change.addingTimeInterval(Date.now.timeIntervalSince(start) - 0.5)
    }
    _ = timekeeper.moment(of: change.addingTimeInterval(-20 * 86_400))
    #expect(read(date, from: timekeeper, bell) == old)
    _ = timekeeper.moment(of: change.addingTimeInterval(-40 * 86_400))
    #expect(timekeeper.turns == 0)
    try await reach { bell.count == 1 }
    try await reach { timekeeper.moment(of: date).text == new }
}

@Test @MainActor func aTimeIsToldAgainAsSoonAsItReadsDifferently() async throws {
    let place = try Place()
    let noon = try place.date(2026, 12, 29)
    try await expectChange(of: noon.addingTimeInterval(-60), from: "now", to: "1m", at: noon, in: place)
}

@Test @MainActor func aDayIsOverAtMidnight() async throws {
    let place = try Place()
    let midnight = try place.date(2026, 12, 30, 0)
    try await expectChange(of: place.date(2026, 12, 29, 21, 30), from: "2h", to: "1d", at: midnight, in: place)
}
