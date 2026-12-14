import Foundation

/// An app on disk, as the command box offers it.
public struct InstalledApplication: Equatable, Sendable, Identifiable {
    /// What the app is called, without the `.app`.
    public let name: String
    public let path: String
    /// Where it was found, shown under the name so two apps of the same name
    /// can be told apart.
    public let directoryName: String
    /// Other names the app answers to, from its `Info.plist`: a display name
    /// that differs from the bundle's file name, and the alternate names and
    /// keywords an app declares for Spotlight, such as `Codex` for ChatGPT.
    public let aliases: [String]

    public init(name: String, path: String, directoryName: String, aliases: [String] = []) {
        self.name = name
        self.path = path
        self.directoryName = directoryName
        self.aliases = aliases
    }

    public var id: String {
        "app.\(path)"
    }
}

/// What a scan found, and what it read to find it.
public struct ApplicationScan: Sendable {
    public let applications: [InstalledApplication]
    /// When each folder the scan listed, and each named bundle, last changed;
    /// `nil` where it was missing. Adding, removing or renaming an entry moves
    /// its folder's date, so the scan holds for as long as these do.
    public let stamps: [String: Date?]
}

/// Finds the apps installed on the machine.
///
/// A plain directory listing rather than Spotlight: the places apps live are
/// known, the answer is wanted in a few milliseconds while the box is opening,
/// and a query to the metadata server can take far longer than that.
public enum ApplicationScanner {
    /// Where macOS keeps apps people open.
    ///
    /// The top of `/System/Library/CoreServices` is not among them: a hundred
    /// agents and helpers for every couple of real apps, and the helpers only
    /// answer queries meant for something else. The few worth having are
    /// named in `allowedCoreServicesApps` instead.
    public static var defaultDirectories: [URL] {
        var directories = [
            "/Applications",
            "/Applications/Utilities",
            "/System/Applications",
            "/System/Applications/Utilities",
            // All real apps, no machinery: About This Mac, Keychain Access,
            // Archive Utility and the rest.
            "/System/Library/CoreServices/Applications",
            // Safari and its kin ship in a cryptex. `/Applications/Safari.app`
            // is only a link into here, and a directory listing does not
            // report it.
            "/System/Cryptexes/App/System/Applications",
        ].map { URL(fileURLWithPath: $0, isDirectory: true) }

        directories.append(
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        )

        return directories
    }

    /// Apps taken by name out of the machinery at the top of CoreServices.
    public static let allowedCoreServicesApps = [
        "Finder",
        "Screen Time",
        "Software Update",
        "Game Center",
        "Pass Viewer",
    ]

    public static var defaultBundlePaths: [String] {
        allowedCoreServicesApps.map { "/System/Library/CoreServices/\($0).app" }
    }

    /// Every app in the given directories, one level down as well, since
    /// `/Applications` holds folders of apps. Sorted by name, with the first
    /// of a repeated name kept: a system app shadowed by a copy elsewhere
    /// should appear once.
    public static func scan(
        directories: [URL] = defaultDirectories,
        bundlePaths: [String] = defaultBundlePaths,
        fileManager: FileManager = .default
    ) -> ApplicationScan {
        var found: [String: InstalledApplication] = [:]
        var stamps: [String: Date?] = [:]

        for path in bundlePaths {
            let url = URL(fileURLWithPath: path)

            stamps.updateValue(modificationDate(of: path), forKey: path)
            guard fileManager.fileExists(atPath: path) else {
                continue
            }

            add(url, in: url.deletingLastPathComponent(), to: &found)
        }

        for directory in directories {
            for url in contents(of: directory, stamps: &stamps, fileManager: fileManager) {
                if url.pathExtension == "app" {
                    add(url, in: directory, to: &found)
                    continue
                }

                // A folder such as `/Applications/Utilities`, one level only:
                // an app bundle is itself a directory and must not be walked.
                guard isDirectory(url, fileManager: fileManager) else {
                    continue
                }

                for nested in contents(of: url, stamps: &stamps, fileManager: fileManager)
                    where nested.pathExtension == "app" {
                    add(nested, in: url, to: &found)
                }
            }
        }

        let applications = found.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        return ApplicationScan(applications: applications, stamps: stamps)
    }

    /// When `path` last changed, following links, or `nil` when it is missing.
    /// A `stat`, so cheap enough to check every folder each time the box opens.
    public static func modificationDate(of path: String) -> Date? {
        var info = stat()
        guard stat(path, &info) == 0 else {
            return nil
        }

        let time = info.st_mtimespec

        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }

    private static func add(
        _ url: URL,
        in directory: URL,
        to found: inout [String: InstalledApplication]
    ) {
        let name = url.deletingPathExtension().lastPathComponent

        guard found[name] == nil else {
            return
        }

        found[name] = InstalledApplication(
            name: name,
            path: url.path,
            directoryName: directory.lastPathComponent,
            aliases: aliases(of: url, besides: name)
        )
    }

    /// The names an app's `Info.plist` gives it besides `name`: what Spotlight
    /// matches an app by, beyond its file name.
    static func aliases(of bundle: URL, besides name: String) -> [String] {
        guard let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")) else {
            return []
        }

        func strings(_ key: String) -> [String] {
            switch info[key] {
            case let value as String: [value]
            case let values as [String]: values
            default: []
            }
        }

        var seen: Set<String> = [name.lowercased()]

        // Keywords often come as one comma-separated string.
        return ["CFBundleDisplayName", "CFBundleName", "CFBundleAlternateNames", "MDItemKeywords"]
            .flatMap(strings)
            .flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// The folder's entries, its date taken first: an app added while the
    /// folder is being read then moves the date past the one recorded.
    private static func contents(
        of directory: URL,
        stamps: inout [String: Date?],
        fileManager: FileManager
    ) -> [URL] {
        stamps.updateValue(modificationDate(of: directory.path), forKey: directory.path)

        return (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
    }

    private static func isDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)

        return exists && isDirectory.boolValue
    }
}

/// The scan, kept until a folder it read changes. Apps are installed rarely
/// and the box is opened often, so each opening only compares the folders'
/// dates, and the disk is listed again once one of them has moved: an app
/// installed a moment ago is there the next time the box opens.
public final class ApplicationIndex {
    private let scan: @Sendable () -> ApplicationScan
    private var last: ApplicationScan?

    public init(scan: @escaping @Sendable () -> ApplicationScan = { ApplicationScanner.scan() }) {
        self.scan = scan
    }

    public func current() -> [InstalledApplication] {
        if let last, last.stamps.allSatisfy({ ApplicationScanner.modificationDate(of: $0.key) == $0.value }) {
            return last.applications
        }

        let fresh = scan()
        last = fresh

        return fresh.applications
    }
}
