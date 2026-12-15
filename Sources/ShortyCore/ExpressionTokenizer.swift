import Foundation

/// One piece of typed text: `3pm`, `+`, `pst`, `2026-12-25`, `1,234`.
struct ExpressionToken: Equatable {
    enum Kind: Equatable {
        case word
        case number
        /// `15:00`, `3:45`, `1:20:30`: a clock or a length of time, by context.
        case clock
        /// `2026-12-25`
        case isoDate
        /// `12/25`, `25/12/2026`: a date or a division, by context.
        case slashDate
        case symbol
    }

    let kind: Kind
    /// As typed, since a zone identifier's case matters: `America/New_York`.
    let raw: String
    /// Lowercased, for keywords; symbols in their one canonical spelling.
    let text: String
    /// Where it sits in the typed text, so the left side can be rebuilt with
    /// the spacing the text had.
    let range: Range<String.Index>
    /// Its place in the text as typed, which stays the same when a `12/25`
    /// is split into a division, so a choice made for one token is found again.
    let ordinal: Int

    /// The number a `number` token stands for, without its grouping.
    var number: Double? {
        guard kind == .number else {
            return nil
        }

        return Double(raw.filter { $0 != "," && $0 != "_" })
    }

    func isSymbol(_ symbol: String) -> Bool {
        kind == .symbol && text == symbol
    }

    func isWord(_ word: String) -> Bool {
        kind == .word && text == word
    }
}

/// Splits typed text into tokens, or gives up on a character no expression
/// uses, which a sentence soon reaches.
enum ExpressionTokenizer {
    static func tokens(_ text: String) -> [ExpressionToken]? {
        var tokens: [ExpressionToken] = []
        var index = text.startIndex

        func add(_ kind: ExpressionToken.Kind, upTo end: String.Index, as canonical: String? = nil) {
            let raw = String(text[index..<end])
            let spelled = canonical ?? raw.lowercased()
            tokens.append(ExpressionToken(kind: kind, raw: raw, text: spelled, range: index..<end, ordinal: tokens.count))
            index = end
        }

        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            let following: Character? = next < text.endIndex ? text[next] : nil

            if character.isWhitespace {
                index = next
                continue
            }

            if character.isLetter || character == "°" {
                add(.word, upTo: wordEnd(in: text, from: index))
                continue
            }

            if character.isASCIIDigit || (character == "." && following?.isASCIIDigit == true) {
                // `0x10` is sixteen, not nought times ten: a base prefix is
                // never the start of a sum, and the number bases read it.
                if character == "0", let following, "xXbBoO".contains(following),
                   text.index(after: next) < text.endIndex, text[text.index(after: next)].isHexDigit {
                    return nil
                }

                guard let (kind, end) = number(in: text, from: index) else {
                    return nil
                }

                add(kind, upTo: end)
                continue
            }

            let pair = following.map { String([character, $0]) }

            if let pair, let canonical = pairs[pair] {
                add(.symbol, upTo: text.index(after: next), as: canonical)
                continue
            }

            if let exponent = superscripts[character] {
                // `m²` is `m^2`, written the way a keyboard cannot.
                tokens.append(ExpressionToken(kind: .symbol, raw: "^", text: "^", range: index..<next, ordinal: tokens.count))
                tokens.append(ExpressionToken(kind: .number, raw: exponent, text: exponent, range: index..<next, ordinal: tokens.count))
                index = next
                continue
            }

            guard let canonical = singles[character] else {
                return nil
            }

            add(.symbol, upTo: next, as: canonical)
        }

