import Foundation

/// Clipboard history as rows.
///
/// The same operations the JSON store offered, each now touching only what it
/// changes: adding a copy writes one row rather than the whole history.
struct ClipboardHistoryDatabase: Sendable {
    private static let unpinnedByteSizeMetaKey = "unpinned_byte_size"
    private static let sizeTrimBatchLimit = 64

    let database: ShortyDatabase

    static func encodeFilesJSON(_ files: [ClipboardFileReference]) -> String? {
        guard !files.isEmpty,
              let data = try? JSONEncoder().encode(files.map(\.path)),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return json
    }

    static func decodeFilesJSON(_ json: String?) -> [ClipboardFileReference] {
        guard let json,
              let data = json.data(using: .utf8),
              let paths = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return paths.map(ClipboardFileReference.init(path:))
    }

    /// Writes an item, replacing whatever was there under the same id.
    ///
    /// Rows for the parts of an item that are lists are deleted and written
    /// again rather than reconciled: there are never more than a handful, and
    /// matching them up would cost more than rewriting them.
    func write(_ item: ClipboardItem) throws {
        try database.locked {
            try database.sqlite.transaction {
                let prior = try database.sqlite.query(
                    "SELECT byte_size, pinned_at FROM items WHERE id = ?",
                    [.text(item.id)]
                ).first
                let oldUnpinnedBytes: Int64 = if let prior, prior[1] == .null {
                    prior[0].int ?? 0
                } else {
                    0
                }
                let isPinnedAfter = item.pinnedAt != nil || (prior != nil && prior?[1] != .null)
                let newByteSize = Int64(item.estimatedByteSize)
                let newUnpinnedBytes: Int64 = isPinnedAfter ? 0 : newByteSize

                let filesJSON = Self.encodeFilesJSON(item.files)

                try database.sqlite.run(
                    """
                    INSERT INTO items (
                        id, plain_text, rtf, rtfd, created_at, updated_at,
                        source_bundle, source_name,
                        image_file, image_type, image_bytes, image_width, image_height,
                        ocr_text, pinned_at, byte_size, files_json
                    )
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        plain_text = excluded.plain_text,
                        rtf = excluded.rtf,
                        rtfd = excluded.rtfd,
                        created_at = excluded.created_at,
                        updated_at = excluded.updated_at,
                        source_bundle = excluded.source_bundle,
                        source_name = excluded.source_name,
                        image_file = excluded.image_file,
                        image_type = excluded.image_type,
                        image_bytes = excluded.image_bytes,
                        image_width = excluded.image_width,
                        image_height = excluded.image_height,
                        ocr_text = COALESCE(excluded.ocr_text, items.ocr_text),
                        pinned_at = COALESCE(excluded.pinned_at, items.pinned_at),
                        byte_size = excluded.byte_size,
                        files_json = excluded.files_json
                    """,
                    [
                        .text(item.id),
                        .text(item.plainText),
                        item.rtfData.map(SQLiteValue.blob) ?? .null,
                        item.rtfdData.map(SQLiteValue.blob) ?? .null,
                        .real(item.createdAt.timeIntervalSince1970),
                        .real(item.updatedAt.timeIntervalSince1970),
                        item.source?.bundleID.map(SQLiteValue.text) ?? .null,
                        item.source?.name.map(SQLiteValue.text) ?? .null,
                        item.image.map { SQLiteValue.text($0.fileName) } ?? .null,
                        item.image.map { SQLiteValue.text($0.type) } ?? .null,
                        item.image.map { SQLiteValue.integer(Int64($0.byteSize)) } ?? .null,
                        item.image.map { SQLiteValue.integer(Int64($0.pixelWidth)) } ?? .null,
                        item.image.map { SQLiteValue.integer(Int64($0.pixelHeight)) } ?? .null,
                        item.ocrText.map(SQLiteValue.text) ?? .null,
                        item.pinnedAt.map { SQLiteValue.real($0.timeIntervalSince1970) } ?? .null,
                        .integer(newByteSize),
                        filesJSON.map(SQLiteValue.text) ?? .null,
                    ]
                )

                try database.sqlite.run("DELETE FROM representations WHERE item_id = ?", [.text(item.id)])

                for (position, representation) in item.additionalRepresentations.enumerated() {
                    try database.sqlite.run(
                        "INSERT INTO representations (item_id, position, type, data) VALUES (?, ?, ?, ?)",
                        [
                            .text(item.id),
                            .integer(Int64(position)),
                            .text(representation.type),
                            .blob(representation.data),
                        ]
                    )
                }

                if let rowID = try database.sqlite.query(
                    "SELECT rowid FROM items WHERE id = ?",
                    [.text(item.id)]
                ).first?[0].int {
                    try upsertFTS(
                        rowID: rowID,
                        plainText: item.plainText,
                        ocrText: item.ocrText,
                        hasImage: item.image != nil,
                        files: item.files
                    )
                }

                try adjustUnpinnedByteSize(by: newUnpinnedBytes - oldUnpinnedBytes)
            }
        }
    }

