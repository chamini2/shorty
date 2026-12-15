import Foundation

/// Reads a size or a transfer rate and gives it the other way it is commonly
/// written: `1.5 GB` in GiB, `4 GiB` in GB, `1 Gb` in bytes, `100 mbps` in
/// MB/s.
///
/// Sizes are where a misreading costs the most: a gigabyte is 1000³ or 1024³
/// bytes depending on who wrote it, and `Gb` is an eighth of `GB`. So nothing
/// is left implicit: the left side spells out the unit and how many bytes it
/// is, and the right side gives the exact byte count, so the reading can be
/// checked before it is copied.
///
/// The case rule is the conventional one: an upper case prefix with a lower
/// case `b` (`Kb`, `Mb`, `Gb`) is bits, and so is a lower case `…bps`
/// (`100 mbps` is a line speed). Anything else with a `b` is bytes: `gb`,
/// `GB`, `mb`. In particular `mb` is megabytes, never millibars.
public enum DataSizeAnswers {
    public static func answers(for text: String) -> [Answer] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Every reading starts with the amount; this keeps keystrokes cheap.
        guard let first = trimmed.first, first.isASCII, first.isNumber || first == "." else {
            return []
        }

        let range = NSRange(trimmed.startIndex..., in: trimmed)

        guard let match = pattern.firstMatch(in: trimmed, range: range),
              let amountRange = Range(match.range(at: 1), in: trimmed),
              let unitRange = Range(match.range(at: 2), in: trimmed),
              let amount = Decimal(
                  string: trimmed[amountRange].filter { $0 != "," && $0 != "_" },
                  locale: Locale(identifier: "en_US_POSIX")
              ),
              let source = DataUnit(String(trimmed[unitRange])) else {
            return []
        }

        let bytes = amount * source.bytes
        let output: (value: DataUnit, detail: String?)

        if let targetRange = Range(match.range(at: 3), in: trimmed) {
            guard let target = DataUnit(String(trimmed[targetRange])),
                  target.isRate == source.isRate,
                  target != source else {
                return []
            }

            output = (target, exact(bytes, isRate: source.isRate))
        } else {
            guard let guessed = guess(from: source, bytes: bytes) else {
                return []
            }

            output = guessed
        }

        let converted = UnitAnswers.readable(double(bytes / output.value.bytes))

        return [
            Answer(
                kind: .dataSize,
                question: source.label(Calculator.display(double(amount)), amount: amount),
                questionDetail: source.explanation,
                value: output.value.label(Calculator.display(converted), amount: Decimal(converted)),
                valueDetail: output.detail,
                copyText: output.value.label(Calculator.plain(converted), amount: Decimal(converted)),
                confidence: 90
            ),
        ]
    }

    /// The other common way to write the same amount: decimal and binary
    /// units swap at the same order, bits become bytes, bytes get the unit a
    /// person would say.
    private static func guess(from source: DataUnit, bytes: Decimal) -> (value: DataUnit, detail: String?)? {
        let isRate = source.isRate

        if source.isBits {
            let value = DataUnit.best(for: bytes, binary: false, isRate: isRate)

            if isRate {
                return (value, DataUnit.best(for: bytes, binary: true, isRate: true).formatted(bytes))
            }

            return (value, value.order == 0 ? nil : exact(bytes, isRate: false))
        }

        if source.order == 0 {
            let value = DataUnit.best(for: bytes, binary: false, isRate: isRate)

            // A few hundred bytes are already in the unit anyone would say.
            guard value.order > 0 else {
                return nil
            }

            return (value, DataUnit.best(for: bytes, binary: true, isRate: isRate).formatted(bytes))
        }

        let value = DataUnit(order: source.order, isBinary: !source.isBinary, isBits: false, isRate: isRate)
        let detail = isRate
            ? DataUnit.best(for: bytes, binary: false, bits: true, isRate: true).formatted(bytes)
            : exact(bytes, isRate: false)

        return (value, detail)
    }

    private static func exact(_ bytes: Decimal, isRate: Bool) -> String {
        let count = bytes.formatted(groupedStyle)

        if isRate {
            return "\(count) bytes/s"
        }

        return bytes == 1 ? "1 byte" : "\(count) bytes"
    }

    private static func double(_ value: Decimal) -> Double {
        NSDecimalNumber(decimal: value).doubleValue
    }

    /// `amount unit` with an optional `to|in|as|into|->|= unit`.
    private static let pattern = try! NSRegularExpression(
        pattern: #"^((?:\d{1,3}(?:,\d{3})+|\d+(?:_\d+)*)(?:\.\d+)?|\.\d+)\s*([A-Za-z][A-Za-z/ ]*?)(?:(?:\s+(?:to|in|as|into)\s+|\s*(?:->|→|=)\s*)([A-Za-z][A-Za-z/ ]*))?$"#,
        options: [.caseInsensitive]
    )
}

