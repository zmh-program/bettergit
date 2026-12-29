import Foundation
import Observation
import Synchronization
import Testing

@testable import BetterGitApp

private struct Place {
    var calendar = Calendar(identifier: .gregorian)

    init(_ zone: String = "Europe/Zurich") throws { calendar.timeZone = try #require(TimeZone(identifier: zone)) }

    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) throws -> Date {
        try #require(
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    func moment(_ date: Date, at now: Date) -> Moment {
        Moment(date, now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
    }

    func words(_ date: Date, at now: Date) -> String {
        let moment = moment(date, at: now)
        return [moment.day, moment.age].compactMap { $0 }.joined(separator: " ")
    }
}

@Test func theDayStandsBeforeHowManyDaysAgoItWas() throws {
    let place = try Place()
    let now = try place.date(2026, 12, 29, 9)
    #expect(try place.words(place.date(2026, 12, 17), at: now) == "Dec 17 12d")
    #expect(try place.words(place.date(2026, 12, 29, 0, 1), at: now) == "Dec 29 0d")
    #expect(try place.words(place.date(2026, 1, 3), at: now) == "Jan 3 360d")
    let moment = try place.moment(place.date(2026, 12, 17, 15, 4), at: now)
    #expect(moment.full.contains("December 17, 2026") && moment.full.contains("3:04"))
    #expect(moment.distance == "12 days ago")
    #expect(try place.moment(place.date(2026, 12, 28), at: now).distance == "1 day ago")
    #expect(place.moment(now, at: now).distance == "today")
}

@Test func daysAreCountedFromMidnightToMidnightWhereTheReaderIs() throws {
    let place = try Place()
    let late = try place.date(2026, 12, 28, 23, 59)
    #expect(place.words(late, at: late.addingTimeInterval(30)) == "Dec 28 0d")
    #expect(place.words(late, at: late.addingTimeInterval(120)) == "Dec 28 1d")
    // At the same time it is still the afternoon in New York.
    #expect(try Place("America/New_York").words(late, at: late.addingTimeInterval(120)) == "Dec 28 0d")
    #expect(try Place("Asia/Tokyo").words(late, at: late.addingTimeInterval(120)) == "Dec 29 0d")
}

@Test func daysOfAnotherLengthCountAsOne() throws {
    let place = try Place()
    // One hour less in March, and one more in October.
    #expect(try place.words(place.date(2026, 3, 28, 23), at: place.date(2026, 3, 30, 0, 10)) == "Mar 28 2d")
    #expect(try place.words(place.date(2026, 10, 24, 23), at: place.date(2026, 10, 26, 0, 10)) == "Oct 24 2d")
    // This day began at one o'clock.
    let coast = try Place("America/Sao_Paulo")
    #expect(try coast.words(coast.date(2018, 11, 4), at: coast.date(2018, 11, 5)) == "Nov 4 1d")
    #expect(try coast.words(coast.date(2018, 11, 3), at: coast.date(2018, 11, 4)) == "Nov 3 1d")
}

@Test func afterAYearTheYearTakesThePlaceOfTheCount() throws {
    let place = try Place()
    let now = try place.date(2026, 12, 29, 9)
    #expect(try place.words(place.date(2025, 12, 29, 0, 1), at: now) == "Dec 29 365d")
    #expect(try place.words(place.date(2025, 12, 28, 23, 59), at: now) == "Dec 28, 2025")
    #expect(try place.moment(place.date(2025, 12, 28), at: now).distance == nil)
    // A year can have a day more, and the turn of the year alone does not make anything old.
    #expect(try place.words(place.date(2027, 3, 1), at: place.date(2028, 3, 1)) == "Mar 1 366d")
    #expect(try place.words(place.date(2026, 12, 30), at: place.date(2027, 1, 4)) == "Dec 30 5d")
}

@Test func aDayThatIsStillToComeIsNotCounted() throws {
    let place = try Place()
    let now = try place.date(2026, 12, 29, 9)
    #expect(try place.words(place.date(2026, 12, 29, 23), at: now) == "Dec 29 0d")
    #expect(try place.words(place.date(2026, 12, 30, 0, 1), at: now) == "Dec 30, 2026")
}

private final class Bell: Sendable {
    private let rings = Mutex(0)
    var count: Int { rings.withLock { $0 } }
    func ring() { rings.withLock { $0 += 1 } }
}

@Test(arguments: [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange])
@MainActor func whatShowsATimeIsToldWhenANewDayBegins(_ name: Notification.Name) async throws {
    let (center, bell) = (NotificationCenter(), Bell())
    let today = Today(center)
    // Every new day tells anew.
    for day in 1...2 {
        withObservationTracking {
            _ = today.now
        } onChange: {
            bell.ring()
        }
        #expect(bell.count == day - 1)
        center.post(name: name, object: nil)
        try await reach { bell.count == day }
    }
}