    /// What a previous copy of the same thing recorded, by primary key.
    ///
    /// Only the fields that survive a re-copy, rather than the whole item:
    /// this runs on every copy, and rebuilding an entry here would pull its
    /// rich-text blobs and representations off disk for nothing.
    func existing(id: String) throws -> (createdAt: Date, source: ClipboardSource?, pinnedAt: Date?)? {
        try database.locked {
            let rows = try database.sqlite.query(
                "SELECT created_at, source_bundle, source_name, pinned_at FROM items WHERE id = ?",
                [.text(id)]
            )

            guard let row = rows.first else {
                return nil
            }

            let source: ClipboardSource? = (row[1].string == nil && row[2].string == nil)
                ? nil
                : ClipboardSource(bundleID: row[1].string, name: row[2].string)
            let pinnedAt = row[3].double.map(Date.init(timeIntervalSince1970:))

            return (Date(timeIntervalSince1970: row[0].double ?? 0), source, pinnedAt)
        }
    }

    @discardableResult
    func setPinned(_ pinned: Bool, id: String, at date: Date = Date()) throws -> Date? {
        try database.locked {
            try database.sqlite.transaction {
                guard let row = try database.sqlite.query(
                    "SELECT byte_size, pinned_at FROM items WHERE id = ?",
                    [.text(id)]
                ).first else {
                    return nil
                }

                let byteSize = row[0].int ?? 0
                let wasPinned = row[1] != .null
                let value: SQLiteValue = pinned ? .real(date.timeIntervalSince1970) : .null
                let updated = try database.sqlite.run(
                    "UPDATE items SET pinned_at = ? WHERE id = ?",
                    [value, .text(id)]
                )

                if updated > 0, wasPinned != pinned {
                    try adjustUnpinnedByteSize(by: pinned ? -byteSize : byteSize)
                }

                return pinned && updated > 0 ? date : nil
            }
        }
    }

    /// Stores what was read out of an entry's picture and refreshes its FTS entry.
    ///
    /// A plain column update: the entry's identity is a hash of what was
    /// copied, which this is not part of, so the row keeps its key.
    func setOCRText(_ text: String?, for id: String) throws {
        try database.locked {
            try database.sqlite.transaction {
                try database.sqlite.run(
                    "UPDATE items SET ocr_text = ? WHERE id = ?",
                    [text.map(SQLiteValue.text) ?? .null, .text(id)]
                )

                if let row = try database.sqlite.query(
                    "SELECT rowid, plain_text, image_file, files_json FROM items WHERE id = ?",
                    [.text(id)]
                ).first, let rowID = row[0].int, let plainText = row[1].string {
                    try upsertFTS(
                        rowID: rowID,
                        plainText: plainText,
                        ocrText: text,
                        hasImage: row[2].string != nil,
                        files: Self.decodeFilesJSON(row[3].string)
                    )
                }
            }
        }
    }

    /// Entries with a picture nothing has been read out of yet.
    func itemsAwaitingText(limit: Int) throws -> [(id: String, fileName: String)] {
        try database.locked {
            try database.sqlite.query(
                """
                SELECT id, image_file FROM items
                WHERE image_file IS NOT NULL AND ocr_text IS NULL
                ORDER BY updated_at DESC
                LIMIT ?
                """,
                [.integer(Int64(limit))]
            ).compactMap { row in
                guard let id = row[0].string, let fileName = row[1].string else {
                    return nil
                }

                return (id, fileName)
            }
        }
    }