/// Byte counts as written for reading: grouped, a fraction only for bits.
/// Fixed to `en_US` like `Calculator.display` (POSIX does not group).
private let groupedStyle = Decimal.FormatStyle(locale: Locale(identifier: "en_US"))
    .precision(.fractionLength(0...3))

/// One unit of digital information: its power of 1000 or 1024, whether it
/// counts bits, and whether it is per second. The one list of data size
/// spellings: the answers here and `UnitAnswers.lookup` both read it.
struct DataUnit: Equatable {
    let order: Int
    let isBinary: Bool
    let isBits: Bool
    let isRate: Bool

    init(order: Int, isBinary: Bool, isBits: Bool, isRate: Bool) {
        self.order = order
        self.isBinary = isBinary && order > 0
        self.isBits = isBits
        self.isRate = isRate
    }

    init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespaces)
        var isRate = false
        var bitsByCase = false
        let lowered = text.lowercased()

        for suffix in ["/s", "/sec", " per second", "ps"] where lowered.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            isRate = true
            // `mbps` is a line speed: bits, whatever the case.
            bitsByCase = suffix == "ps" && text == text.lowercased()
            break
        }

        // `Kb`, `Mb`, `Gb`: upper case prefix, lower case b.
        if text.count == 2, let prefix = text.first, prefix.isUppercase, text.last == "b" {
            bitsByCase = true
        }

        guard let (order, isBinary, isBits) = Self.spellings[text.lowercased()] else {
            return nil
        }

        self.init(order: order, isBinary: isBinary, isBits: isBits || bitsByCase, isRate: isRate)
    }

    var bytes: Decimal {
        var result: Decimal = 1

        for _ in 0..<order {
            result *= isBinary ? 1024 : 1000
        }

        return isBits ? result / 8 : result
    }

    /// Bytes in one of this unit, for the evaluator, whose base is the byte.
    var byteCount: Double {
        NSDecimalNumber(decimal: bytes).doubleValue
    }

    var dimension: [String: Int] {
        isRate ? ["information": 1, "time": -1] : ["information": 1]
    }

    /// A byte count (per second, for a rate) in the preferred unit when it
    /// names one of the same dimension, else in decimal bytes the way Finder
    /// writes them; stepped to the largest unit of the same kind (decimal or
    /// binary, bits or bytes) when the number would be below one or in the
    /// tens of thousands.
    static func display(bytes: Double, dimension: [String: Int], preferring symbol: String?) -> (text: String, copy: String, name: String)? {
        let isRate: Bool

        switch dimension {
        case ["information": 1]: isRate = false
        case ["information": 1, "time": -1]: isRate = true
        default: return nil
        }

        let preferred = symbol.flatMap(DataUnit.init).flatMap { $0.isRate == isRate ? $0 : nil }
            ?? DataUnit(order: 0, isBinary: false, isBits: false, isRate: isRate)
        let amount = abs(bytes / preferred.byteCount)
        let target = amount >= 1 && amount < 10_000 && preferred.order > 0
            ? preferred
            : best(for: Decimal(abs(bytes)), binary: preferred.isBinary, bits: preferred.isBits, isRate: isRate)
        let value = UnitAnswers.readable(bytes / target.byteCount)

        return (
            target.label(Calculator.display(value), amount: Decimal(value)),
            target.label(Calculator.plain(value), amount: Decimal(value)),
            target.name
        )
    }

    var symbol: String {
        if order == 0 {
            return isRate ? (isBits ? "bit/s" : "B/s") : (isBits ? "bits" : "bytes")
        }

        let letter = Self.prefixes[order]
        let prefix = isBinary ? "\(letter)i" : (isBits && order == 1 ? "k" : letter)
        let unit = isBits ? "\(prefix)bit" : "\(prefix)B"

        return isRate ? "\(unit)/s" : unit
    }

    var name: String {
        let prefix = (isBinary ? Self.binaryNames : Self.decimalNames)[order]
        let unit = prefix + (isBits ? "bits" : "bytes")

        return isRate ? "\(unit) per second" : unit
    }

    /// The name and, for anything bigger than its base, how many bytes one
    /// of it holds: `gigabits · 125,000,000 bytes each`.
    var explanation: String {
        guard !isRate, order > 0 else {
            return name
        }

        let each = bytes.formatted(groupedStyle)

        return "\(name) · \(each) bytes each"
    }

    /// `1.5 GB`; a single byte or bit is singular.
    func label(_ number: String, amount: Decimal) -> String {
        guard order == 0, !isRate, amount == 1 else {
            return "\(number) \(symbol)"
        }

        return "\(number) \(isBits ? "bit" : "byte")"
    }

    func formatted(_ bytes: Decimal) -> String {
        let value = UnitAnswers.readable(NSDecimalNumber(decimal: bytes / self.bytes).doubleValue)

        return label(Calculator.display(value), amount: Decimal(value))
    }

    /// The largest unit that keeps the number at one or more.
    static func best(for bytes: Decimal, binary: Bool, bits: Bool = false, isRate: Bool) -> DataUnit {
        var best = DataUnit(order: 0, isBinary: binary, isBits: bits, isRate: isRate)

        for order in 1..<prefixes.count {
            let candidate = DataUnit(order: order, isBinary: binary, isBits: bits, isRate: isRate)

            guard bytes >= candidate.bytes else {
                break
            }

            best = candidate
        }

        return best
    }

    private static let prefixes = ["", "K", "M", "G", "T", "P"]
    private static let decimalNames = ["", "kilo", "mega", "giga", "tera", "peta"]
    private static let binaryNames = ["", "kibi", "mebi", "gibi", "tebi", "pebi"]

    /// Lower case spelling → (order, binary, bits).
    private static let spellings: [String: (Int, Bool, Bool)] = {
        var result: [String: (Int, Bool, Bool)] = [
            "b": (0, false, false), "byte": (0, false, false), "bytes": (0, false, false),
            "bit": (0, false, true), "bits": (0, false, true),
        ]

        for order in 1..<prefixes.count {
            let letter = prefixes[order].lowercased()
            let decimal = decimalNames[order]
            let binary = binaryNames[order]

            for spelling in ["\(letter)b", "\(decimal)byte", "\(decimal)bytes"] {
                result[spelling] = (order, false, false)
            }

            for spelling in ["\(letter)ib", "\(binary)byte", "\(binary)bytes"] {
                result[spelling] = (order, true, false)
            }

            for spelling in ["\(letter)bit", "\(letter)bits", "\(decimal)bit", "\(decimal)bits"] {
                result[spelling] = (order, false, true)
            }

            for spelling in ["\(letter)ibit", "\(letter)ibits", "\(binary)bit", "\(binary)bits"] {
                result[spelling] = (order, true, true)
            }
        }

        return result
    }()
}
