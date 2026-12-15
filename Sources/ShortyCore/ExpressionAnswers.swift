import Foundation

/// Everything typed into the box read as one expression language: numbers,
/// quantities, lengths of time, moments and true or false, with operators
/// that apply wherever the types make sense.
///
///     (1pm pst in utc) - 1hr          tomorrow at 10am + (100km / 20km/hr)
///     3pm pst in rome                 today at 10am + 5h > now + 12hr
///     9:15 to 17:40                   1h30m + 45m
///
/// Ambiguous tokens are read every way the types allow; the likelier
/// readings come first, so a wrong guess is in sight before it is copied.
public enum ExpressionAnswers {
    public static func answers(
        for text: String,
        now: Date,
        localTimeZone: TimeZone,
        locale: Locale
    ) -> [Answer] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            return []
        }

        let format = MomentFormat(now: now, localZone: localTimeZone, locale: locale)
        let rows = ExpressionRows(format: format)

        // Plain arithmetic has its own conventions for the left side and for
        // how sure it is, which the calculator keeps.
        var found = Calculator.answers(for: trimmed)

        for reading in readings(of: trimmed, format: format) {
            guard let row = rows.row(for: reading.term) else {
                continue
            }

            found.append(row.ranked(reading.rank))
        }

        var seen = Set<String>()

        return found
            .enumerated()
            .sorted { left, right in
                left.element.confidence == right.element.confidence
                    ? left.offset < right.offset
                    : left.element.confidence > right.element.confidence
            }
            .map(\.element)
            .filter { seen.insert($0.copyText).inserted }
    }

    /// Every reading of the text that type-checks, with how far each is from
    /// the likeliest: 0 for the likeliest, more for each less likely choice.
    static func readings(of text: String, format: MomentFormat) -> [(term: ExpressionTerm, rank: Int)] {
        guard let tokens = ExpressionTokenizer.tokens(text) else {
            return []
        }

        let context = ExpressionContext(text: text, format: format)
        var found: [(term: ExpressionTerm, penalty: Int)] = []

        for choice in choices(for: tokens) {
            let prepared = choice.choices.slashDates ? tokens : splitSlashes(tokens)
            var parser = ExpressionParser(tokens: prepared, context: context, choices: choice.choices)

            if let term = parser.parse() {
                found.append((term, choice.penalty))
            }

            // Only worth reading the other way when a zone made it matter.
            guard parser.askedWhichZone else {
                continue
            }

            var other = choice.choices
            other.inNamesSource = false
            var alternative = ExpressionParser(tokens: prepared, context: context, choices: other)

            if let term = alternative.parse() {
                found.append((term, choice.penalty + 2))
            }
        }

        guard let best = found.map(\.penalty).min() else {
            return []
        }

        return found
            .sorted { $0.penalty < $1.penalty }
            .map { ($0.term, $0.penalty - best) }
    }

    /// Each combination of readings for the ambiguous tokens, and how much
    /// less likely it is. Bare clocks are all clocks, or all lengths of time
    /// (`3:45 + 1:20`), or, with a few of them, a mixture (`3:45 + 1:20` as a
    /// clock plus a duration).
    private static func choices(for tokens: [ExpressionToken]) -> [(choices: ExpressionChoices, penalty: Int)] {
        let bareClocks = tokens.indices.filter { position in
            tokens[position].kind == .clock
                && !(tokens[safe: position + 1].map { $0.isWord("am") || $0.isWord("pm") } ?? false)
        }.map { tokens[$0].ordinal }

        var clockReadings: [(Set<Int>, Int)] = [(Set(bareClocks), 0)]

        if !bareClocks.isEmpty {
            clockReadings.append(([], 1))
        }

        if (2...3).contains(bareClocks.count) {
            for mask in 1..<(1 << bareClocks.count) - 1 {
                let moments = bareClocks.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
                clockReadings.append((Set(moments), 2))
            }
        }

        let hasM = tokens.contains { $0.kind == .word && $0.raw == "m" }
        let hasSlash = tokens.contains { $0.kind == .slashDate }
        let hasEpoch = tokens.contains { token in
            token.kind == .number && [10, 13].contains(token.raw.count) && token.raw.allSatisfy(\.isASCIIDigit)
        }

        var all: [(ExpressionChoices, Int)] = []

        for (clocks, clockPenalty) in clockReadings {
            for minutes in hasM ? [true, false] : [true] {
                for slashDates in hasSlash ? [true, false] : [true] {
                    for epochs in hasEpoch ? [false, true] : [false] {
                        let choices = ExpressionChoices(
                            momentClocks: clocks,
                            minutes: minutes,
                            slashDates: slashDates,
                            epochs: epochs
                        )
                        // A bare `m` is metres first; minutes when metres do
                        // not add up (`1h30m`, `now - 15m`) or as a second row.
                        let penalty = clockPenalty + (minutes ? 1 : 0) + (slashDates ? 0 : 1) + (epochs ? 1 : 0)
                        all.append((choices, penalty))
                    }
                }
            }
        }

        return all
    }

    /// `12/25` read as twelve divided by twenty-five.
    private static func splitSlashes(_ tokens: [ExpressionToken]) -> [ExpressionToken] {
        tokens.flatMap { token -> [ExpressionToken] in
            guard token.kind == .slashDate else {
                return [token]
            }

            var pieces: [ExpressionToken] = []

            for part in token.raw.split(separator: "/") {
                if !pieces.isEmpty {
                    pieces.append(ExpressionToken(kind: .symbol, raw: "/", text: "/", range: token.range, ordinal: token.ordinal))
                }

                pieces.append(ExpressionToken(kind: .number, raw: String(part), text: String(part), range: token.range, ordinal: token.ordinal))
            }

            return pieces
        }
    }
}

