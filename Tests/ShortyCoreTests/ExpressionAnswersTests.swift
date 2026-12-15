import XCTest
@testable import ShortyCore

/// The typed expression language, as proposed: one grammar, values that are
/// numbers, quantities, durations, moments or booleans, and operators that
/// apply only where the types make sense.
final class ExpressionAnswersTests: XCTestCase {
    /// Tuesday 2026-12-15 10:15 UTC: winter, so Los Angeles is UTC-8 and
    /// Madrid, where the reader is, UTC+1.
    private let now = Date(timeIntervalSince1970: 1_797_329_700)
    private let madrid = TimeZone(identifier: "Europe/Madrid")!

    private func rows(_ text: String, locale: String = "en_US") -> [Answer] {
        ExpressionAnswers.answers(for: text, now: now, localTimeZone: madrid, locale: Locale(identifier: locale))
    }

    private func top(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws -> Answer {
        try XCTUnwrap(rows(text).first, "`\(text)` had no answer", file: file, line: line)
    }

    // MARK: Time in a zone

    func testANamedTimeInOneZoneShownInAnother() throws {
        let row = try top("3pm pst in rome")
        XCTAssertEqual(row.kind, .zoneTime)
        XCTAssertEqual(row.question, "3:00 PM")
        XCTAssertEqual(row.questionDetail, "Today, Tue Dec 15 · Los Angeles (PST, UTC-8)")
        XCTAssertEqual(row.value, "12:00 AM")
        XCTAssertEqual(row.valueDetail, "Tomorrow, Wed Dec 16 · Rome (UTC+1)")
        XCTAssertEqual(row.copyText, "12:00 AM, Wed Dec 16 (Rome)")
        XCTAssertEqual(row.confidence, 90)
    }

    func testWithNoTargetTheAnswerIsInYourZone() throws {
        let row = try top("3pm pst")
        XCTAssertEqual(row.value, "12:00 AM")
        XCTAssertEqual(row.valueDetail, "Tomorrow, Wed Dec 16 · Madrid (your zone, UTC+1)")
        XCTAssertEqual(row.confidence, 70)
    }

    func testMultiWordZonesAndTo() throws {
        let row = try top("15:00 tokyo to new york")
        XCTAssertEqual(row.questionDetail, "Today, Tue Dec 15 · Tokyo (UTC+9)")
        XCTAssertEqual(row.value, "1:00 AM")
        XCTAssertEqual(row.valueDetail, "Today, Tue Dec 15 · New York (UTC-5)")
        XCTAssertEqual(try top("noon cet in nyc").questionDetail, "Today, Tue Dec 15 · Paris (CET, UTC+1)")
        XCTAssertEqual(try top("noon cet in nyc").value, "6:00 AM")
    }

    /// A time followed by `in` a zone is that zone's time, shown in yours;
    /// the other reading comes second, so a wrong guess is in sight.
    func testATimeInAZoneIsThatZonesTimeShownInYours() throws {
        let answers = rows("tomorrow 9am in london")
        let first = try XCTUnwrap(answers.first)
        XCTAssertEqual(first.question, "9:00 AM")
        XCTAssertEqual(first.questionDetail, "Tomorrow, Wed Dec 16 · London (UTC)")
        XCTAssertEqual(first.value, "10:00 AM")
        XCTAssertEqual(first.valueDetail, "Tomorrow, Wed Dec 16 · Madrid (your zone, UTC+1)")
        XCTAssertEqual(first.confidence, 70)

        let second = try XCTUnwrap(answers.dropFirst().first)
        XCTAssertEqual(second.questionDetail, "Tomorrow, Wed Dec 16 · Madrid (your zone, UTC+1)")
        XCTAssertEqual(second.value, "8:00 AM")
        XCTAssertEqual(second.confidence, 50)

        XCTAssertEqual(try top("3pm in tokyo").value, "7:00 AM")
    }

    func testTheCurrentTimeSomewhere() throws {
        let row = try top("now in tokyo")
        XCTAssertEqual(row.question, "11:15 AM")
        XCTAssertEqual(row.questionDetail, "Today, Tue Dec 15 · Madrid (your zone, UTC+1)")
        XCTAssertEqual(row.value, "7:15 PM")
        XCTAssertEqual(row.valueDetail, "Today, Tue Dec 15 · Tokyo (UTC+9)")
        XCTAssertEqual(try top("time in london").value, "10:15 AM")
        XCTAssertEqual(try top("tokyo time").value, "7:15 PM")
    }

    func testADayAndATimeInANamedZone() throws {
        let row = try top("dec 20 3pm pst in rome")
        XCTAssertEqual(row.questionDetail, "Sun, Dec 20 · Los Angeles (PST, UTC-8)")
        XCTAssertEqual(row.value, "12:00 AM")
        XCTAssertEqual(row.valueDetail, "Mon, Dec 21 · Rome (UTC+1)")
    }

    /// A zone that moves the answer must be named exactly; one after `in`
    /// may also be found by search, as a country.
    func testSourceZonesAreStrictAndInZonesMayBeSearched() throws {
        XCTAssertTrue(rows("3pm tokio").isEmpty)
        XCTAssertTrue(rows("3pm peru").isEmpty)
        XCTAssertEqual(try top("3pm in peru").questionDetail, "Today, Tue Dec 15 · Lima (UTC-5)")
        XCTAssertEqual(try top("3pm in peru").value, "9:00 PM")
        XCTAssertTrue(rows("3pm in xy").isEmpty)
    }

    func testNothingIsAnsweredForAZoneATimeOrHalfAnExpression() {
        for text in ["tokyo", "3", "3pm pst in", "banana in tokyo", "(2 + 3", "2 +", "until christmas"] {
            XCTAssertTrue(rows(text).isEmpty, text)
        }
    }

    func testNowAndTodayAnswerAlone() throws {
        let now = try top("now")
        XCTAssertEqual(now.question, "now")
        XCTAssertEqual(now.questionDetail, "Madrid (your zone, UTC+1)")
        XCTAssertEqual(now.value, "11:15 AM")
        XCTAssertEqual(now.valueDetail, "Today, Tue Dec 15")
        XCTAssertEqual(now.copyText, "2026-12-15 11:15")

        XCTAssertEqual(try top("today").copyText, "2026-12-15")
        XCTAssertEqual(try top("tomorrow").copyText, "2026-12-16")
    }

    // MARK: Parentheses and composition

    func testAConvertedTimeCanBeWorkedWith() throws {
        let row = try top("(1PM PST in UTC) - 1hr")
        XCTAssertEqual(row.kind, .date)
        XCTAssertEqual(row.question, "12:00 PM")
        XCTAssertEqual(row.questionDetail, "Today, Tue Dec 15 · Los Angeles (PST, UTC-8) · 1:00 PM − 1 hour")
        XCTAssertEqual(row.value, "8:00 PM")
        XCTAssertEqual(row.valueDetail, "Today, Tue Dec 15 · UTC · in 9 hours 45 minutes")
        XCTAssertEqual(row.copyText, "2026-12-15 20:00")
    }

    func testAZonesTimeInParenthesesThenMovedAndConvertedAgain() throws {
        let row = try top("(tomorrow 9am in london) + 2hr in argentina")
        XCTAssertEqual(row.question, "11:00 AM")
        XCTAssertEqual(row.questionDetail, "Tomorrow, Wed Dec 16 · London (UTC) · 9:00 AM + 2 hours")
        XCTAssertEqual(row.value, "8:00 AM")
        XCTAssertEqual(row.valueDetail, "Tomorrow, Wed Dec 16 · Buenos Aires (UTC-3) · in 1 day")
    }

    /// `km/hr` is km divided by an hour, bound to its number, so a distance
    /// over a speed is a time, and a time can be added to a moment.
    func testUnitsDivideAndATimeQuantityIsADuration() throws {
        let trip = try top("100km / 20km/hr")
        XCTAssertEqual(trip.value, "5 hours")
        XCTAssertEqual(trip.question, "100 km ÷ 20 km/hr")

        let arrival = try top("tomorrow at 10am + (100km / 20km/hr)")
        XCTAssertEqual(arrival.value, "3:00 PM")
        XCTAssertEqual(arrival.valueDetail?.hasPrefix("Tomorrow, Wed Dec 16"), true)
    }

    func testComparisonsAreBooleans() throws {
        let row = try top("today at 10am + (100km / 20km/hr) > (now + 12hr)")
        XCTAssertEqual(row.kind, .boolean)
        XCTAssertEqual(row.question, "3:00 PM > 11:15 PM")
        XCTAssertEqual(row.value, "false")
        XCTAssertEqual(row.valueDetail, "8 hours 15 minutes earlier")
        XCTAssertEqual(row.copyText, "false")

        XCTAssertEqual(try top("dec 25 > now").value, "true")
        XCTAssertEqual(try top("2h > 90 min").value, "true")
        XCTAssertEqual(try top("2h > 90 min and 3 < 2").value, "false")
        XCTAssertEqual(try top("true and not false").value, "true")
        XCTAssertEqual(try top("now > dec 25 or true").value, "true")
        XCTAssertTrue(rows("true + 1").isEmpty)
    }

    func testDataSizesAreQuantitiesToo() throws {
        let transfer = try top("1.5 GB / 10 MB/s")
        XCTAssertEqual(transfer.kind, .duration)
        XCTAssertEqual(transfer.value, "2 minutes 30 seconds")
        XCTAssertEqual(transfer.valueDetail, "2.5 minutes · 150 seconds")
        XCTAssertEqual(try top("2 GiB + 500 MB").value.hasSuffix("GiB"), true)
        XCTAssertTrue(rows("1.5 GB").isEmpty)
    }

    func testAUnitMadeOfOthersConverts() throws {
        XCTAssertEqual(try top("60 mph in km/h").value, "96.56 km/h")
        XCTAssertEqual(try top("60 mph in km/h").copyText, "96.56 km/h")
    }

    func testAPastedEpochCanBeWorkedWith() throws {
        XCTAssertEqual(try top("1797318900 + 1h").copyText, "2026-12-15 09:15")
        XCTAssertTrue(rows("1797318900").isEmpty)
    }

    func testQuantitiesOfOneDimensionAddAndOfTwoDoNot() throws {
        XCTAssertEqual(try top("5 km + 300 m").value, "5.3 km")
        XCTAssertTrue(rows("5 km + 2 kg").isEmpty)
        XCTAssertTrue(rows("now + now").isEmpty)
        XCTAssertTrue(rows("now * 2").isEmpty)
    }

    func testALoneQuantityIsLeftToTheUnitConverter() {
        XCTAssertTrue(rows("5 km").isEmpty)
        XCTAssertTrue(rows("5m").isEmpty)
        XCTAssertTrue(rows("2h").isEmpty)
    }

    // MARK: Date arithmetic

    func testMovingADayOrAMoment() throws {
        let row = try top("today + 3d")
        XCTAssertEqual(row.kind, .date)
        XCTAssertEqual(row.question, "Today, Tue Dec 15")
        XCTAssertEqual(row.questionDetail, "+ 3 days")
        XCTAssertEqual(row.value, "Fri, Dec 18")
        XCTAssertEqual(row.valueDetail, "in 3 days")
        XCTAssertEqual(row.copyText, "2026-12-18")
        XCTAssertEqual(row.confidence, 90)

        // Across zones the sum is worked on the left and the arrow only
        // changes the zone, so both clocks are the same moment.
        let earlier = try top("now - 1h in pst")
        XCTAssertEqual(earlier.question, "10:15 AM")
        XCTAssertEqual(earlier.questionDetail, "Today, Tue Dec 15 · Madrid (your zone, UTC+1) · 11:15 AM − 1 hour")
        XCTAssertEqual(earlier.value, "1:15 AM")

        let london = try top("london time - 10min")
        XCTAssertEqual(london.question, "11:05 AM")
        XCTAssertEqual(london.questionDetail, "Today, Tue Dec 15 · Madrid (your zone, UTC+1) · 11:15 AM − 10 minutes")
        XCTAssertEqual(london.value, "10:05 AM")
        XCTAssertEqual(london.valueDetail, "Today, Tue Dec 15 · London (UTC) · 10 minutes ago")
        XCTAssertEqual(earlier.valueDetail, "Today, Tue Dec 15 · Los Angeles (PST, UTC-8) · 1 hour ago")
        XCTAssertEqual(earlier.copyText, "2026-12-15 01:15")

        let later = try top("3:30pm + 45m")
        XCTAssertEqual(later.value, "4:15 PM")
        XCTAssertEqual(later.valueDetail, "Today, Tue Dec 15 · in 5 hours")
    }

    func testMonthsAndYearsGoByTheCalendar() throws {
        XCTAssertEqual(try top("2026-12-25 + 2w").value, "Fri, Jan 8, 2027")
        XCTAssertEqual(try top("2026-12-25 + 2w").valueDetail, "in 24 days")
        XCTAssertEqual(try top("now + 1mo").copyText, "2027-01-15 11:15")
        XCTAssertEqual(try top("now + 1mo").valueDetail, "Fri, Jan 15, 2027 · in 31 days")
        XCTAssertEqual(try top("2026-01-31 + 1mo").copyText, "2026-02-28")
        XCTAssertEqual(try top("today + 1h 30m").copyText, "2026-12-15 01:30")
    }

    /// Madrid moves its clocks forward on Sunday 2026-03-29: a day later is
    /// the same wall-clock time, 24 hours later is an hour on.
    func testADayAcrossDaylightSavingKeepsTheClockAndHoursDoNot() throws {
        XCTAssertEqual(try top("2026-03-28 12:00 + 1d").copyText, "2026-03-29 12:00")
        XCTAssertEqual(try top("2026-03-28 12:00 + 24h").copyText, "2026-03-29 13:00")
    }

    func testRelativeDaysInWords() throws {
        XCTAssertEqual(try top("in 3 weeks").value, "Tue, Jan 5, 2027")
        XCTAssertEqual(try top("in 3 weeks").questionDetail, "+ 3 weeks")
        XCTAssertEqual(try top("3 days ago").copyText, "2026-12-12")
        XCTAssertEqual(try top("2 weeks from now").copyText, "2026-12-29 11:15")
        XCTAssertEqual(try top("in 3 hours").copyText, "2026-12-15 14:15")
        XCTAssertEqual(try top("next friday").copyText, "2026-12-18")
        XCTAssertEqual(try top("friday").copyText, "2026-12-18")
        XCTAssertEqual(try top("last monday").copyText, "2026-12-14")
    }

    func testADateAloneIsReadInFull() throws {
        let row = try top("tomorrow")
        XCTAssertEqual(row.question, "December 16, 2026")
        XCTAssertEqual(row.value, "Tomorrow, Wed Dec 16")
        XCTAssertEqual(row.valueDetail, "in 1 day")
        XCTAssertEqual(row.copyText, "2026-12-16")

        for text in ["dec 25", "25 dec", "december 25 2026", "dec 25, 2026", "2026-12-25"] {
            let christmas = try top(text)
            XCTAssertEqual(christmas.kind, .date, text)
            XCTAssertEqual(christmas.question, "December 25, 2026", text)
            XCTAssertEqual(christmas.value, "Fri, Dec 25", text)
            XCTAssertEqual(christmas.valueDetail, "in 10 days", text)
            XCTAssertEqual(christmas.copyText, "2026-12-25", text)
        }

        XCTAssertEqual(try top("2026-12-25").confidence, 90)
    }

    /// The order of a numeric date is the reader's, and the other only when
    /// the reader's cannot be a date; the left side says which was used.
    func testANumericDateSaysWhichOrderItWasReadIn() throws {
        let date = try XCTUnwrap(rows("12/25").first { $0.kind == .date })
        XCTAssertEqual(date.question, "December 25, 2026")
        XCTAssertEqual(date.questionDetail, "month/day")
        XCTAssertEqual(date.confidence, 80)
        XCTAssertTrue(rows("12/25").contains { $0.kind == .arithmetic && $0.value == "0.48" })

        XCTAssertEqual(rows("25/12").first { $0.kind == .date }?.questionDetail, "day/month")
        XCTAssertEqual(rows("12/11", locale: "en_GB").first { $0.kind == .date }?.copyText, "2026-11-12")
        XCTAssertFalse(rows("13/13").contains { $0.kind == .date })
        XCTAssertEqual(try top("12/25 + 3d").copyText, "2026-12-28")
    }

    // MARK: Intervals

    func testTheTimeBetweenTwoClocks() throws {
        let row = try top("9:15 to 17:40")
        XCTAssertEqual(row.kind, .interval)
        XCTAssertEqual(row.question, "9:15 AM → 5:40 PM")
        XCTAssertEqual(row.questionDetail, "Today, Tue Dec 15")
        XCTAssertEqual(row.value, "8 hours 25 minutes")
        XCTAssertEqual(row.valueDetail, "8.42 hours · 505 minutes")
        XCTAssertEqual(row.copyText, "8 hours 25 minutes")

        XCTAssertEqual(try top("from 9:15 to 5:40pm").value, "8 hours 25 minutes")
        XCTAssertEqual(try top("22:00 to 6:00").value, "8 hours")
        XCTAssertEqual(try top("22:00 to 6:00").questionDetail, "Today, Tue Dec 15 → Tomorrow, Wed Dec 16")
    }

    /// Two clocks subtracted are a span first and a sum of hours second.
    func testClocksSubtractedAreASpanThenADuration() throws {
        let answers = rows("17:40 - 9:15")
        XCTAssertEqual(answers.first?.kind, .interval)
        XCTAssertEqual(answers.first?.value, "8 hours 25 minutes")
        XCTAssertTrue(answers.contains { $0.kind == .duration && $0.value == "8:25" })
    }

    func testTheDaysBetweenTwoDates() throws {
        let row = try top("2026-12-25 - now")
        XCTAssertEqual(row.kind, .interval)
        XCTAssertEqual(row.question, "Today, Tue Dec 15 → Fri, Dec 25")
        XCTAssertEqual(row.value, "10 days")
        XCTAssertEqual(row.valueDetail, "1 week 3 days · 8 weekdays")

        XCTAssertEqual(try top("days until dec 25").value, "10 days")
        XCTAssertEqual(try top("until dec 25").value, "10 days")
        XCTAssertEqual(try top("since 2026-01-01").value, "348 days")
        XCTAssertEqual(try top("since 2026-01-01").valueDetail, "49 weeks 5 days · 248 weekdays")
        XCTAssertEqual(try top("between mar 1 and jun 3").value, "94 days")
        XCTAssertEqual(try top("mar 1 to jun 3").valueDetail, "13 weeks 3 days · 67 weekdays")
    }

    /// A span runs from its first end to its second, so one written
    /// backwards is negative, weekdays included.
    func testASpanKeepsItsSign() throws {
        let back = try top("dec 25 to dec 1")
        XCTAssertEqual(back.question, "Fri, Dec 25 → Tue, Dec 1")
        XCTAssertEqual(back.value, "-24 days")
        XCTAssertEqual(back.valueDetail, "-3 weeks 3 days · -18 weekdays")
        XCTAssertEqual(try top("between jun 3 and mar 1").value, "-94 days")
        XCTAssertEqual(try top("(dec 25 - now) in hours").value, "240 hours")
    }

    // MARK: Durations

    func testDurationsAddUp() throws {
        let row = try top("1h30m + 45m")
        XCTAssertEqual(row.kind, .duration)
        XCTAssertEqual(row.question, "1 hr 30 min + 45 min")
        XCTAssertEqual(row.value, "2 hours 15 minutes")
        XCTAssertEqual(row.valueDetail, "2.25 hours · 135 minutes")
        XCTAssertEqual(row.copyText, "2 hours 15 minutes")
        XCTAssertEqual(row.confidence, 90)
    }

    func testHoursAndMinutesWithAColonStayInThatForm() throws {
        let answers = rows("3:45 + 1:20")
        let first = try XCTUnwrap(answers.first)
        XCTAssertEqual(first.kind, .duration)
        XCTAssertEqual(first.value, "5:05")
        XCTAssertEqual(first.valueDetail, "5 hours 5 minutes")
        XCTAssertEqual(first.questionDetail, "hours:minutes")
        XCTAssertTrue(answers.dropFirst().contains { $0.value == "5:05 AM" })
    }

    func testDurationsScaleAndConvert() throws {
        XCTAssertEqual(try top("8h25m * 5").value, "42 hours 5 minutes")
        XCTAssertEqual(try top("8h25m / 2").value, "4 hours 12 minutes 30 seconds")
        XCTAssertEqual(try top("90 min in hours").value, "1.5 hours")
        XCTAssertEqual(try top("90 min in hours").copyText, "1.5 hours")
        XCTAssertEqual(try top("2.5h in minutes").value, "150 minutes")
        XCTAssertEqual(try top("8h / 30m").value, "16")
        XCTAssertEqual(try top("2h + 10%").value, "2 hours 12 minutes")
        XCTAssertEqual(try top("20% of 2h").value, "24 minutes")
    }

    func testADurationAloneIsAnsweredOnlyWhenItReadsDifferently() throws {
        XCTAssertEqual(try top("1.5 hours").value, "1 hour 30 minutes")
        XCTAssertEqual(try top("3600 s").value, "1 hour")
        let minutes = try top("90m")
        XCTAssertEqual(minutes.value, "1 hour 30 minutes")
        // `m` is metres first, which the unit converter answers above this.
        XCTAssertEqual(minutes.confidence, 40)
    }

    /// A span inside something larger shows its ends, and two readings of a
    /// zone never share a left side.
    func testASpanInsideAnExpressionShowsItsEnds() throws {
        let row = try top("(10am to now) * 100 km/h")
        XCTAssertEqual(row.question, "(10:00 AM → now) × 100 km/h")

        let readings = rows("(((10am in tokyo) + 2hr) to now) * (20*5 km/h)")
        XCTAssertEqual(readings.count, 2)
        XCTAssertFalse(readings.contains { $0.question.contains("()") })
        XCTAssertEqual(Set(readings.map(\.question)).count, readings.count)
        XCTAssertTrue(readings.allSatisfy { $0.question.contains("Tokyo") })
    }

    /// A bare `m` is metres first; minutes come second, or first when metres
    /// make no sense.
    func testABareMIsMetresFirst() throws {
        let both = rows("5m + 3m")
        XCTAssertEqual(both.first?.value, "8 m")
        XCTAssertEqual(both.dropFirst().first?.kind, .duration)
        XCTAssertEqual(try top("1h30m + 45m").value, "2 hours 15 minutes")
        XCTAssertEqual(try top("3:30pm + 45m").value, "4:15 PM")

        let lone = AnswerEngine.answers(for: "90m", now: now, localTimeZone: madrid, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(lone.first?.kind, .unit)
        XCTAssertEqual(lone.dropFirst().first?.value, "1 hour 30 minutes")
    }
}
