import Foundation

/// How every time row writes a moment, so both sides of a row, and every kind
/// of row, read alike.
final class MomentFormat {
    let now: Date
    let localZone: TimeZone
    let locale: Locale
    /// Whether `12/25` is month first where the reader lives.
    let monthFirst: Bool

    private var formatters: [String: DateFormatter] = [:]

    init(now: Date, localZone: TimeZone, locale: Locale) {
        self.now = now
        self.localZone = localZone
        self.locale = locale

        let pattern = DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: locale) ?? "M/d"
        let month = pattern.firstIndex(of: "M")
        let day = pattern.firstIndex(of: "d")
        monthFirst = month.flatMap { month in day.map { month < $0 } } ?? true
    }

    func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.locale = locale
        return calendar
    }

    /// `3:00 PM`, or `15:00` where the reader's clock has no AM and PM.
    ///
    /// The system puts a narrow no-break space before `PM`, which pastes as
    /// an odd character almost anywhere; a plain space reads the same.
    func clock(_ date: Date, in zone: TimeZone) -> String {
        format(date, in: zone, template: "jmm").replacingOccurrences(of: "\u{202F}", with: " ")
    }

    /// `Today, Tue Dec 15`, `Fri, Dec 25`, `Fri, Dec 25, 2027`: the day is
    /// always said, since a clock alone hides that it is already tomorrow
    /// somewhere else.
    func day(_ date: Date, in zone: TimeZone) -> String {
        switch dayOffset(date, in: zone) {
        case 0:
            return "Today, \(compactDay(date, in: zone))"
        case 1:
            return "Tomorrow, \(compactDay(date, in: zone))"
        case -1:
            return "Yesterday, \(compactDay(date, in: zone))"
        default:
            return plainDay(date, in: zone)
        }
    }

    /// Whole days from today to the date, both read in the zone shown.
    ///
    /// Counted against the moment being worked from, not against the real
    /// clock: `isDateInToday` asks the system what day it is, which made every
    /// answer wrong whenever the two differed.
    func dayOffset(_ date: Date, in zone: TimeZone) -> Int {
        let calendar = calendar(zone)

        return calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: now),
            to: calendar.startOfDay(for: date)
        ).day ?? 0
    }

    /// `Fri, Dec 25`, with the year only when it is not this one.
    func plainDay(_ date: Date, in zone: TimeZone) -> String {
        format(date, in: zone, template: isThisYear(date, in: zone) ? "EEEMMMd" : "EEEMMMdyyyy")
    }

    /// `Tue Dec 15`: after `Today, ` a second comma reads as a list.
    func compactDay(_ date: Date, in zone: TimeZone) -> String {
        plainDay(date, in: zone).replacingOccurrences(of: ",", with: "")
    }

    /// `December 25, 2026`, which leaves no doubt which number was the month.
    func longDate(_ date: Date, in zone: TimeZone) -> String {
        format(date, in: zone, template: "MMMMdyyyy")
    }

    /// `Los Angeles (PST, UTC-8)`, `Rome (UTC+1)`, `Madrid (your zone, UTC+1)`.
    ///
    /// The offset is the one in force at `date`, so a summer answer says
    /// `UTC-7`. The abbreviation is shown only when it was typed, so the row
    /// echoes what it took `pst` to mean.
    func zoneLabel(_ zone: TimeZone, abbreviation: String?, at date: Date) -> String {
        let offset = ZoneClock.utcOffsetLabel(of: zone, at: date)

        guard let city = TimeZoneResolver.cityLabel(for: zone) else {
            guard let abbreviation, abbreviation != offset else {
                return offset
            }

            return "\(abbreviation) (\(offset))"
        }

        let notes = [
            abbreviation,
            zone.identifier == localZone.identifier ? "your zone" : nil,
            offset,
        ]

        return "\(city) (\(notes.compactMap { $0 }.joined(separator: ", ")))"
    }

    /// The zone's name alone, for text that is pasted elsewhere.
    func zoneName(_ zone: TimeZone, at date: Date) -> String {
        TimeZoneResolver.cityLabel(for: zone) ?? ZoneClock.utcOffsetLabel(of: zone, at: date)
    }

    /// `in 3 hours 20 minutes`, `2 days ago`, `now`.
    ///
    /// Under a day it counts the clock; beyond, it counts calendar days, so
    /// midnight on Christmas is `in 10 days` rather than `in 9 days` because
    /// of the hours left today. `byDay` counts days even when closer, for an
    /// answer that is a date and has no clock.
    func relative(_ date: Date, in zone: TimeZone, byDay: Bool = false) -> String {
        let delta = date.timeIntervalSince(now)
        let magnitude = abs(delta)
        let text: String

        if !byDay, magnitude < 60 {
            return "now"
        }

        if !byDay, magnitude < 24 * 3600 {
            text = DurationText.spelled(seconds: (magnitude / 60).rounded() * 60, useDays: false)
        } else {
            let days = dayOffset(date, in: zone)

            guard days != 0 || !byDay else {
                return "today"
            }

            if abs(days) >= 365 {
                let calendar = calendar(zone)
                let ends = [calendar.startOfDay(for: now), calendar.startOfDay(for: date)].sorted()
                let parts = calendar.dateComponents([.year, .month], from: ends[0], to: ends[1])
                text = [(parts.year ?? 0, "year"), (parts.month ?? 0, "month")]
                    .filter { $0.0 != 0 }
                    .map { DurationText.count(Double($0.0), $0.1) }
                    .joined(separator: " ")
            } else {
                text = DurationText.count(Double(max(abs(days), 1)), "day")
            }
        }

        return delta < 0 ? "\(text) ago" : "in \(text)"
    }

    /// `2026-12-25`, for the pasteboard.
    func isoDay(_ date: Date, in zone: TimeZone) -> String {
        format(date, in: zone, fixed: "yyyy-MM-dd")
    }

    /// `2026-12-25 15:00`, for the pasteboard.
    func isoMinute(_ date: Date, in zone: TimeZone) -> String {
        format(date, in: zone, fixed: "yyyy-MM-dd HH:mm")
    }

    /// `2026-12-15T10:15:00.123Z`, or `+01:00` away from UTC. `fraction` is
    /// the digits after the second as they were given, so nothing is rounded.
    func iso8601(_ date: Date, in zone: TimeZone, fraction: String = "") -> String {
        let stamp = format(date, in: zone, fixed: "yyyy-MM-dd'T'HH:mm:ss")
        let point = fraction.isEmpty ? "" : ".\(fraction)"
        let offset = zone.secondsFromGMT(for: date) == 0 ? "Z" : format(date, in: zone, fixed: "xxx")

        return stamp + point + offset
    }

    private func isThisYear(_ date: Date, in zone: TimeZone) -> Bool {
        let calendar = calendar(zone)
        return calendar.component(.year, from: date) == calendar.component(.year, from: now)
    }

    private func format(_ date: Date, in zone: TimeZone, template: String) -> String {
        let key = "t|\(template)|\(zone.identifier)"

        return formatter(key, zone: zone, locale: locale) {
            DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: locale) ?? "yyyy-MM-dd HH:mm"
        }.string(from: date)
    }

    /// Machine formats, which must not follow the reader's locale.
    private func format(_ date: Date, in zone: TimeZone, fixed: String) -> String {
        let key = "f|\(fixed)|\(zone.identifier)"

        return formatter(key, zone: zone, locale: Locale(identifier: "en_US_POSIX")) { fixed }.string(from: date)
    }

    private func formatter(
        _ key: String,
        zone: TimeZone,
        locale: Locale,
        pattern: () -> String
    ) -> DateFormatter {
        if let cached = formatters[key] {
            return cached
        }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = locale
        formatter.timeZone = zone
        formatter.dateFormat = pattern()
        formatters[key] = formatter

        return formatter
    }
}
