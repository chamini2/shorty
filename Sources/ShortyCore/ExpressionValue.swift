import Foundation

/// What a piece of an expression works out to. Operators apply only where
/// the types make sense: a length plus a length, a moment plus a length of
/// time, two moments apart; anything else has no reading.
enum ExpressionValue {
    case number(Double)
    /// `20%`, kept apart from `0.2` because `45 + 20%` adds a fifth of 45.
    case percent(Double)
    case quantity(Quantity)
    case duration(Duration)
    case moment(Moment)
    case boolean(Verdict)

    /// A percentage anywhere but beside a `+` or `-` is just its fraction.
    var asNumber: Double? {
        switch self {
        case let .number(value):
            value
        case let .percent(value):
            value / 100
        default:
            nil
        }
    }
}

/// An amount of something measured: SI value, the powers of the base
/// dimensions it has, and the unit it was written in, which the answer is
/// shown in when it fits.
struct Quantity {
    var si: Double
    var dimension: [String: Int]
    var unit: String?
    /// Temperatures, whose zero is not SI's, cannot be added or scaled.
    var hasOffset = false
    /// The unit asked for: `in km/h`.
    var target: UnitExpression?
}

/// A unit as written after a number or after `in`: `km`, `km/hr`, `m²`.
struct UnitExpression {
    var factor: Double
    var offset: Double = 0
    var dimension: [String: Int]
    /// As written, for the left side: `km/hr`.
    var text: String
    /// The one unit's own symbol, which the answer prefers.
    var symbol: String?
    /// A single unit of time: `in hours`.
    var timeUnit: TimeUnit?
    /// More than one unit, joined by `/` or `·`.
    var composite = false
}

/// A length of time: calendar months and days, which go through `Calendar`
/// so a month after January 31 is the end of February and a day across a
/// daylight-saving change keeps the clock, and exact seconds, which do not.
struct Duration {
    var months = 0
    var days = 0
    var seconds: Double = 0
    /// Spelled with days only when it was about days: `8h25m * 5` is a working
    /// week, `42 hours 5 minutes`, not `1 day 18 hours`.
    var usesDays = false
    /// Written `3:45`, and answered the same way.
    var clockStyle = false
    /// Read from a bare `m`, which may have meant metres.
    var bareM = false
    /// The literal's own words while untouched: `1.5 hours`.
    var literal: [String]?
    /// When it is the gap between two moments, the two moments.
    var ends: Ends?
    /// `in hours`
    var target: TimeUnit?

    struct Ends {
        let from: Moment
        let to: Moment
        /// Counted in calendar days, both ends being days.
        let byDay: Bool
    }

    /// Exact seconds, when there are no months to make it uncertain.
    var exactSeconds: Double? {
        months == 0 ? Double(days) * 86400 + seconds : nil
    }

    /// Seconds with months at their average length, for comparing.
    var approximateSeconds: Double {
        Double(months) * TimeUnit.month.seconds + Double(days) * 86400 + seconds
    }

    /// `1 hour 30 minutes`, `3 weeks`, `1 month`: how an operation on a
    /// moment is written on the left.
    var long: String {
        if let literal {
            return literal.joined(separator: " ")
        }

        let parts = [
            months == 0 ? nil : DurationText.count(Double(months), "month"),
            Double(days) * 86400 + seconds == 0 && months != 0
                ? nil
                : DurationText.spelled(seconds: Double(days) * 86400 + seconds, useDays: usesDays || days != 0),
        ]

        return parts.compactMap { $0 }.joined(separator: " ")
    }

    func scaled(by factor: Double) -> Duration? {
        var scaled = Duration(usesDays: usesDays, clockStyle: clockStyle, bareM: bareM)

        if months != 0 {
            // Only whole months scale: half of a month has no length.
            guard days == 0, seconds == 0, factor == factor.rounded() else {
                return nil
            }

            scaled.months = months * Int(factor)
            return scaled
        }

        let total = (Double(days) * 86400 + seconds) * factor

        guard total.isFinite else {
            return nil
        }

        scaled.seconds = total
        return scaled
    }

    func negated() -> Duration {
        var negated = self
        negated.months = -months
        negated.days = -days
        negated.seconds = -seconds
        negated.literal = nil
        negated.ends = nil
        return negated
    }
}

/// A moment, the zone it is read in, and how it came to be, so the left side
/// can say what was typed and the right side where it ended up.
struct Moment {
    var date: Date
    /// The zone it is read in, for its calendar arithmetic and, once
    /// converted, for showing it.
    var zone: TimeZone
    var abbreviation: String?
    /// Moved into a zone with `in`: shown there. Otherwise shown in yours.
    var converted = false
    /// Has a clock, rather than being a day.
    var timed: Bool
    /// The first moment typed, which the left side shows.
    var origin: Origin
    /// `+ 3 days`, `− 1 hour`, in the order applied.
    var operations: [String] = []
    /// The literal it was read from, while nothing has been done to it.
    var literal: MomentLiteral?
    /// Read from an epoch, which the stamp reader already answers alone.
    var isEpoch = false

    struct Origin {
        let date: Date
        let zone: TimeZone
        let abbreviation: String?
        /// The zone was typed, rather than assumed to be yours.
        let named: Bool
        let timed: Bool
    }

    var isNow: Bool {
        literal?.isNow == true
    }
}

/// A comparison's answer and how to show it.
struct Verdict {
    let value: Bool
    let question: String
    var questionDetail: String?
    var difference: String?
}
