import Foundation

/// A pasted machine timestamp, read as the moment it names: epoch seconds,
/// milliseconds, microseconds or nanoseconds, ISO 8601, an email or HTTP
/// date, what `date` prints, an access log's stamp.
///
/// A stamp has one reading, so it is answered here rather than by the
/// expression reader, whose digits and dashes would only misread it.
public enum TimestampAnswers {
    public static func answers(
        for text: String,
        now: Date,
        localTimeZone: TimeZone,
        locale: Locale
    ) -> [Answer] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let stamp = PastedStamp.parse(trimmed, localZone: localTimeZone) else {
            return []
        }

        return PastedStamp.answers(
            for: stamp,
            display: MomentFormat(now: now, localZone: localTimeZone, locale: locale)
        )
    }
}

/// A moment pasted in one of the forms machines write: epoch seconds or
/// milliseconds, ISO 8601, an email or HTTP date, a log line's stamp.
struct PastedStamp {
    /// The moment, to the whole second.
    let date: Date
    /// Digits after the second as they were given, trailing zeros dropped, so
    /// a pasted `.123` comes back as `.123` and not as binary noise.
    let fraction: String
    /// The zone the stamp was written in; nil when it named none and is read
    /// as local.
    let zone: TimeZone?
    /// `milliseconds` for an epoch, nil for a written date.
    let epochUnit: String?

    static func parse(_ text: String, localZone: TimeZone) -> PastedStamp? {
        if let epoch = epoch(text) {
            return epoch
        }

        let range = NSRange(text.startIndex..., in: text)

        if let match = iso.firstMatch(in: text, range: range) {
            return isoStamp(match, in: text, localZone: localZone)
        }

        if let match = rfc2822.firstMatch(in: text, range: range) {
            return written(
                year: group(match, 3, text), month: group(match, 2, text), day: group(match, 1, text),
                hour: group(match, 4, text), minute: group(match, 5, text), second: group(match, 6, text),
                zone: group(match, 7, text)
            )
        }

        if let match = unixDate.firstMatch(in: text, range: range) {
            return written(
                year: group(match, 7, text), month: group(match, 1, text), day: group(match, 2, text),
                hour: group(match, 3, text), minute: group(match, 4, text), second: group(match, 5, text),
                zone: group(match, 6, text)
            )
        }

        if let match = apache.firstMatch(in: text, range: range) {
            return written(
                year: group(match, 3, text), month: group(match, 2, text), day: group(match, 1, text),
                hour: group(match, 4, text), minute: group(match, 5, text), second: group(match, 6, text),
                zone: group(match, 7, text)
            )
        }

        return nil
    }

    /// The moment where it was written and where you are, then the same
    /// moment in the other machine form, since a pasted epoch is usually
    /// wanted as a date and a pasted date as an epoch.
    static func answers(for stamp: PastedStamp, display: MomentFormat) -> [Answer] {
        let utc = TimeZone(secondsFromGMT: 0) ?? display.localZone
        let date = stamp.date
        let source = stamp.epochUnit == nil ? stamp.zone ?? display.localZone : utc
        // A stamp with no zone is already in your time, so the conversion
        // worth showing is the other way, to UTC.
        let shown = stamp.zone == nil && stamp.epochUnit == nil ? utc : display.localZone

        let sourceNote: String

        if let unit = stamp.epochUnit {
            sourceNote = "epoch \(unit), UTC"
        } else if let zone = stamp.zone {
            sourceNote = ZoneClock.utcOffsetLabel(of: zone, at: date)
        } else {
            sourceNote = display.zoneLabel(source, abbreviation: nil, at: date)
        }

        let question = display.clock(date, in: source)
        let questionDetail = "\(display.plainDay(date, in: source)) · \(sourceNote)"

        let local = Answer(
            kind: .timestamp,
            question: question,
            questionDetail: questionDetail,
            value: display.clock(date, in: shown),
            valueDetail: [
                display.day(date, in: shown),
                display.zoneLabel(shown, abbreviation: nil, at: date),
                display.relative(date, in: shown),
            ].joined(separator: " · "),
            copyText: display.iso8601(date, in: shown, fraction: stamp.fraction),
            confidence: 90
        )

        let other: Answer

        if stamp.epochUnit != nil {
            let iso = display.iso8601(date, in: utc, fraction: stamp.fraction)
            other = Answer(
                kind: .timestamp,
                question: question,
                questionDetail: questionDetail,
                value: iso,
                valueDetail: "ISO 8601, UTC",
                copyText: iso,
                confidence: 80
            )
        } else {
            let seconds = String(Int64(date.timeIntervalSince1970)) + (stamp.fraction.isEmpty ? "" : ".\(stamp.fraction)")
            other = Answer(
                kind: .timestamp,
                question: question,
                questionDetail: questionDetail,
                value: seconds,
                valueDetail: "epoch seconds",
                copyText: seconds,
                confidence: 80
            )
        }

        return [local, other]
    }

