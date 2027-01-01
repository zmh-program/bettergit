import SwiftUI

// When something happened, as one short value. Today it is the minutes or hours since then, yesterday it is a day, and
// days are counted for as long as the month is the same. In any other month the date says more.
struct Moment: Equatable {
    let text: String
    let spoken: String

    init(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) {
        // Counted from one midnight to the next, as some days are an hour longer or shorter than the others.
        let days =
            calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
            ).day ?? 0
        let minutes = Int((now.timeIntervalSince(date) / 60).rounded(.down))
        func ago(_ count: Int, _ unit: String) -> String { "\(count.counted(unit)) ago" }
        // A clock that runs ahead elsewhere can name a time that is still to come.
        if days <= 0, minutes < 1 {
            (text, spoken) = ("now", "just now")
        } else if days <= 0, minutes < 60 {
            (text, spoken) = ("\(minutes)m", ago(minutes, "minute"))
        } else if days <= 0 {
            (text, spoken) = ("\(minutes / 60)h", ago(minutes / 60, "hour"))
        } else if days == 1 || calendar.isDate(date, equalTo: now, toGranularity: .month) {
            (text, spoken) = ("\(days)d", ago(days, "day"))
        } else {
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .month(.abbreviated).day()
            let isThisYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
            text = date.formatted(isThisYear ? style : style.year())
            spoken = text
        }
    }
}

extension Moment {
    // The title of a day, by the same rule.
    static func day(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String
    {
        if calendar.isDate(date, inSameDayAs: now) || date > now { return "Today" }
        let days = calendar.dateComponents([.day], from: date, to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 1 { return "Yesterday" }
        if calendar.isDate(date, equalTo: now, toGranularity: .month) { return "\(days) days ago" }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.wide).day()
        return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? style : style.year())
    }
}

struct TimeLabel: View {
    let date: Date

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let moment = Moment(date, now: .now)
            Text(moment.text).fontWeight(.regular).foregroundStyle(Color.muted).monospacedDigit()
                .whole().accessibilityLabel(moment.spoken)
        }
    }
}

extension Int {
    var grouped: String { (-999...999).contains(self) ? String(self) : formatted() }

    func counted(_ unit: String) -> String { "\(grouped) \(unit)\(self == 1 ? "" : "s")" }
}
