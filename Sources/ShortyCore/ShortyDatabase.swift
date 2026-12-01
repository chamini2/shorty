import Foundation

/// Everything Shorty remembers between launches, in one file.
///
/// It used to be three JSON documents, each rewritten whole on every change.
/// That is fine for a short list and wrong for a long one: at ten thousand
/// clipboard entries a single copy rewrote 2.3 MB, and the cost grew with
/// the history rather than staying put.
///
/// Pictures stay as files beside the database, keyed by the hash of their
/// contents. Putting the bytes in a row would bring the rewriting back, in a
/// place where it costs the most.
/// Every access goes through `locked`, which is what makes one handle safe
/// to share between the pasteboard poll and the interface.
public final class ShortyDatabase: @unchecked Sendable {
    public static let schemaVersion = 1

    let sqlite: SQLiteDatabase
    /// Where this database lives, which is also where its JSON ancestors do.
    public let url: URL
    private let lock = NSRecursiveLock()

    public init(url: URL = ShortyDatabase.defaultURL) throws {
        self.url = url
        sqlite = try SQLiteDatabase(url: url)
        try createSchema()
    }

    /// The folder this database sits in. A migration belongs to a database,
    /// not to a fixed path: pointing one at a scratch file and having it
    /// import — and rename — the real files is a way to lose them.
    var directory: URL {
        url.deletingLastPathComponent()
    }

    /// The one connection everything shares.
    ///
    /// Separate connections to the same file would each take their own lock
    /// and leave SQLite to arbitrate, which it does by failing writes as
    /// busy. One handle, one lock, no arbitration.
    public static let shared: ShortyDatabase? = try? ShortyDatabase()

    public static var defaultURL: URL {
        ClipboardHistoryStore.defaultURL
            .deletingLastPathComponent()
            .appendingPathComponent("Shorty.sqlite")
    }

    /// Runs `body` with nobody else touching the database.
    ///
    /// One connection shared by the pasteboard poll and the interface, which
    /// is the usual way to corrupt a database if left unguarded.
    @discardableResult
    func locked<Result>(_ body: () throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }

