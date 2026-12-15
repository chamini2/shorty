import Foundation

/// Reads an amount of something physical and converts it: `5 km`, `72f`,
/// `6'2"`, `3 cups in ml`, `100 kph to mph`.
///
/// With a target the answer is what was asked for. Without one the guess is
/// the same amount in the other measurement system, since that is what a
/// pasted unit usually needs: a recipe in cups, a height in centimetres, a
/// temperature in the other scale. The left side always spells the unit out,
/// because a one letter unit is a guess: `5m` is metres here, and saying so
/// shows the reading before it is copied.
///
/// Time units are not read here (`5m` as minutes belongs to durations), nor is
/// money.
public enum UnitAnswers {
    public static func answers(for text: String, locale: Locale) -> [Answer] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Every reading starts with the amount; this keeps keystrokes cheap.
        guard let first = trimmed.first,
              first.isNumber || first == "." || first == "-" || first == "−" else {
            return []
        }

        // A plain `ton` is the long ton where the imperial one is still used.
        let longTons = usesLongTons(locale)
        let normalized = normalize(trimmed)

        for (left, right) in readings(of: normalized) {
            guard let source = quantity(left, longTons: longTons) else {
                continue
            }

            guard let right else {
                return guessed(from: source).map { [$0] } ?? []
            }

            guard let target = unit(right, longTons: longTons) else {
                continue
            }

            guard target.family == source.spec.family,
                  target.id != source.spec.id || source.isFeetAndInches else {
                return []
            }

            return [answer(from: source, to: .unit(target), confidence: 90)]
        }

