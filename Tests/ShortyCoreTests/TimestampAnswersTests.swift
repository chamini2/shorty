import XCTest
@testable import ShortyCore

final class TimestampAnswersTests: XCTestCase {
    /// Tuesday 2026-12-15 10:15 UTC: winter, so Los Angeles is UTC-8 and
    /// Madrid UTC+1.
    private let now = Date(timeIntervalSince1970: 1_797_329_700)
    private let madrid = TimeZone(identifier: "Europe/Madrid")!
    private let locale = Locale(identifier: "en_US")

    private func answers(_ text: String) -> [Answer] {
        TimestampAnswers.answers(for: text, now: now, localTimeZone: madrid, locale: locale)
    }

    func testEpochSecondsReadInUTCAndAnsweredInYourZone() throws {
        let rows = answers("1797318900")
        XCTAssertEqual(rows.count, 2)

        let local = try XCTUnwrap(rows.first)
        XCTAssertEqual(local.kind, .timestamp)
        XCTAssertEqual(local.question, "7:15 AM")
        XCTAssertEqual(local.questionDetail, "Tue, Dec 15 · epoch seconds, UTC")
        XCTAssertEqual(local.value, "8:15 AM")
        XCTAssertEqual(local.valueDetail, "Today, Tue Dec 15 · Madrid (your zone, UTC+1) · 3 hours ago")
        XCTAssertEqual(local.copyText, "2026-12-15T08:15:00+01:00")
        XCTAssertEqual(local.confidence, 90)

        let iso = try XCTUnwrap(rows.last)
        XCTAssertEqual(iso.value, "2026-12-15T07:15:00Z")
        XCTAssertEqual(iso.valueDetail, "ISO 8601, UTC")
        XCTAssertEqual(iso.copyText, "2026-12-15T07:15:00Z")
        XCTAssertEqual(iso.confidence, 80)
    }

    func testThirteenDigitsAreMillisecondsAndKeepTheirFraction() throws {
        let rows = answers("1797318900123")
        let local = try XCTUnwrap(rows.first)
        XCTAssertEqual(local.questionDetail, "Tue, Dec 15 · epoch milliseconds, UTC")
        XCTAssertEqual(local.value, "8:15 AM")
        XCTAssertEqual(local.copyText, "2026-12-15T08:15:00.123+01:00")
        XCTAssertEqual(rows.last?.value, "2026-12-15T07:15:00.123Z")
    }

    func testFinerEpochsAndAFractionOfASecond() {
        XCTAssertEqual(answers("1797318900123456").last?.value, "2026-12-15T07:15:00.123456Z")
        XCTAssertEqual(answers("1797318900123456789").last?.value, "2026-12-15T07:15:00.123456789Z")
        XCTAssertEqual(answers("1797318900.5").last?.value, "2026-12-15T07:15:00.5Z")
        XCTAssertEqual(answers("1797318900000").last?.value, "2026-12-15T07:15:00Z")
    }

    func testOtherDigitCountsAreNotEpochs() {
        XCTAssertTrue(answers("179731890").isEmpty)
        XCTAssertTrue(answers("17973189001").isEmpty)
        XCTAssertTrue(answers("179731890012").isEmpty)
        XCTAssertTrue(answers("3").isEmpty)
    }

    func testISO8601InUTCIsAnsweredWithItsEpoch() throws {
        let rows = answers("2026-12-15T10:15:00Z")
        let local = try XCTUnwrap(rows.first)
        XCTAssertEqual(local.question, "10:15 AM")
        XCTAssertEqual(local.questionDetail, "Tue, Dec 15 · UTC")
        XCTAssertEqual(local.value, "11:15 AM")
        XCTAssertEqual(local.valueDetail, "Today, Tue Dec 15 · Madrid (your zone, UTC+1) · now")

        let epoch = try XCTUnwrap(rows.last)
        XCTAssertEqual(epoch.value, "1797329700")
        XCTAssertEqual(epoch.valueDetail, "epoch seconds")
        XCTAssertEqual(epoch.copyText, "1797329700")
    }

    func testISO8601OffsetsFractionsAndSeparators() {
        XCTAssertEqual(answers("2026-12-15T10:15:00+01:00").first?.questionDetail, "Tue, Dec 15 · UTC+1")
        XCTAssertEqual(answers("2026-12-15T10:15:00+01:00").first?.value, "10:15 AM")
        XCTAssertEqual(answers("2026-12-15 10:15:00-0800").first?.value, "7:15 PM")
        XCTAssertEqual(answers("2026-12-15T10:15:00+05:30").first?.questionDetail, "Tue, Dec 15 · UTC+5:30")
        XCTAssertEqual(answers("2026-12-15T10:15:00.250Z").last?.value, "1797329700.25")
        XCTAssertEqual(answers("2026-12-15T10:15Z").last?.value, "1797329700")
    }

    func testAStampWithNoZoneIsYoursAndIsShownInUTC() throws {
        let row = try XCTUnwrap(answers("2026-12-15 11:15:00,123").first)
        XCTAssertEqual(row.question, "11:15 AM")
        XCTAssertEqual(row.questionDetail, "Tue, Dec 15 · Madrid (your zone, UTC+1)")
        XCTAssertEqual(row.value, "10:15 AM")
        XCTAssertEqual(row.valueDetail, "Today, Tue Dec 15 · UTC · now")
        XCTAssertEqual(row.copyText, "2026-12-15T10:15:00.123Z")
        XCTAssertEqual(answers("2026-12-15 11:15:00,123").last?.value, "1797329700.123")
    }

    func testEmailHTTPUnixAndLogDates() {
        XCTAssertEqual(answers("Tue, 15 Dec 2026 10:15:00 +0000").last?.value, "1797329700")
        XCTAssertEqual(answers("Tue, 15 Dec 2026 10:15:00 GMT").last?.value, "1797329700")
        XCTAssertEqual(answers("15 Dec 2026 02:15:00 PST").last?.value, "1797329700")
        XCTAssertEqual(answers("Tue Dec 15 10:15:00 UTC 2026").last?.value, "1797329700")
        XCTAssertEqual(answers("15/Dec/2026:11:15:00 +0100").last?.value, "1797329700")
        XCTAssertEqual(answers("[15/Dec/2026:11:15:00 +0100]").last?.value, "1797329700")
        XCTAssertEqual(answers("Tue, 15 Dec 2026 10:15:00 GMT").first?.questionDetail, "Tue, Dec 15 · UTC")
    }

    func testAStampInAnotherYearSaysTheYearAndHowLongAgo() throws {
        let row = try XCTUnwrap(answers("2025-12-01T10:15:00Z").first)
        XCTAssertEqual(row.questionDetail, "Mon, Dec 1, 2025 · UTC")
        XCTAssertEqual(row.valueDetail, "Mon, Dec 1, 2025 · Madrid (your zone, UTC+1) · 1 year ago")
    }

    func testImpossibleOrHalfTypedStampsAreNotAnswered() {
        XCTAssertTrue(answers("2026-02-30T10:15:00Z").isEmpty)
        XCTAssertTrue(answers("2026-12-15T25:15:00Z").isEmpty)
        XCTAssertTrue(answers("2026-12-15T10:1").isEmpty)
        XCTAssertTrue(answers("Tue, 15 Foo 2026 10:15:00 GMT").isEmpty)
        XCTAssertTrue(answers("2026-12-15 10:15").isEmpty)
    }
}
