import Foundation

/// A wall-clock time as typed.
struct ClockLiteral {
    let hour: Int
    let minute: Int
    let second: Int
}

/// A day as typed, before it is placed in a zone.
enum DayLiteral {
    /// `today` 0, `tomorrow` 1, `yesterday` -1.
    case relative(Int)
    /// `friday` is the coming one, today included; `next friday` the first
    /// after today; `last friday` the last before it.
    case weekday(Int, WeekdayMode)
    /// `dec 25`, `2026-12-25`, `12/25`. `order` says how a numeric date was
    /// read, which the row then shows.
    case calendar(year: Int?, month: Int, day: Int, order: String?)
}

enum WeekdayMode {
    case coming
    case next
    case last
}

/// A moment as typed: `now`, `tomorrow 9am`, `dec 20 3pm`, `15:00`.
struct MomentLiteral {
    var day: DayLiteral?
    var clock: ClockLiteral?
    var isNow = false

    var isTimed: Bool {
        isNow || clock != nil
    }

    /// `now` or `today` alone: what the Time list already answers.
    var isPlainNow: Bool {
        if isNow {
            return true
        }

        if clock == nil, case .relative(0) = day {
            return true
        }

        return false
    }

    /// A clock with no day, which a span may carry past midnight.
    var isClockOnly: Bool {
        day == nil && clock != nil
    }

    /// A calendar date typed without its year, which `until` may move to
    /// next year and `since` to last.
    var lacksYear: Bool {
        if case let .calendar(year, _, _, _) = day {
            return year == nil
        }

        return false
    }

    var order: String? {
        if case let .calendar(_, _, _, order) = day {
            return order
        }

        return nil
    }

    /// The moment in `zone`, counted from today there.
    func resolve(in zone: TimeZone, now: Date) -> Date? {
        if isNow {
            return now
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: now)
        var date = today

        switch day {
        case nil:
            break
        case let .relative(offset):
            guard let moved = calendar.date(byAdding: .day, value: offset, to: today) else {
                return nil
            }

            date = moved
        case let .weekday(target, mode):
            let current = calendar.component(.weekday, from: today)
            let ahead = (target - current + 7) % 7
            let offset: Int

            switch mode {
            case .coming:
                offset = ahead
            case .next:
                offset = ahead == 0 ? 7 : ahead
            case .last:
                let back = (current - target + 7) % 7
                offset = -(back == 0 ? 7 : back)
            }

            guard let moved = calendar.date(byAdding: .day, value: offset, to: today) else {
                return nil
            }

            date = moved
        case let .calendar(year, month, day, _):
            let year = year ?? calendar.component(.year, from: now)

            // `Calendar` would quietly roll February 29 into March.
            guard let found = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                  calendar.component(.month, from: found) == month,
                  calendar.component(.day, from: found) == day else {
                return nil
            }

            date = found
        }

        guard let clock else {
            return date
        }

        return calendar.date(bySettingHour: clock.hour, minute: clock.minute, second: clock.second, of: date)
    }
}

/// A length of time as typed: `1h30m`, `2 days`, `an hour`.
struct DurationLiteral {
    var months = 0
    var days = 0
    var seconds: Double = 0
    var usesDays = false
    /// `5m`: minutes here, and metres to the unit converter.
    var bareM = false
    /// `1 hr 30 min`
    var short: [String] = []
    /// `1 hour 30 minutes`
    var long: [String] = []
}

/// The units a length of time is written in.
enum TimeUnit: CaseIterable {
    case second
    case minute
    case hour
    case day
    case week
    case month
    case year

    /// Months and years at their average length, for the only places a
    /// calendar cannot be used: comparing and converting.
    var seconds: Double {
        switch self {
        case .second: 1
        case .minute: 60
        case .hour: 3600
        case .day: 86400
        case .week: 604_800
        case .month: 2_629_746
        case .year: 31_556_952
        }
    }

    var name: String {
        switch self {
        case .second: "second"
        case .minute: "minute"
        case .hour: "hour"
        case .day: "day"
        case .week: "week"
        case .month: "month"
        case .year: "year"
        }
    }