    @discardableResult
    func remove(id: String) throws -> Bool {
        try database.locked {
            try database.sqlite.transaction {
                guard let row = try database.sqlite.query(
                    "SELECT rowid, byte_size, pinned_at FROM items WHERE id = ?",
                    [.text(id)]
                ).first, let rowID = row[0].int else {
                    return false
                }

                let removed = try database.sqlite.run("DELETE FROM items WHERE rowid = ?", [.integer(rowID)]) > 0
                if removed {
                    try database.sqlite.run("DELETE FROM items_fts WHERE rowid = ?", [.integer(rowID)])
                    if row[2] == .null {
                        try adjustUnpinnedByteSize(by: -(row[1].int ?? 0))
                    }
                }
                return removed
            }
        }
    }

    /// Hydrates a single full `ClipboardItem` (including `rtf`, `rtfd`, and
    /// `representations`) by primary key, used when pasting or copying.
    func item(id: String) throws -> ClipboardItem? {
        try database.locked {
            let rows = try database.sqlite.query(
                """
                SELECT id, plain_text, rtf, rtfd, created_at, updated_at,
                       source_bundle, source_name,
                       image_file, image_type, image_bytes, image_width, image_height,
                       ocr_text, pinned_at, files_json
                FROM items
                WHERE id = ?
                """,
                [.text(id)]
            )

            guard let row = rows.first else {
                return nil
            }

            return try fullItem(from: row)
        }
    }

    /// Pinned entries (newest pinned first), followed by up to `limit` newest
    /// unpinned entries. Pinned entries always load regardless of `limit`.
    func recentItems(limit: Int) throws -> [ClipboardItem] {
        try database.locked {
            let pinnedRows = try database.sqlite.query(
                """
                SELECT id, plain_text, rtf, rtfd, created_at, updated_at,
                       source_bundle, source_name,
                       image_file, image_type, image_bytes, image_width, image_height,
                       ocr_text, pinned_at, files_json
                FROM items
                WHERE pinned_at IS NOT NULL
                ORDER BY pinned_at DESC, id DESC
                """
            )

            let recentRows = try database.sqlite.query(
                """
                SELECT id, plain_text, rtf, rtfd, created_at, updated_at,
                       source_bundle, source_name,
                       image_file, image_type, image_bytes, image_width, image_height,
                       ocr_text, pinned_at, files_json
                FROM items
                WHERE pinned_at IS NULL
                ORDER BY updated_at DESC, id DESC
                LIMIT ?
                """,
                [.integer(Int64(limit))]
            )

            return try (pinnedRows + recentRows).compactMap(fullItem(from:))
        }
    }

    /// Lightweight, cursor-paginated query for the picker UI.
    ///
    /// - Empty query: all pinned + cursor-paged unpinned (`ORDER BY updated_at DESC, id DESC`).
    /// - Folded query `>= 3` chars: FTS5 trigram `MATCH` joined to `items`.
    /// - Folded query `1–2` chars: recency-ordered `LIKE` on `items_fts.body`.
    func search(
        query: String,
        cursor: ClipboardHistoryCursor?,
        limit: Int
    ) throws -> ClipboardHistoryPage {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = ClipboardItem.foldForSearch(trimmed)
        let fetchLimit = max(1, limit) + 1

        return try database.locked {
            let pinned: [ClipboardItem]
            let fetched: [ClipboardItem]

            if folded.isEmpty {
                pinned = cursor == nil ? try queryLightweightPinned() : []
                fetched = try queryLightweightUnpinned(cursor: cursor, limit: fetchLimit)
            } else if folded.count >= 3 {
                let ftsQuery = Self.ftsLiteralQuery(folded)
                pinned = cursor == nil ? try queryFTSSearchPinned(ftsQuery: ftsQuery) : []
                fetched = try queryFTSSearchUnpinned(ftsQuery: ftsQuery, cursor: cursor, limit: fetchLimit)
            } else {
                let likePattern = "%\(Self.escapeLike(folded))%"
                pinned = cursor == nil ? try queryLikeSearchPinned(pattern: likePattern) : []
                fetched = try queryLikeSearchUnpinned(pattern: likePattern, cursor: cursor, limit: fetchLimit)
            }

            let hasMore = fetched.count > limit
            let pageItems = hasMore ? Array(fetched.prefix(limit)) : fetched
            let nextCursor = hasMore
                ? pageItems.last.map { ClipboardHistoryCursor(updatedAt: $0.updatedAt, id: $0.id) }
                : nil

            return ClipboardHistoryPage(pinned: pinned, items: pageItems, nextCursor: nextCursor)
        }
    }

