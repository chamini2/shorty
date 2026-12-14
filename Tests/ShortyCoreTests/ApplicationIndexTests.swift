import XCTest
@testable import ShortyCore

final class ApplicationIndexTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ApplicationIndexTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        root = nil
        try super.tearDownWithError()
    }

    private func makeBundle(_ relativePath: String) throws {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("Contents"),
            withIntermediateDirectories: true
        )
    }

    func testFindsAppsAndTheOnesOneFolderDown() throws {
        try makeBundle("Apps/Safari.app")
        try makeBundle("Apps/Utilities/Terminal.app")
        try makeBundle("Apps/NotAnApp.txt")

        let found = ApplicationScanner.scan(directories: [root.appendingPathComponent("Apps")], bundlePaths: []).applications

        XCTAssertEqual(found.map(\.name), ["Safari", "Terminal"])
        XCTAssertEqual(found.first { $0.name == "Terminal" }?.directoryName, "Utilities")
    }

    func testDoesNotWalkIntoABundle() throws {
        // An app bundle is a directory; the scan must not go hunting inside it.
        try makeBundle("Apps/Xcode.app")
        try makeBundle("Apps/Xcode.app/Contents/Applications/Instruments.app")

        let found = ApplicationScanner.scan(directories: [root.appendingPathComponent("Apps")], bundlePaths: []).applications

        XCTAssertEqual(found.map(\.name), ["Xcode"])
    }

    func testNamedBundlesAreTakenEvenWhereTheDirectoryIsNotScanned() throws {
        // Finder and its few neighbours are allowed by name out of the
        // machinery at the top of CoreServices.
        try makeBundle("CoreServices/Finder.app")
        try makeBundle("CoreServices/ControlStrip.app")

        let found = ApplicationScanner.scan(
            directories: [],
            bundlePaths: [root.appendingPathComponent("CoreServices/Finder.app").path]
        ).applications

        XCTAssertEqual(found.map(\.name), ["Finder"])
    }

    func testAMissingNamedBundleIsSkipped() {
        XCTAssertTrue(
            ApplicationScanner.scan(directories: [], bundlePaths: ["/nowhere/Nothing.app"]).applications.isEmpty
        )
    }

    func testTheFirstOfARepeatedNameWins() throws {
        try makeBundle("First/Mail.app")
        try makeBundle("Second/Mail.app")

        let found = ApplicationScanner.scan(
            directories: [
                root.appendingPathComponent("First"),
                root.appendingPathComponent("Second"),
            ],
            bundlePaths: []
        ).applications

        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.directoryName, "First")
    }

    /// An index over `Apps` and a missing `Home`, counting its scans through a
    /// reference, since the scan is `@Sendable` and a captured `var` cannot be
    /// mutated from one.
    private func makeIndex(counting scans: ScanCounter) -> ApplicationIndex {
        let directories = [root.appendingPathComponent("Apps"), root.appendingPathComponent("Home")]

        return ApplicationIndex {
            scans.count += 1
            return ApplicationScanner.scan(directories: directories, bundlePaths: [])
        }
    }

    func testTheIndexScansOnceWhileNothingChanges() throws {
        try makeBundle("Apps/Mail.app")
        try makeBundle("Apps/Utilities/Terminal.app")
        let scans = ScanCounter()
        let index = makeIndex(counting: scans)

        XCTAssertEqual(index.current().map(\.name), ["Mail", "Terminal"])
        _ = index.current()
        XCTAssertEqual(scans.count, 1, "a second opening of the box should not rescan the disk")
    }

    func testAnInstalledAppIsThereTheNextTimeTheBoxOpens() throws {
        try makeBundle("Apps/Mail.app")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Apps/Utilities"),
            withIntermediateDirectories: true
        )
        let index = makeIndex(counting: ScanCounter())
        XCTAssertEqual(index.current().map(\.name), ["Mail"])

        try makeBundle("Apps/Zed.app")
        XCTAssertEqual(index.current().map(\.name), ["Mail", "Zed"], "installed at the top")

        try makeBundle("Apps/Utilities/Terminal.app")
        XCTAssertEqual(index.current().map(\.name), ["Mail", "Terminal", "Zed"], "installed one folder down")

        try makeBundle("Home/Notes.app")
        XCTAssertEqual(
            index.current().map(\.name),
            ["Mail", "Notes", "Terminal", "Zed"],
            "installed in a folder that did not exist before"
        )

        try FileManager.default.removeItem(at: root.appendingPathComponent("Apps/Zed.app"))
        XCTAssertEqual(index.current().map(\.name), ["Mail", "Notes", "Terminal"], "uninstalled")
    }

    func testApplicationsReachTheCommandBoxAsAGroup() throws {
        let apps = [
            InstalledApplication(name: "Safari", path: "/Applications/Safari.app", directoryName: "Applications"),
            InstalledApplication(name: "Terminal", path: "/System/Applications/Utilities/Terminal.app", directoryName: "Utilities"),
        ]
        let entries = CommandCatalog.rootEntries(query: "", applications: apps)
        let group = try XCTUnwrap(entries.first { $0.title == "Applications" })

        XCTAssertEqual(group.detail, "2 installed")

        guard case let .list(rows) = group.destination else {
            return XCTFail("Expected Applications to lead to a list")
        }

        XCTAssertEqual(rows.map(\.title), ["Safari", "Terminal"])
        XCTAssertEqual(rows.first?.action, .openApplication(path: "/Applications/Safari.app"))
        // The row draws the app's own icon, which the catalog only points at.
        XCTAssertEqual(rows.first?.iconPath, "/Applications/Safari.app")
    }

    func testSearchFindsAnAppAndSaysWhereItCameFrom() {
        let apps = [InstalledApplication(name: "Safari", path: "/Applications/Safari.app", directoryName: "Applications")]
        let entries = CommandCatalog.rootEntries(query: "saf", applications: apps)

        XCTAssertEqual(entries.map(\.title), ["Applications › Safari"])
    }

    func testOnlyTenAppsAreSurfacedAtOnce() {
        let apps = (0..<40).map {
            InstalledApplication(name: "Note\($0)", path: "/Applications/Note\($0).app", directoryName: "Applications")
        }
        let entries = CommandCatalog.rootEntries(query: "note", applications: apps)

        // Apps only: the scratch pad answers to `note` as well, and the cap
        // is on how many apps crowd the box, not on what else matches.
        XCTAssertEqual(entries.filter { $0.title.hasPrefix("Applications › ") }.count, 10)
    }

    func testAnAppIsFoundByTheOtherNamesItsInfoPlistGivesIt() throws {
        try makeBundle("Apps/ChatGPT.app")
        let info: NSDictionary = [
            "CFBundleName": "ChatGPT",
            "CFBundleAlternateNames": ["Codex"],
            "MDItemKeywords": "codex",
        ]
        try info.write(to: root.appendingPathComponent("Apps/ChatGPT.app/Contents/Info.plist"))

        let apps = ApplicationScanner.scan(directories: [root.appendingPathComponent("Apps")], bundlePaths: []).applications

        // The file name and repeats in another case are not aliases again.
        XCTAssertEqual(apps.first?.aliases, ["Codex"])
        XCTAssertEqual(
            CommandCatalog.rootEntries(query: "codex", applications: apps).first?.title,
            "Applications › ChatGPT"
        )
    }

    /// Shared with the scan closure, which is `@Sendable`.
    private final class ScanCounter: @unchecked Sendable {
        var count = 0
    }
}