private extension Answer {
    /// A less likely reading, shown below the likeliest: 70 for the next
    /// choice, 50 beyond.
    func ranked(_ rank: Int) -> Answer {
        let confidence = rank == 0 ? self.confidence : rank == 1 ? min(self.confidence, 70) : min(self.confidence, 50)

        return Answer(
            kind: kind,
            question: question,
            questionDetail: questionDetail,
            value: value,
            valueDetail: valueDetail,
            copyText: copyText,
            confidence: confidence
        )
    }
}

/// How each kind of result is shown.
struct ExpressionRows {
    let format: MomentFormat

    func row(for term: ExpressionTerm) -> Answer? {
        switch term.value {
        case .number, .percent:
            // Plain arithmetic is the calculator's row; this one is for
            // numbers that came out of times or units: `8h / 30m`.
            guard term.involvesTime || term.involvesUnits, let number = term.value.asNumber, number.isFinite else {
                return nil
            }

            return Answer(
                kind: .arithmetic,
                question: term.text,
                value: Calculator.display(number),
                copyText: Calculator.plain(number),
                confidence: 90
            )
        case let .quantity(quantity):
            return quantityRow(quantity, term: term)
        case let .duration(duration):
            return durationRow(duration, term: term)
        case let .moment(moment):
            return momentRow(moment)
        case let .boolean(verdict):
            return Answer(
                kind: .boolean,
                question: verdict.question,
                questionDetail: verdict.questionDetail,
                value: "\(verdict.value)",
                valueDetail: verdict.difference,
                copyText: "\(verdict.value)",
                confidence: 90
            )
        }
    }

    // MARK: Quantities

    /// A lone `5 km` or `5 km in miles` is the unit converter's; this row is
    /// for sums and for units it does not know as one, such as `km/h`.
    private func quantityRow(_ quantity: Quantity, term: ExpressionTerm) -> Answer? {
        guard term.operators > 0 || (term.convertedUnit && term.composite), quantity.si.isFinite else {
            return nil
        }

        let value: String
        let copy: String

        if let target = quantity.target {
            // Two decimals, or four figures under one: `96.56 km/h`, not the
            // `96.56064` an exact conversion carries.
            let exact = (quantity.si - target.offset) / target.factor
            let places = abs(exact) >= 1 || exact == 0 ? 2 : max(2, 3 - Int(floor(log10(abs(exact)))))
            let scale = pow(10, Double(places))
            let amount = (exact * scale).rounded() / scale
            value = "\(Calculator.display(amount)) \(target.text)"
            copy = "\(Calculator.plain(amount)) \(target.text)"
        } else {
            guard let shown = UnitAnswers.display(
                siValue: quantity.si,
                dimension: quantity.dimension,
                preferring: quantity.unit,
                locale: format.locale
            ) else {
                return nil
            }

            value = shown.text
            copy = shown.copy
        }

        return Answer(kind: .unit, question: term.text, value: value, copyText: copy, confidence: 90)
    }

    // MARK: Lengths of time

