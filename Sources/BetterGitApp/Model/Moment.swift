import Foundation
import Observation

// When something happened, the way it is shown everywhere: the day, and next to it how many days ago that was. After a
// year the count says little, so it goes, and the day names its year instead.
struct Moment: Equatable {
    let day: String
    let age: String?
    // The same for those who listen.
    let distance: String?
    // To the minute, for the pointer and for those who listen.
    let full: String

    init(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) {
        let today = calendar.startOfDay(for: now)
        let start = calendar.startOfDay(for: date)
        // Days are counted from one midnight to the next. Some of them are an hour longer or shorter than the others.
        let days = Int((today.timeIntervalSince(start) / 86_400).rounded())
        let limit = calendar.date(byAdding: .year, value: -1, to: today).map { calendar.startOfDay(for: $0) } ?? today
        // A clock that runs ahead elsewhere can name a day that is still to come.
        let isCounted = days >= 0 && start >= limit
        let zone = calendar.timeZone
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: zone).month(.abbreviated).day()
        day = date.formatted(isCounted ? style : style.year())
        if isCounted {
            age = "\(days)d"
            distance = days == 0 ? "today" : "\(Subject.count(days, "day")) ago"
        } else {
            (age, distance) = (nil, nil)
        }
        full = date.formatted(
            Date.FormatStyle(date: .long, time: .shortened, locale: locale, calendar: calendar, timeZone: zone))
    }
}

extension Date {
    // A view that shows this is drawn again when a new day begins.
    @MainActor var moment: Moment { Moment(self, now: Today.shared.now) }
}

// Knows when a new day begins, here or because the Mac has come to another time zone.
@MainActor @Observable final class Today {
    static let shared = Today()

    private var turns = 0

    var now: Date {
        _ = turns
        return .now
    }

    init(_ center: NotificationCenter = .default) {
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
            _ = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.turn() }
            }
        }
    }

    private func turn() { turns += 1 }
}
