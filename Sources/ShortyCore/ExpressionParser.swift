import Foundation

/// What a reading of the text works out to, and how it was read.
struct ExpressionTerm {
    var value: ExpressionValue
    /// The expression as understood, for the left side: `1 hr 30 min + 45 min`.
    var text: String
    /// Operators and comparisons applied; a lone `5 km` has none.
    var operators = 0
    var involvesTime = false
    var involvesUnits = false
    /// Ended in a conversion to a unit: `in miles`.
    var convertedUnit = false
    /// Written with a unit made of others: `km/hr`.
    var composite = false
}

/// The readings a text has, one per way of taking its ambiguous tokens.
///
/// A bare `3:45` is a clock or three hours forty-five, `m` minutes or
/// metres, `12/25` a date or a division, a 10-digit number an epoch or a
/// number, and `9am in london` London's nine o'clock or yours. Each choice is
/// tried and kept wherever the types work out; the ones that needed a less
/// likely choice rank lower.
struct ExpressionChoices {
    /// Ordinals of the bare clocks read as clocks; the rest are durations.
    var momentClocks: Set<Int>
    var minutes = true
    var slashDates = true
    var epochs = false
    /// `9am in london` is nine in London, shown in your zone.
    var inNamesSource = true
}

/// What every reading of one text shares: the text, the clock and zone it is
/// read against, and the zones already looked up.
final class ExpressionContext {
    let text: String
    let format: MomentFormat

    private var strictZones: [String: NamedZone?] = [:]
    private var searchedZones: [String: NamedZone?] = [:]

    init(text: String, format: MomentFormat) {
        self.text = text
        self.format = format
    }

    var now: Date {
        format.now
    }

    var localZone: TimeZone {
        format.localZone
    }

    var locale: Locale {
        format.locale
    }

    /// Looking a zone up walks every zone on the machine, and every reading
    /// asks again; once per text is enough.
    func strictZone(_ name: String) -> NamedZone? {
        if let cached = strictZones[name] {
            return cached
        }

        let found = NamedZone.strict(name)
        strictZones[name] = found
        return found
    }

    func searchedZone(_ name: String) -> NamedZone? {
        if let cached = searchedZones[name] {
            return cached
        }

        let found = NamedZone.searched(name, locale: locale)
        searchedZones[name] = found
        return found
    }
}

/// Reads one reading of the text, by precedence from the loosest:
///
///     input      := span-form | logic
///     logic      := and ("or" and)*        and := not ("and" not)*
///     not        := "not" not | comparison
///     comparison := conversion [("<"|">"|"<="|">="|"=="|"!=") conversion]
///     conversion := sum (("in"|"to"|"as"|"into"|"→") target)*
///     sum        := product (("+"|"-") product)*
///     product    := unary (("*"|"x"|"/"|"per"|"%") unary)*
///     unary      := ("-"|"+") unary | power
///     power      := postfix ["^" unary]
///     postfix    := primary ["%" ["of" product]] | duration ("ago" | ("from"|"after"|"before") unary)
///     primary    := "(" input ")" | moment [zone] | number [unit] | function | constant | ...
struct ExpressionParser {
    let tokens: [ExpressionToken]
    let context: ExpressionContext
    let choices: ExpressionChoices
    var index = 0
    /// Set when a conversion could have read its moment either way, so the
    /// other way is worth trying.
    var askedWhichZone = false
    /// Set while reading the right side of `+` or `-`, where a trailing `%`
    /// belongs to the sum rather than to the number.
    private var suppressesPercent = false

    init(tokens: [ExpressionToken], context: ExpressionContext, choices: ExpressionChoices) {
        self.tokens = tokens
        self.context = context
        self.choices = choices
    }

    mutating func parse() -> ExpressionTerm? {
        guard let term = input(), atEnd else {
            return nil
        }

        return term
    }

    // MARK: Cursor

    var atEnd: Bool {
        index >= tokens.count
    }

    var peek: ExpressionToken? {
        tokens[safe: index]
    }

    func peek(_ offset: Int) -> ExpressionToken? {
        tokens[safe: index + offset]
    }

    /// Takes a keyword or a symbol when it is next.
    mutating func accept(_ texts: String...) -> Bool {
        guard let token = peek, token.kind == .word || token.kind == .symbol, texts.contains(token.text) else {
            return false
        }

        index += 1
        return true
    }

    func readsAsMoment(_ token: ExpressionToken) -> Bool {
        choices.momentClocks.contains(token.ordinal)
    }

    /// Whether a token can begin a value, which tells `10 % 3` from `20%`
    /// and `12 x 4` from a word.
    private func startsValue(_ token: ExpressionToken?) -> Bool {
        guard let token else {
            return false
        }

        switch token.kind {
        case .number, .clock, .isoDate, .slashDate:
            return true
        case .word:
            return !["in", "to", "as", "into", "of", "and", "or", "ago", "from", "after", "before"].contains(token.text)
        case .symbol:
            return token.text == "(" || token.text == "-"
        }
    }

    // MARK: Spans and logic

    private mutating func input() -> ExpressionTerm? {
        let start = index

        if let span = spanForm() {
            return span
        }

        index = start
        return logic()
    }