    func count() throws -> Int {
        try database.locked {
            Int(try database.sqlite.query("SELECT COUNT(*) FROM items").first?.first?.int ?? 0)
        }
    }

    /// Drops unpinned entries older than `maxAgeDays`, over `maxBytes`, or past
    /// `maxItems`. Pinned entries are never trimmed.
    ///
    /// Keeps the recency-index design rather than scanning or re-sorting the
    /// whole table on every copy: age and count look up cut-offs on
    /// `items_unpinned_recency`, size checks a running total in `meta` and
    /// drains oldest rows in small batches, and FTS entries are deleted
    /// directly by `rowid`.
    @discardableResult
    func trim(
        maxItems: Int?,
        maxAgeDays: Int? = nil,
        maxBytes: Int? = nil,
        now: Date = Date()
    ) throws -> Bool {
        try database.locked {
            try database.sqlite.transaction {
                var removedAny = false

                if let maxAgeDays, maxAgeDays > 0 {
                    let cutoff = now.timeIntervalSince1970 - Double(maxAgeDays) * 86_400
                    let expired = try database.sqlite.query(
                        """
                        SELECT rowid, byte_size FROM items
                        WHERE pinned_at IS NULL AND updated_at < ?
                        """,
                        [.real(cutoff)]
                    ).compactMap { row -> (rowID: Int64, byteSize: Int64)? in
                        guard let rowID = row[0].int else { return nil }
                        return (rowID, row[1].int ?? 0)
                    }

                    if try deleteUnpinnedRows(expired) {
                        removedAny = true
                    }
                }

                if let maxBytes, maxBytes > 0, try currentUnpinnedByteSize() > Int64(maxBytes) {
                    // Recompute the exact sum before draining so a stale `meta`
                    // counter (e.g. after a downgrade/upgrade or manual edit)
                    // can never wipe valid history.
                    let actualTotal = try recomputeUnpinnedByteSize()
                    var excess = actualTotal - Int64(maxBytes)

                    while excess > 0 {
                        let batch = try database.sqlite.query(
                            """
                            SELECT rowid, byte_size FROM items
                            WHERE pinned_at IS NULL
                            ORDER BY updated_at ASC, id ASC
                            LIMIT ?
                            """,
                            [.integer(Int64(Self.sizeTrimBatchLimit))]
                        ).compactMap { row -> (rowID: Int64, byteSize: Int64)? in
                            guard let rowID = row[0].int else { return nil }
                            return (rowID, row[1].int ?? 0)
                        }

                        guard !batch.isEmpty else {
                            break
                        }

                        var toDelete: [(rowID: Int64, byteSize: Int64)] = []
                        for row in batch {
                            guard excess > 0 else { break }
                            toDelete.append(row)
                            excess -= max(1, row.byteSize)
                        }

                        guard try deleteUnpinnedRows(toDelete) else {
                            break
                        }
                        removedAny = true
                    }
                }

                if let maxItems, maxItems > 0 {
                    let cutoff = try database.sqlite.query(
                        "SELECT updated_at, id FROM items WHERE pinned_at IS NULL ORDER BY updated_at DESC, id DESC LIMIT 1 OFFSET ?",
                        [.integer(Int64(maxItems))]
                    )

                    if let oldestTime = cutoff.first?[0].double, let oldestID = cutoff.first?[1].string {
                        let pastLimit = try database.sqlite.query(
                            """
                            SELECT rowid, byte_size FROM items
                            WHERE pinned_at IS NULL
                              AND (updated_at < ? OR (updated_at = ? AND id <= ?))
                            """,
                            [.real(oldestTime), .real(oldestTime), .text(oldestID)]
                        ).compactMap { row -> (rowID: Int64, byteSize: Int64)? in
                            guard let rowID = row[0].int else { return nil }
                            return (rowID, row[1].int ?? 0)
                        }

                        if try deleteUnpinnedRows(pastLimit) {
                            removedAny = true
                        }
                    }
                }

                return removedAny
            }
        }
    }

