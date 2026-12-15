@testable import ShortyCore
import XCTest

final class UnitAnswersTests: XCTestCase {
    private let locale = Locale(identifier: "en_US")

    private func answer(_ text: String, locale: Locale? = nil) -> Answer? {
        UnitAnswers.answers(for: text, locale: locale ?? self.locale).first
    }

    func testGuessesTheOtherSystem() throws {
        let km = try XCTUnwrap(answer("5 km"))
        XCTAssertEqual(km.kind, .unit)
        XCTAssertEqual(km.question, "5 km")
        XCTAssertEqual(km.questionDetail, "kilometres")
        XCTAssertEqual(km.value, "3.11 mi")
        XCTAssertEqual(km.valueDetail, "miles")
        XCTAssertEqual(km.copyText, "3.11 mi")
        XCTAssertEqual(km.confidence, 70)

        XCTAssertEqual(answer("60 mph")?.value, "96.56 km/h")
        XCTAssertEqual(answer("10 st")?.value, "63.5 kg")
        XCTAssertEqual(answer("1 gal")?.value, "3.79 L")
        XCTAssertEqual(answer("1 gal")?.questionDetail, "US gallons")
        XCTAssertEqual(answer("2 cups")?.value, "473.18 mL")
    }

    func testAmounts() {
        XCTAssertEqual(answer("1,234.5 km")?.question, "1,234.5 km")
        XCTAssertEqual(answer("1,234.5 km")?.value, "767.08 mi")

        let grouped = answer("1_000 kg")
        XCTAssertEqual(grouped?.question, "1,000 kg")
        XCTAssertEqual(grouped?.value, "2,204.62 lb")
        XCTAssertEqual(grouped?.copyText, "2204.62 lb")

        XCTAssertEqual(answer("-3 ft")?.value, "-91.44 cm")
        XCTAssertEqual(answer(".5 kg")?.value, "1.1 lb")
        XCTAssertNil(answer("1,23 km"))
    }

    func testSingleLetterUnitsAreLessSure() throws {
        let metres = try XCTUnwrap(answer("5m"))
        XCTAssertEqual(metres.question, "5 m")
        XCTAssertEqual(metres.questionDetail, "metres")
        XCTAssertEqual(metres.value, "16.4 ft")
        XCTAssertEqual(metres.confidence, 50)

        let grams = try XCTUnwrap(answer("5g"))
        XCTAssertEqual(grams.value, "0.176 oz")
        XCTAssertEqual(grams.confidence, 50)

        XCTAssertEqual(answer("5 m in ft")?.confidence, 90)
    }

    func testTemperatures() throws {
        let fahrenheit = try XCTUnwrap(answer("72 °F"))
        XCTAssertEqual(fahrenheit.question, "72 °F")
        XCTAssertEqual(fahrenheit.questionDetail, "degrees Fahrenheit")
        XCTAssertEqual(fahrenheit.value, "22.22 °C")
        XCTAssertEqual(fahrenheit.valueDetail, "degrees Celsius")

        for text in ["72f", "72°f", "72 degrees f", "72 fahrenheit", "72 deg F", "72 ° F"] {
            XCTAssertEqual(answer(text)?.question, "72 °F", text)
        }

        XCTAssertEqual(answer("22c")?.value, "71.6 °F")
        XCTAssertEqual(answer("22 celsius")?.value, "71.6 °F")
        XCTAssertEqual(answer("-40 c")?.value, "-40 °F")
        XCTAssertEqual(answer("300K")?.value, "26.85 °C")
        XCTAssertEqual(answer("300 kelvin")?.questionDetail, "kelvin")
        XCTAssertEqual(answer("0 c to K")?.value, "273.15 K")
    }

    func testInchesAndTheInConnector() {
        let inches = answer("5 in")
        XCTAssertEqual(inches?.question, "5 in")
        XCTAssertEqual(inches?.questionDetail, "inches")
        XCTAssertEqual(inches?.value, "12.7 cm")

        XCTAssertEqual(answer("5 ft in cm")?.value, "152.4 cm")
        XCTAssertEqual(answer("5 ft in cm")?.confidence, 90)
        XCTAssertEqual(answer("5 in in cm")?.value, "12.7 cm")
        XCTAssertEqual(answer("5 in in cm")?.questionDetail, "inches")
    }