    /// `until dec 25`, `days since 2026-01-01`, `between mar 1 and jun 3`,
    /// `from 9:15 to 5:40pm`. A span keeps its sign: from the first end to
    /// the second, so `dec 25 to dec 1` is 24 days back.
    private mutating func spanForm() -> ExpressionTerm? {
        if accept("how") {
            guard accept("many") else {
                return nil
            }
        }

        var unit: TimeUnit?

        if let token = peek, token.kind == .word, token.text.count > 1, let named = TimeUnit.names[token.text],
           let next = peek(1), ["until", "till", "til", "since", "between"].contains(next.text) {
            unit = named
            index += 1
        }

        let from: Moment
        let to: Moment
        var wraps = false

        if accept("until", "till", "til") {
            guard var end = momentOperand() else {
                return nil
            }

            from = nowMoment()
            // `until mar 1` in December means next March.
            if end.literal?.lacksYear == true, end.date < startOfToday(), let rolled = shifted(end, years: 1) {
                end = rolled
            }

            to = end
        } else if accept("since") {
            guard var start = momentOperand() else {
                return nil
            }

            if start.literal?.lacksYear == true, start.date > context.now, let rolled = shifted(start, years: -1) {
                start = rolled
            }

            from = start
            to = nowMoment()
        } else if accept("between") {
            guard let first = momentOperand(), accept("and"), let second = momentOperand() else {
                return nil
            }

            from = first
            to = second
        } else if accept("from") {
            guard let first = momentOperand(), accept("to", "until", "till", "-", "→"), let second = momentOperand() else {
                return nil
            }

            from = first
            to = second
            wraps = true
        } else {
            return nil
        }

        guard var span = span(from: from, to: to, wraps: wraps) else {
            return nil
        }

        if unit != .day {
            span.target = unit
        }

        return ExpressionTerm(value: .duration(span), text: spanText(span), operators: 1, involvesTime: true)
    }

    /// `12:00 PM Madrid → now`: a span as understood, for when it is part of
    /// something larger. A span alone is shown from its ends by its own row.
    /// An end outside your zone is named, so two readings of `10am in spain`
    /// never look the same.
    private func spanText(_ span: Duration) -> String {
        guard let ends = span.ends else {
            return ""
        }

        let format = context.format

        func end(_ moment: Moment) -> String {
            guard !moment.isNow else {
                return "now"
            }

            let text = ends.byDay || !moment.timed
                ? format.compactDay(moment.date, in: moment.zone)
                : format.clock(moment.date, in: moment.zone)

            guard moment.zone.identifier != format.localZone.identifier else {
                return text
            }

            return "\(text) \(format.zoneName(moment.zone, at: moment.date))"
        }

        return "\(end(ends.from)) → \(end(ends.to))"
    }

    private mutating func momentOperand() -> Moment? {
        guard let term = sum(), case let .moment(moment) = term.value else {
            return nil
        }

        return moment
    }

    private mutating func logic() -> ExpressionTerm? {
        guard var left = conjunction() else {
            return nil
        }

        while accept("or", "||") {
            guard let right = conjunction(), let combined = combine(left, right, "or", { $0 || $1 }) else {
                return nil
            }

            left = combined
        }

        return left
    }

    private mutating func conjunction() -> ExpressionTerm? {
        guard var left = negation() else {
            return nil
        }

        while accept("and", "&&") {
            guard let right = negation(), let combined = combine(left, right, "and", { $0 && $1 }) else {
                return nil
            }

            left = combined
        }

        return left
    }

    private func combine(
        _ left: ExpressionTerm,
        _ right: ExpressionTerm,
        _ word: String,
        _ body: (Bool, Bool) -> Bool
    ) -> ExpressionTerm? {
        guard case let .boolean(first) = left.value, case let .boolean(second) = right.value else {
            return nil
        }

        let verdict = Verdict(value: body(first.value, second.value), question: "\(first.question) \(word) \(second.question)")
        return joined(left, right, value: .boolean(verdict), text: verdict.question)
    }

    private mutating func negation() -> ExpressionTerm? {
        if accept("not", "!") {
            guard var term = negation(), case let .boolean(verdict) = term.value else {
                return nil
            }

            term.value = .boolean(Verdict(value: !verdict.value, question: "not \(verdict.question)"))
            term.operators += 1
            return term
        }

        return comparison()
    }

    private mutating func comparison() -> ExpressionTerm? {
        guard let left = conversion() else {
            return nil
        }

        guard let token = peek, token.kind == .symbol, ["<", ">", "<=", ">=", "==", "!="].contains(token.text) else {
            return left
        }

        index += 1

        guard let right = conversion(), let verdict = compare(left.value, right.value, token.text) else {
            return nil
        }

        return joined(left, right, value: .boolean(verdict), text: verdict.question)
    }

    // MARK: Conversions

    private mutating func conversion() -> ExpressionTerm? {
        guard var term = sum() else {
            return nil
        }

        while let token = peek, ["in", "to", "as", "into", "→"].contains(token.text),
              token.kind == .word || token.kind == .symbol {
            let start = index
            index += 1

            guard let converted = convert(term, keyword: token.text) else {
                index = start
                break
            }

            term = converted
        }

        return term
    }

