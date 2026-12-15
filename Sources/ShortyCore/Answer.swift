import Foundation

/// Something the command box worked out from what was typed or pasted: a sum,
/// a conversion, a time somewhere else.
///
/// Read as a sum: what Shorty took the text to mean on the left, what it comes
/// to on the right. The left side is the interpretation, not an echo of the
/// text, so a wrong guess is visible before it is copied: `3pm pst` reads as
/// `3:00 PM` on `Today, Tue Dec 15 · Los Angeles (PST, UTC-8)`.
public struct Answer: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case arithmetic
        case numberBase
        case unit
        case dataSize
        case timestamp
        case zoneTime
        case date
        case interval
        case duration
        /// A comparison: `today 10am + 5h > now + 12h` is `false`.
        case boolean
    }

    public let kind: Kind
    /// The text as understood, in the large type on the left.
    public let question: String
    /// What the left side assumed: the day, the zone, the base of a unit.
    public let questionDetail: String?
    /// The answer, in the large type on the right.
    public let value: String
    /// What the answer means: its day and zone, or the same amount another way.
    public let valueDetail: String?
    /// What `return` puts on the pasteboard: the answer alone, in a form that
    /// pastes cleanly, so no grouping commas in a number.
    public let copyText: String
    /// How sure the guess is, 0 to 100. When one text reads several ways the
    /// surest comes first.
    public let confidence: Int

    public init(
        kind: Kind,
        question: String,
        questionDetail: String? = nil,
        value: String,
        valueDetail: String? = nil,
        copyText: String,
        confidence: Int
    ) {
        self.kind = kind
        self.question = question
        self.questionDetail = questionDetail
        self.value = value
        self.valueDetail = valueDetail
        self.copyText = copyText
        self.confidence = confidence
    }
}

/// Every reading of a text, surest first.
///
/// Each recogniser looks at the whole text on its own and answers only when
/// it reads the whole of it; nothing here throws, since a half-typed query is
/// the normal state of the box. Readings that come to the same answer are
/// shown once.
public enum AnswerEngine {
    /// More than this and the answers push the commands out of sight.
    public static let maximumAnswers = 3

    public static func answers(
        for text: String,
        now: Date = Date(),
        localTimeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> [Answer] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // A pasted paragraph is not a question.
        guard !trimmed.isEmpty, trimmed.count <= maximumLength, !trimmed.contains("\n") else {
            return []
        }

        // In the order a tie should break: a pasted stamp, then what the one
        // typed grammar makes of the text, then a single value converted.
        let found = TimestampAnswers.answers(for: trimmed, now: now, localTimeZone: localTimeZone, locale: locale)
            + ExpressionAnswers.answers(for: trimmed, now: now, localTimeZone: localTimeZone, locale: locale)
            + NumberBaseAnswers.answers(for: trimmed)
            + DataSizeAnswers.answers(for: trimmed)
            + UnitAnswers.answers(for: trimmed, locale: locale)

        var seen = Set<String>()

        return found
            .enumerated()
            .sorted { left, right in
                left.element.confidence == right.element.confidence
                    ? left.offset < right.offset
                    : left.element.confidence > right.element.confidence
            }
            .map(\.element)
            .filter { seen.insert($0.copyText).inserted }
            .prefix(maximumAnswers)
            .map { $0 }
    }

    private static let maximumLength = 200
}
