import Foundation
import OSLog

enum WindowSwitcherMetrics {
    private static let logger = Logger(subsystem: "dev.shorty.Shorty", category: "WindowSwitcher")
    private static let verbose = ProcessInfo.processInfo.environment["SHORTY_SWITCHER_METRICS"] == "1"

    static func record(_ operation: String, since start: UInt64, details: String = "") {
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        guard verbose || elapsed >= 75 else {
            return
        }

        logger.notice("\(operation, privacy: .public) \(elapsed, format: .fixed(precision: 1)) ms \(details, privacy: .public)")
    }
}
