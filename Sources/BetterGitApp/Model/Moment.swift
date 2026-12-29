import Foundation
import Observation

// When something happened, the way it is shown everywhere: as one short value. Today that is the minutes or hours since
// then, and yesterday it is a day. Before that the days are counted for as long as the month is the same, and in any
// other month the date says more.
struct Moment: Equatable {
    let text: String
    // The same in words, for those who listen. A date has none, as it speaks for itself.
    let distance: String?
    // The text holds until then, and never past midnight.
    let until: Date

    init(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) {
        let today = calendar.startOfDay(for: now)
        let tomorrow =
            calendar.date(byAdding: .day, value: 1, to: today).map { calendar.startOfDay(for: $0) }
            ?? today.addingTimeInterval(86_400)
        // Days are counted from one midnight to the next. Some of them are an hour longer or shorter than the others.
        let days = Int((today.timeIntervalSince(calendar.startOfDay(for: date)) / 86_400).rounded())
        let minutes = Int((now.timeIntervalSince(date) / 60).rounded(.down))
        var change = tomorrow
        if days == 0, minutes < 1 {
            // A clock that runs ahead elsewhere can name a time that is still to come.
            (text, distance) = ("now", "just now")
            change = date.addingTimeInterval(60)
        } else if days == 0, minutes < 60 {
            (text, distance) = ("\(minutes)m", "\(Subject.count(minutes, "minute")) ago")
            change = date.addingTimeInterval(Double(minutes + 1) * 60)
        } else if days == 0 {
            let hours = minutes / 60
            (text, distance) = ("\(hours)h", "\(Subject.count(hours, "hour")) ago")
            change = date.addingTimeInterval(Double(hours + 1) * 3_600)
        } else if days == 1 || days > 1 && calendar.isDate(date, equalTo: now, toGranularity: .month) {
            (text, distance) = ("\(days)d", "\(Subject.count(days, "day")) ago")
        } else {
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .month(.abbreviated).day()
            let isThisYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
            (text, distance) = (date.formatted(isThisYear ? style : style.year()), nil)
        }
        until = min(change, tomorrow)
    }
}

extension Date {
    // To the minute, for the pointer.
    var full: String { formatted(date: .long, time: .shortened) }

    // To the minute and how long ago that was, for those who listen.
    var spoken: String { [full, Moment(self, now: .now).distance].compactMap { $0 }.joined(separator: ", ") }
}

// Puts times into words, and tells every view that shows one when it is about to read differently. In between it
// sleeps, and it does not wake for a time that nobody has asked for since the last turn.
@MainActor @Observable final class Timekeeper {
    static let shared = Timekeeper()

    private(set) var turns = 0
    @ObservationIgnored private var known: [Date: Moment] = [:]
    @ObservationIgnored private var alarm: Date?
    @ObservationIgnored private var sleeper: Task<Void, Never>?
    private let now: @MainActor () -> Date
    private let calendar: Calendar?
    private let locale: Locale?

    init(
        _ center: NotificationCenter = .default, calendar: Calendar? = nil, locale: Locale? = nil,
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        (self.calendar, self.locale, self.now) = (calendar, locale, now)
        // Another day, place, clock or language can change what any time reads, whatever was known about it.
        let changes = [
            Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
            NSLocale.currentLocaleDidChangeNotification,
        ]
        for name in changes {
            _ = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.known = [:]
                    self?.turn()
                }
            }
        }
    }

    // Lists ask with every frame while they scroll, so an answer is kept for as long as it holds.
    func moment(of date: Date) -> Moment {
        _ = turns
        let time = now()
        if let moment = known[date], time < moment.until {
            wake(at: moment.until, from: time)
            return moment
        }
        let moment = Moment(date, now: time, calendar: calendar ?? .current, locale: locale ?? .current)
        if known.count > 4000 { known = [:] }
        known[date] = moment
        wake(at: moment.until, from: time)
        return moment
    }

    // The first change that is due counts. Changes that are close together are told together.
    private func wake(at date: Date, from time: Date) {
        if let alarm, alarm <= date { return }
        alarm = date
        sleeper?.cancel()
        let delay = max(date.timeIntervalSince(time), 0.5)
        sleeper = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(100)) } catch { return }
            self?.turn()
        }
    }

    private func turn() {
        sleeper?.cancel()
        (alarm, sleeper) = (nil, nil)
        turns += 1
    }
}