    private mutating func convert(_ term: ExpressionTerm, keyword: String) -> ExpressionTerm? {
        var term = term

        switch term.value {
        case let .moment(moment):
            let start = index

            // `9:15 to 17:40` is a span; `15:00 tokyo to nyc` a conversion.
            if keyword == "to" || keyword == "→", let other = sum(), case let .moment(end) = other.value,
               let span = span(from: moment, to: end, wraps: true) {
                return ExpressionTerm(value: .duration(span), text: spanText(span), operators: 1, involvesTime: true)
            }

            index = start

            guard let name = zoneName(), let zone = context.searchedZone(name) else {
                return nil
            }

            term.value = .moment(converted(moment, to: zone))
            return term
        case var .duration(duration):
            guard let unit = peek.flatMap({ timeUnit($0) }) else {
                return nil
            }

            index += 1
            duration.target = unit
            term.value = .duration(duration)
            term.convertedUnit = true
            return term
        case .number, .percent:
            // `10 / 100 as %`: the number shown as a percentage.
            guard let number = term.value.asNumber, let token = peek,
                  token.isSymbol("%") || token.isWord("percent") || token.isWord("pct") else {
                return nil
            }

            index += 1
            term.value = .percent(number * 100)
            term.convertedUnit = true
            return term
        case var .quantity(quantity):
            guard let unit = unitExpression(),
                  unit.dimension == quantity.dimension,
                  unit.offset == 0 || !unit.composite else {
                return nil
            }

            quantity.target = unit
            term.value = .quantity(quantity)
            term.convertedUnit = true
            term.composite = term.composite || unit.composite
            return term
        default:
            return nil
        }
    }

    /// A moment moved into a named zone. A time typed with no zone of its own
    /// (`9am in london`) is, in the preferred reading, that zone's time, which
    /// is then shown in yours; the other reading is your nine o'clock shown
    /// in London.
    private mutating func converted(_ moment: Moment, to zone: NamedZone) -> Moment {
        if let literal = moment.literal, !literal.isNow, !moment.origin.named,
           moment.operations.isEmpty, !moment.converted, !moment.isEpoch {
            askedWhichZone = true

            if choices.inNamesSource, let read = momentValue(literal, in: zone) {
                return read
            }
        }

        var moved = moment
        moved.zone = zone.zone
        moved.abbreviation = zone.abbreviation
        moved.converted = true
        moved.literal = nil
        return moved
    }

    // MARK: Arithmetic

    private mutating func sum() -> ExpressionTerm? {
        guard var left = product() else {
            return nil
        }

        while let token = peek, token.isSymbol("+") || token.isSymbol("-") {
            index += 1
            let subtract = token.text == "-"
            let sign = subtract ? "−" : "+"

            // `45 + 20%` means 54: a percentage added to something is a
            // share of that something, which is how people say it out loud.
            if let share = percentShare() {
                guard let value = scale(left.value, by: 1 + (subtract ? -share.value : share.value)) else {
                    return nil
                }

                left = joined(left, share.term, value: value, text: "\(left.text) \(sign) \(share.term.text)")
                continue
            }

            guard let right = product(), let value = add(left.value, right.value, subtract: subtract) else {
                return nil
            }

            left = joined(left, right, value: value, text: "\(left.text) \(sign) \(right.text)")
        }

        return left
    }

    /// A trailing `%` on the right of a `+` or `-`, as in `45 + 20%`, read as
    /// the fraction it stands for. Only when the percentage ends the term:
    /// `45 + 20% * 2` is ordinary arithmetic and stays that way.
    private mutating func percentShare() -> (value: Double, term: ExpressionTerm)? {
        let start = index
        suppressesPercent = true
        let parsed = unary()
        suppressesPercent = false

        guard var term = parsed, let amount = term.value.asNumber, accept("%") else {
            index = start
            return nil
        }

        let ends = peek.map { token in
            token.isSymbol(")") || token.isSymbol(",") || ["in", "to", "as", "and", "or", "<", ">", "<=", ">=", "==", "!="].contains(token.text)
        } ?? true

        guard ends else {
            index = start
            return nil
        }

        term.text += "%"
        return (amount / 100, term)
    }

    private mutating func product() -> ExpressionTerm? {
        guard var left = unary() else {
            return nil
        }

        while let token = peek {
            let operation: String

            if token.isSymbol("*") || ((token.isWord("x") || token.isWord("times")) && startsValue(peek(1))) {
                operation = "*"
            } else if token.isSymbol("/") || token.isWord("per") {
                operation = "/"
            } else if token.isSymbol("%"), startsValue(peek(1)) {
                // With a value after it the sign is a remainder: `10 % 3`.
                operation = "%"
            } else {
                break
            }

            index += 1

            guard let right = unary() else {
                return nil
            }

            let value: ExpressionValue?
            let symbol: String

            switch operation {
            case "*":
                value = multiply(left.value, right.value)
                symbol = "×"
            case "/":
                value = divide(left.value, right.value)
                symbol = "÷"
            default:
                value = remainder(left.value, right.value)
                symbol = "%"
            }

            guard let value else {
                return nil
            }

            left = joined(left, right, value: value, text: "\(left.text) \(symbol) \(right.text)")
        }

        return left
    }