    func testConnectors() {
        for text in ["10 km to mi", "10 km in miles", "10km as mi", "10 km into mi", "10km->mi", "10 km = mi", "10 KM TO MI"] {
            XCTAssertEqual(answer(text)?.value, "6.21 mi", text)
            XCTAssertEqual(answer(text)?.confidence, 90, text)
        }
    }

    func testHeights() throws {
        let height = try XCTUnwrap(answer("6'2\""))
        XCTAssertEqual(height.question, "6′ 2″")
        XCTAssertEqual(height.questionDetail, "feet and inches")
        XCTAssertEqual(height.value, "187.96 cm")
        XCTAssertEqual(height.valueDetail, "centimetres")

        for text in ["6′2″", "6' 2\"", "6ft 2in", "6 ft 2 in", "6 feet 2 inches"] {
            XCTAssertEqual(answer(text)?.question, "6′ 2″", text)
        }

        XCTAssertEqual(answer("5 foot 11")?.value, "180.34 cm")
        XCTAssertEqual(answer("6'2\" in m")?.value, "1.88 m")
        XCTAssertEqual(answer("5 ft 11 in in cm")?.value, "180.34 cm")
    }

    func testMetreLengthsBecomeFeetAndInches() throws {
        let metres = try XCTUnwrap(answer("1.88 m"))
        XCTAssertEqual(metres.value, "6′ 2″")
        XCTAssertEqual(metres.valueDetail, "feet and inches · 74.02 in")

        XCTAssertEqual(answer("188 cm")?.value, "6′ 2″")
        XCTAssertEqual(answer("180cm")?.value, "5′ 10.9″")
        XCTAssertEqual(answer("30 cm")?.value, "11.81 in")
        XCTAssertEqual(answer("20 m")?.value, "65.62 ft")
    }

    func testGuessIsRescaledForReading() {
        XCTAssertEqual(answer("0.2 km")?.value, "656.17 ft")
        XCTAssertEqual(answer("1 lb")?.value, "453.59 g")
        XCTAssertEqual(answer("0.5 l")?.value, "16.91 fl oz")
        XCTAssertEqual(answer("20000 km")?.value, "12,427.42 mi")
        XCTAssertEqual(answer("1 acre")?.value, "0.405 ha")
    }

    func testVolumesSayWhichGallon() {
        let imperial = answer("1 imperial gallon")
        XCTAssertEqual(imperial?.question, "1 imp gal")
        XCTAssertEqual(imperial?.questionDetail, "imperial gallons")
        XCTAssertEqual(imperial?.value, "4.55 L")

        XCTAssertEqual(answer("1 uk pint")?.value, "568.26 mL")
        XCTAssertEqual(answer("1 imp gal")?.questionDetail, "imperial gallons")
        XCTAssertEqual(answer("1 L to gal")?.valueDetail, "US gallons")
        XCTAssertEqual(answer("1 L to uk gal")?.value, "0.22 imp gal")
        XCTAssertEqual(answer("1 tbsp")?.value, "14.79 mL")
        XCTAssertEqual(answer("12 fl oz")?.value, "354.88 mL")
    }

    func testOtherFamilies() {
        XCTAssertEqual(answer("100 kph")?.value, "62.14 mph")
        XCTAssertEqual(answer("10 m/s")?.value, "36 km/h")
        XCTAssertEqual(answer("20 knots")?.value, "37.04 km/h")
        XCTAssertEqual(answer("1000 sq ft")?.value, "92.9 m²")
        XCTAssertEqual(answer("50 m²")?.value, "538.2 ft²")
        XCTAssertEqual(answer("50 m2")?.question, "50 m²")
        XCTAssertEqual(answer("500 kcal")?.value, "2,092 kJ")
        XCTAssertEqual(answer("1 kWh")?.value, "3.6 MJ")
        XCTAssertEqual(answer("32 psi")?.value, "2.21 bar")
        XCTAssertEqual(answer("1013 hPa")?.value, "29.91 inHg")
        XCTAssertEqual(answer("1 atm")?.value, "1.01 bar")
        XCTAssertEqual(answer("180 deg")?.value, "3.14 rad")
        XCTAssertEqual(answer("90°")?.question, "90°")
        XCTAssertEqual(answer("3.14159 rad")?.value, "180°")
        XCTAssertEqual(answer("100 kW")?.value, "134.1 hp")
    }