    private func deleteUnpinnedRows(_ rows: [(rowID: Int64, byteSize: Int64)]) throws -> Bool {
        guard !rows.isEmpty else {
            return false
        }

        var deletedBytes: Int64 = 0
        for row in rows {
            if try database.sqlite.run("DELETE FROM items WHERE rowid = ?", [.integer(row.rowID)]) > 0 {
                try database.sqlite.run("DELETE FROM items_fts WHERE rowid = ?", [.integer(row.rowID)])
                deletedBytes += row.byteSize
            }
        }

        try adjustUnpinnedByteSize(by: -deletedBytes)
        return true
    }

    private func currentUnpinnedByteSize() throws -> Int64 {
        if let raw = try database.sqlite.query(
            "SELECT value FROM meta WHERE key = ?",
            [.text(Self.unpinnedByteSizeMetaKey)]
        ).first?[0].string, let cached = Int64(raw) {
            return cached
        }

        return try recomputeUnpinnedByteSize()
    }

    private func recomputeUnpinnedByteSize() throws -> Int64 {
        let computed = try database.sqlite.query(
            "SELECT COALESCE(SUM(byte_size), 0) FROM items WHERE pinned_at IS NULL"
        ).first?.first?.int ?? 0
        try writeUnpinnedByteSize(computed)
        return computed
    }

    /// Updates the running unpinned byte total in `meta`. Must be called
    /// *after* mutating `items` inside the same transaction so a lazy
    /// initialization sees the post-mutation sum.
    private func adjustUnpinnedByteSize(by delta: Int64) throws {
        guard delta != 0 else {
            return
        }

        if let raw = try database.sqlite.query(
            "SELECT value FROM meta WHERE key = ?",
            [.text(Self.unpinnedByteSizeMetaKey)]
        ).first?[0].string, let current = Int64(raw) {
            try writeUnpinnedByteSize(max(0, current + delta))
        } else {
            _ = try recomputeUnpinnedByteSize()
        }
    }

    private func writeUnpinnedByteSize(_ total: Int64) throws {
        try database.sqlite.run(
            "INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            [.text(Self.unpinnedByteSizeMetaKey), .text(String(total))]
        )
    }

    /// Every image still spoken for, for the orphan sweep.
    func referencedAssets() throws -> [ClipboardAsset] {
        try database.locked {
            let rows = try database.sqlite.query(
                """
                SELECT image_file, image_type, image_bytes, image_width, image_height
                FROM items WHERE image_file IS NOT NULL
                """
            )

            return rows.compactMap { row in
                guard let fileName = row[0].string, let type = row[1].string else {
                    return nil
                }

                return ClipboardAsset(
                    fileName: fileName,
                    type: type,
                    byteSize: Int(row[2].int ?? 0),
                    pixelWidth: Int(row[3].int ?? 0),
                    pixelHeight: Int(row[4].int ?? 0)
                )
            }
        }
    }

    // MARK: - Private helpers

    private static let lightweightColumns = """
        i.id, i.plain_text, i.created_at, i.updated_at,
        i.source_bundle, i.source_name,
        i.image_file, i.image_type, i.image_bytes, i.image_width, i.image_height,
        i.ocr_text, i.pinned_at, i.files_json,
        (i.rtf IS NOT NULL OR i.rtfd IS NOT NULL)
    """

    private func queryLightweightPinned() throws -> [ClipboardItem] {
        let rows = try database.sqlite.query(
            """
            SELECT \(Self.lightweightColumns)
            FROM items i
            WHERE i.pinned_at IS NOT NULL
            ORDER BY i.pinned_at DESC, i.id DESC
            """
        )
        return rows.compactMap(lightweightItem(from:))
    }