    /// Looser than a power and tighter than anything else, so `-2^2` is -4
    /// while `-2 * 3` is still -6.
    private mutating func unary() -> ExpressionTerm? {
        if accept("-") {
            guard var term = unary(), let value = negate(term.value) else {
                return nil
            }

            term.value = value
            term.text = "-\(term.text)"
            return term
        }

        if accept("+") {
            return unary()
        }

        return power()
    }

    /// `2 ^ 3 ^ 2` is 512, not 64: powers group to the right, the way they do
    /// on paper.
    private mutating func power() -> ExpressionTerm? {
        guard let base = postfix() else {
            return nil
        }

        guard accept("^") else {
            return base
        }

        guard let exponent = unary(), let value = raise(base.value, exponent.value) else {
            return nil
        }

        return joined(base, exponent, value: value, text: "\(base.text)^\(exponent.text)")
    }

    private mutating func postfix() -> ExpressionTerm? {
        guard var term = primary() else {
            return nil
        }

        if case let .duration(duration) = term.value, duration.ends == nil, let relative = relativeMoment(duration, text: term.text) {
            return relative
        }

        // `5!` is 120. Whole numbers only, and none past 170!, the last a
        // Double holds.
        while let token = peek, token.isSymbol("!"), case let .number(amount) = term.value {
            guard amount >= 0, amount <= 170, amount == amount.rounded() else {
                return nil
            }

            index += 1
            term.value = .number((1...max(1, Int(amount))).reduce(1.0) { $0 * Double($1) })
            term.text += "!"
            term.operators += 1
        }

        guard !suppressesPercent, let token = peek, token.isSymbol("%"), let amount = term.value.asNumber else {
            return term
        }

        let start = index
        index += 1

        // `20% of 45` is 9.
        if accept("of") {
            guard let whole = product(), let value = scale(whole.value, by: amount / 100) else {
                index = start
                return term
            }

            return joined(term, whole, value: value, text: "\(term.text)% of \(whole.text)")
        }

        // With a value after it the sign is a remainder, not a percentage.
        if startsValue(peek) {
            index = start
            return term
        }

        term.value = .percent(amount)
        term.text += "%"
        return term
    }

    /// `3 days ago`, `2 weeks from now`, `3 days after dec 25`.
    private mutating func relativeMoment(_ duration: Duration, text: String) -> ExpressionTerm? {
        let start = index
        let base: Moment
        let forward: Bool

        if accept("ago") {
            base = implicitBase(for: duration)
            forward = false
        } else if accept("from", "after", "before") {
            forward = tokens[index - 1].text != "before"

            guard let anchor = unary(), case let .moment(moment) = anchor.value else {
                index = start
                return nil
            }

            base = moment
        } else {
            return nil
        }

        guard let moved = shift(base, by: duration, forward: forward) else {
            index = start
            return nil
        }

        return ExpressionTerm(value: .moment(moved), text: text, operators: 1, involvesTime: true)
    }

    /// `in 3 weeks` counts from today, `in 3 hours` from now.
    private func implicitBase(for duration: Duration) -> Moment {
        duration.seconds == 0 ? todayMoment() : nowMoment()
    }

    // MARK: Values

    private mutating func primary() -> ExpressionTerm? {
        guard let token = peek else {
            return nil
        }

        if token.isSymbol("(") {
            index += 1

            guard var inner = input(), accept(")") else {
                return nil
            }

            inner.text = "(\(inner.text))"
            return inner
        }

        if token.kind == .word {
            if let term = wordPrimary(token) {
                return term
            }
        }

        if let moment = momentPrimary() {
            return moment
        }

        switch token.kind {
        case .number:
            return numberPrimary(token)
        case .clock:
            // In this reading a bare `3:45` is three hours forty-five.
            guard !readsAsMoment(token), let seconds = clockSeconds(token.raw) else {
                return nil
            }

            index += 1
            let duration = Duration(seconds: seconds, clockStyle: true)
            return ExpressionTerm(value: .duration(duration), text: token.raw, involvesTime: true)
        case .word:
            return functionPrimary(token)
        default:
            return nil
        }
    }

    /// Keywords that start a value: `true`, `in 3 weeks`, `time in london`,
    /// `tokyo time`.
    private mutating func wordPrimary(_ token: ExpressionToken) -> ExpressionTerm? {
        let start = index

        switch token.text {
        case "true", "false":
            index += 1
            let verdict = Verdict(value: token.text == "true", question: token.text)
            return ExpressionTerm(value: .boolean(verdict), text: token.text)
        case "in":
            index += 1

            guard let literal = durationLiteral() else {
                index = start
                return nil
            }

            let duration = Duration(literal)

            guard let moved = shift(implicitBase(for: duration), by: duration, forward: true) else {
                index = start
                return nil
            }

            return ExpressionTerm(value: .moment(moved), text: "in \(literal.short.joined(separator: " "))", operators: 1, involvesTime: true)
        case "time", "current":
            if token.text == "current" {
                index += 1
            }

            guard accept("time") else {
                index = start
                return nil
            }

            return ExpressionTerm(value: .moment(nowMoment()), text: "now", involvesTime: true)
        default:
            // `tokyo time`
            if let name = zoneName(), accept("time"), let zone = context.searchedZone(name) {
                var now = nowMoment()
                now.literal = nil
                now.zone = zone.zone
                now.abbreviation = zone.abbreviation
                now.converted = true
                return ExpressionTerm(value: .moment(now), text: "\(name) time", involvesTime: true)
            }

            index = start
            return nil
        }
    }

