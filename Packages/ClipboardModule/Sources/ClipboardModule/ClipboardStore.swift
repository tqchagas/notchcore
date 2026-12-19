import Darwin
import Foundation
import SQLite3

public enum ClipboardItemKind: String, Codable, Sendable {
    case text
    case image
}

public struct ClipboardEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: ClipboardItemKind
    public var plainText: String
    public var pageTitle: String?
    public var ocrText: String?
    public var imagePath: String?
    public var isPinned: Bool
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        kind: ClipboardItemKind,
        plainText: String,
        pageTitle: String? = nil,
        ocrText: String? = nil,
        imagePath: String? = nil,
        isPinned: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.plainText = plainText
        self.pageTitle = pageTitle
        self.ocrText = ocrText
        self.imagePath = imagePath
        self.isPinned = isPinned
        self.createdAt = createdAt
    }
}

public actor ClipboardStore {
    private let dbURL: URL
    private nonisolated(unsafe) var db: OpaquePointer?

    public init(dbURL: URL) {
        self.dbURL = dbURL
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public func open() throws {
        guard db == nil else { return }
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sqlite3_open(dbURL.path, &handle) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw NSError(domain: "ClipboardStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to open SQLite DB"])
        }
        chmod(dbURL.path, 0o600)
        self.db = handle
        try execute("""
        CREATE TABLE IF NOT EXISTS items (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            plain_text TEXT NOT NULL,
            page_title TEXT,
            ocr_text TEXT,
            image_path TEXT,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );
        CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
            id UNINDEXED,
            plain_text,
            page_title,
            ocr_text
        );
        """)
    }

    public func close() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    public func insert(_ entry: ClipboardEntry, maxUnpinned: Int = 200) throws {
        guard let db else { return }
        let sql = """
        INSERT OR REPLACE INTO items (id, kind, plain_text, page_title, ocr_text, image_path, is_pinned, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, entry.id)
        bindText(stmt, index: 2, entry.kind.rawValue)
        bindText(stmt, index: 3, entry.plainText)
        bindOptionalText(stmt, index: 4, entry.pageTitle)
        bindOptionalText(stmt, index: 5, entry.ocrText)
        bindOptionalText(stmt, index: 6, entry.imagePath)
        sqlite3_bind_int(stmt, 7, entry.isPinned ? 1 : 0)
        sqlite3_bind_double(stmt, 8, entry.createdAt.timeIntervalSince1970)
        sqlite3_step(stmt)

        try upsertFTS(entry)
        try pruneUnpinned(keeping: maxUnpinned)
    }

    public func updatePageTitle(_ title: String, for id: String) throws {
        guard let db else { return }
        let sql = "UPDATE items SET page_title = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, title)
        bindText(stmt, index: 2, id)
        sqlite3_step(stmt)

        if let entry = fetchByID(id) {
            try upsertFTS(entry)
        }
    }

    public func updateOCRText(_ text: String, for id: String) throws {
        guard let db else { return }
        let sql = "UPDATE items SET ocr_text = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, text)
        bindText(stmt, index: 2, id)
        sqlite3_step(stmt)

        if let entry = fetchByID(id) {
            try upsertFTS(entry)
        }
    }

    public func setPinned(_ pinned: Bool, for id: String) throws {
        guard let db else { return }
        let sql = "UPDATE items SET is_pinned = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, pinned ? 1 : 0)
        bindText(stmt, index: 2, id)
        sqlite3_step(stmt)
    }

    public func clearUnpinned() throws {
        guard let db else { return }
        var orphanPaths: [String] = []
        let sel = "SELECT image_path FROM items WHERE is_pinned = 0 AND image_path IS NOT NULL;"
        var selStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sel, -1, &selStmt, nil) == SQLITE_OK, let selStmt {
            while sqlite3_step(selStmt) == SQLITE_ROW {
                if let p = columnText(selStmt, 0), !p.isEmpty {
                    orphanPaths.append(p)
                }
            }
            sqlite3_finalize(selStmt)
        }

        try execute("""
        BEGIN IMMEDIATE;
        DELETE FROM items_fts WHERE id IN (SELECT id FROM items WHERE is_pinned = 0);
        DELETE FROM items WHERE is_pinned = 0;
        COMMIT;
        """)

        for path in orphanPaths {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    public func search(query: String, limit: Int = 100) -> [ClipboardEntry] {
        guard let db else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let sql = """
            SELECT id, kind, plain_text, page_title, ocr_text, image_path, is_pinned, created_at
            FROM items
            ORDER BY is_pinned DESC, created_at DESC
            LIMIT ?;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))
            return readRows(stmt)
        }

        let escaped = trimmed.replacingOccurrences(of: "\"", with: "\"\"")
        let matchQuery = "\"\(escaped)\"*"
        let sql = """
        SELECT i.id, i.kind, i.plain_text, i.page_title, i.ocr_text, i.image_path, i.is_pinned, i.created_at
        FROM items i
        JOIN items_fts f ON i.id = f.id
        WHERE items_fts MATCH ?
        ORDER BY i.is_pinned DESC, i.created_at DESC
        LIMIT ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, matchQuery)
        sqlite3_bind_int(stmt, 2, Int32(limit))
        return readRows(stmt)
    }

    private func pruneUnpinned(keeping limit: Int) throws {
        guard let db else { return }
        let safeLimit = Int32(max(0, limit))

        var orphanPaths: [String] = []
        let selectPathsSQL = """
        SELECT image_path FROM items
        WHERE image_path IS NOT NULL AND id IN (
            SELECT id FROM items WHERE is_pinned = 0 ORDER BY created_at DESC LIMIT -1 OFFSET ?
        );
        """
        var selStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, selectPathsSQL, -1, &selStmt, nil) == SQLITE_OK, let selStmt {
            sqlite3_bind_int(selStmt, 1, safeLimit)
            while sqlite3_step(selStmt) == SQLITE_ROW {
                if let p = columnText(selStmt, 0), !p.isEmpty {
                    orphanPaths.append(p)
                }
            }
            sqlite3_finalize(selStmt)
        }

        try execute("BEGIN IMMEDIATE;")
        do {
            let deleteFTSSQL = """
            DELETE FROM items_fts WHERE id IN (
                SELECT id FROM items WHERE is_pinned = 0 ORDER BY created_at DESC LIMIT -1 OFFSET ?
            );
            """
            var ftsStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, deleteFTSSQL, -1, &ftsStmt, nil) == SQLITE_OK, let ftsStmt {
                sqlite3_bind_int(ftsStmt, 1, safeLimit)
                sqlite3_step(ftsStmt)
                sqlite3_finalize(ftsStmt)
            }

            let deleteItemsSQL = """
            DELETE FROM items WHERE id IN (
                SELECT id FROM items WHERE is_pinned = 0 ORDER BY created_at DESC LIMIT -1 OFFSET ?
            );
            """
            var itemsStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, deleteItemsSQL, -1, &itemsStmt, nil) == SQLITE_OK, let itemsStmt {
                sqlite3_bind_int(itemsStmt, 1, safeLimit)
                sqlite3_step(itemsStmt)
                sqlite3_finalize(itemsStmt)
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }

        for path in orphanPaths {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    private func upsertFTS(_ entry: ClipboardEntry) throws {
        guard let db else { return }
        let del = "DELETE FROM items_fts WHERE id = ?;"
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, del, -1, &delStmt, nil) == SQLITE_OK, let delStmt {
            bindText(delStmt, index: 1, entry.id)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }

        let ins = "INSERT INTO items_fts (id, plain_text, page_title, ocr_text) VALUES (?, ?, ?, ?);"
        var insStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, ins, -1, &insStmt, nil) == SQLITE_OK, let insStmt {
            bindText(insStmt, index: 1, entry.id)
            bindText(insStmt, index: 2, entry.plainText)
            bindOptionalText(insStmt, index: 3, entry.pageTitle)
            bindOptionalText(insStmt, index: 4, entry.ocrText)
            sqlite3_step(insStmt)
            sqlite3_finalize(insStmt)
        }
    }

    private func fetchByID(_ id: String) -> ClipboardEntry? {
        guard let db else { return nil }
        let sql = "SELECT id, kind, plain_text, page_title, ocr_text, image_path, is_pinned, created_at FROM items WHERE id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, id)
        return readRows(stmt).first
    }

    private func readRows(_ stmt: OpaquePointer) -> [ClipboardEntry] {
        var rows: [ClipboardEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnText(stmt, 0) ?? ""
            let kindRaw = columnText(stmt, 1) ?? "text"
            let plain = columnText(stmt, 2) ?? ""
            let title = columnText(stmt, 3)
            let ocr = columnText(stmt, 4)
            let imgPath = columnText(stmt, 5)
            let pinned = sqlite3_column_int(stmt, 6) == 1
            let ts = sqlite3_column_double(stmt, 7)
            rows.append(ClipboardEntry(
                id: id,
                kind: ClipboardItemKind(rawValue: kindRaw) ?? .text,
                plainText: plain,
                pageTitle: title,
                ocrText: ocr,
                imagePath: imgPath,
                isPinned: pinned,
                createdAt: Date(timeIntervalSince1970: ts)
            ))
        }
        return rows
    }

    private func execute(_ sql: String) throws {
        guard let db else { return }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error"
            sqlite3_free(errMsg)
            throw NSError(domain: "ClipboardStore", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, _ value: String?) {
        if let value {
            bindText(stmt, index: index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }
}