    /// How the left side writes it: `1 hr 30 min`.
    func short(_ amount: Double) -> String {
        switch self {
        case .second: "sec"
        case .minute: "min"
        case .hour: "hr"
        case .day: amount == 1 ? "day" : "days"
        case .week: "wk"
        case .month: "mo"
        case .year: "yr"
        }
    }

    /// `mo` is months and `m` is minutes, which is the one place this syntax
    /// has to pick a side between the two; `m` as metres is a separate
    /// reading that the types choose between.
    static let names: [String: TimeUnit] = [
        "s": .second, "sec": .second, "secs": .second, "second": .second, "seconds": .second,
        "m": .minute, "min": .minute, "mins": .minute, "minute": .minute, "minutes": .minute,
        "h": .hour, "hr": .hour, "hrs": .hour, "hour": .hour, "hours": .hour,
        "d": .day, "day": .day, "days": .day,
        "w": .week, "wk": .week, "wks": .week, "week": .week, "weeks": .week,
        "mo": .month, "mon": .month, "month": .month, "months": .month,
        "y": .year, "yr": .year, "yrs": .year, "year": .year, "years": .year,
    ]
}

/// A zone as named in the text, and the abbreviation it was named by, which
/// the row repeats so `pst` is seen to mean Los Angeles.
struct NamedZone {
    let zone: TimeZone
    let abbreviation: String?

    /// Exact names only: a source zone guessed wrong silently moves the
    /// answer, so `tokio` is not Tokyo here.
    static func strict(_ typed: String) -> NamedZone? {
        guard !typed.isEmpty, let zone = try? TimeZoneResolver.resolve(typed) else {
            return nil
        }

        return NamedZone(zone: zone, abbreviation: abbreviation(typed, for: zone))
    }

    /// Exact names first, then the directory's search, which also finds a
    /// country: `in ecuador`. Three letters at least, below which a search
    /// matches nearly anything.
    static func searched(_ typed: String, locale: Locale) -> NamedZone? {
        if let exact = strict(typed) {
            return exact
        }

        guard typed.count >= 3, let match = TimeZoneDirectory.search(typed, limit: 1, locale: locale).first else {
            return nil
        }

        return NamedZone(zone: match.timeZone, abbreviation: nil)
    }

    private static func abbreviation(_ typed: String, for zone: TimeZone) -> String? {
        let upper = typed.uppercased()

        guard (2...5).contains(upper.count),
              upper.allSatisfy(\.isLetter),
              TimeZone(abbreviation: upper)?.identifier == zone.identifier else {
            return nil
        }

        return upper
    }
}

// MARK: - Reading literals

extension ExpressionParser {
    /// `now`, a day with an optional clock, or a clock with an optional day.
    mutating func momentLiteral() -> MomentLiteral? {
        let start = index

        if accept("now") {
            return MomentLiteral(isNow: true)
        }

        if let day = dayLiteral() {
            let beforeClock = index
            _ = accept("at")

            if let clock = clockLiteral() {
                return MomentLiteral(day: day, clock: clock)
            }

            index = beforeClock
            return MomentLiteral(day: day)
        }

        if let clock = clockLiteral() {
            let beforeDay = index
            _ = accept("on")

            if let day = dayLiteral() {
                return MomentLiteral(day: day, clock: clock)
            }

            index = beforeDay
            return MomentLiteral(clock: clock)
        }

        index = start
        return nil
    }

    /// `3pm`, `3:30 pm`, `15:00`, `noon`. A bare `3:45` is a clock only in
    /// the readings that take it as one; in the others it is hours and
    /// minutes.
    mutating func clockLiteral() -> ClockLiteral? {
        guard let token = peek else {
            return nil
        }

        let start = index

        switch token.kind {
        case .word where token.text == "noon":
            index += 1
            return ClockLiteral(hour: 12, minute: 0, second: 0)
        case .word where token.text == "midnight":
            index += 1
            return ClockLiteral(hour: 0, minute: 0, second: 0)
        case .number, .clock:
            let parts = token.raw.split(separator: ":").map { Int($0) }

            guard parts.allSatisfy({ $0 != nil }), let hour = parts.first ?? nil else {
                return nil
            }

            let minute = parts.count > 1 ? parts[1] ?? 0 : 0
            let second = parts.count > 2 ? parts[2] ?? 0 : 0
            index += 1

            let meridiem: Bool? = accept("am") ? false : accept("pm") ? true : nil

            guard minute < 60, second < 60, token.kind == .clock || meridiem != nil else {
                index = start
                return nil
            }

            if let afternoon = meridiem {
                guard (1...12).contains(hour) else {
                    index = start
                    return nil
                }

                return ClockLiteral(hour: hour % 12 + (afternoon ? 12 : 0), minute: minute, second: second)
            }

            guard hour < 24, readsAsMoment(token) else {
                index = start
                return nil
            }

            return ClockLiteral(hour: hour, minute: minute, second: second)
        default:
            return nil
        }
    }