    func testLookupGivesSIFactorsAndDimensions() throws {
        let km = try XCTUnwrap(UnitAnswers.lookup("km", locale: locale))
        XCTAssertEqual(km, UnitAnswers.UnitLookup(symbol: "km", name: "kilometres", factor: 1000, offset: 0, dimension: ["length": 1]))

        let speed = try XCTUnwrap(UnitAnswers.lookup("km/hr", locale: locale))
        XCTAssertEqual(speed.symbol, "km/h")
        XCTAssertEqual(speed.factor, 1000.0 / 3600, accuracy: 1e-9)
        XCTAssertEqual(speed.dimension, ["length": 1, "time": -1])
        XCTAssertEqual(UnitAnswers.lookup("ft/s", locale: locale)?.factor ?? 0, 0.3048, accuracy: 1e-9)
        XCTAssertEqual(UnitAnswers.lookup("mph", locale: locale)?.factor ?? 0, 0.44704, accuracy: 1e-6)

        let fahrenheit = try XCTUnwrap(UnitAnswers.lookup("°F", locale: locale))
        XCTAssertEqual(fahrenheit.factor, 5.0 / 9, accuracy: 1e-9)
        XCTAssertEqual(fahrenheit.offset, 255.372_222, accuracy: 1e-5)
        XCTAssertEqual(fahrenheit.dimension, ["temperature": 1])

        XCTAssertEqual(UnitAnswers.lookup("L", locale: locale)?.factor ?? 0, 0.001, accuracy: 1e-12)
        XCTAssertEqual(UnitAnswers.lookup("L", locale: locale)?.dimension, ["length": 3])
        XCTAssertEqual(UnitAnswers.lookup("sq m", locale: locale)?.dimension, ["length": 2])
        XCTAssertEqual(UnitAnswers.lookup("kWh", locale: locale)?.factor, 3_600_000)
        XCTAssertEqual(UnitAnswers.lookup("kWh", locale: locale)?.dimension, ["mass": 1, "length": 2, "time": -2])
        XCTAssertEqual(UnitAnswers.lookup("psi", locale: locale)?.dimension, ["mass": 1, "length": -1, "time": -2])
        XCTAssertEqual(UnitAnswers.lookup("hp", locale: locale)?.dimension, ["mass": 1, "length": 2, "time": -3])
        XCTAssertEqual(UnitAnswers.lookup("deg", locale: locale)?.factor ?? 0, Double.pi / 180, accuracy: 1e-12)
        XCTAssertEqual(UnitAnswers.lookup("K", locale: locale)?.factor, 1)
        XCTAssertEqual(UnitAnswers.lookup("ton", locale: Locale(identifier: "en_GB"))?.symbol, "UK tons")

        for text in ["k", "min", "h", "s", "hr", "day", "foo", ""] {
            XCTAssertNil(UnitAnswers.lookup(text, locale: locale), text)
        }
    }

    func testDisplayWritesSIAmountsInAReadableUnit() throws {
        let speed = try XCTUnwrap(
            UnitAnswers.display(siValue: 100_000.0 / 3600, dimension: ["length": 1, "time": -1], preferring: "km/h", locale: locale)
        )
        XCTAssertEqual(speed.text, "100 km/h")
        XCTAssertEqual(speed.copy, "100 km/h")
        XCTAssertEqual(speed.name, "kilometres per hour")

        XCTAssertEqual(UnitAnswers.display(siValue: 5000, dimension: ["length": 1], preferring: "m", locale: locale)?.text, "5,000 m")
        XCTAssertEqual(UnitAnswers.display(siValue: 5000, dimension: ["length": 1], preferring: "m", locale: locale)?.copy, "5000 m")
        XCTAssertEqual(UnitAnswers.display(siValue: 20_000, dimension: ["length": 1, "time": 0], preferring: "m", locale: locale)?.text, "20 km")
        XCTAssertEqual(UnitAnswers.display(siValue: 1609.344, dimension: ["length": 1], preferring: nil, locale: locale)?.text, "5,280 ft")
        XCTAssertEqual(
            UnitAnswers.display(siValue: 1609.344, dimension: ["length": 1], preferring: nil, locale: Locale(identifier: "fr_FR"))?.text,
            "1,609.34 m"
        )
        XCTAssertEqual(UnitAnswers.display(siValue: 300, dimension: ["temperature": 1], preferring: "°F", locale: locale)?.text, "80.33 °F")
        XCTAssertEqual(UnitAnswers.display(siValue: 3, dimension: ["length": 1], preferring: "kg", locale: locale)?.text, "9.84 ft")
        XCTAssertNil(UnitAnswers.display(siValue: 3, dimension: ["time": 1], preferring: nil, locale: locale))
        XCTAssertNil(UnitAnswers.display(siValue: 3, dimension: ["length": 4], preferring: "m", locale: locale))
    }