        return tokens
    }

    /// Letters, with underscores inside (`New_York`); digits only for the
    /// functions whose names have them (`log2`), since `h30m` in `1h30m` is an
    /// hour and thirty minutes.
    private static func wordEnd(in text: String, from start: String.Index) -> String.Index {
        var end = text.index(after: start)

        while end < text.endIndex, text[end].isLetter || text[end] == "_" {
            end = text.index(after: end)
        }

        var digits = end

        while digits < text.endIndex, text[digits].isASCIIDigit {
            digits = text.index(after: digits)
        }

        if digits != end, Calculator.functions[text[start..<digits].lowercased()] != nil {
            return digits
        }

        return end
    }

    /// A run of digits and what may join them, by its shape: colons make a
    /// clock, slashes a date, a point a decimal, and `_` or a comma before
    /// exactly three digits a thousands group.
    private static func number(in text: String, from start: String.Index) -> (ExpressionToken.Kind, String.Index)? {
        if isISODate(text, at: start) {
            return (.isoDate, text.index(start, offsetBy: 10))
        }

        var end = start
        var colons = 0
        var slashes = 0
        var points = 0
        var grouped = false

        scanning: while end < text.endIndex {
            let character = text[end]
            let after = text.index(after: end)
            let digitFollows = after < text.endIndex && text[after].isASCIIDigit

            if character.isASCIIDigit {
                end = after
                continue
            }

            switch character {
            case "_" where digitFollows && colons == 0 && slashes == 0 && points == 0:
                grouped = true
            case "," where colons == 0 && slashes == 0 && points == 0 && groupsThousands(text, at: end):
                grouped = true
            case "." where digitFollows && points == 0 && colons == 0 && slashes == 0:
                points += 1
            case ":" where digitFollows && points == 0 && slashes == 0 && !grouped && colons < 2:
                colons += 1
            case "/" where digitFollows && points == 0 && colons == 0 && !grouped && slashes < 2:
                slashes += 1
            default:
                break scanning
            }

            end = after
        }

        guard colons > 0 else {
            return (slashes > 0 ? .slashDate : .number, end)
        }

        // `3:4` is half a clock; each part after the hours has two digits.
        guard String(text[start..<end]).components(separatedBy: ":").dropFirst().allSatisfy({ $0.count == 2 }) else {
            return nil
        }

        return (.clock, end)
    }

    /// Three digits after the comma, and no fourth: what a thousands
    /// separator always looks like. `log(2,8)` has two arguments, and
    /// reading it as `28` gave a quietly wrong answer.
    private static func groupsThousands(_ text: String, at comma: String.Index) -> Bool {
        var position = text.index(after: comma)

        for _ in 0..<3 {
            guard position < text.endIndex, text[position].isASCIIDigit else {
                return false
            }

            position = text.index(after: position)
        }

        return position >= text.endIndex || !text[position].isASCIIDigit
    }

    private static func isISODate(_ text: String, at start: String.Index) -> Bool {
        let shape = Array("dddd-dd-dd")
        var position = start

        for expected in shape {
            guard position < text.endIndex else {
                return false
            }

            let character = text[position]

            guard expected == "d" ? character.isASCIIDigit : character == expected else {
                return false
            }

            position = text.index(after: position)
        }

        return position >= text.endIndex || !text[position].isASCIIDigit
    }

    /// The signs people type that mean the same thing: `×` and `x` from a
    /// receipt, `÷` and the typographic minus from anything typeset.
    private static let singles: [Character: String] = [
        "+": "+", "-": "-", "−": "-", "–": "-", "*": "*", "×": "*", "·": "*",
        "/": "/", "÷": "/", "^": "^", "%": "%", "(": "(", ")": ")", ",": ",",
        "<": "<", ">": ">", "=": "==", "!": "!", "≤": "<=", "≥": ">=", "≠": "!=", "→": "→",
    ]

    private static let pairs: [String: String] = [
        "**": "^", "->": "→", "<=": "<=", ">=": ">=", "==": "==", "!=": "!=", "&&": "&&", "||": "||",
    ]

    private static let superscripts: [Character: String] = ["²": "2", "³": "3"]
}

extension Character {
    var isASCIIDigit: Bool {
        isASCII && isNumber
    }
}