    private func queryLightweightUnpinned(
        cursor: ClipboardHistoryCursor?,
        limit: Int
    ) throws -> [ClipboardItem] {
        let rows: [[SQLiteValue]]
        if let cursor {
            let ts = cursor.updatedAt.timeIntervalSince1970
            rows = try database.sqlite.query(
                """
                SELECT \(Self.lightweightColumns)
                FROM items i
                WHERE i.pinned_at IS NULL
                  AND (i.updated_at < ? OR (i.updated_at = ? AND i.id < ?))
                ORDER BY i.updated_at DESC, i.id DESC
                LIMIT ?
                """,
                [.real(ts), .real(ts), .text(cursor.id), .integer(Int64(limit))]
            )
        } else {
            rows = try database.sqlite.query(
                """
                SELECT \(Self.lightweightColumns)
                FROM items i
                WHERE i.pinned_at IS NULL
                ORDER BY i.updated_at DESC, i.id DESC
                LIMIT ?
                """,
                [.integer(Int64(limit))]
            )
        }
        return rows.compactMap(lightweightItem(from:))
    }

    private func queryFTSSearchPinned(ftsQuery: String) throws -> [ClipboardItem] {
        let rows = try database.sqlite.query(
            """
            SELECT \(Self.lightweightColumns)
            FROM items_fts f
            JOIN items i ON i.rowid = f.rowid
            WHERE f.body MATCH ? AND i.pinned_at IS NOT NULL
            ORDER BY i.pinned_at DESC, i.id DESC
            """,
            [.text(ftsQuery)]
        )
        return rows.compactMap(lightweightItem(from:))
    }

    private func queryFTSSearchUnpinned(
        ftsQuery: String,
        cursor: ClipboardHistoryCursor?,
        limit: Int
    ) throws -> [ClipboardItem] {
        let rows: [[SQLiteValue]]
        if let cursor {
            let ts = cursor.updatedAt.timeIntervalSince1970
            rows = try database.sqlite.query(
                """
                SELECT \(Self.lightweightColumns)
                FROM items_fts f
                JOIN items i ON i.rowid = f.rowid
                WHERE f.body MATCH ?
                  AND i.pinned_at IS NULL
                  AND (i.updated_at < ? OR (i.updated_at = ? AND i.id < ?))
                ORDER BY i.updated_at DESC, i.id DESC
                LIMIT ?
                """,
                [.text(ftsQuery), .real(ts), .real(ts), .text(cursor.id), .integer(Int64(limit))]
            )
        } else {
            rows = try database.sqlite.query(
                """
                SELECT \(Self.lightweightColumns)
                FROM items_fts f
                JOIN items i ON i.rowid = f.rowid
                WHERE f.body MATCH ? AND i.pinned_at IS NULL
                ORDER BY i.updated_at DESC, i.id DESC
                LIMIT ?
                """,
                [.text(ftsQuery), .integer(Int64(limit))]
            )
        }
        return rows.compactMap(lightweightItem(from:))
    }

    private func queryLikeSearchPinned(pattern: String) throws -> [ClipboardItem] {
        let rows = try database.sqlite.query(
            """
            SELECT \(Self.lightweightColumns)
            FROM items i
            CROSS JOIN items_fts f ON f.rowid = i.rowid
            WHERE i.pinned_at IS NOT NULL AND f.body LIKE ? ESCAPE '\\'
            ORDER BY i.pinned_at DESC, i.id DESC
            """,
            [.text(pattern)]
        )
        return rows.compactMap(lightweightItem(from:))
    }

    private func queryLikeSearchUnpinned(
        pattern: String,
        cursor: ClipboardHistoryCursor?,
        limit: Int
    ) throws -> [ClipboardItem] {
        let rows: [[SQLiteValue]]
        if let cursor {
            let ts = cursor.updatedAt.timeIntervalSince1970
            rows = try database.sqlite.query(
                """
                SELECT \(Self.lightweightColumns)
                FROM items i
                CROSS JOIN items_fts f ON f.rowid = i.rowid
                WHERE i.pinned_at IS NULL
                  AND (i.updated_at < ? OR (i.updated_at = ? AND i.id < ?))
                  AND f.body LIKE ? ESCAPE '\\'
                ORDER BY i.updated_at DESC, i.id DESC
                LIMIT ?
                """,
                [.real(ts), .real(ts), .text(cursor.id), .text(pattern), .integer(Int64(limit))]
            )
        } else {
            rows = try database.sqlite.query(
                """
                SELECT \(Self.lightweightColumns)
                FROM items i
                CROSS JOIN items_fts f ON f.rowid = i.rowid
                WHERE i.pinned_at IS NULL
                  AND f.body LIKE ? ESCAPE '\\'
                ORDER BY i.updated_at DESC, i.id DESC
                LIMIT ?
                """,
                [.text(pattern), .integer(Int64(limit))]
            )
        }
        return rows.compactMap(lightweightItem(from:))
    }