    // MARK: - Epochs

    /// Seconds, milliseconds, microseconds or nanoseconds by their digit
    /// count: ten digits cover 2001 to 2286, and each finer unit adds three.
    /// The first ten digits are always the seconds, so the rest is the
    /// fraction exactly, with no division to lose a nanosecond.
    private static func epoch(_ text: String) -> PastedStamp? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)

        guard parts.count <= 2,
              let whole = parts.first,
              whole.allSatisfy(\.isASCIIDigit),
              parts.count == 1 || (whole.count == 10 && !parts[1].isEmpty && parts[1].allSatisfy(\.isASCIIDigit)) else {
            return nil
        }

        let units = [10: "seconds", 13: "milliseconds", 16: "microseconds", 19: "nanoseconds"]

        guard let unit = units[whole.count], let seconds = Int64(whole.prefix(10)) else {
            return nil
        }

        let fraction = parts.count == 2 ? String(parts[1]) : String(whole.dropFirst(10))

        return PastedStamp(
            date: Date(timeIntervalSince1970: TimeInterval(seconds)),
            fraction: trimmedFraction(fraction),
            zone: TimeZone(secondsFromGMT: 0),
            epochUnit: unit
        )
    }

    // MARK: - Written dates

    /// `2026-12-15T10:15:00Z`, `2026-12-15 10:15:00,123`, `...+05:30`.
    /// Without a `T`, a zone or seconds it is not a stamp: `2026-12-25 15:00`
    /// is a date someone typed, which the date reader answers.
    private static let iso = try! NSRegularExpression(
        pattern: #"^(\d{4})-(\d{2})-(\d{2})(t|\s+)(\d{1,2}):(\d{2})(?::(\d{2})(?:[.,](\d{1,9}))?)?\s*(z|utc|gmt|[+-]\d{2}(?::?\d{2})?)?$"#,
        options: [.caseInsensitive]
    )

    /// `Tue, 15 Dec 2026 10:15:00 +0000`, and HTTP's `... GMT`.
    private static let rfc2822 = try! NSRegularExpression(
        pattern: #"^(?:[a-z]{3},?\s+)?(\d{1,2})\s+([a-z]{3})\s+(\d{4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s+([+-]\d{4}|[a-z]{1,5})$"#,
        options: [.caseInsensitive]
    )

    /// `Tue Dec 15 10:15:00 UTC 2026`, what `date` prints.
    private static let unixDate = try! NSRegularExpression(
        pattern: #"^[a-z]{3}\s+([a-z]{3})\s+(\d{1,2})\s+(\d{1,2}):(\d{2}):(\d{2})\s+([a-z]{2,5})\s+(\d{4})$"#,
        options: [.caseInsensitive]
    )

    /// `15/Dec/2026:10:15:00 +0000`, an Apache or nginx access log.
    private static let apache = try! NSRegularExpression(
        pattern: #"^\[?(\d{1,2})/([a-z]{3})/(\d{4}):(\d{2}):(\d{2}):(\d{2})\s+([+-]\d{4})\]?$"#,
        options: [.caseInsensitive]
    )

    private static func isoStamp(_ match: NSTextCheckingResult, in text: String, localZone: TimeZone) -> PastedStamp? {
        let separator = group(match, 4, text) ?? ""
        let seconds = group(match, 7, text)
        let zoneText = group(match, 9, text)

        guard separator.lowercased() == "t" || seconds != nil || zoneText != nil else {
            return nil
        }

        let zone: TimeZone?

        if let zoneText {
            guard let parsed = self.zone(zoneText) else {
                return nil
            }

            zone = parsed
        } else {
            zone = nil
        }

        guard let date = moment(
            year: group(match, 1, text), month: group(match, 2, text).flatMap { Int($0) },
            day: group(match, 3, text), hour: group(match, 5, text), minute: group(match, 6, text),
            second: seconds ?? "0", zone: zone ?? localZone
        ) else {
            return nil
        }

        return PastedStamp(date: date, fraction: trimmedFraction(group(match, 8, text) ?? ""), zone: zone, epochUnit: nil)
    }

    private static func written(
        year: String?,
        month: String?,
        day: String?,
        hour: String?,
        minute: String?,
        second: String?,
        zone zoneText: String?
    ) -> PastedStamp? {
        guard let monthName = month?.lowercased(),
              let monthNumber = months.firstIndex(of: monthName),
              let zoneText,
              let zone = zone(zoneText),
              let date = moment(
                  year: year, month: monthNumber + 1, day: day, hour: hour,
                  minute: minute, second: second ?? "0", zone: zone
              ) else {
            return nil
        }

        return PastedStamp(date: date, fraction: "", zone: zone, epochUnit: nil)
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// The fixed offsets RFC 2822 gives its named zones; any other name is
    /// looked up as an abbreviation, which follows that zone's daylight
    /// saving.
    private static let namedOffsets: [String: Int] = [
        "Z": 0, "UT": 0, "UTC": 0, "GMT": 0,
        "EST": -5, "EDT": -4, "CST": -6, "CDT": -5,
        "MST": -7, "MDT": -6, "PST": -8, "PDT": -7,
    ]

    /// `+0530`, `+05:30`, `-08`, `GMT`, `CET`.
    private static func zone(_ text: String) -> TimeZone? {
        let upper = text.uppercased()

        if let hours = namedOffsets[upper] {
            return TimeZone(secondsFromGMT: hours * 3600)
        }

        guard let sign = upper.first, sign == "+" || sign == "-" else {
            return TimeZone(abbreviation: upper)
        }

        let digits = upper.dropFirst().filter { $0 != ":" }

        guard digits.count == 2 || digits.count == 4,
              let hours = Int(digits.prefix(2)),
              let minutes = Int(digits.dropFirst(2).isEmpty ? "0" : String(digits.dropFirst(2))),
              hours <= 14, minutes < 60 else {
            return nil
        }

        let seconds = (hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)

        return TimeZone(secondsFromGMT: seconds)
    }

    /// The moment the fields name in `zone`, or nil when they name no real
    /// one: `Calendar` would quietly roll February 30 into March.
    private static func moment(
        year: String?,
        month: Int?,
        day: String?,
        hour: String?,
        minute: String?,
        second: String,
        zone: TimeZone
    ) -> Date? {
        guard let year = year.flatMap({ Int($0) }),
              let month,
              let day = day.flatMap({ Int($0) }),
              let hour = hour.flatMap({ Int($0) }),
              let minute = minute.flatMap({ Int($0) }),
              let second = Int(second),
              hour < 24, minute < 60, second < 60 else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone

        let wanted = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)

        guard let date = calendar.date(from: wanted) else {
            return nil
        }

        let read = calendar.dateComponents([.year, .month, .day], from: date)

        guard read.year == year, read.month == month, read.day == day else {
            return nil
        }

        return date
    }

    private static func trimmedFraction(_ digits: String) -> String {
        String(digits.reversed().drop { $0 == "0" }.reversed())
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, _ text: String) -> String? {
        let range = match.range(at: index)

        guard range.location != NSNotFound, let found = Range(range, in: text) else {
            return nil
        }

        return String(text[found])
    }
}