    /// A moment as typed, and the zone after it if one is named: `3pm pst`,
    /// `dec 20 3pm new york`. A zone there moves the answer, so it must be
    /// named exactly.
    private mutating func momentPrimary() -> ExpressionTerm? {
        let start = index

        if choices.epochs, let token = peek, token.kind == .number, [10, 13].contains(token.raw.count),
           token.raw.allSatisfy(\.isASCIIDigit), let number = Double(token.raw) {
            index += 1
            let seconds = token.raw.count == 13 ? number / 1000 : number
            var moment = nowMoment()
            moment.date = Date(timeIntervalSince1970: seconds)
            moment.origin = Moment.Origin(date: moment.date, zone: context.localZone, abbreviation: nil, named: false, timed: true)
            moment.literal = nil
            moment.isEpoch = true
            return ExpressionTerm(value: .moment(moment), text: token.raw, involvesTime: true)
        }

        guard let literal = momentLiteral() else {
            return nil
        }

        var zone: NamedZone?

        if let name = zoneName() {
            guard let named = context.strictZone(name) else {
                index = start
                return nil
            }

            zone = named
        }

        guard let moment = momentValue(literal, in: zone) else {
            index = start
            return nil
        }

        return ExpressionTerm(value: .moment(moment), text: String(context.text[tokens[start].range.lowerBound..<tokens[index - 1].range.upperBound]), involvesTime: true)
    }

    /// A number, with its unit if one follows: `90 min`, `1h30m`, `20 km/hr`.
    private mutating func numberPrimary(_ token: ExpressionToken) -> ExpressionTerm? {
        if let literal = durationLiteral() {
            return ExpressionTerm(value: .duration(Duration(literal)), text: literal.short.joined(separator: " "), involvesTime: true)
        }

        guard let amount = token.number else {
            return nil
        }

        index += 1

        guard let unit = unitExpression() else {
            return ExpressionTerm(value: .number(amount), text: token.raw)
        }

        let quantity = Quantity(
            si: amount * unit.factor + unit.offset,
            dimension: unit.dimension,
            unit: unit.symbol ?? (unit.composite ? nil : unit.text),
            hasOffset: unit.offset != 0
        )
        var term = ExpressionTerm(value: normalized(quantity), text: "\(Calculator.display(amount)) \(unit.text)")
        term.involvesUnits = true
        term.involvesTime = unit.dimension["time"] != nil
        term.composite = unit.composite
        return term
    }

    /// A constant, or a function applied to what follows it. `sqrt 100` and
    /// `sqrt(100)` are the same thing; anything taking more than one argument
    /// needs the parentheses and commas to say where each one ends.
    private mutating func functionPrimary(_ token: ExpressionToken) -> ExpressionTerm? {
        if let constant = Calculator.constants[token.text] {
            index += 1
            return ExpressionTerm(value: .number(constant), text: token.raw)
        }

        guard let function = Calculator.functions[token.text] else {
            return nil
        }

        index += 1
        var arguments: [ExpressionTerm] = []

        if accept("(") {
            repeat {
                guard let argument = input() else {
                    return nil
                }

                arguments.append(argument)
            } while accept(",")

            guard accept(")") else {
                return nil
            }
        } else {
            // Without parentheses it takes one argument, and binds tighter
            // than any operator: `sqrt 16 + 9` is 13, not 5.
            guard let argument = unary() else {
                return nil
            }

            arguments.append(argument)
        }

        let numbers = arguments.compactMap(\.value.asNumber)

        guard numbers.count == arguments.count, let value = function(numbers), value.isFinite else {
            return nil
        }

        var term = ExpressionTerm(value: .number(value), text: "\(token.raw)(\(arguments.map(\.text).joined(separator: ", ")))")
        term.operators = arguments.map(\.operators).reduce(0, +)
        term.involvesTime = arguments.contains(where: \.involvesTime)
        term.involvesUnits = arguments.contains(where: \.involvesUnits)
        return term
    }

    /// `km`, `km/hr`, `m^2`, `MB/s`: units joined by `/`, `per` or `·`, each
    /// with an optional power. A unit of time is this reader's own; every
    /// other unit comes from the unit converter's table.
    mutating func unitExpression() -> UnitExpression? {
        guard var unit = unitAtom() else {
            return nil
        }

        while let token = peek {
            let dividing = token.isSymbol("/") || token.isWord("per")

            guard dividing || token.isSymbol("*"), let next = peek(1), next.kind == .word else {
                break
            }

            let start = index
            index += 1

            guard let other = unitAtom(), unit.offset == 0, other.offset == 0 else {
                index = start
                break
            }

            unit.factor = dividing ? unit.factor / other.factor : unit.factor * other.factor

            for (name, power) in other.dimension {
                unit.dimension[name, default: 0] += dividing ? -power : power
            }

            unit.dimension = unit.dimension.filter { $0.value != 0 }
            unit.text += "\(dividing ? "/" : "·")\(other.text)"
            unit.symbol = nil
            unit.timeUnit = nil
            unit.composite = true
        }

        return unit
    }