    mutating func dayLiteral() -> DayLiteral? {
        guard let token = peek else {
            return nil
        }

        let start = index

        switch token.kind {
        case .word:
            switch token.text {
            case "today":
                index += 1
                return .relative(0)
            case "tomorrow":
                index += 1
                return .relative(1)
            case "yesterday":
                index += 1
                return .relative(-1)
            default:
                break
            }

            var mode = WeekdayMode.coming

            if accept("next") {
                mode = .next
            } else if accept("last") {
                mode = .last
            } else {
                _ = accept("this")
            }

            if let weekday = peek.flatMap({ $0.kind == .word ? Self.weekdays[$0.text] : nil }) {
                index += 1
                return .weekday(weekday, mode)
            }

            index = start

            // `dec 25`, `december 25 2026`, `dec 25, 2026`
            guard let month = Self.months[token.text], let day = dayNumber(peek(1)) else {
                return nil
            }

            index += 2
            _ = accept("st", "nd", "rd", "th")
            let year = yearNumber()

            return validDay(month: month, day: day) ? .calendar(year: year, month: month, day: day, order: nil) : nil
        case .number:
            // `25 dec`, `25th december 2026`
            guard let day = dayNumber(token) else {
                return nil
            }

            index += 1
            _ = accept("st", "nd", "rd", "th")

            guard let next = peek, next.kind == .word, let month = Self.months[next.text], validDay(month: month, day: day) else {
                index = start
                return nil
            }

            index += 1
            return .calendar(year: yearNumber(), month: month, day: day, order: nil)
        case .isoDate:
            let parts = token.raw.split(separator: "-").compactMap { Int($0) }

            guard parts.count == 3, validDay(month: parts[1], day: parts[2]) else {
                return nil
            }

            index += 1
            return .calendar(year: parts[0], month: parts[1], day: parts[2], order: nil)
        case .slashDate:
            return slashDay(token)
        default:
            return nil
        }
    }

    /// `12/25`, `25/12/2026`, `2026/12/25`: the reader's own order first, the
    /// other only when the reader's cannot be a date, as `25/12` cannot be
    /// month first. The row says which order was used.
    private mutating func slashDay(_ token: ExpressionToken) -> DayLiteral? {
        let texts = token.raw.split(separator: "/")
        let parts = texts.compactMap { Int($0) }

        guard parts.count == texts.count, parts.count >= 2 else {
            return nil
        }

        if parts.count == 3, texts[0].count == 4 {
            guard validDay(month: parts[1], day: parts[2]) else {
                return nil
            }

            index += 1
            return .calendar(year: parts[0], month: parts[1], day: parts[2], order: nil)
        }

        guard parts.count == 2 || texts[2].count == 4 else {
            return nil
        }

        let year = parts.count == 3 ? parts[2] : nil
        let monthDay = (month: parts[0], day: parts[1], order: "month/day")
        let dayMonth = (month: parts[1], day: parts[0], order: "day/month")

        for reading in context.format.monthFirst ? [monthDay, dayMonth] : [dayMonth, monthDay]
        where validDay(month: reading.month, day: reading.day) {
            index += 1
            return .calendar(year: year, month: reading.month, day: reading.day, order: reading.order)
        }

        return nil
    }

    private func dayNumber(_ token: ExpressionToken?) -> Int? {
        guard let token, token.kind == .number, !token.raw.contains("."),
              let day = Int(token.raw), (1...31).contains(day) else {
            return nil
        }

        return day
    }

    private mutating func yearNumber() -> Int? {
        let start = index
        _ = accept(",")

        guard let token = peek, token.kind == .number, token.raw.count == 4, let year = Int(token.raw) else {
            index = start
            return nil
        }

        index += 1
        return year
    }