        return []
    }

    /// Up to two decimals for ordinary amounts and three significant figures
    /// for small ones: `3.11`, `0.124`. Enough to use, not so many that the
    /// number has to be read twice.
    static func readable(_ value: Double) -> Double {
        let magnitude = abs(value)

        guard magnitude < 1 else {
            return (value * 100).rounded() / 100
        }

        guard magnitude > 0 else {
            return 0
        }

        let scale = pow(10, 2 - floor(log10(magnitude)))

        return (value * scale).rounded() / scale
    }

    // MARK: Lookup for expressions

    /// One unit as the expression evaluator sees it: a multiple of SI base
    /// units, so it can multiply and divide quantities without knowing what
    /// a unit is called.
    struct UnitLookup: Equatable, Sendable {
        let symbol: String
        let name: String
        /// SI value of one of this unit, less `offset`: `km` is 1000.
        let factor: Double
        /// Where zero sits in SI, for temperature scales; 0 otherwise.
        /// SI value = amount × factor + offset.
        let offset: Double
        /// Exponents of the base dimensions: speed is `["length": 1, "time": -1]`.
        let dimension: [String: Int]
    }

    /// The unit a spelling names, with the same spellings and case rules as
    /// the answers (`K` is kelvin only in upper case, `ton` follows the
    /// locale, `Gb` is bits and `GB` bytes). Time units are not here: the
    /// evaluator owns them.
    static func lookup(_ unitText: String, locale: Locale) -> UnitLookup? {
        let text = normalize(unitText.trimmingCharacters(in: .whitespacesAndNewlines))

        guard let spec = unit(text, longTons: usesLongTons(locale)) else {
            return DataUnit(text).map {
                UnitLookup(symbol: $0.symbol, name: $0.name, factor: $0.byteCount, offset: 0, dimension: $0.dimension)
            }
        }

        let zero = spec.si(0)

        return UnitLookup(
            symbol: spec.symbol,
            name: spec.name,
            factor: spec.si(1) - zero,
            offset: zero,
            dimension: spec.family.dimension
        )
    }

    /// An SI amount written in a unit a person would use: the preferred one
    /// (the unit the input was in) when it fits the dimension, otherwise the
    /// locale's usual one, then stepped along its system so the number reads
    /// easily. Nil when no unit here has that dimension.
    static func display(
        siValue: Double,
        dimension: [String: Int],
        preferring symbol: String?,
        locale: Locale
    ) -> (text: String, copy: String, name: String)? {
        let wanted = dimension.filter { $0.value != 0 }

        guard siValue.isFinite else {
            return nil
        }

        if wanted["information"] != nil {
            return DataUnit.display(bytes: siValue, dimension: wanted, preferring: symbol)
        }

        guard let family = Family.allCases.first(where: { $0.dimension == wanted }) else {
            return nil
        }

        let longTons = usesLongTons(locale)
        let preferred = symbol
            .flatMap { specs[$0] ?? unit(normalize($0), longTons: longTons) }
            .flatMap { $0.family == family ? $0 : nil }
            ?? specs[family.usual(metric: locale.measurementSystem != .us)]

        guard let preferred else {
            return nil
        }

        let target = rescaled(preferred) { $0.fromSI(siValue) }
        let value = readable(target.fromSI(siValue))

        return (
            target.label(Calculator.display(value)),
            target.label(Calculator.plain(value)),
            target.name
        )
    }

    private static func usesLongTons(_ locale: Locale) -> Bool {
        locale.region?.identifier == "GB"
    }

    // MARK: Reading

    private enum Family: CaseIterable {
        case length, mass, temperature, volume, speed, area, energy, pressure, angle, power

        var dimension: [String: Int] {
            switch self {
            case .length: ["length": 1]
            case .mass: ["mass": 1]
            case .temperature: ["temperature": 1]
            case .volume: ["length": 3]
            case .speed: ["length": 1, "time": -1]
            case .area: ["length": 2]
            case .energy: ["mass": 1, "length": 2, "time": -2]
            case .pressure: ["mass": 1, "length": -1, "time": -2]
            case .angle: ["angle": 1]
            case .power: ["mass": 1, "length": 2, "time": -3]
            }
        }

        /// Foundation's base unit in SI: litres and degrees are not SI.
        var siPerBase: Double {
            switch self {
            case .volume: 0.001
            case .angle: Double.pi / 180
            default: 1
            }
        }

        /// The unit for a result that has no input unit to follow.
        func usual(metric: Bool) -> String {
            switch self {
            case .length: metric ? "m" : "ft"
            case .mass: metric ? "kg" : "lb"
            case .temperature: metric ? "°C" : "°F"
            case .volume: metric ? "L" : "gal"
            case .speed: metric ? "km/h" : "mph"
            case .area: metric ? "m²" : "ft²"
            case .energy: metric ? "kJ" : "kcal"
            case .pressure: metric ? "kPa" : "psi"
            case .angle: "°"
            case .power: metric ? "kW" : "hp"
            }
        }
    }

    private struct Spec: @unchecked Sendable {
        let id: String
        let symbol: String
        let name: String
        let family: Family
        let unit: Dimension
        /// `90°` rather than `90 °`.
        var spaced = true

        func label(_ amount: String) -> String {
            spaced ? "\(amount) \(symbol)" : "\(amount)\(symbol)"
        }

        func convert(_ value: Double, to other: Spec) -> Double {
            other.unit.converter.value(fromBaseUnitValue: unit.converter.baseUnitValue(fromValue: value))
        }

        func si(_ value: Double) -> Double {
            unit.converter.baseUnitValue(fromValue: value) * family.siPerBase
        }

        func fromSI(_ value: Double) -> Double {
            unit.converter.value(fromBaseUnitValue: value / family.siPerBase)
        }
    }

    private struct Quantity {
        let value: Double
        let spec: Spec
        /// `6'2"`: held in feet, shown as feet and inches.
        let isFeetAndInches: Bool
        let confidence: Int
    }

    private enum Output {
        case unit(Spec)
        case feetAndInches
    }

    /// One spelling for the lookups: lower case, single spaces, typographic
    /// primes and degree look-alikes folded in.
    private static func normalize(_ text: String) -> String {
        var result = ""
        var lastWasSpace = false

        for character in text {
            switch character {
            case "′", "‘", "’": result.append("'")
            case "″", "“", "”": result.append("\"")
            case "º", "˚": result.append("°")
            case "−": result.append("-")
            case _ where character.isWhitespace:
                if !lastWasSpace {
                    result.append(" ")
                }
                lastWasSpace = true
                continue
            default: result.append(character)
            }

            lastWasSpace = false
        }

        return result.replacingOccurrences(of: "''", with: "\"")
    }

    /// Every way to cut the text into a source and a target at a connector,
    /// then the whole text as a source alone. `in` is both a connector and
    /// inches, so `5 in in cm` is tried at each `in`, and the first cut where
    /// both sides read wins.
    private static func readings(of text: String) -> [(String, String?)] {
        let range = NSRange(text.startIndex..., in: text)
        var result: [(String, String?)] = []

        for match in connector.matches(in: text, range: range) {
            guard let cut = Range(match.range, in: text) else {
                continue
            }

            let left = text[..<cut.lowerBound].trimmingCharacters(in: .whitespaces)
            let right = text[cut.upperBound...].trimmingCharacters(in: .whitespaces)

            // `5 kg in` is half typed: no answer until the target is.
            guard !left.isEmpty, !right.isEmpty else {
                continue
            }

            result.append((left, right))
        }

        result.append((text, nil))
        return result
    }

    private static let connector = try! NSRegularExpression(
        pattern: #"(?<=\s)(?:to|in|as|into)(?=\s)|->|→|="#,
        options: [.caseInsensitive]
    )

    /// `5`, `-3`, `.5`, `1,234.5`, `1_000`, with the unit after it.
    private static let amount = try! NSRegularExpression(
        pattern: #"^-?(?:(?:\d{1,3}(?:,\d{3})+|\d+(?:_\d+)*)(?:\.\d+)?|\.\d+)"#
    )

    /// `6'2"`, `6' 2"`, `6ft 2in`, `5 foot 11`.
    private static let feetAndInches = try! NSRegularExpression(
        pattern: #"^(\d+)\s*(?:'|ft|feet|foot)\s*(\d+(?:\.\d+)?)\s*(?:"|in|inch|inches)?$"#,
        options: [.caseInsensitive]
    )

    private static func quantity(_ text: String, longTons: Bool) -> Quantity? {
        let range = NSRange(text.startIndex..., in: text)

        if let match = feetAndInches.firstMatch(in: text, range: range),
           let feetRange = Range(match.range(at: 1), in: text),
           let inchesRange = Range(match.range(at: 2), in: text),
           let feet = Double(text[feetRange]),
           let inches = Double(text[inchesRange]),
           inches < 12,
           let spec = specs["ft"] {
            return Quantity(value: feet + inches / 12, spec: spec, isFeetAndInches: true, confidence: 70)
        }

        guard let match = amount.firstMatch(in: text, range: range),
              let numberRange = Range(match.range, in: text) else {
            return nil
        }

        let number = text[numberRange].filter { $0 != "," && $0 != "_" }
        let unitText = text[numberRange.upperBound...].trimmingCharacters(in: .whitespaces)

        guard let value = Double(number), value.isFinite,
              let spec = unit(unitText, longTons: longTons) else {
            return nil
        }

        // `5m`, `5g`: a single letter is a guess another reading may claim.
        let isSingleLetter = unitText.count == 1 && unitText.first?.isLetter == true

        return Quantity(value: value, spec: spec, isFeetAndInches: false, confidence: isSingleLetter ? 50 : 70)
    }

    private static func unit(_ text: String, longTons: Bool) -> Spec? {
        // `K` is kelvin, but `5k` is five thousand.
        let id = text == "K" ? "K" : aliases[text.lowercased()]

        guard let id else {
            return nil
        }

        if id == "ton" {
            return specs[longTons ? "long ton" : "short ton"]
        }

        return specs[id]
    }

    // MARK: Answering

    private static func guessed(from source: Quantity) -> Answer? {
        guard let output = guess(for: source) else {
            return nil
        }

        return answer(from: source, to: output, confidence: source.confidence)
    }

    /// The counterpart in the other system, scaled so the number is easy to
    /// read: `0.2 km` is `656 ft`, not `0.124 mi`.
    private static func guess(for source: Quantity) -> Output? {
        let value = source.value
        let feet = specs["ft"].map { source.spec.convert(value, to: $0) } ?? 0

        if source.isFeetAndInches {
            return rescaled(source, preferring: "cm")
        }

        switch source.spec.id {
        case "m" where feet >= 1 && feet < 10:
            return .feetAndInches
        case "m" where abs(feet) < 1:
            return rescaled(source, preferring: "in")
        case "cm" where value >= 100 && value <= 250:
            return .feetAndInches
        default:
            break
        }

        guard let preferred = counterparts[source.spec.id] else {
            return nil
        }

        return rescaled(source, preferring: preferred)
    }

    private static func rescaled(_ source: Quantity, preferring id: String) -> Output? {
        guard let preferred = specs[id] else {
            return nil
        }

        return .unit(rescaled(preferred, excluding: source.spec.id) { source.spec.convert(source.value, to: $0) })
    }

    /// The preferred unit, unless the amount in it is below one or in the
    /// tens of thousands: then the largest unit of its ladder that still keeps
    /// the number at one or more.
    private static func rescaled(_ preferred: Spec, excluding excluded: String? = nil, amount: (Spec) -> Double) -> Spec {
        let converted = abs(amount(preferred))

        guard converted < 1 || converted >= 10_000,
              let ladder = ladders.first(where: { $0.contains(preferred.id) }) else {
            return preferred
        }

        return ladder
            .compactMap { specs[$0] }
            .filter { $0.id != excluded }
            .last { abs(amount($0)) >= 1 }
            ?? preferred
    }

    private static func answer(from source: Quantity, to output: Output, confidence: Int) -> Answer {
        let question: String
        let questionDetail: String

        if source.isFeetAndInches {
            question = feetAndInchesLabel(source.value)
            questionDetail = "feet and inches"
        } else {
            question = source.spec.label(Calculator.display(source.value))
            questionDetail = source.spec.name
        }

        let value: String
        let valueDetail: String
        let copyText: String

        switch output {
        case let .unit(target):
            let converted = readable(source.spec.convert(source.value, to: target))
            value = target.label(Calculator.display(converted))
            copyText = target.label(Calculator.plain(converted))
            valueDetail = target.name
        case .feetAndInches:
            let feet = specs["ft"].map { source.spec.convert(source.value, to: $0) } ?? 0
            value = feetAndInchesLabel(feet)
            copyText = value
            valueDetail = "feet and inches · \(Calculator.display(readable(feet * 12))) in"
        }

        return Answer(
            kind: .unit,
            question: question,
            questionDetail: questionDetail,
            value: value,
            valueDetail: valueDetail,
            copyText: copyText,
            confidence: confidence
        )
    }

    /// `6′ 2″`, inches to a tenth: a height to the hundredth of an inch is
    /// noise.
    private static func feetAndInchesLabel(_ feet: Double) -> String {
        let totalInches = (feet * 12 * 10).rounded() / 10
        let wholeFeet = (totalInches / 12).rounded(.down)
        let inches = ((totalInches - wholeFeet * 12) * 10).rounded() / 10

        return "\(Calculator.display(wholeFeet))′ \(Calculator.display(inches))″"
    }

    // MARK: Units

    private static let usCup = UnitVolume(symbol: "cup", converter: UnitConverterLinear(coefficient: 0.2365882365))
    private static let usTablespoon = UnitVolume(symbol: "tbsp", converter: UnitConverterLinear(coefficient: 0.01478676478125))
    private static let usTeaspoon = UnitVolume(symbol: "tsp", converter: UnitConverterLinear(coefficient: 0.00492892159375))
    private static let longTon = UnitMass(symbol: "long ton", converter: UnitConverterLinear(coefficient: 1016.0469088))
    private static let megajoules = UnitEnergy(symbol: "MJ", converter: UnitConverterLinear(coefficient: 1_000_000))
    private static let wattHours = UnitEnergy(symbol: "Wh", converter: UnitConverterLinear(coefficient: 3600))
    private static let atmospheres = UnitPressure(symbol: "atm", converter: UnitConverterLinear(coefficient: 101_325))
    private static let feetPerSecond = UnitSpeed(symbol: "ft/s", converter: UnitConverterLinear(coefficient: 0.3048))
    /// Foundation rounds these to six places, which shows: 100 km at 20 km/h
    /// would come to 4:59:59.
    private static let kilometresPerHour = UnitSpeed(symbol: "km/h", converter: UnitConverterLinear(coefficient: 1000.0 / 3600))
    private static let knots = UnitSpeed(symbol: "kn", converter: UnitConverterLinear(coefficient: 1852.0 / 3600))

    /// Every unit, with every spelling it answers to (lower case).
    private static let table: [(Spec, [String])] = [
        // Length
        (Spec(id: "km", symbol: "km", name: "kilometres", family: .length, unit: UnitLength.kilometers),
         ["km", "kms"] + spelled("kilometre", "kilometer")),
        (Spec(id: "m", symbol: "m", name: "metres", family: .length, unit: UnitLength.meters),
         ["m", "mtr"] + spelled("metre", "meter")),
        (Spec(id: "cm", symbol: "cm", name: "centimetres", family: .length, unit: UnitLength.centimeters),
         ["cm", "cms"] + spelled("centimetre", "centimeter")),
        (Spec(id: "mm", symbol: "mm", name: "millimetres", family: .length, unit: UnitLength.millimeters),
         ["mm"] + spelled("millimetre", "millimeter")),
        (Spec(id: "µm", symbol: "µm", name: "micrometres", family: .length, unit: UnitLength.micrometers),
         ["µm", "μm", "um", "micron", "microns"] + spelled("micrometre", "micrometer")),
        (Spec(id: "nm", symbol: "nm", name: "nanometres", family: .length, unit: UnitLength.nanometers),
         ["nm"] + spelled("nanometre", "nanometer")),
        (Spec(id: "mi", symbol: "mi", name: "miles", family: .length, unit: UnitLength.miles),
         ["mi", "mile", "miles"]),
        (Spec(id: "yd", symbol: "yd", name: "yards", family: .length, unit: UnitLength.yards),
         ["yd", "yds", "yard", "yards"]),
        (Spec(id: "ft", symbol: "ft", name: "feet", family: .length, unit: UnitLength.feet),
         ["ft", "foot", "feet", "'"]),
        (Spec(id: "in", symbol: "in", name: "inches", family: .length, unit: UnitLength.inches),
         ["in", "inch", "inches", "\""]),
        (Spec(id: "nmi", symbol: "nmi", name: "nautical miles", family: .length, unit: UnitLength.nauticalMiles),
         ["nmi", "nautical mile", "nautical miles"]),

        // Mass
        (Spec(id: "t", symbol: "t", name: "tonnes", family: .mass, unit: UnitMass.metricTons),
         ["t", "tonne", "tonnes", "metric ton", "metric tons"]),
        (Spec(id: "kg", symbol: "kg", name: "kilograms", family: .mass, unit: UnitMass.kilograms),
         ["kg", "kgs", "kilo", "kilos"] + spelled("kilogram", "kilogramme")),
        (Spec(id: "g", symbol: "g", name: "grams", family: .mass, unit: UnitMass.grams),
         ["g"] + spelled("gram", "gramme")),
        (Spec(id: "mg", symbol: "mg", name: "milligrams", family: .mass, unit: UnitMass.milligrams),
         ["mg"] + spelled("milligram", "milligramme")),
        (Spec(id: "µg", symbol: "µg", name: "micrograms", family: .mass, unit: UnitMass.micrograms),
         ["µg", "μg", "ug", "mcg"] + spelled("microgram", "microgramme")),
        (Spec(id: "lb", symbol: "lb", name: "pounds", family: .mass, unit: UnitMass.pounds),
         ["lb", "lbs", "pound", "pounds"]),
        (Spec(id: "oz", symbol: "oz", name: "ounces", family: .mass, unit: UnitMass.ounces),
         ["oz", "ounce", "ounces"]),
        (Spec(id: "st", symbol: "st", name: "stone", family: .mass, unit: UnitMass.stones),
         ["st", "stone", "stones"]),
        (Spec(id: "short ton", symbol: "US tons", name: "US short tons", family: .mass, unit: UnitMass.shortTons),
         ["short ton", "short tons", "us ton", "us tons"]),
        (Spec(id: "long ton", symbol: "UK tons", name: "imperial long tons", family: .mass, unit: longTon),
         ["long ton", "long tons", "uk ton", "uk tons", "imperial ton", "imperial tons"]),

        // Temperature
        (Spec(id: "°C", symbol: "°C", name: "degrees Celsius", family: .temperature, unit: UnitTemperature.celsius),
         degrees("c", "celsius", "centigrade")),
        (Spec(id: "°F", symbol: "°F", name: "degrees Fahrenheit", family: .temperature, unit: UnitTemperature.fahrenheit),
         degrees("f", "fahrenheit")),
        (Spec(id: "K", symbol: "K", name: "kelvin", family: .temperature, unit: UnitTemperature.kelvin),
         ["kelvin", "kelvins", "°k", "degrees kelvin"]),

        // Volume: plain `gal`, `cup`, `pint` are US.
        (Spec(id: "L", symbol: "L", name: "litres", family: .volume, unit: UnitVolume.liters),
         ["l", "ltr"] + spelled("litre", "liter")),
        (Spec(id: "mL", symbol: "mL", name: "millilitres", family: .volume, unit: UnitVolume.milliliters),
         ["ml"] + spelled("millilitre", "milliliter")),
        (Spec(id: "cL", symbol: "cL", name: "centilitres", family: .volume, unit: UnitVolume.centiliters),
         ["cl"] + spelled("centilitre", "centiliter")),
        (Spec(id: "dL", symbol: "dL", name: "decilitres", family: .volume, unit: UnitVolume.deciliters),
         ["dl"] + spelled("decilitre", "deciliter")),
        (Spec(id: "m³", symbol: "m³", name: "cubic metres", family: .volume, unit: UnitVolume.cubicMeters),
         ["m3", "m³", "m^3", "cubic metre", "cubic metres", "cubic meter", "cubic meters"]),
        (Spec(id: "cm³", symbol: "cm³", name: "cubic centimetres", family: .volume, unit: UnitVolume.cubicCentimeters),
         ["cm3", "cm³", "cm^3", "cc", "cubic centimetre", "cubic centimetres", "cubic centimeter", "cubic centimeters"]),
        (Spec(id: "gal", symbol: "gal", name: "US gallons", family: .volume, unit: UnitVolume.gallons),
         ["gal", "gals", "gallon", "gallons"] + us("gal", "gallon", "gallons")),
        (Spec(id: "imp gal", symbol: "imp gal", name: "imperial gallons", family: .volume, unit: UnitVolume.imperialGallons),
         imperial("gal", "gallon", "gallons")),
        (Spec(id: "qt", symbol: "qt", name: "US quarts", family: .volume, unit: UnitVolume.quarts),
         ["qt", "quart", "quarts"] + us("qt", "quart", "quarts")),
        (Spec(id: "imp qt", symbol: "imp qt", name: "imperial quarts", family: .volume, unit: UnitVolume.imperialQuarts),
         imperial("qt", "quart", "quarts")),
        (Spec(id: "pt", symbol: "pt", name: "US pints", family: .volume, unit: UnitVolume.pints),
         ["pt", "pint", "pints"] + us("pt", "pint", "pints")),
        (Spec(id: "imp pt", symbol: "imp pt", name: "imperial pints", family: .volume, unit: UnitVolume.imperialPints),
         imperial("pt", "pint", "pints")),
        (Spec(id: "cup", symbol: "cups", name: "US cups", family: .volume, unit: usCup),
         ["cup", "cups"] + us("cup", "cups")),
        (Spec(id: "fl oz", symbol: "fl oz", name: "US fluid ounces", family: .volume, unit: UnitVolume.fluidOunces),
         ["fl oz", "floz", "fl. oz", "fl. oz.", "fluid ounce", "fluid ounces"] + us("fl oz", "fluid ounce", "fluid ounces")),
        (Spec(id: "imp fl oz", symbol: "imp fl oz", name: "imperial fluid ounces", family: .volume, unit: UnitVolume.imperialFluidOunces),
         imperial("fl oz", "fluid ounce", "fluid ounces")),
        (Spec(id: "tbsp", symbol: "tbsp", name: "US tablespoons", family: .volume, unit: usTablespoon),
         ["tbsp", "tbs", "tablespoon", "tablespoons"]),
        (Spec(id: "tsp", symbol: "tsp", name: "US teaspoons", family: .volume, unit: usTeaspoon),
         ["tsp", "teaspoon", "teaspoons"]),

        // Speed
        (Spec(id: "km/h", symbol: "km/h", name: "kilometres per hour", family: .speed, unit: kilometresPerHour),
         ["km/h", "kph", "kmh", "kmph", "km/hr", "kilometres per hour", "kilometers per hour"]),
        (Spec(id: "mph", symbol: "mph", name: "miles per hour", family: .speed, unit: UnitSpeed.milesPerHour),
         ["mph", "mi/h", "mile per hour", "miles per hour"]),
        (Spec(id: "m/s", symbol: "m/s", name: "metres per second", family: .speed, unit: UnitSpeed.metersPerSecond),
         ["m/s", "metres per second", "meters per second", "metre per second", "meter per second"]),
        (Spec(id: "ft/s", symbol: "ft/s", name: "feet per second", family: .speed, unit: feetPerSecond),
         ["ft/s", "feet per second", "foot per second"]),
        (Spec(id: "kn", symbol: "kn", name: "knots", family: .speed, unit: knots),
         ["kn", "kts", "knot", "knots"]),

        // Area
        (Spec(id: "m²", symbol: "m²", name: "square metres", family: .area, unit: UnitArea.squareMeters),
         squared("m", "metre", "metres", "meter", "meters")),
        (Spec(id: "km²", symbol: "km²", name: "square kilometres", family: .area, unit: UnitArea.squareKilometers),
         squared("km", "kilometre", "kilometres", "kilometer", "kilometers")),
        (Spec(id: "cm²", symbol: "cm²", name: "square centimetres", family: .area, unit: UnitArea.squareCentimeters),
         squared("cm", "centimetre", "centimetres", "centimeter", "centimeters")),
        (Spec(id: "ft²", symbol: "ft²", name: "square feet", family: .area, unit: UnitArea.squareFeet),
         squared("ft", "foot", "feet") + ["sqft"]),
        (Spec(id: "in²", symbol: "in²", name: "square inches", family: .area, unit: UnitArea.squareInches),
         squared("in", "inch", "inches")),
        (Spec(id: "yd²", symbol: "yd²", name: "square yards", family: .area, unit: UnitArea.squareYards),
         squared("yd", "yard", "yards")),
        (Spec(id: "mi²", symbol: "mi²", name: "square miles", family: .area, unit: UnitArea.squareMiles),
         squared("mi", "mile", "miles")),
        (Spec(id: "ac", symbol: "ac", name: "acres", family: .area, unit: UnitArea.acres),
         ["ac", "acre", "acres"]),
        (Spec(id: "ha", symbol: "ha", name: "hectares", family: .area, unit: UnitArea.hectares),
         ["ha", "hectare", "hectares"]),

        // Energy
        (Spec(id: "J", symbol: "J", name: "joules", family: .energy, unit: UnitEnergy.joules),
         ["j", "joule", "joules"]),
        (Spec(id: "kJ", symbol: "kJ", name: "kilojoules", family: .energy, unit: UnitEnergy.kilojoules),
         ["kj", "kilojoule", "kilojoules"]),
        (Spec(id: "MJ", symbol: "MJ", name: "megajoules", family: .energy, unit: megajoules),
         ["mj", "megajoule", "megajoules"]),
        (Spec(id: "cal", symbol: "cal", name: "calories", family: .energy, unit: UnitEnergy.calories),
         ["cal", "calorie", "calories"]),
        (Spec(id: "kcal", symbol: "kcal", name: "kilocalories", family: .energy, unit: UnitEnergy.kilocalories),
         ["kcal", "kcals", "kilocalorie", "kilocalories"]),
        (Spec(id: "Wh", symbol: "Wh", name: "watt-hours", family: .energy, unit: wattHours),
         ["wh", "watt hour", "watt hours", "watt-hour", "watt-hours"]),
        (Spec(id: "kWh", symbol: "kWh", name: "kilowatt-hours", family: .energy, unit: UnitEnergy.kilowattHours),
         ["kwh", "kilowatt hour", "kilowatt hours", "kilowatt-hour", "kilowatt-hours"]),

        // Pressure: `mb` is megabytes, so millibars only as `mbar`.
        (Spec(id: "Pa", symbol: "Pa", name: "pascals", family: .pressure, unit: UnitPressure.newtonsPerMetersSquared),
         ["pa", "pascal", "pascals"]),
        (Spec(id: "hPa", symbol: "hPa", name: "hectopascals", family: .pressure, unit: UnitPressure.hectopascals),
         ["hpa", "hectopascal", "hectopascals"]),
        (Spec(id: "kPa", symbol: "kPa", name: "kilopascals", family: .pressure, unit: UnitPressure.kilopascals),
         ["kpa", "kilopascal", "kilopascals"]),
        (Spec(id: "MPa", symbol: "MPa", name: "megapascals", family: .pressure, unit: UnitPressure.megapascals),
         ["mpa", "megapascal", "megapascals"]),
        (Spec(id: "bar", symbol: "bar", name: "bar", family: .pressure, unit: UnitPressure.bars),
         ["bar", "bars"]),
        (Spec(id: "mbar", symbol: "mbar", name: "millibars", family: .pressure, unit: UnitPressure.millibars),
         ["mbar", "millibar", "millibars"]),
        (Spec(id: "psi", symbol: "psi", name: "pounds per square inch", family: .pressure, unit: UnitPressure.poundsForcePerSquareInch),
         ["psi", "pound per square inch", "pounds per square inch"]),
        (Spec(id: "atm", symbol: "atm", name: "atmospheres", family: .pressure, unit: atmospheres),
         ["atm", "atmosphere", "atmospheres"]),
        (Spec(id: "mmHg", symbol: "mmHg", name: "millimetres of mercury", family: .pressure, unit: UnitPressure.millimetersOfMercury),
         ["mmhg", "mm hg", "millimetres of mercury", "millimeters of mercury"]),
        (Spec(id: "inHg", symbol: "inHg", name: "inches of mercury", family: .pressure, unit: UnitPressure.inchesOfMercury),
         ["inhg", "in hg", "inches of mercury"]),

        // Angle: a bare `degrees` is an angle; `degrees f` is a temperature.
        (Spec(id: "°", symbol: "°", name: "degrees", family: .angle, unit: UnitAngle.degrees, spaced: false),
         ["°", "deg", "degs", "degree", "degrees"]),
        (Spec(id: "rad", symbol: "rad", name: "radians", family: .angle, unit: UnitAngle.radians),
         ["rad", "rads", "radian", "radians"]),

        // Power
        (Spec(id: "W", symbol: "W", name: "watts", family: .power, unit: UnitPower.watts),
         ["w", "watt", "watts"]),
        (Spec(id: "kW", symbol: "kW", name: "kilowatts", family: .power, unit: UnitPower.kilowatts),
         ["kw", "kilowatt", "kilowatts"]),
        (Spec(id: "MW", symbol: "MW", name: "megawatts", family: .power, unit: UnitPower.megawatts),
         ["mw", "megawatt", "megawatts"]),
        (Spec(id: "hp", symbol: "hp", name: "horsepower", family: .power, unit: UnitPower.horsepower),
         ["hp", "bhp", "horsepower"]),
    ]

    private static let specs: [String: Spec] = Dictionary(
        table.map { ($0.0.id, $0.0) },
        uniquingKeysWith: { first, _ in first }
    )

    private static let aliases: [String: String] = {
        var result: [String: String] = ["ton": "ton", "tons": "ton"]

        for (spec, spellings) in table {
            for spelling in spellings {
                result[spelling] = spec.id
            }
        }

        return result
    }()

    /// What a unit is usually wanted in when no target is given.
    private static let counterparts: [String: String] = [
        "km": "mi", "m": "ft", "cm": "in", "mm": "in", "µm": "in", "nm": "in",
        "mi": "km", "yd": "m", "ft": "m", "in": "cm", "nmi": "km",
        "t": "lb", "kg": "lb", "g": "oz", "mg": "g", "µg": "mg",
        "lb": "kg", "oz": "g", "st": "kg", "short ton": "t", "long ton": "t",
        "°C": "°F", "°F": "°C", "K": "°C",
        "L": "gal", "mL": "fl oz", "cL": "fl oz", "dL": "fl oz", "m³": "gal", "cm³": "fl oz",
        "gal": "L", "imp gal": "L", "qt": "L", "imp qt": "L", "pt": "L", "imp pt": "L",
        "cup": "mL", "fl oz": "mL", "imp fl oz": "mL", "tbsp": "mL", "tsp": "mL",
        "km/h": "mph", "mph": "km/h", "m/s": "km/h", "ft/s": "km/h", "kn": "km/h",
        "m²": "ft²", "ft²": "m²", "km²": "mi²", "mi²": "km²", "cm²": "in²", "in²": "cm²", "yd²": "m²",
        "ac": "ha", "ha": "ac",
        "kcal": "kJ", "kJ": "kcal", "kWh": "MJ", "MJ": "kWh", "J": "cal", "cal": "J", "Wh": "kJ",
        "psi": "bar", "bar": "psi", "hPa": "inHg", "mbar": "inHg", "atm": "bar",
        "Pa": "psi", "kPa": "psi", "MPa": "psi", "mmHg": "kPa", "inHg": "hPa",
        "°": "rad", "rad": "°",
        "W": "hp", "kW": "hp", "MW": "hp", "hp": "kW",
    ]

    /// Units of one system, smallest first, that a guess may step along when
    /// the number would otherwise be below one or in the tens of thousands.
    private static let ladders: [[String]] = [
        ["mm", "cm", "m", "km"], ["in", "ft", "mi"],
        ["mg", "g", "kg", "t"],
        ["mL", "L"], ["fl oz", "gal"],
        ["cm²", "m²", "km²"], ["in²", "ft²", "mi²"],
    ]

    // MARK: Spellings

    private static func spelled(_ uk: String, _ us: String) -> [String] {
        [uk, uk + "s", us, us + "s"]
    }

    private static func degrees(_ names: String...) -> [String] {
        names.flatMap { name in
            [name, "°" + name, "degrees " + name, "degree " + name, "deg " + name, "° " + name]
        }
    }

    private static func us(_ names: String...) -> [String] {
        names.map { "us " + $0 }
    }

    private static func imperial(_ names: String...) -> [String] {
        names.flatMap { ["imperial " + $0, "imp " + $0, "uk " + $0] }
    }

    private static func squared(_ symbol: String, _ words: String...) -> [String] {
        [
            symbol + "2", symbol + "²", symbol + "^2",
            "sq " + symbol, "sq. " + symbol, "sq" + symbol,
            "square " + symbol,
        ] + words.map { "square " + $0 }
    }
}
