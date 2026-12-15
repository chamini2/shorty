import Foundation

/// Works out what was typed, when what was typed is arithmetic.
///
/// The syntax is the one everybody already knows from Python and school
/// algebra, with one deliberate difference: `^` raises to a power rather than
/// meaning bitwise exclusive-or. In a box where people type `2^10` expecting
/// 1024, the programmer's reading would be a trap.
///
/// Nothing here throws for the user's benefit. A half-typed expression is the
/// normal state of a box being typed into, so anything that does not parse
/// simply has no answer and shows no row.
public enum Calculator {
    /// The sum as a row: the expression as understood on the left, so a
    /// typed `x` shows up as the `×` it was taken for.
    public static func answers(for text: String) -> [Answer] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if let percentage = percentageQuestion(trimmed) {
            return [percentage]
        }

        // `2026-12-25` is a date, never 1989.
        guard !looksLikeDate(trimmed), isWorthEvaluating(trimmed), let result = evaluation(trimmed) else {
            return []
        }

        // `10 / 100 as %` answers as the percentage it asked for.
        let percent = result.asPercent ? result.value * 100 : nil

        return [
            Answer(
                kind: .arithmetic,
                question: readable(trimmed),
                value: percent.map { "\(display($0))%" } ?? display(result.value),
                copyText: percent.map { "\(plain($0))%" } ?? plain(result.value),
                confidence: confidence(of: trimmed)
            ),
        ]
    }

    /// The answer, or nothing when the text is not arithmetic.
    ///
    /// Read by the same expression reader as times and units, keeping only a
    /// reading that is a plain number: `12/25` is twelve over twenty-five
    /// here, whatever else it may also be.
    public static func evaluate(_ text: String) -> Double? {
        evaluation(text)?.value
    }

    /// The number, and whether it was asked for as a percentage.
    private static func evaluation(_ text: String) -> (value: Double, asPercent: Bool)? {
        // A plain number does not depend on the clock, zone or locale.
        let format = MomentFormat(now: Date(timeIntervalSince1970: 0), localZone: .gmt, locale: Locale(identifier: "en_US_POSIX"))

        for reading in ExpressionAnswers.readings(of: text, format: format) {
            let term = reading.term

            guard !term.involvesTime, !term.involvesUnits, let value = term.value.asNumber, value.isFinite else {
                continue
            }

            if case .percent = term.value, term.convertedUnit {
                return (value, true)
            }

            return (value, false)
        }

        return nil
    }

    /// Whether the text is worth showing an answer for.
    ///
    /// A bare number is not: `42` answers itself, and a ten digit one is a
    /// timestamp that the epoch conversion already explains. There has to be
    /// something to work out.
    public static func isWorthEvaluating(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            return false
        }

        let hasOperation = trimmed.contains { "+-*/%^()×÷−!".contains($0) }
        let hasWord = trimmed.rangeOfCharacter(from: .letters) != nil

        return hasOperation || hasWord
    }

    /// Grouped for reading, and trimmed of the noise a `Double` carries: the
    /// answer to `0.1 + 0.2` is `0.3` here rather than seventeen decimal
    /// places of binary floating point.
    public static func display(_ value: Double) -> String {
        let rounded = (value * roundingScale).rounded() / roundingScale
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.maximumFractionDigits = maximumFractionDigits

        return formatter.string(from: NSNumber(value: rounded)) ?? plain(rounded)
    }

    /// The same number without the grouping, which is what belongs on the
    /// pasteboard: a comma pasted into a spreadsheet is not a number.
    public static func plain(_ value: Double) -> String {
        let rounded = (value * roundingScale).rounded() / roundingScale

        if rounded == rounded.rounded(), abs(rounded) < 1e15 {
            return String(Int64(rounded))
        }

        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = maximumFractionDigits

        return formatter.string(from: NSNumber(value: rounded)) ?? "\(rounded)"
    }

    /// How sure an expression is arithmetic. Only a name or a constant on
    /// its own (`e`, `pi`, `sqrt 2`) is a weak guess: `e` is far more often
    /// the start of a word. `12/25` reads as a date first.
    private static func confidence(of text: String) -> Int {
        if looksLikeDayAndMonth(text) {
            return 60
        }

        let hasOperator = text.contains { "+-*/%^×÷−".contains($0) }
            || text.range(of: #"\d\s*[xX]\s*[\d(.]"#, options: .regularExpression) != nil

        return hasOperator ? 90 : 40
    }

    private static func looksLikeDate(_ text: String) -> Bool {
        text.range(of: #"^\d{4}-\d{1,2}-\d{1,2}$"#, options: .regularExpression) != nil
    }

    /// `12/25`: two small whole numbers either side of a slash.
    private static func looksLikeDayAndMonth(_ text: String) -> Bool {
        guard let match = text.firstMatch(of: /^(\d{1,2})\s*\/\s*(\d{1,2})$/),
              let first = Int(match.1), let second = Int(match.2) else {
            return false
        }

        return (1...31).contains(first) && (1...31).contains(second) && min(first, second) <= 12
    }

    /// The expression as it was read: operators as they are written on
    /// paper, so `12x4` shows as `12 × 4` and a misread is visible.
    /// Everything else keeps the spacing it was typed with, and a `-` that
    /// negates stays a plain minus.
    private static func readable(_ text: String) -> String {
        guard let tokens = ExpressionTokenizer.tokens(text) else {
            return text
        }

        var result = ""
        var previous: ExpressionToken?
        var afterOperator = false

        for (position, token) in tokens.enumerated() {
            if isBinary(token, after: previous, before: tokens[safe: position + 1]) {
                result += " \(symbols[token.text] ?? token.text) "
                afterOperator = true
            } else {
                if let previous, !afterOperator, previous.range.upperBound <= token.range.lowerBound,
                   text[previous.range.upperBound..<token.range.lowerBound].contains(where: \.isWhitespace) {
                    result += " "
                }

                switch token.kind {
                case .slashDate:
                    result += token.raw.split(separator: "/").joined(separator: " ÷ ")
                case .symbol:
                    result += token.text
                default:
                    result += token.raw
                }

                afterOperator = false
            }

            previous = token
        }

        return result
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// A sign between two values, as opposed to a minus that negates, a `%`
    /// that makes a percentage, or an `x` inside a word.
    private static func isBinary(_ token: ExpressionToken, after previous: ExpressionToken?, before next: ExpressionToken?) -> Bool {
        guard let previous, endsValue(previous) else {
            return false
        }

        // `20% of 45` keeps its percentage whole: `of` follows a share.
        if token.isSymbol("%"), next?.isWord("of") == true {
            return false
        }

        if token.isSymbol("%") || token.isWord("x") {
            return next.map(startsValue) ?? false
        }

        return token.kind == .symbol && ["+", "-", "*", "/", "^", "<", ">", "<=", ">=", "==", "!="].contains(token.text)
    }

    private static func endsValue(_ token: ExpressionToken) -> Bool {
        switch token.kind {
        case .symbol:
            token.text == ")" || token.text == "%"
        case .word:
            functions[token.text] == nil
        default:
            true
        }
    }

    private static func startsValue(_ token: ExpressionToken) -> Bool {
        token.kind != .symbol || token.text == "("
    }

    private static let symbols = ["*": "×", "/": "÷", "-": "−", "x": "×"]

    /// `what % is 9 of 45`, `9 is what % of 45`, `15% off 80`: the three ways
    /// a percentage is asked for in words.
    private static func percentageQuestion(_ text: String) -> Answer? {
        let lowered = text.lowercased()
        let number = #"(-?[\d.,_]+)"#
        let percent = #"(?:%|percent|pct)"#

        if let groups = captures(lowered, #"^what\s*\#(percent)\s*(?:is|of)?\s*\#(number)\s+(?:of|out of)\s+\#(number)\??$"#)
            ?? captures(lowered, #"^\#(number)\s+(?:is\s+)?what\s*\#(percent)\s+of\s+\#(number)\??$"#),
            let part = evaluate(groups[0]), let whole = evaluate(groups[1]), whole != 0 {
            let share = part / whole * 100

            return Answer(
                kind: .arithmetic,
                question: "\(display(part)) of \(display(whole))",
                questionDetail: "as a percentage",
                value: "\(display(share))%",
                copyText: "\(plain(share))%",
                confidence: 90
            )
        }

        if let groups = captures(lowered, #"^\#(number)\s*\#(percent)\s+off\s+\#(number)$"#),
           let share = evaluate(groups[0]), let whole = evaluate(groups[1]) {
            let saved = whole * share / 100
            let value = whole - saved

            return Answer(
                kind: .arithmetic,
                question: "\(display(whole)) − \(display(share))%",
                questionDetail: "\(display(share))% off",
                value: display(value),
                valueDetail: "saves \(display(saved))",
                copyText: plain(value),
                confidence: 90
            )
        }

        return nil
    }

    private static func captures(_ text: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }

        return (1..<match.numberOfRanges).compactMap { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }

    static let constants: [String: Double] = [
        "pi": .pi,
        "e": M_E,
        "tau": .pi * 2,
    ]

    static let functions: [String: @Sendable ([Double]) -> Double?] = [
        "sqrt": single(sqrt),
        "cbrt": single(cbrt),
        "abs": single(abs),
        "round": single { $0.rounded() },
        "floor": single(floor),
        "ceil": single(ceil),
        "ln": single(log),
        "log": { arguments in
            // One argument is the common log, two is log to a base, the way
            // a calculator and a maths textbook respectively mean it.
            switch arguments.count {
            case 1:
                return log10(arguments[0])
            case 2:
                return log(arguments[1]) / log(arguments[0])
            default:
                return nil
            }
        },
        "log2": single(log2),
        "log10": single(log10),
        "exp": single(exp),
        "sin": single(sin),
        "cos": single(cos),
        "tan": single(tan),
        "asin": single(asin),
        "acos": single(acos),
        "atan": single(atan),
        "min": { $0.count >= 2 ? $0.min() : nil },
        "max": { $0.count >= 2 ? $0.max() : nil },
    ]

    private static func single(
        _ body: @escaping @Sendable (Double) -> Double
    ) -> @Sendable ([Double]) -> Double? {
        { arguments in
            arguments.count == 1 ? body(arguments[0]) : nil
        }
    }

    private static let maximumFractionDigits = 10
    /// Floating point arithmetic leaves dust: `0.1 + 0.2` is not quite `0.3`.
    /// Rounding at the tenth decimal sweeps it up without touching any answer
    /// a person typed.
    private static let roundingScale: Double = 1e10
}