    private mutating func unitAtom() -> UnitExpression? {
        guard let token = peek, token.kind == .word else {
            return nil
        }

        // `in` after a number is inches only when nothing follows that could
        // make it the keyword: `5 in` but not `5 in cm`.
        if token.text == "in", let next = peek(1), next.kind != .symbol {
            return nil
        }

        var unit: UnitExpression

        if let time = timeUnit(token) {
            unit = UnitExpression(factor: time.seconds, dimension: ["time": 1], text: token.raw, symbol: time.short(2), timeUnit: time)
        } else if let found = UnitAnswers.lookup(token.raw, locale: context.locale) {
            unit = UnitExpression(
                factor: found.factor,
                offset: found.offset,
                dimension: found.dimension.filter { $0.value != 0 },
                text: token.raw,
                symbol: found.symbol
            )
        } else {
            return nil
        }

        index += 1

        if let caret = peek, caret.isSymbol("^"), let exponent = peek(1)?.number, exponent == exponent.rounded(), abs(exponent) <= 4 {
            guard unit.offset == 0 else {
                return nil
            }

            index += 2
            let power = Int(exponent)
            unit.factor = pow(unit.factor, exponent)
            unit.dimension = unit.dimension.mapValues { $0 * power }
            unit.text += power == 2 ? "²" : power == 3 ? "³" : "^\(power)"
            unit.symbol = nil
            unit.timeUnit = nil
            unit.composite = true
        }

        return unit
    }

    // MARK: Moments

    func nowMoment() -> Moment {
        let now = context.now
        let zone = context.localZone

        return Moment(
            date: now,
            zone: zone,
            timed: true,
            origin: Moment.Origin(date: now, zone: zone, abbreviation: nil, named: false, timed: true),
            literal: MomentLiteral(isNow: true)
        )
    }

    private func todayMoment() -> Moment {
        let literal = MomentLiteral(day: .relative(0))
        return momentValue(literal, in: nil) ?? nowMoment()
    }

    private func startOfToday() -> Date {
        context.format.calendar(context.localZone).startOfDay(for: context.now)
    }

    /// A literal placed in its zone: the named one, or yours.
    func momentValue(_ literal: MomentLiteral, in named: NamedZone?) -> Moment? {
        let zone = named?.zone ?? context.localZone

        guard let date = literal.resolve(in: zone, now: context.now) else {
            return nil
        }

        return Moment(
            date: date,
            zone: zone,
            abbreviation: named?.abbreviation,
            timed: literal.isTimed,
            origin: Moment.Origin(
                date: date,
                zone: zone,
                abbreviation: named?.abbreviation,
                named: named != nil,
                timed: literal.isTimed
            ),
            literal: literal
        )
    }

    /// Months and days through the calendar of the moment's zone, then the
    /// exact seconds.
    func shift(_ moment: Moment, by duration: Duration, forward: Bool) -> Moment? {
        let sign = forward ? 1 : -1
        let calendar = context.format.calendar(moment.zone)
        var date = moment.date

        if duration.months != 0 {
            guard let moved = calendar.date(byAdding: .month, value: sign * duration.months, to: date) else {
                return nil
            }

            date = moved
        }

        if duration.days != 0 {
            guard let moved = calendar.date(byAdding: .day, value: sign * duration.days, to: date) else {
                return nil
            }

            date = moved
        }

        date = date.addingTimeInterval(Double(sign) * duration.seconds)

        var moved = moment
        moved.date = date
        moved.timed = moment.timed || duration.seconds != 0
        moved.literal = nil
        moved.operations.append("\(forward ? "+" : "−") \(duration.long)")
        return moved
    }

    private func shifted(_ moment: Moment, years: Int) -> Moment? {
        guard let date = context.format.calendar(moment.zone).date(byAdding: .year, value: years, to: moment.date) else {
            return nil
        }

        var moved = moment
        moved.date = date
        return moved
    }

    /// From one moment to another. Two days are counted in calendar days, and
    /// `now` counts as today beside a day; two clocks with no day carry past
    /// midnight when the second is earlier (`22:00 to 6:00` is a night).
    func span(from: Moment, to: Moment, wraps: Bool) -> Duration? {
        let fromDay = !from.timed || (from.isNow && !to.timed)
        let toDay = !to.timed || (to.isNow && !from.timed)

        if fromDay, toDay {
            let calendar = context.format.calendar(from.zone)
            let days = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: from.date),
                to: calendar.startOfDay(for: to.date)
            ).day ?? 0

            var start = from
            var end = to
            start.timed = false
            end.timed = false