    func testLookupReadsDataSizesWithTheirCaseRules() throws {
        let gigabytes = try XCTUnwrap(UnitAnswers.lookup("GB", locale: locale))
        XCTAssertEqual(
            gigabytes,
            UnitAnswers.UnitLookup(symbol: "GB", name: "gigabytes", factor: 1e9, offset: 0, dimension: ["information": 1])
        )
        XCTAssertEqual(UnitAnswers.lookup("gb", locale: locale)?.factor, 1e9)
        XCTAssertEqual(UnitAnswers.lookup("Gb", locale: locale)?.factor, 125_000_000)
        XCTAssertEqual(UnitAnswers.lookup("Gb", locale: locale)?.symbol, "Gbit")
        XCTAssertEqual(UnitAnswers.lookup("GiB", locale: locale)?.factor, 1_073_741_824)
        XCTAssertEqual(UnitAnswers.lookup("bit", locale: locale)?.factor, 0.125)
        XCTAssertEqual(UnitAnswers.lookup("mb", locale: locale)?.name, "megabytes")

        let line = try XCTUnwrap(UnitAnswers.lookup("Mbps", locale: locale))
        XCTAssertEqual(line.symbol, "Mbit/s")
        XCTAssertEqual(line.factor, 125_000)
        XCTAssertEqual(line.dimension, ["information": 1, "time": -1])
        XCTAssertEqual(UnitAnswers.lookup("MB/s", locale: locale)?.factor, 1_000_000)
        XCTAssertEqual(UnitAnswers.lookup("Mbit/s", locale: locale)?.factor, 125_000)
        XCTAssertEqual(UnitAnswers.lookup("MiB/s", locale: locale)?.symbol, "MiB/s")
    }

    func testDisplayWritesByteCounts() {
        let bytes = ["information": 1]
        let rate = ["information": 1, "time": -1]

        let plain = UnitAnswers.display(siValue: 1.5e9, dimension: bytes, preferring: nil, locale: locale)
        XCTAssertEqual(plain?.text, "1.5 GB")
        XCTAssertEqual(plain?.name, "gigabytes")

        let binary = UnitAnswers.display(siValue: 1.5e9, dimension: bytes, preferring: "MiB", locale: locale)
        XCTAssertEqual(binary?.text, "1,430.51 MiB")
        XCTAssertEqual(binary?.copy, "1430.51 MiB")

        XCTAssertEqual(UnitAnswers.display(siValue: 2e13, dimension: bytes, preferring: "MB", locale: locale)?.text, "20 TB")
        XCTAssertEqual(UnitAnswers.display(siValue: 500, dimension: bytes, preferring: nil, locale: locale)?.text, "500 bytes")
        XCTAssertEqual(UnitAnswers.display(siValue: 1e9, dimension: bytes, preferring: "km", locale: locale)?.text, "1 GB")
        XCTAssertEqual(UnitAnswers.display(siValue: 12.5e6, dimension: rate, preferring: "Mbps", locale: locale)?.text, "100 Mbit/s")
        XCTAssertEqual(UnitAnswers.display(siValue: 12.5e6, dimension: rate, preferring: nil, locale: locale)?.text, "12.5 MB/s")
        XCTAssertEqual(UnitAnswers.display(siValue: 12.5e6, dimension: rate, preferring: "GB", locale: locale)?.text, "12.5 MB/s")
        XCTAssertNil(UnitAnswers.display(siValue: 1, dimension: ["information": 2], preferring: nil, locale: locale))
    }

    func testTonFollowsTheLocale() {
        XCTAssertEqual(answer("1 ton")?.questionDetail, "US short tons")
        XCTAssertEqual(answer("1 ton", locale: Locale(identifier: "en_GB"))?.questionDetail, "imperial long tons")
        XCTAssertEqual(answer("1 tonne")?.value, "2,204.62 lb")
    }

    func testNoAnswerForAnythingElse() {
        for text in [
            "5", "5 kg in", "5 kg to km", "abc", "5k", "12 x 4", "5 km in km", "5 mb", "5 b",
            "5 min", "5 s", "5 h", "3pm", "5 kg to", "kg", "1,23 km", "5 foo", "6 ft 13", "",
        ] {
            XCTAssertEqual(UnitAnswers.answers(for: text, locale: locale), [], text)
        }
    }
}
