import Foundation

/// How a length of time is written in an answer: `2 hours 15 minutes`, and
/// the same amount in single units underneath, `2.25 hours · 135 minutes`.
enum DurationText {
    /// `1 hour`, `1.5 hours`, `1,560 minutes`.
    static func count(_ value: Double, _ unit: String) -> String {
        "\(Calculator.display(value)) \(unit)\(abs(value) == 1 ? "" : "s")"
    }

    /// `1 day 2 hours 3 minutes`, every unit that is not zero.
    ///
    /// Days only when the amount was about days: `8h25m * 5` is a working
    /// week, which reads as `42 hours 5 minutes`, not `1 day 18 hours`.
    static func spelled(seconds: Double, useDays: Bool) -> String {
        let magnitude = rounded(abs(seconds))
        var whole = Int(magnitude)
        let fraction = magnitude - Double(whole)
        var parts: [String] = []

        for (size, name) in [(86400, "day"), (3600, "hour"), (60, "minute")] where useDays || size < 86400 {
            let amount = whole / size

            guard amount > 0 else {
                continue
            }

            whole -= amount * size
            parts.append(count(Double(amount), name))
        }

        if whole > 0 || fraction > 0 {
            parts.append(count(Double(whole) + fraction, "second"))
        }

        let text = parts.isEmpty ? "0 seconds" : parts.joined(separator: " ")

        return seconds < 0 && !parts.isEmpty ? "-\(text)" : text
    }

    /// How many units `spelled` writes: `1 hour 30 minutes` is two.
    static func componentCount(seconds: Double, useDays: Bool) -> Int {
        spelled(seconds: seconds, useDays: useDays).split(separator: " ").count / 2
    }

    /// `8.42 hours · 505 minutes`: the amount in the largest unit it reaches
    /// and the one below, which is what a timesheet or an invoice asks for.
    /// Nothing under a minute, where the spelled form already says it.
    static func detail(seconds: Double, useDays: Bool) -> String? {
        let magnitude = abs(seconds)
        let sign: Double = seconds < 0 ? -1 : 1
        let units: [(size: Double, name: String)]

        if useDays, magnitude >= 86400 {
            units = [(86400, "day"), (3600, "hour")]
        } else if magnitude >= 3600 {
            units = [(3600, "hour"), (60, "minute")]
        } else if magnitude >= 60 {
            units = [(60, "minute"), (1, "second")]
        } else {
            return nil
        }

        return units
            .map { count(sign * ((magnitude / $0.size) * 100).rounded() / 100, $0.name) }
            .joined(separator: " · ")
    }

    /// `5:05`, or `1:02:03` when there are seconds: the form it was typed in.
    static func clockStyle(seconds: Double) -> String {
        let magnitude = Int(abs(seconds).rounded())
        let hours = magnitude / 3600
        let minutes = magnitude % 3600 / 60
        let rest = magnitude % 60
        let sign = seconds < 0 && magnitude > 0 ? "-" : ""

        guard rest == 0 else {
            return String(format: "%@%d:%02d:%02d", sign, hours, minutes, rest)
        }

        return String(format: "%@%d:%02d", sign, hours, minutes)
    }

    /// Whole seconds once there are minutes, since `8 minutes 34.286 seconds`
    /// is noise; milliseconds below that.
    private static func rounded(_ seconds: Double) -> Double {
        seconds >= 60 ? seconds.rounded() : (seconds * 1000).rounded() / 1000
    }
}