    private func upsertFTS(
        rowID: Int64,
        plainText: String,
        ocrText: String?,
        hasImage: Bool,
        files: [ClipboardFileReference]
    ) throws {
        let body = ClipboardItem.makeFoldedSearchBody(
            plainText: plainText,
            ocrText: ocrText,
            hasImage: hasImage,
            files: files
        )
        try database.sqlite.run("DELETE FROM items_fts WHERE rowid = ?", [.integer(rowID)])
        try database.sqlite.run(
            "INSERT INTO items_fts (rowid, body) VALUES (?, ?)",
            [.integer(rowID), .text(body)]
        )
    }

    private static func ftsLiteralQuery(_ folded: String) -> String {
        let escaped = folded.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }

    private static func escapeLike(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private func lightweightItem(from row: [SQLiteValue]) -> ClipboardItem? {
        guard let id = row[0].string, let plainText = row[1].string else {
            return nil
        }

        let source: ClipboardSource? = (row[4].string == nil && row[5].string == nil)
            ? nil
            : ClipboardSource(bundleID: row[4].string, name: row[5].string)

        let image: ClipboardAsset? = row[6].string.map { fileName in
            ClipboardAsset(
                fileName: fileName,
                type: row[7].string ?? "",
                byteSize: Int(row[8].int ?? 0),
                pixelWidth: Int(row[9].int ?? 0),
                pixelHeight: Int(row[10].int ?? 0)
            )
        }

        let files = Self.decodeFilesJSON(row[13].string)
        let isRichText = (row[14].int ?? 0) != 0

        return ClipboardItem(
            storedID: id,
            plainText: plainText,
            createdAt: Date(timeIntervalSince1970: row[2].double ?? 0),
            updatedAt: Date(timeIntervalSince1970: row[3].double ?? 0),
            source: source,
            image: image,
            files: files,
            ocrText: row[11].string,
            pinnedAt: row[12].double.map(Date.init(timeIntervalSince1970:)),
            isRichText: isRichText
        )
    }

    private func fullItem(from row: [SQLiteValue]) throws -> ClipboardItem? {
        guard let id = row[0].string, let plainText = row[1].string else {
            return nil
        }

        let representations = try database.sqlite.query(
            "SELECT type, data FROM representations WHERE item_id = ? ORDER BY position",
            [.text(id)]
        ).compactMap { representation -> ClipboardRepresentation? in
            guard let type = representation[0].string, let data = representation[1].data else {
                return nil
            }

            return ClipboardRepresentation(type: type, data: data)
        }

        let files = row.count > 15 ? Self.decodeFilesJSON(row[15].string) : []

        let source: ClipboardSource? = (row[6].string == nil && row[7].string == nil)
            ? nil
            : ClipboardSource(bundleID: row[6].string, name: row[7].string)

        let image: ClipboardAsset? = row[8].string.map { fileName in
            ClipboardAsset(
                fileName: fileName,
                type: row[9].string ?? "",
                byteSize: Int(row[10].int ?? 0),
                pixelWidth: Int(row[11].int ?? 0),
                pixelHeight: Int(row[12].int ?? 0)
            )
        }

        // The id is the hash of exactly these fields, so rebuilding the item
        // rebuilds the same id; the column is what rows are keyed and
        // deduplicated by.
        return ClipboardItem(
            plainText: plainText,
            rtfData: row[2].data,
            rtfdData: row[3].data,
            additionalRepresentations: representations,
            createdAt: Date(timeIntervalSince1970: row[4].double ?? 0),
            updatedAt: Date(timeIntervalSince1970: row[5].double ?? 0),
            source: source,
            image: image,
            files: files,
            ocrText: row.count > 13 ? row[13].string : nil,
            pinnedAt: row.count > 14 ? row[14].double.map(Date.init(timeIntervalSince1970:)) : nil
        )
    }
}
