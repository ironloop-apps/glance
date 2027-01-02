import Foundation

enum DateText {
    /// "Today at 22:00", "Yesterday at 22:00", "Thu 03:00", else a short date.
    /// Works for past and future dates.
    static func moment(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = dayOffset(date, now: now, calendar: calendar)
        let time = date.formatted(date: .omitted, time: .shortened)
        switch days {
        case 0: return "Today at \(time)"
        case -1: return "Yesterday at \(time)"
        case 1: return "Tomorrow at \(time)"
        case -6...6: return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
        default: return date.formatted(date: .abbreviated, time: .shortened)
        }
    }

    /// The same, for the middle of a sentence.
    static func inline(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let text = moment(date, now: now, calendar: calendar)
        guard abs(dayOffset(date, now: now, calendar: calendar)) <= 1 else { return text }
        return text.prefix(1).lowercased() + text.dropFirst()
    }

    /// As short as it can be said of something ahead: "02:57" today or in the night to come, "Tue 17:04" within a week.
    static func ahead(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        // Nearer a day, "17:04" at 17:10 would look past.
        calendar.isDate(date, inSameDayAs: now) || date.timeIntervalSince(now) < 12 * 3600 ? date.formatted(date: .omitted, time: .shortened)
            : moment(date, now: now, calendar: calendar).replacingOccurrences(of: "Tomorrow at", with: date.formatted(.dateTime.weekday(.abbreviated)))
    }

    /// "today", "tomorrow", "in 12 days", "3 days ago".
    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = dayOffset(date, now: now, calendar: calendar)
        switch days {
        case 0: return "today"
        case 1: return "tomorrow"
        case -1: return "yesterday"
        case ..<0: return "\(-days) days ago"
        default: return "in \(days) days"
        }
    }

    static func duration(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0))
        if total >= 86_400 { return "\(total / 86_400)d \(total % 86_400 / 3_600)h" }
        if total >= 3_600 { return "\(total / 3_600)h \(total % 3_600 / 60)m" }
        if total >= 60 { return "\(total / 60)m \(total % 60)s" }
        return "\(total)s"
    }

    static func dayOffset(_ date: Date, now: Date, calendar: Calendar) -> Int {
        let from = calendar.startOfDay(for: now)
        let to = calendar.startOfDay(for: date)
        return calendar.dateComponents([.day], from: from, to: to).day ?? 0
    }
}
