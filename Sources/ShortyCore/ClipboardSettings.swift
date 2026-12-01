import Foundation
import Yams

public enum ClipboardSettingsError: Error, CustomStringConvertible {
    case invalidBlock(String)
    case unknownSetting(String)

    public var description: String {
        switch self {
        case let .invalidBlock(message):
            return "Invalid clipboard config: \(message)"
        case let .unknownSetting(name):
            return "Unknown clipboard setting `\(name)`."
        }
    }
}

/// Options for what the clipboard does beyond recording and pasting.
public struct ClipboardSettings: Equatable, Sendable {
    public static let `default` = ClipboardSettings()

    /// Previewing a link means fetching it, so enabling this hits the site it
    /// points at. Off by default, leaving the picker showing the plain URL and
    /// never touching the network unless opted in.
    public let linkPreviewsEnabled: Bool

    /// Optional count cap on unpinned entries. Nil relies on `historyDays`
    /// and `historyMaxBytes` instead.
    public let historyLimit: Int?

    /// How many days to keep unpinned entries (`nil` disables age pruning).
    public let historyDays: Int?

    /// Maximum total bytes for unpinned entries (`nil` disables size pruning).
    public let historyMaxBytes: Int?

    /// Whether the words in a copied picture are read, so a screenshot is
    /// searchable by what it says. On-device and off the copy path; off for
    /// anyone who would rather their screenshots went unread.
    public let readsPictures: Bool

    public init(
        linkPreviewsEnabled: Bool = false,
        historyLimit: Int? = nil,
        historyDays: Int? = ClipboardConstants.defaultHistoryDays,
        historyMaxBytes: Int? = ClipboardConstants.defaultHistoryMaxBytes,
        readsPictures: Bool = true
    ) {
        self.linkPreviewsEnabled = linkPreviewsEnabled
        self.historyLimit = historyLimit
        self.historyDays = historyDays
        self.historyMaxBytes = historyMaxBytes
        self.readsPictures = readsPictures
    }
}

public enum ClipboardSettingsParser {
    private static let falseValues: Set<String> = ["false", "no", "off", "0"]
    private static let trueValues: Set<String> = ["true", "yes", "on", "1"]

    public static func parse(yaml contents: String) throws -> ClipboardSettings {
        guard let root = try Yams.compose(yaml: contents), let node = root["clipboard"] else {
            return .default
        }

        guard let mapping = node.mapping else {
            throw ClipboardSettingsError.invalidBlock("`clipboard` must be a mapping of settings.")
        }

        var settings = ClipboardSettings.default

        for pair in mapping {
            guard let name = pair.key.string else {
                throw ClipboardSettingsError.invalidBlock("Setting names must be strings.")
            }

            switch name {
            case "link-previews":
                settings = ClipboardSettings(
                    linkPreviewsEnabled: try boolean(from: pair.value, name: name),
                    historyLimit: settings.historyLimit,
                    historyDays: settings.historyDays,
                    historyMaxBytes: settings.historyMaxBytes,
                    readsPictures: settings.readsPictures
                )
            case "history-limit":
                settings = ClipboardSettings(
                    linkPreviewsEnabled: settings.linkPreviewsEnabled,
                    historyLimit: try optionalPositiveCount(from: pair.value, name: name),
                    historyDays: settings.historyDays,
                    historyMaxBytes: settings.historyMaxBytes,
                    readsPictures: settings.readsPictures
                )
            case "history-days":
                settings = ClipboardSettings(
                    linkPreviewsEnabled: settings.linkPreviewsEnabled,
                    historyLimit: settings.historyLimit,
                    historyDays: try optionalPositiveCount(from: pair.value, name: name),
                    historyMaxBytes: settings.historyMaxBytes,
                    readsPictures: settings.readsPictures
                )
            case "history-max-mb":
                let megabytes = try optionalPositiveCount(from: pair.value, name: name)
                settings = ClipboardSettings(
                    linkPreviewsEnabled: settings.linkPreviewsEnabled,
                    historyLimit: settings.historyLimit,
                    historyDays: settings.historyDays,
                    historyMaxBytes: megabytes.map { $0 * 1024 * 1024 },
                    readsPictures: settings.readsPictures
                )
            case "read-images":
                settings = ClipboardSettings(
                    linkPreviewsEnabled: settings.linkPreviewsEnabled,
                    historyLimit: settings.historyLimit,
                    historyDays: settings.historyDays,
                    historyMaxBytes: settings.historyMaxBytes,
                    readsPictures: try boolean(from: pair.value, name: name)
                )
            default:
                throw ClipboardSettingsError.unknownSetting(name)
            }
        }

        return settings
    }

    private static func optionalPositiveCount(from node: Node, name: String) throws -> Int? {
        let raw = (node.string ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if falseValues.contains(raw) {
            return nil
        }

        guard let value = node.int, value > 0 else {
            throw ClipboardSettingsError.invalidBlock("Setting `\(name)` must be a whole number above zero, or `off`.")
        }

        return value
    }

    private static func boolean(from node: Node, name: String) throws -> Bool {
        let rawValue = (node.string ?? "").trimmingCharacters(in: .whitespaces).lowercased()

        if falseValues.contains(rawValue) {
            return false
        }

        if trueValues.contains(rawValue) {
            return true
        }

        throw ClipboardSettingsError.invalidBlock("Setting `\(name)` must be true or false.")
    }
}
