@testable import ShortyCore
import XCTest

final class DataSizeAnswersTests: XCTestCase {
    func testDecimalSizeGivesBinaryAndExactBytes() throws {
        let answer = try XCTUnwrap(DataSizeAnswers.answers(for: "1.5 GB").first)

        XCTAssertEqual(answer.kind, .dataSize)
        XCTAssertEqual(answer.question, "1.5 GB")
        XCTAssertEqual(answer.questionDetail, "gigabytes · 1,000,000,000 bytes each")
        XCTAssertEqual(answer.value, "1.4 GiB")
        XCTAssertEqual(answer.valueDetail, "1,500,000,000 bytes")
        XCTAssertEqual(answer.copyText, "1.4 GiB")
        XCTAssertEqual(answer.confidence, 90)
    }

    func testLowerCaseIsBytes() throws {
        let answer = try XCTUnwrap(DataSizeAnswers.answers(for: "5 mb").first)

        XCTAssertEqual(answer.question, "5 MB")
        XCTAssertEqual(answer.questionDetail, "megabytes · 1,000,000 bytes each")
        XCTAssertEqual(answer.value, "4.77 MiB")
        XCTAssertEqual(DataSizeAnswers.answers(for: "5gb").first?.question, "5 GB")
        XCTAssertEqual(DataSizeAnswers.answers(for: "5 kB").first?.question, "5 KB")
        XCTAssertEqual(DataSizeAnswers.answers(for: "2 terabytes").first?.question, "2 TB")
    }

    func testBinarySizeGivesDecimal() throws {
        let answer = try XCTUnwrap(DataSizeAnswers.answers(for: "4 GiB").first)

        XCTAssertEqual(answer.question, "4 GiB")
        XCTAssertEqual(answer.questionDetail, "gibibytes · 1,073,741,824 bytes each")
        XCTAssertEqual(answer.value, "4.29 GB")
        XCTAssertEqual(answer.valueDetail, "4,294,967,296 bytes")
        XCTAssertEqual(DataSizeAnswers.answers(for: "16 mebibytes").first?.question, "16 MiB")
    }

    func testUpperCasePrefixWithLowerCaseBIsBits() throws {
        let answer = try XCTUnwrap(DataSizeAnswers.answers(for: "1 Gb").first)

        XCTAssertEqual(answer.question, "1 Gbit")
        XCTAssertEqual(answer.questionDetail, "gigabits · 125,000,000 bytes each")
        XCTAssertEqual(answer.value, "125 MB")
        XCTAssertEqual(answer.valueDetail, "125,000,000 bytes")

        XCTAssertEqual(DataSizeAnswers.answers(for: "8 Mbit").first?.value, "1 MB")
        XCTAssertEqual(DataSizeAnswers.answers(for: "1 Kb").first?.question, "1 kbit")

        let bits = try XCTUnwrap(DataSizeAnswers.answers(for: "8 bits").first)
        XCTAssertEqual(bits.questionDetail, "bits")
        XCTAssertEqual(bits.value, "1 byte")
        XCTAssertNil(bits.valueDetail)
    }

    func testPlainBytesGetReadableUnits() throws {
        let answer = try XCTUnwrap(DataSizeAnswers.answers(for: "1,048,576 bytes").first)

        XCTAssertEqual(answer.question, "1,048,576 bytes")
        XCTAssertEqual(answer.questionDetail, "bytes")
        XCTAssertEqual(answer.value, "1.05 MB")
        XCTAssertEqual(answer.valueDetail, "1 MiB")
        XCTAssertEqual(answer.copyText, "1.05 MB")

        XCTAssertEqual(DataSizeAnswers.answers(for: "1_500 b").first?.value, "1.5 KB")
    }

    func testRates() throws {
        let line = try XCTUnwrap(DataSizeAnswers.answers(for: "100 mbps").first)
        XCTAssertEqual(line.question, "100 Mbit/s")
        XCTAssertEqual(line.questionDetail, "megabits per second")
        XCTAssertEqual(line.value, "12.5 MB/s")
        XCTAssertEqual(line.valueDetail, "11.92 MiB/s")

        let bytes = try XCTUnwrap(DataSizeAnswers.answers(for: "100 MB/s").first)
        XCTAssertEqual(bytes.questionDetail, "megabytes per second")
        XCTAssertEqual(bytes.value, "95.37 MiB/s")
        XCTAssertEqual(bytes.valueDetail, "800 Mbit/s")

        XCTAssertEqual(DataSizeAnswers.answers(for: "1 Gbps").first?.value, "125 MB/s")
        XCTAssertEqual(DataSizeAnswers.answers(for: "10 MiB/s").first?.value, "10.49 MB/s")
        XCTAssertEqual(DataSizeAnswers.answers(for: "1 mb/s").first?.question, "1 MB/s")
    }

    func testExplicitTarget() throws {
        let answer = try XCTUnwrap(DataSizeAnswers.answers(for: "3 GiB in MB").first)

        XCTAssertEqual(answer.question, "3 GiB")
        XCTAssertEqual(answer.value, "3,221.23 MB")
        XCTAssertEqual(answer.valueDetail, "3,221,225,472 bytes")
        XCTAssertEqual(answer.copyText, "3221.23 MB")

        XCTAssertEqual(DataSizeAnswers.answers(for: "1 GB to Gb").first?.value, "8 Gbit")
        XCTAssertEqual(DataSizeAnswers.answers(for: "2 TB -> GiB").first?.value, "1,862.65 GiB")

        let rate = try XCTUnwrap(DataSizeAnswers.answers(for: "1 Gbps in MB/s").first)
        XCTAssertEqual(rate.value, "125 MB/s")
        XCTAssertEqual(rate.valueDetail, "125,000,000 bytes/s")
    }

    func testNoAnswerForAnythingElse() {
        for text in [
            "5", "5 kg in", "5 kg to km", "abc", "5k", "12 x 4", "5 GB in", "5 GB to km",
            "5 GB in GB", "1 GB in MB/s", "500 bytes", "5 b", "5 m", "-5 GB", "0b1010", "0xff", "",
        ] {
            XCTAssertEqual(DataSizeAnswers.answers(for: text), [], text)
        }
    }
}
