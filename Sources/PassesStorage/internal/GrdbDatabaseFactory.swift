import Darwin
import Foundation
import GRDB

/// Opens the passes database and migrates it to `Schema.version`. Encryption at rest is iOS Data
/// Protection on the files; there is no SQLCipher key.
enum GrdbDatabaseFactory {
    /// Opens (creating if absent) the database at `url`, migrates it, protects its files and wipes
    /// old free pages once. Throws `DatabaseOpenError` for a downgrade or a missing migration step.
    static func open(at url: URL) throws -> DatabaseQueue {
        try prepareFiles(at: url)
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA secure_delete = ON")
            // TRUNCATE keeps the journal file, which holds old content while secure_delete zeroes it.
            try db.execute(sql: "PRAGMA journal_mode = TRUNCATE")
        }
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        // Setting the mode recovers a hot journal, which deletes it; make and protect it again.
        try prepareFiles(at: url)
        try migrate(queue)
        wipeFreePagesOnce(queue)
        return queue
    }

    /// Both files exist and are protected before SQLite connects: it takes the journal's class from
    /// the database file's, and creates a missing file at the default class.
    static func prepareFiles(at url: URL) throws {
        try createIfAbsent(url)
        try createIfAbsent(journalURL(for: url))
        do {
            try applyDataProtection(at: url)
        } catch {
            throw DatabaseError(resultCode: isDiskFull(error) ? .SQLITE_FULL : .SQLITE_CANTOPEN)
        }
    }

    private static func isDiskFull(_ error: any Error) -> Bool {
        let cocoa = error as NSError
        return cocoa.code == CocoaError.fileWriteOutOfSpace.rawValue
            || (cocoa.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(ENOSPC)
    }

    /// Creates `url` empty if absent; never touches an existing file, which may hold a hot journal.
    private static func createIfAbsent(_ url: URL) throws {
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        if descriptor >= 0 {
            Darwin.close(descriptor)
        } else if errno != EEXIST {
            // The code the mapper turns into the same typed failure SQLite's own open would give.
            throw DatabaseError(resultCode: errno == ENOSPC ? .SQLITE_FULL : .SQLITE_CANTOPEN)
        }
    }

    private static let journalSuffix = "-journal"

    static func journalURL(for dbURL: URL) -> URL {
        dbURL.deletingLastPathComponent().appendingPathComponent(dbURL.lastPathComponent + journalSuffix)
    }

    /// The DB file plus every sidecar SQLite may create alongside it. Both the protection
    /// step and the `DataProtectionAssertion` iterate this list, so they cannot drift.
    static func protectedFileURLs(for dbURL: URL) -> [URL] {
        ["", "-wal", "-shm", journalSuffix].map { suffix in
            dbURL.deletingLastPathComponent()
                .appendingPathComponent(dbURL.lastPathComponent + suffix)
        }
    }

    // MARK: - Migration

    static func migrate(_ queue: DatabaseQueue) throws {
        try queue.write { db in
            guard let onDisk = try readVersion(db) else {
                // Fresh database: run the full DDL and stamp the current version.
                for statement in Schema.ddl {
                    try db.execute(sql: statement)
                }
                try writeVersion(db, Schema.version)
                try writeMeta(db, Schema.MetaKeys.freePagesWiped, "1")
                return
            }

            if onDisk > Schema.version {
                throw DatabaseOpenError.unsupported(onDiskSchemaVersion: onDisk)
            }

            var version = onDisk
            while version < Schema.version {
                guard let statements = Schema.migrations[version] else {
                    throw DatabaseOpenError.missingMigration(fromVersion: version)
                }
                for statement in statements {
                    try db.execute(sql: statement)
                }
                version += 1
                try writeVersion(db, version)
            }
        }
    }

    // MARK: - schema_meta version row

    /// Returns the on-disk schema version, or `nil` if the `schema_meta` table or its
    /// version row is absent (i.e. a fresh database).
    static func readVersion(_ db: Database) throws -> Int? {
        guard try db.tableExists(Schema.Tables.schemaMeta) else { return nil }
        let row = try Row.fetchOne(
            db,
            sql: "SELECT value FROM \(Schema.Tables.schemaMeta) WHERE key = ?",
            arguments: [Schema.MetaKeys.schemaVersion]
        )
        guard let data: Data = row?["value"] else { return nil }
        guard let text = String(bytes: data, encoding: .utf8) else { return nil }
        return Int(text)
    }

    static func writeMeta(_ db: Database, _ key: String, _ value: String) throws {
        try db.execute(
            sql: """
                INSERT INTO \(Schema.Tables.schemaMeta) (key, value) VALUES (?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """,
            arguments: [key, Data(value.utf8)]
        )
    }

    // MARK: - One-time free-page wipe

    /// Overwrites the free pages of a file written before deletes were wiped, once. Best effort: a
    /// failure (a damaged free list) rolls back, leaves the key unset and is retried at the next open.
    static func wipeFreePagesOnce(_ queue: DatabaseQueue) {
        try? queue.write { db in try wipeFreePages(db) }
    }

    static func wipeFreePages(_ db: Database) throws {
        let recorded = try Int.fetchOne(
            db, sql: "SELECT COUNT(*) FROM \(Schema.Tables.schemaMeta) WHERE key = ?",
            arguments: [Schema.MetaKeys.freePagesWiped])
        if recorded == 1 { return }
        let pages = try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0
        let size = try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 4096
        if pages > 0 {
            // A row nearly a page long takes a page of its own; the table's root takes one free page,
            // so one row per free page leaves none unwritten. Dropping it zeroes its pages (secure_delete).
            try db.execute(sql: "CREATE TABLE wipe_free_pages (zeros BLOB NOT NULL)")
            try db.execute(
                sql: """
                    WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
                    INSERT INTO wipe_free_pages (zeros) SELECT zeroblob(?) FROM n
                    """,
                arguments: [pages, size - 64])
            try db.execute(sql: "DROP TABLE wipe_free_pages")
        }
        try writeMeta(db, Schema.MetaKeys.freePagesWiped, "1")
    }

    /// The version is stored as the decimal string in the `value` BLOB column. iOS passes
    /// databases never cross to Android, so byte-for-byte parity with Android's encoding is
    /// unnecessary; a decimal string keeps the row human-readable when inspecting the DB.
    static func writeVersion(_ db: Database, _ version: Int) throws {
        try writeMeta(db, Schema.MetaKeys.schemaVersion, String(version))
    }

    // MARK: - Data Protection

    /// Excludes the database and every existing sidecar from backup and, on iOS, protects them with
    /// `FileProtectionType.complete`. There is no app-managed key.
    static func applyDataProtection(at dbURL: URL) throws {
        let fileManager = FileManager.default
        for fileURL in protectedFileURLs(for: dbURL) where fileManager.fileExists(atPath: fileURL.path) {
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            #if os(iOS)
            try fileManager.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: fileURL.path
            )
            #endif
        }
    }
}

/// Failure modes raised while bringing the database to the current schema version. Mapped
/// to `StorageError` (`.unsupported` / `.unknown(.databaseCorrupt)`) by the repository.
enum DatabaseOpenError: Error, Equatable {
    /// The on-disk schema version is newer than this build understands (a downgrade).
    case unsupported(onDiskSchemaVersion: Int)
    /// An intermediate version has no registered migration — a schema-definition bug.
    case missingMigration(fromVersion: Int)
}