            return Duration(days: days, usesDays: true, ends: .init(from: start, to: end, byDay: true))
        }

        var end = to

        if wraps, from.literal?.isClockOnly == true, to.literal?.isClockOnly == true, to.date < from.date,
           let next = context.format.calendar(to.zone).date(byAdding: .day, value: 1, to: to.date) {
            end.date = next
        }

        let seconds = end.date.timeIntervalSince(from.date)
        return Duration(seconds: seconds, usesDays: abs(seconds) >= 86400, ends: .init(from: from, to: end, byDay: false))
    }

    // MARK: Type rules

    private func add(_ left: ExpressionValue, _ right: ExpressionValue, subtract: Bool) -> ExpressionValue? {
        switch (left, right) {
        case let (.moment(moment), .duration(duration)):
            return shift(moment, by: duration, forward: !subtract).map(ExpressionValue.moment)
        case let (.duration(duration), .moment(moment)) where !subtract:
            return shift(moment, by: duration, forward: true).map(ExpressionValue.moment)
        case let (.moment(later), .moment(earlier)) where subtract:
            return span(from: earlier, to: later, wraps: false).map(ExpressionValue.duration)
        case let (.duration(first), .duration(second)):
            let other = subtract ? second.negated() : second
            var sum = Duration(
                months: first.months + other.months,
                days: first.days + other.days,
                seconds: first.seconds + other.seconds,
                usesDays: first.usesDays || second.usesDays,
                clockStyle: first.clockStyle && second.clockStyle
            )
            sum.bareM = first.bareM || second.bareM
            return .duration(sum)
        case let (.quantity(first), .quantity(second)):
            guard first.dimension == second.dimension, !first.hasOffset, !second.hasOffset else {
                return nil
            }

            var sum = first
            sum.si = subtract ? first.si - second.si : first.si + second.si
            sum.target = nil
            return .quantity(sum)
        default:
            guard let first = left.asNumber, let second = right.asNumber else {
                return nil
            }

            return .number(subtract ? first - second : first + second)
        }
    }

    private func multiply(_ left: ExpressionValue, _ right: ExpressionValue) -> ExpressionValue? {
        if let first = left.asNumber, let second = right.asNumber {
            return .number(first * second)
        }

        if let factor = right.asNumber {
            return scale(left, by: factor)
        }

        if let factor = left.asNumber {
            return scale(right, by: factor)
        }

        guard let first = quantity(left), let second = quantity(right), !first.hasOffset, !second.hasOffset else {
            return nil
        }

        var dimension = first.dimension
        second.dimension.forEach { dimension[$0.key, default: 0] += $0.value }
        return normalized(Quantity(si: first.si * second.si, dimension: dimension.filter { $0.value != 0 }, unit: nil))
    }

    private func divide(_ left: ExpressionValue, _ right: ExpressionValue) -> ExpressionValue? {
        if let divisor = right.asNumber {
            // No answer rather than an infinity: a box showing `inf` has told
            // the user nothing they did not already know.
            guard divisor != 0 else {
                return nil
            }

            if let first = left.asNumber {
                return .number(first / divisor)
            }

            return scale(left, by: 1 / divisor)
        }

        let numerator: Quantity

        if let number = left.asNumber {
            numerator = Quantity(si: number, dimension: [:], unit: nil)
        } else if let first = quantity(left) {
            numerator = first
        } else {
            return nil
        }

        guard let denominator = quantity(right), denominator.si != 0, !numerator.hasOffset, !denominator.hasOffset else {
            return nil
        }

        var dimension = numerator.dimension
        denominator.dimension.forEach { dimension[$0.key, default: 0] -= $0.value }
        return normalized(Quantity(si: numerator.si / denominator.si, dimension: dimension.filter { $0.value != 0 }, unit: nil))
    }

    private func remainder(_ left: ExpressionValue, _ right: ExpressionValue) -> ExpressionValue? {
        guard case let .number(first) = left, case let .number(second) = right, second != 0 else {
            return nil
        }

        return .number(first.truncatingRemainder(dividingBy: second))
    }

    private func raise(_ base: ExpressionValue, _ exponent: ExpressionValue) -> ExpressionValue? {
        guard let power = exponent.asNumber else {
            return nil
        }

        if let number = base.asNumber {
            return .number(pow(number, power))
        }

        guard var quantity = quantity(base), !quantity.hasOffset, power == power.rounded() else {
            return nil
        }

        quantity.si = pow(quantity.si, power)
        quantity.dimension = quantity.dimension.mapValues { $0 * Int(power) }
        quantity.unit = nil
        return normalized(quantity)
    }

    private func negate(_ value: ExpressionValue) -> ExpressionValue? {
        switch value {
        case let .number(number):
            .number(-number)
        case let .percent(percent):
            .percent(-percent)
        case let .quantity(quantity) where !quantity.hasOffset:
            .quantity(Quantity(si: -quantity.si, dimension: quantity.dimension, unit: quantity.unit))
        case let .duration(duration):
            .duration(duration.negated())
        default:
            nil
        }
    }

    /// A number of times something: `8h25m * 5`, `2h + 10%`, `20% of 45`.
    private func scale(_ value: ExpressionValue, by factor: Double) -> ExpressionValue? {
        switch value {
        case let .duration(duration):
            return duration.scaled(by: factor).map(ExpressionValue.duration)
        case var .quantity(quantity) where !quantity.hasOffset:
            quantity.si *= factor
            quantity.target = nil
            return .quantity(quantity)
        default:
            return value.asNumber.map { .number($0 * factor) }
        }
    }

    /// A length of time as an amount of the time dimension, to combine with
    /// other quantities: `100km / 20km/hr` is a time.
    private func quantity(_ value: ExpressionValue) -> Quantity? {
        switch value {
        case let .quantity(quantity):
            return quantity
        case let .duration(duration):
            return duration.exactSeconds.map { Quantity(si: $0, dimension: ["time": 1], unit: nil) }
        default:
            return nil
        }
    }

    /// A quantity with nothing left of its dimensions is a number, and one of
    /// time alone is a length of time.
    private func normalized(_ quantity: Quantity) -> ExpressionValue {
        let dimension = quantity.dimension.filter { $0.value != 0 }

        if dimension.isEmpty {
            return .number(quantity.si)
        }

        if dimension == ["time": 1] {
            return .duration(Duration(seconds: quantity.si))
        }

        var normalized = quantity
        normalized.dimension = dimension
        return .quantity(normalized)
    }

    private func compare(_ left: ExpressionValue, _ right: ExpressionValue, _ operation: String) -> Verdict? {
        let order: ComparisonResult
        var detail: String?
        var difference: String?
        let format = context.format

        switch (left, right) {
        case let (.moment(first), .moment(second)):
            order = first.date == second.date ? .orderedSame : first.date < second.date ? .orderedAscending : .orderedDescending
            let gap = abs(first.date.timeIntervalSince(second.date))
            let firstZone = first.converted ? first.zone : context.localZone
            let secondZone = second.converted ? second.zone : context.localZone
            let firstDay = format.day(first.date, in: firstZone)
            let secondDay = format.day(second.date, in: secondZone)
            detail = firstDay == secondDay ? firstDay : "\(firstDay) · \(secondDay)"
            difference = order == .orderedSame
                ? "same time"
                : "\(DurationText.spelled(seconds: gap >= 60 ? (gap / 60).rounded() * 60 : gap, useDays: gap >= 86400)) \(order == .orderedAscending ? "earlier" : "later")"
        case let (.duration(first), .duration(second)):
            let gap = first.approximateSeconds - second.approximateSeconds
            order = gap == 0 ? .orderedSame : gap < 0 ? .orderedAscending : .orderedDescending
            difference = gap == 0
                ? "the same length"
                : "\(DurationText.spelled(seconds: abs(gap), useDays: first.usesDays || second.usesDays)) \(gap < 0 ? "shorter" : "longer")"
        case let (.quantity(first), .quantity(second)):
            guard first.dimension == second.dimension else {
                return nil
            }

            order = first.si == second.si ? .orderedSame : first.si < second.si ? .orderedAscending : .orderedDescending
        case let (.boolean(first), .boolean(second)):
            guard operation == "==" || operation == "!=" else {
                return nil
            }

            order = first.value == second.value ? .orderedSame : .orderedAscending
        default:
            guard let first = left.asNumber, let second = right.asNumber else {
                return nil
            }

            order = first == second ? .orderedSame : first < second ? .orderedAscending : .orderedDescending
        }

        let value: Bool

        switch operation {
        case "<":
            value = order == .orderedAscending
        case ">":
            value = order == .orderedDescending
        case "<=":
            value = order != .orderedDescending
        case ">=":
            value = order != .orderedAscending
        case "==":
            value = order == .orderedSame
        default:
            value = order != .orderedSame
        }

        let symbols = ["<=": "≤", ">=": "≥", "==": "=", "!=": "≠"]
        let question = "\(summary(left)) \(symbols[operation] ?? operation) \(summary(right))"
        return Verdict(value: value, question: question, questionDetail: detail, difference: difference)
    }

    /// One side of a comparison, as it worked out: `3:00 PM`, `2 hours`.
    private func summary(_ value: ExpressionValue) -> String {
        let format = context.format

        switch value {
        case let .number(number):
            return Calculator.display(number)
        case let .percent(percent):
            return "\(Calculator.display(percent))%"
        case let .quantity(quantity):
            return UnitAnswers.display(siValue: quantity.si, dimension: quantity.dimension, preferring: quantity.unit, locale: context.locale)?.text
                ?? Calculator.display(quantity.si)
        case let .duration(duration):
            return duration.exactSeconds.map { DurationText.spelled(seconds: $0, useDays: duration.usesDays) } ?? duration.long
        case let .moment(moment):
            let zone = moment.converted ? moment.zone : context.localZone
            return moment.timed ? format.clock(moment.date, in: zone) : format.plainDay(moment.date, in: zone)
        case let .boolean(verdict):
            return verdict.question
        }
    }

    private func joined(
        _ left: ExpressionTerm,
        _ right: ExpressionTerm,
        value: ExpressionValue,
        text: String
    ) -> ExpressionTerm {
        ExpressionTerm(
            value: value,
            text: text,
            operators: left.operators + right.operators + 1,
            involvesTime: left.involvesTime || right.involvesTime,
            involvesUnits: left.involvesUnits || right.involvesUnits,
            composite: left.composite || right.composite
        )
    }

    private func clockSeconds(_ raw: String) -> Double? {
        let parts = raw.split(separator: ":").compactMap { Double($0) }

        guard parts.count >= 2 else {
            return nil
        }

        return parts[0] * 3600 + parts[1] * 60 + (parts.count > 2 ? parts[2] : 0)
    }
}

extension Duration {
    init(_ literal: DurationLiteral) {
        self.init(
            months: literal.months,
            days: literal.days,
            seconds: literal.seconds,
            usesDays: literal.usesDays,
            bareM: literal.bareM,
            literal: literal.long
        )
    }
}
