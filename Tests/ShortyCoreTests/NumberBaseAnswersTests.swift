@testable import ShortyCore
import XCTest

final class NumberBaseAnswersTests: XCTestCase {
    func testPrefixedHexReadsBackInDecimal() throws {
        let answer = try XCTUnwrap(NumberBaseAnswers.answers(for: "0xff").first)

        XCTAssertEqual(answer.kind, .numberBase)
        XCTAssertEqual(answer.question, "0xff")
        XCTAssertEqual(answer.questionDetail, "hexadecimal")
        XCTAssertEqual(answer.value, "255")
        XCTAssertEqual(answer.valueDetail, "0b1111_1111 · 0o377")
        XCTAssertEqual(answer.copyText, "255")
        XCTAssertEqual(answer.confidence, 90)
    }

    func testPrefixesAreCaseInsensitiveAndAllowSeparators() throws {
        XCTAssertEqual(NumberBaseAnswers.answers(for: "0XFF").first?.value, "255")

        let answer = try XCTUnwrap(NumberBaseAnswers.answers(for: "0x1F_FF").first)
        XCTAssertEqual(answer.question, "0x1fff")
        XCTAssertEqual(answer.value, "8,191")
        XCTAssertEqual(answer.valueDetail, "0b1_1111_1111_1111 · 0o17777")
        XCTAssertEqual(answer.copyText, "8191")
    }

    func testBinaryAndOctalLiterals() throws {
        let binary = try XCTUnwrap(NumberBaseAnswers.answers(for: "0b1010").first)
        XCTAssertEqual(binary.question, "0b1010")
        XCTAssertEqual(binary.questionDetail, "binary")
        XCTAssertEqual(binary.value, "10")
        XCTAssertEqual(binary.valueDetail, "0xa · 0o12")

        let octal = try XCTUnwrap(NumberBaseAnswers.answers(for: "0o17").first)
        XCTAssertEqual(octal.questionDetail, "octal")
        XCTAssertEqual(octal.value, "15")
        XCTAssertEqual(octal.valueDetail, "0xf · 0b1111")
    }

    func testDecimalWithTarget() throws {
        let hex = try XCTUnwrap(NumberBaseAnswers.answers(for: "255 in hex").first)
        XCTAssertEqual(hex.question, "255")
        XCTAssertEqual(hex.questionDetail, "decimal")
        XCTAssertEqual(hex.value, "0xff")
        XCTAssertEqual(hex.valueDetail, "0b1111_1111 · 0o377")
        XCTAssertEqual(hex.copyText, "0xff")

        let binary = try XCTUnwrap(NumberBaseAnswers.answers(for: "255 to binary").first)
        XCTAssertEqual(binary.value, "0b1111_1111")
        XCTAssertEqual(binary.copyText, "0b11111111")
        XCTAssertEqual(binary.valueDetail, "0xff · 0o377")

        let octal = try XCTUnwrap(NumberBaseAnswers.answers(for: "65536 as oct").first)
        XCTAssertEqual(octal.question, "65,536")
        XCTAssertEqual(octal.value, "0o200000")

        XCTAssertEqual(NumberBaseAnswers.answers(for: "255 in HEXADECIMAL").first?.value, "0xff")
        XCTAssertEqual(NumberBaseAnswers.answers(for: "255 in bin").first?.value, "0b1111_1111")
    }

    func testPrefixedWithTarget() throws {
        let answer = try XCTUnwrap(NumberBaseAnswers.answers(for: "0xff in binary").first)

        XCTAssertEqual(answer.question, "0xff")
        XCTAssertEqual(answer.value, "0b1111_1111")
        XCTAssertEqual(answer.valueDetail, "255 · 0o377")
        XCTAssertEqual(answer.copyText, "0b11111111")

        XCTAssertEqual(NumberBaseAnswers.answers(for: "0b1010 in dec").first?.value, "10")
    }

    func testReadsUpToSixtyFourBits() {
        XCTAssertEqual(
            NumberBaseAnswers.answers(for: "18446744073709551615 in hex").first?.value,
            "0xffffffffffffffff"
        )
        XCTAssertEqual(NumberBaseAnswers.answers(for: "18446744073709551616 in hex"), [])
        XCTAssertEqual(NumberBaseAnswers.answers(for: "0x1_0000_0000_0000_0000"), [])
    }

    func testNoAnswerForAnythingElse() {
        for text in [
            "255", "5", "0x", "0b", "0xfg", "0b102", "0o8", "0xff in hex", "255 in decimal",
            "255 in", "255 in base7", "-5 in hex", "abc", "5k", "12 x 4", "", "0xff in",
        ] {
            XCTAssertEqual(NumberBaseAnswers.answers(for: text), [], text)
        }
    }
}