    private func durationRow(_ duration: Duration, term: ExpressionTerm) -> Answer? {
        if let ends = duration.ends {
            return intervalRow(duration, ends: ends)
        }

        guard let total = duration.exactSeconds, total.isFinite else {
            return nil
        }

        let spelled = DurationText.spelled(seconds: total, useDays: duration.usesDays)

        if let target = duration.target {
            let value = DurationText.count(total / target.seconds, target.name)

            return Answer(
                kind: .duration,
                question: term.text,
                value: value,
                valueDetail: spelled == value ? nil : spelled,
                copyText: value,
                confidence: 90
            )
        }

        if duration.clockStyle {
            guard term.operators > 0 else {
                return nil
            }

            let value = DurationText.clockStyle(seconds: total)

            return Answer(
                kind: .duration,
                question: term.text,
                questionDetail: "hours:minutes",
                value: value,
                valueDetail: spelled,
                copyText: value,
                confidence: 90
            )
        }

        let confidence: Int

        if term.operators > 0 {
            confidence = 90
        } else {
            // Alone, only worth a row when it reads differently: `90m` is an
            // hour and a half, while `5m` would just say `5 minutes` back.
            guard spelled != duration.literal?.joined(separator: " ")
                    || DurationText.componentCount(seconds: total, useDays: duration.usesDays) >= 2 else {
                return nil
            }

            // Below the unit converter's `90m` as metres.
            confidence = duration.bareM ? 40 : 70
        }

        return Answer(
            kind: .duration,
            question: term.text,
            value: spelled,
            valueDetail: DurationText.detail(seconds: total, useDays: duration.usesDays),
            copyText: spelled,
            confidence: confidence
        )
    }

    /// The gap between two moments, both ends shown as understood.
    private func intervalRow(_ duration: Duration, ends: Duration.Ends) -> Answer? {
        let fromZone = shownZone(ends.from)
        let toZone = shownZone(ends.to)

        if ends.byDay {
            let days = duration.days
            let value = duration.target.map { DurationText.count(Double(days) * 86400 / $0.seconds, $0.name) }
                ?? DurationText.count(Double(days), "day")
            let weeks = abs(days) >= 7 ? weeksAndDays(days) : nil
            let weekdays = DurationText.count(Double(weekdayCount(from: ends.from.date, days: days, in: fromZone)), "weekday")

            return Answer(
                kind: .interval,
                question: "\(format.day(ends.from.date, in: fromZone)) → \(format.day(ends.to.date, in: toZone))",
                value: value,
                valueDetail: [weeks, weekdays].compactMap { $0 }.joined(separator: " · "),
                copyText: value,
                confidence: 90
            )
        }

        let seconds = duration.seconds
        let useDays = abs(seconds) >= 86400
        let value = duration.target.map { DurationText.count(seconds / $0.seconds, $0.name) }
            ?? DurationText.spelled(seconds: seconds, useDays: useDays)
        let fromDay = format.day(ends.from.date, in: fromZone)
        let toDay = format.day(ends.to.date, in: toZone)

        return Answer(
            kind: .interval,
            question: "\(format.clock(ends.from.date, in: fromZone)) → \(format.clock(ends.to.date, in: toZone))",
            questionDetail: fromDay == toDay ? fromDay : "\(fromDay) → \(toDay)",
            value: value,
            valueDetail: DurationText.detail(seconds: seconds, useDays: useDays),
            copyText: value,
            confidence: 90
        )
    }

    /// `6 weeks 5 days`, `1 week`.
    private func weeksAndDays(_ days: Int) -> String {
        let weeks = abs(days) / 7
        let rest = abs(days) % 7
        let text = [DurationText.count(Double(weeks), "week"), rest == 0 ? nil : DurationText.count(Double(rest), "day")]
            .compactMap { $0 }
            .joined(separator: " ")

        return days < 0 ? "-\(text)" : text
    }

    /// Monday to Friday, counting the first day and not the last, so a span
    /// from a Monday to the next Monday has five. Negative for a span back.
    private func weekdayCount(from start: Date, days: Int, in zone: TimeZone) -> Int {
        let calendar = format.calendar(zone)
        let length = abs(days)

        guard let first = calendar.date(byAdding: .day, value: days < 0 ? days : 0, to: calendar.startOfDay(for: start)) else {
            return 0
        }

        var count = length / 7 * 5

        for offset in (length / 7 * 7)..<length {
            guard let day = calendar.date(byAdding: .day, value: offset, to: first) else {
                continue
            }

            let weekday = calendar.component(.weekday, from: day)
            count += weekday == 1 || weekday == 7 ? 0 : 1
        }

        return days < 0 ? -count : count
    }

    // MARK: Moments

    /// A moment is shown in the zone it was moved into, and otherwise in
    /// yours, so `3pm pst` answers with your time.
    private func shownZone(_ moment: Moment) -> TimeZone {
        moment.converted ? moment.zone : format.localZone
    }

    private func momentRow(_ moment: Moment) -> Answer? {
        guard !moment.isEpoch || !moment.operations.isEmpty || moment.converted else {
            // The stamp reader answers a pasted epoch.
            return nil
        }

        if moment.operations.isEmpty {
            return moment.converted || moment.origin.named ? zoneRow(moment) : literalRow(moment)
        }

        return dateRow(moment)
    }