        return try body()
    }

    private func createSchema() throws {
        try locked {
            try sqlite.execute(
                """
                CREATE TABLE IF NOT EXISTS meta (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS items (
                    id            TEXT PRIMARY KEY,
                    plain_text    TEXT NOT NULL,
                    rtf           BLOB,
                    rtfd          BLOB,
                    created_at    REAL NOT NULL,
                    updated_at    REAL NOT NULL,
                    source_bundle TEXT,
                    source_name   TEXT,
                    image_file    TEXT,
                    image_type    TEXT,
                    image_bytes   INTEGER,
                    image_width   INTEGER,
                    image_height  INTEGER,
                    ocr_text      TEXT,
                    pinned_at     REAL,
                    byte_size     INTEGER NOT NULL DEFAULT 0,
                    files_json    TEXT
                );

                CREATE INDEX IF NOT EXISTS items_by_recency ON items (updated_at DESC);

                -- Joined to `items` by SQLite's implicit `rowid` (since `items.id` is TEXT PRIMARY KEY).
                -- NEVER run `VACUUM` without rebuilding `items_fts`, as `VACUUM` can renumber implicit rowids.
                CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
                    body,
                    tokenize = 'trigram'
                );

                CREATE TABLE IF NOT EXISTS representations (
                    item_id  TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
                    position INTEGER NOT NULL,
                    type     TEXT NOT NULL,
                    data     BLOB NOT NULL,
                    PRIMARY KEY (item_id, position)
                );

                CREATE TABLE IF NOT EXISTS link_cards (
                    url        TEXT PRIMARY KEY,
                    title      TEXT,
                    summary    TEXT,
                    site_name  TEXT,
                    image_file TEXT,
                    fetched_at REAL NOT NULL,
                    failed     INTEGER NOT NULL
                );

                CREATE INDEX IF NOT EXISTS link_cards_by_age ON link_cards (fetched_at);

                CREATE TABLE IF NOT EXISTS recent_files (
                    path      TEXT PRIMARY KEY,
                    opened_at REAL NOT NULL
                );

                CREATE INDEX IF NOT EXISTS recent_files_by_recency ON recent_files (opened_at DESC);

                CREATE TABLE IF NOT EXISTS recent_apps (
                    path      TEXT PRIMARY KEY,
                    opened_at REAL NOT NULL,
                    opens     INTEGER NOT NULL DEFAULT 1
                );

                CREATE INDEX IF NOT EXISTS recent_apps_by_recency ON recent_apps (opened_at DESC);
                """
            )

            try sqlite.run(
                "INSERT INTO meta (key, value) VALUES ('schema_version', ?) ON CONFLICT(key) DO NOTHING",
                [.text(String(Self.schemaVersion))]
            )

            try addMissingColumns()
        }
    }

    /// Columns added after a database was first written.
    ///
    /// `CREATE TABLE IF NOT EXISTS` leaves an existing table exactly as it
    /// was, so a new column has to be asked for separately. Adding one is
    /// cheap in SQLite and the value is null for every row already there,
    /// which is what a history with nothing read out of its pictures means.
    private func addMissingColumns() throws {
        let existing = Set(
            try sqlite.query("PRAGMA table_info(items)").compactMap { $0[1].string }
        )

        if !existing.contains("ocr_text") {
            try sqlite.execute("ALTER TABLE items ADD COLUMN ocr_text TEXT")
        }

        if !existing.contains("pinned_at") {
            try sqlite.execute("ALTER TABLE items ADD COLUMN pinned_at REAL")
        }

        if !existing.contains("byte_size") {
            try sqlite.execute("ALTER TABLE items ADD COLUMN byte_size INTEGER NOT NULL DEFAULT 0")
        }

        if !existing.contains("files_json") {
            try sqlite.execute("ALTER TABLE items ADD COLUMN files_json TEXT")
        }

        try sqlite.execute("CREATE INDEX IF NOT EXISTS items_by_pinned ON items (pinned_at DESC) WHERE pinned_at IS NOT NULL")
        try sqlite.execute("CREATE INDEX IF NOT EXISTS items_unpinned_recency ON items (updated_at DESC, id DESC) WHERE pinned_at IS NULL")

        try backfillFilesJSONIfNeeded()
        try backfillByteSizeIfNeeded()
        try backfillFTSIfNeeded()
    }

    private func backfillFilesJSONIfNeeded() throws {
        let hasLegacyTable = try sqlite.query(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'files'"
        ).isEmpty == false

        guard hasLegacyTable else {
            return
        }

        let rows = try sqlite.query(
            """
            SELECT DISTINCT f.item_id
            FROM files f
            JOIN items i ON i.id = f.item_id
            WHERE i.files_json IS NULL
            """
        )

        try sqlite.transaction {
            for row in rows {
                guard let id = row[0].string else { continue }
                let paths = try sqlite.query(
                    "SELECT path FROM files WHERE item_id = ? ORDER BY position",
                    [.text(id)]
                ).compactMap { $0[0].string }

                guard !paths.isEmpty,
                      let data = try? JSONEncoder().encode(paths),
                      let json = String(data: data, encoding: .utf8) else {
                    continue
                }

                try sqlite.run(
                    "UPDATE items SET files_json = ? WHERE id = ?",
                    [.text(json), .text(id)]
                )
            }

            try sqlite.execute("DROP TABLE files")
        }
    }

    private func backfillByteSizeIfNeeded() throws {
        let done = try sqlite.query("SELECT value FROM meta WHERE key = 'byte_size_backfilled'").first?[0].string
        guard done == nil else {
            return
        }

        try sqlite.transaction {
            try sqlite.run(
                """
                UPDATE items
                SET byte_size = LENGTH(CAST(plain_text AS BLOB))
                    + COALESCE(LENGTH(rtf), 0)
                    + COALESCE(LENGTH(rtfd), 0)
                    + COALESCE(image_bytes, 0)
                    + COALESCE((SELECT SUM(LENGTH(data)) FROM representations WHERE representations.item_id = items.id), 0)
                WHERE byte_size = 0
                """
            )

            try sqlite.run(
                "INSERT INTO meta (key, value) VALUES ('byte_size_backfilled', '1') ON CONFLICT(key) DO UPDATE SET value = '1'"
            )
        }
    }

    private func backfillFTSIfNeeded() throws {
        let ftsColumns = Set(
            try sqlite.query("PRAGMA table_info(items_fts)").compactMap { $0[1].string }
        )
        let needsRebuild = ftsColumns.contains("item_id")
        let done = try sqlite.query("SELECT value FROM meta WHERE key = 'fts_backfilled'").first?[0].string
        guard needsRebuild || done == nil else {
            return
        }

        if needsRebuild {
            try sqlite.execute("DROP TABLE items_fts")
            try sqlite.execute(
                """
                CREATE VIRTUAL TABLE items_fts USING fts5(
                    body,
                    tokenize = 'trigram'
                );
                """
            )
        }

        let rows = try sqlite.query(
            "SELECT rowid, plain_text, ocr_text, image_file, files_json FROM items"
        )

        try sqlite.transaction {
            try sqlite.run("DELETE FROM items_fts")

            for row in rows {
                guard let rowID = row[0].int, let plainText = row[1].string else { continue }
                let ocrText = row[2].string
                let hasImage = row[3].string != nil
                let files = ClipboardHistoryDatabase.decodeFilesJSON(row[4].string)
                let body = ClipboardItem.makeFoldedSearchBody(
                    plainText: plainText,
                    ocrText: ocrText,
                    hasImage: hasImage,
                    files: files
                )
                try sqlite.run(
                    "INSERT INTO items_fts (rowid, body) VALUES (?, ?)",
                    [.integer(rowID), .text(body)]
                )
            }

            try sqlite.run(
                "INSERT INTO meta (key, value) VALUES ('fts_backfilled', '1') ON CONFLICT(key) DO UPDATE SET value = '1'"
            )
        }
    }

    /// A value remembered between launches, by name.
    ///
    /// `meta` already holds the schema version; anything small and singular
    /// belongs here rather than in a table of its own.
    public func metaValue(for key: String) -> String? {
        locked {
            try? sqlite.query("SELECT value FROM meta WHERE key = ?", [.text(key)]).first?[0].string
        }
    }

    public func setMetaValue(_ value: String?, for key: String) {
        locked {
            guard let value else {
                _ = try? sqlite.run("DELETE FROM meta WHERE key = ?", [.text(key)])
                return
            }

            _ = try? sqlite.run(
                "INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                [.text(key), .text(value)]
            )
        }
    }

    /// Whether anything has been imported or written yet, which is what says
    /// a migration from the old JSON files is still owed.
    func isEmpty(table: String) -> Bool {
        locked {
            let rows = try? sqlite.query("SELECT COUNT(*) FROM \(table)")

            return rows?.first?.first?.int == 0
        }
    }
}
