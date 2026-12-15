import Foundation

/// Reads a whole number written in one base and gives it in another:
/// `0xff`, `0b1010`, `0o17`, `255 in hex`, `0xff in binary`.
///
/// A prefixed number with nothing after it is read back in decimal, since a
/// prefix is the one thing a person cannot read at a glance. A bare decimal
/// with no target answers itself, so it gets no row. Only non-negative
/// integers that fit in 64 bits are read; anything else is not this.
public enum NumberBaseAnswers {
    public static func answers(for text: String) -> [Answer] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Every reading starts with a digit; this keeps the keystroke path cheap.
        guard let first = trimmed.first, first.isASCII, first.isNumber else {
            return []
        }

        let range = NSRange(trimmed.startIndex..., in: trimmed)

        guard let match = pattern.firstMatch(in: trimmed, range: range),
              let sourceRange = Range(match.range(at: 1), in: trimmed),
              let (source, number) = read(String(trimmed[sourceRange])) else {
            return []
        }

        let target: Base

        if let targetRange = Range(match.range(at: 2), in: trimmed) {
            guard let named = Base.named[trimmed[targetRange].lowercased()],
                  named != source else {
                return []
            }

            target = named
        } else {
            // `255` answers itself.
            guard source != .decimal else {
                return []
            }

            target = .decimal
        }

        // The bases on neither side, so the row shows all four at once.
        let others = Base.allCases
            .filter { $0 != source && $0 != target }
            .map { $0.display(number) }
            .joined(separator: " · ")

        return [
            Answer(
                kind: .numberBase,
                question: source.display(number),
                questionDetail: source.name,
                value: target.display(number),
                valueDetail: others,
                copyText: target.copy(number),
                confidence: 90
            ),
        ]
    }

    private enum Base: CaseIterable {
        case decimal
        case hexadecimal
        case binary
        case octal

        static let named: [String: Base] = [
            "hex": .hexadecimal, "hexadecimal": .hexadecimal,
            "bin": .binary, "binary": .binary,
            "oct": .octal, "octal": .octal,
            "dec": .decimal, "decimal": .decimal,
        ]

        var name: String {
            switch self {
            case .decimal: "decimal"
            case .hexadecimal: "hexadecimal"
            case .binary: "binary"
            case .octal: "octal"
            }
        }

        var radix: Int {
            switch self {
            case .decimal: 10
            case .hexadecimal: 16
            case .binary: 2
            case .octal: 8
            }
        }

        var prefix: String {
            switch self {
            case .decimal: ""
            case .hexadecimal: "0x"
            case .binary: "0b"
            case .octal: "0o"
            }
        }

        /// For reading: decimal in thousands, binary in nibbles, so a long run
        /// of ones and zeros can be counted.
        func display(_ number: UInt64) -> String {
            let digits = String(number, radix: radix)

            switch self {
            case .decimal:
                return grouped(digits, size: 3, separator: ",")
            case .binary:
                return prefix + grouped(digits, size: 4, separator: "_")
            case .hexadecimal, .octal:
                return prefix + digits
            }
        }

        /// For pasting: no separators, but the prefix stays, since `11111111`
        /// pasted anywhere reads as eleven million.
        func copy(_ number: UInt64) -> String {
            prefix + String(number, radix: radix)
        }
    }

    /// `^source( in|to|as target)?$`, the source a prefixed literal with
    /// optional `_` separators or a plain decimal.
    private static let pattern = try! NSRegularExpression(
        pattern: #"^(0[xX][0-9a-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|[0-9][0-9_]*)(?:\s+(?:in|to|as)\s+([A-Za-z]+))?$"#
    )

    private static func read(_ literal: String) -> (Base, UInt64)? {
        let lowered = literal.lowercased()
        let base: Base

        switch lowered.prefix(2) {
        case "0x": base = .hexadecimal
        case "0b": base = .binary
        case "0o": base = .octal
        default: base = .decimal
        }

        let digits = lowered.dropFirst(base.prefix.count).filter { $0 != "_" }

        guard !digits.isEmpty, let number = UInt64(digits, radix: base.radix) else {
            return nil
        }

        return (base, number)
    }

    private static func grouped(_ digits: String, size: Int, separator: Character) -> String {
        var result = ""
        result.reserveCapacity(digits.count + digits.count / size)

        for (offset, digit) in digits.enumerated() {
            if offset > 0, (digits.count - offset) % size == 0 {
                result.append(separator)
            }

            result.append(digit)
        }

        return result
    }
}