    /// February 29 passes here and fails later in a year without one.
    private func validDay(month: Int, day: Int) -> Bool {
        let lengths = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...12).contains(month) && (1...lengths[month - 1]).contains(day)
    }

    static let weekdays: [String: Int] = [
        "sunday": 1, "sun": 1,
        "monday": 2, "mon": 2,
        "tuesday": 3, "tue": 3, "tues": 3,
        "wednesday": 4, "wed": 4,
        "thursday": 5, "thu": 5, "thur": 5, "thurs": 5,
        "friday": 6, "fri": 6,
        "saturday": 7, "sat": 7,
    ]

    static let months: [String: Int] = [
        "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
        "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6, "jul": 7, "july": 7,
        "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10, "nov": 11, "november": 11, "dec": 12, "december": 12,
    ]

    /// `1h30m`, `1 hour 30 minutes`, `2.5h`, `an hour`: amounts each with a
    /// unit of time. Stops before a unit that goes on (`km/hr`, `m/s`), which
    /// is a quantity, not a length of time.
    mutating func durationLiteral() -> DurationLiteral? {
        let start = index
        var literal = DurationLiteral()

        while let token = peek {
            let amount: Double

            if let number = token.number {
                amount = number
            } else if literal.short.isEmpty, token.isWord("a") || token.isWord("an") {
                amount = 1
            } else {
                break
            }

            guard let unitToken = peek(1), let unit = timeUnit(unitToken),
                  !(peek(2)?.isSymbol("/") == true && peek(3)?.kind == .word),
                  peek(2)?.isSymbol("^") != true else {
                break
            }

            index += 2

            switch unit {
            case .month, .year:
                // A fraction of a month has no length.
                guard amount == amount.rounded() else {
                    index = start
                    return nil
                }

                literal.months += Int(amount) * (unit == .year ? 12 : 1)
            case .day, .week:
                let days = amount * (unit == .week ? 7 : 1)
                let whole = days.rounded(.towardZero)
                literal.days += Int(whole)
                literal.seconds += (days - whole) * 86400
                literal.usesDays = true
            default:
                literal.seconds += amount * unit.seconds
            }

            literal.bareM = literal.bareM || unitToken.raw == "m"
            literal.short.append("\(Calculator.display(amount)) \(unit.short(amount))")
            literal.long.append(DurationText.count(amount, unit.name))
        }

        guard !literal.short.isEmpty else {
            index = start
            return nil
        }

        return literal
    }

    /// A word as a unit of time. `m` is minutes only in the readings that
    /// take it as minutes; in the others it is metres.
    func timeUnit(_ token: ExpressionToken) -> TimeUnit? {
        guard token.kind == .word, let unit = TimeUnit.names[token.text] else {
            return nil
        }

        if token.text == "m" {
            // `M` is never minutes, and `mo`'s lower case is the one taken.
            guard token.raw == "m", choices.minutes else {
                return nil
            }
        }

        return unit
    }

    /// The words that may name a zone, up to the next keyword or symbol, with
    /// an identifier's slashes kept: `Asia/Tokyo`, `new york`. Nil when there
    /// are none.
    mutating func zoneName() -> String? {
        let start = index
        var end = index

        while let token = peek(end - index) {
            if token.kind == .word, !Self.reserved.contains(token.text) {
                end += 1
                continue
            }

            // A slash between two words with no space is an identifier's.
            if token.isSymbol("/"), end > start,
               let before = tokens[safe: end - 1], let after = tokens[safe: end + 1], after.kind == .word,
               before.range.upperBound == token.range.lowerBound, token.range.upperBound == after.range.lowerBound {
                end += 1
                continue
            }

            break
        }

        guard end > start, tokens[end - 1].kind == .word else {
            return nil
        }

        index = end
        return String(context.text[tokens[start].range.lowerBound..<tokens[end - 1].range.upperBound])
    }

    private static let reserved: Set<String> = [
        "in", "to", "as", "into", "time", "and", "or", "not", "ago", "from", "after", "before",
        "until", "till", "since", "between", "x", "times", "at", "on", "of", "per", "true", "false",
    ]
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
