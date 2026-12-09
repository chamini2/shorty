import XCTest
@testable import ShortyCore

/// The store's own behaviour, now that rows rather than a rewritten file
/// stand behind it.
final class ClipboardHistoryDatabaseTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()

        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("History-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    private func store(limit: Int = 100) throws -> ClipboardHistoryStore {
        ClipboardHistoryStore(
            database: try ShortyDatabase(url: directory.appendingPathComponent("Shorty.sqlite")),
            maxStoredItems: limit
        )
    }

    func testEntriesComeBackNewestFirst() throws {
        let store = try store()
        store.addPlainText("one")
        store.addPlainText("two")

        XCTAssertEqual(store.recentItems(limit: 10).map(\.plainText), ["two", "one"])
    }

    func testCopyingSomethingTwiceKeepsOneEntry() throws {
        let store = try store()
        store.add(ClipboardItem(plainText: "same", source: ClipboardSource(bundleID: "com.a", name: "A")))
        let first = try XCTUnwrap(store.recentItems(limit: 1).first)

        store.add(ClipboardItem(plainText: "same"))
        let entries = store.recentItems(limit: 10)

        XCTAssertEqual(entries.count, 1)
        // It keeps the day it first arrived, and the app that owned up to it.
        XCTAssertEqual(entries[0].createdAt.timeIntervalSince1970, first.createdAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(entries[0].source?.bundleID, "com.a")
        XCTAssertGreaterThanOrEqual(entries[0].updatedAt, first.updatedAt)
    }

    func testTheOldestGoWhenTheLimitIsReached() throws {
        let store = try store(limit: 2)
        store.addPlainText("one")
        store.addPlainText("two")
        store.addPlainText("three")

        XCTAssertEqual(store.recentItems(limit: 10).map(\.plainText), ["three", "two"])
    }

    func testLoweringTheLimitTrimsAtOnce() throws {
        let store = try store(limit: 10)
        ["one", "two", "three"].forEach(store.addPlainText)

        store.setRetention(maxDays: ClipboardConstants.defaultHistoryDays, maxBytes: ClipboardConstants.defaultHistoryMaxBytes, maxItems: 1)

        XCTAssertEqual(store.recentItems(limit: 10).map(\.plainText), ["three"])
    }

    func testRemovingReportsWhetherAnythingWent() throws {
        let store = try store()
        store.addPlainText("one")
        let entry = try XCTUnwrap(store.recentItems(limit: 1).first)

        XCTAssertTrue(store.remove(id: entry.id))
        XCTAssertFalse(store.remove(id: entry.id))
        XCTAssertTrue(store.recentItems(limit: 10).isEmpty)
    }

    func testEverythingAnEntryCarriesSurvivesAReopen() throws {
        let asset = ClipboardAsset(fileName: "a.png", type: "public.png", byteSize: 9, pixelWidth: 2, pixelHeight: 3)
        let original = ClipboardItem(
            plainText: "rich",
            rtfData: Data([0x01]),
            rtfdData: Data([0x02]),
            additionalRepresentations: [ClipboardRepresentation(type: "public.html", data: Data([0x03]))],
            source: ClipboardSource(bundleID: "com.example", name: "Example"),
            image: asset,
            files: [ClipboardFileReference(path: "/tmp/a.txt"), ClipboardFileReference(path: "/tmp/b.txt")]
        )

        try store().add(original)
        let restored = try XCTUnwrap(try store().recentItems(limit: 1).first)

        XCTAssertEqual(restored.id, original.id)
        XCTAssertEqual(restored.rtfData, original.rtfData)
        XCTAssertEqual(restored.rtfdData, original.rtfdData)
        XCTAssertEqual(restored.additionalRepresentations, original.additionalRepresentations)
        XCTAssertEqual(restored.source?.name, "Example")
        XCTAssertEqual(restored.image, asset)
        // Files keep their order, which is the order they were copied in.
        XCTAssertEqual(restored.files.map(\.path), ["/tmp/a.txt", "/tmp/b.txt"])
    }

    func testTheListsOfAnEntryAreReplacedRatherThanRepeated() throws {
        let store = try store()
        let item = ClipboardItem(
            plainText: "same",
            additionalRepresentations: [ClipboardRepresentation(type: "public.html", data: Data([0x01]))],
            files: [ClipboardFileReference(path: "/tmp/a.txt")]
        )

        store.add(item)
        store.add(item)

        let restored = try XCTUnwrap(store.recentItems(limit: 1).first)
        XCTAssertEqual(restored.additionalRepresentations.count, 1)
        XCTAssertEqual(restored.files.count, 1)
    }

    func testPinnedItemsSurviveTrimAndRecopyAndLoadAboveRecentLimit() throws {
        let store = try store(limit: 2)
        store.addPlainText("one")
        let pinned = try XCTUnwrap(store.recentItems(limit: 1).first)
        let pinnedAt = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertEqual(store.setPinned(true, id: pinned.id, at: pinnedAt), pinnedAt)

        // Adding more than the limit trims old unpinned items, never pinned ones.
        store.addPlainText("two")
        store.addPlainText("three")
        store.addPlainText("four")

        let items = store.recentItems(limit: 2)
        XCTAssertEqual(items.map(\.plainText), ["one", "four", "three"])
        XCTAssertTrue(items[0].isPinned)
        XCTAssertFalse(items[1].isPinned)

        // Re-copying a pinned item keeps it pinned.
        store.addPlainText("one")
        let afterRecopy = try XCTUnwrap(store.recentItems(limit: 2).first { $0.plainText == "one" })
        XCTAssertTrue(afterRecopy.isPinned)

        // Unpinning returns it to normal trimming.
        XCTAssertNil(store.setPinned(false, id: pinned.id))
        let afterUnpin = store.recentItems(limit: 10)
        XCTAssertEqual(afterUnpin.count, 2)
        XCTAssertFalse(afterUnpin.contains { $0.isPinned })
    }

    func testCursorPaginationAndFTSSearchWithDiacriticFolding() throws {
        let store = try store(limit: 100)
        store.addPlainText("Café au lait")
        store.addPlainText("https://fal.ai/dashboard")
        store.addPlainText("alpha one")
        store.addPlainText("beta two")
        store.addPlainText("gamma three")

        // Page 1 (2 items) + Page 2 (2 items) + Page 3 (1 item)
        let p1 = store.search(query: "", cursor: nil, limit: 2)
        XCTAssertEqual(p1.items.map(\.plainText), ["gamma three", "beta two"])
        XCTAssertNotNil(p1.nextCursor)

        let p2 = store.search(query: "", cursor: p1.nextCursor, limit: 2)
        XCTAssertEqual(p2.items.map(\.plainText), ["alpha one", "https://fal.ai/dashboard"])
        XCTAssertNotNil(p2.nextCursor)

        let p3 = store.search(query: "", cursor: p2.nextCursor, limit: 2)
        XCTAssertEqual(p3.items.map(\.plainText), ["Café au lait"])
        XCTAssertNil(p3.nextCursor)

        // FTS5 trigram search (>= 3 chars) with diacritic folding
        let cafe = store.search(query: "cafe", cursor: nil, limit: 10)
        XCTAssertEqual(cafe.items.map(\.plainText), ["Café au lait"])

        // FTS5 literal punctuation
        let fal = store.search(query: "fal.ai", cursor: nil, limit: 10)
        XCTAssertEqual(fal.items.map(\.plainText), ["https://fal.ai/dashboard"])

        // 1-2 char LIKE fallback
        let twoChar = store.search(query: "fa", cursor: nil, limit: 10)
        XCTAssertEqual(twoChar.items.map(\.plainText), ["https://fal.ai/dashboard"])
    }

    func testLightweightSearchPreservesIDAndRichTextAndHydratesFullItem() throws {
        let store = try store(limit: 100)
        let rtf = Data([0x7B, 0x5C, 0x72, 0x74, 0x66])
        let original = ClipboardItem(
            plainText: "styled note",
            rtfData: rtf,
            additionalRepresentations: [ClipboardRepresentation(type: "public.html", data: Data([0x3C, 0x62, 0x3E]))]
        )
        store.add(original)

        let page = store.search(query: "styled", cursor: nil, limit: 10)
        let row = try XCTUnwrap(page.items.first)
        XCTAssertEqual(row.id, original.id)
        XCTAssertTrue(row.isRichText)
        XCTAssertNil(row.rtfData)
        XCTAssertTrue(row.additionalRepresentations.isEmpty)

        let hydrated = try XCTUnwrap(store.item(id: row.id))
        XCTAssertEqual(hydrated.id, original.id)
        XCTAssertEqual(hydrated.rtfData, rtf)
        XCTAssertEqual(hydrated.additionalRepresentations.count, 1)
    }

    func testSizeAndAgeRetentionExemptsPinnedItems() throws {
        let db = try ShortyDatabase(url: directory.appendingPathComponent("Shorty.sqlite"))
        let store = ClipboardHistoryStore(database: db, maxStoredItems: nil, maxAgeDays: 30, maxTotalBytes: 25)
        store.addPlainText(String(repeating: "a", count: 15))
        let pinned = try XCTUnwrap(store.recentItems(limit: 1).first)
        store.setPinned(true, id: pinned.id)

        store.addPlainText(String(repeating: "b", count: 15))
        store.addPlainText(String(repeating: "c", count: 15))

        let items = store.recentItems(limit: 10)
        XCTAssertEqual(items.map(\.plainText), [String(repeating: "a", count: 15), String(repeating: "c", count: 15)])
        XCTAssertEqual(db.metaValue(for: "unpinned_byte_size"), "15")

        // Unpinning adds the item back into the unpinned total and triggers trim.
        store.setPinned(false, id: pinned.id)
        XCTAssertEqual(db.metaValue(for: "unpinned_byte_size"), "15")

        // An overstated `meta.unpinned_byte_size` resyncs before trimming rather
        // than wiping valid entries.
        db.setMetaValue("999999", for: "unpinned_byte_size")
        store.addPlainText("tiny")
        XCTAssertEqual(store.recentItems(limit: 10).map(\.plainText), ["tiny", String(repeating: "c", count: 15)])
        XCTAssertEqual(db.metaValue(for: "unpinned_byte_size"), "19")
    }

    func testSearchDoesNotMatchAcrossDistinctFields() throws {
        let store = try store(limit: 100)
        store.add(
            ClipboardItem(
                plainText: "alpha",
                files: [ClipboardFileReference(path: "/tmp/beta.txt")]
            )
        )

        XCTAssertEqual(store.search(query: "alpha", cursor: nil, limit: 10).items.count, 1)
        XCTAssertEqual(store.search(query: "beta.txt", cursor: nil, limit: 10).items.count, 1)
        XCTAssertTrue(store.search(query: "alpha\nbeta", cursor: nil, limit: 10).items.isEmpty)
    }

    func testLegacyFilesTableIsMigratedAndDropped() throws {
        let url = directory.appendingPathComponent("Legacy.sqlite")
        let raw = try SQLiteDatabase(url: url)
        try raw.execute(
            """
            CREATE TABLE items (
                id TEXT PRIMARY KEY,
                plain_text TEXT NOT NULL,
                rtf BLOB,
                rtfd BLOB,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                source_bundle TEXT,
                source_name TEXT,
                image_file TEXT,
                image_type TEXT,
                image_bytes INTEGER,
                image_width INTEGER,
                image_height INTEGER
            );
            CREATE TABLE files (
                item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                position INTEGER NOT NULL,
                path TEXT NOT NULL,
                PRIMARY KEY (item_id, position)
            );
            INSERT INTO items (id, plain_text, created_at, updated_at) VALUES ('k1', '', 1, 1);
            INSERT INTO files (item_id, position, path) VALUES ('k1', 0, '/tmp/one.txt');
            INSERT INTO files (item_id, position, path) VALUES ('k1', 1, '/tmp/two.txt');
            """
        )

        let db = try ShortyDatabase(url: url)
        let store = ClipboardHistoryStore(database: db)
        let restored = try XCTUnwrap(store.item(id: "k1"))
        XCTAssertEqual(restored.files.map(\.path), ["/tmp/one.txt", "/tmp/two.txt"])

        let hasFilesTable = try db.sqlite.query(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'files'"
        )
        XCTAssertTrue(hasFilesTable.isEmpty)
    }
}