    /// A date or time typed alone: the date said in full, so the order a
    /// numeric one was read in is plain, and how far off it is.
    private func literalRow(_ moment: Moment) -> Answer? {
        guard let literal = moment.literal else {
            return nil
        }

        let zone = format.localZone

        // `now`: the clock, the day and the zone it is read in.
        if literal.isNow {
            return Answer(
                kind: .date,
                question: "now",
                questionDetail: format.zoneLabel(zone, abbreviation: nil, at: moment.date),
                value: format.clock(moment.date, in: zone),
                valueDetail: format.day(moment.date, in: zone),
                copyText: format.isoMinute(moment.date, in: zone),
                confidence: 90
            )
        }

        if !moment.timed {
            return Answer(
                kind: .date,
                question: format.longDate(moment.date, in: zone),
                questionDetail: literal.order,
                value: format.day(moment.date, in: zone),
                valueDetail: format.relative(moment.date, in: zone, byDay: true),
                copyText: format.isoDay(moment.date, in: zone),
                confidence: literal.order == nil ? 90 : 80
            )
        }

        return Answer(
            kind: .date,
            question: format.clock(moment.date, in: zone),
            questionDetail: format.day(moment.date, in: zone),
            value: format.relative(moment.date, in: zone),
            copyText: format.isoMinute(moment.date, in: zone),
            // A clock alone is a weak guess: `9:15` is as often a length.
            confidence: literal.isClockOnly ? 50 : 70
        )
    }

    /// The same moment in two zones, each with its day and its zone said in
    /// full, the assumed one included.
    private func zoneRow(_ moment: Moment) -> Answer? {
        let origin = moment.origin

        guard origin.timed else {
            return nil
        }

        let shown = shownZone(moment)
        let abbreviation = moment.converted ? moment.abbreviation : nil
        let clock = format.clock(moment.date, in: shown)

        return Answer(
            kind: .zoneTime,
            question: format.clock(origin.date, in: origin.zone),
            questionDetail: "\(format.day(origin.date, in: origin.zone)) · \(format.zoneLabel(origin.zone, abbreviation: origin.abbreviation, at: origin.date))",
            value: clock,
            valueDetail: "\(format.day(moment.date, in: shown)) · \(format.zoneLabel(shown, abbreviation: abbreviation, at: moment.date))",
            copyText: "\(clock), \(format.compactDay(moment.date, in: shown)) (\(format.zoneName(shown, at: moment.date)))",
            // Sure when both zones were named; one of them assumed, less so.
            confidence: origin.named && moment.converted ? 90 : 70
        )
    }

    /// A moment moved: where it started and what was done on the left, where
    /// it landed on the right.
    private func dateRow(_ moment: Moment) -> Answer {
        let origin = moment.origin
        let shown = shownZone(moment)
        let abbreviation = moment.converted ? moment.abbreviation : nil
        let zones = origin.named || moment.converted
        // Across zones the sum is done on the left, in the zone it started in,
        // and the arrow is only the change of zone: `london time - 10min`
        // reads 12:26 PM (from 12:36 PM − 10 minutes) → 4:26 PM London. Each
        // side is then a clock you can check against the other.
        let crossesZones = shown.identifier != origin.zone.identifier
        let leftDate = crossesZones ? moment.date : origin.date
        let operations = moment.operations.joined(separator: " ")
        let worked = crossesZones
            ? "\(origin.timed ? format.clock(origin.date, in: origin.zone) : format.day(origin.date, in: origin.zone)) \(operations)"
            : operations

        let questionDetail = [
            origin.timed ? format.day(leftDate, in: origin.zone) : nil,
            zones ? format.zoneLabel(origin.zone, abbreviation: origin.abbreviation, at: leftDate) : nil,
            worked,
        ]

        let valueDetail = [
            moment.timed ? format.day(moment.date, in: shown) : nil,
            zones ? format.zoneLabel(shown, abbreviation: abbreviation, at: moment.date) : nil,
            format.relative(moment.date, in: shown, byDay: !moment.timed),
        ]

        return Answer(
            kind: .date,
            question: origin.timed ? format.clock(leftDate, in: origin.zone) : format.day(leftDate, in: origin.zone),
            questionDetail: questionDetail.compactMap { $0 }.joined(separator: " · "),
            value: moment.timed ? format.clock(moment.date, in: shown) : format.day(moment.date, in: shown),
            valueDetail: valueDetail.compactMap { $0 }.joined(separator: " · "),
            copyText: moment.timed ? format.isoMinute(moment.date, in: shown) : format.isoDay(moment.date, in: shown),
            confidence: 90
        )
    }
}
