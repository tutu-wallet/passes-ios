import Foundation
import GRDB
import Testing

@testable import PassesStorage

/// With secure_delete on, the rollback journal holds copies of deleted content, so it must persist
/// under the database's protection and backup exclusion instead of being created anew per write.
@Suite("Rollback journal")
struct RollbackJournalTests {

    private func withTempDatabase(_ body: (URL) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("walt_passes_journal_\(UUID().uuidString).db")
        defer {
            for file in GrdbDatabaseFactory.protectedFileURLs(for: url) {
                try? FileManager.default.removeItem(at: file)
            }
        }
        try await body(url)
    }

    private func journal(of url: URL) -> URL { GrdbDatabaseFactory.journalURL(for: url) }

    private func fileNumber(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.systemFileNumber] as? Int)
    }

    private func size(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.size] as? Int)
    }

    private func excluded(_ url: URL) throws -> Bool {
        try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    }

    private func insertRows(_ db: Database, count: Int) throws {
        for id in 1...count {
            try db.execute(
                sql: """
                    INSERT INTO documents (id, display_label, pdf_bytes, byte_count, page_count, imported_at_epoch_ms)
                    VALUES (?, 'd', zeroblob(1000), 1, 1, 0)
                    """, arguments: [id])
        }
    }

    @Test func journalExistsEmptyAndExcludedAfterOpen() async throws {
        try await withTempDatabase { url in
            try GrdbDatabaseFactory.open(at: url).close()
            #expect(try size(journal(of: url)) == 0)
            #expect(try excluded(journal(of: url)))
        }
    }

    @Test func journalIsTheSameFileAcrossTransactionsAndReopen() async throws {
        try await withTempDatabase { url in
            var queue = try GrdbDatabaseFactory.open(at: url)
            let number = try fileNumber(journal(of: url))
            for round in 0..<3 {
                try await queue.write { db in
                    try db.execute(sql: "DELETE FROM documents")
                    try insertRows(db, count: 50)
                }
                #expect(try fileNumber(journal(of: url)) == number, "round \(round)")
                #expect(try size(journal(of: url)) == 0)
                #expect(try excluded(journal(of: url)))
            }
            try queue.close()
            queue = try GrdbDatabaseFactory.open(at: url)
            #expect(try fileNumber(journal(of: url)) == number)
            #expect(try excluded(journal(of: url)))
            try queue.close()
        }
    }

    @Test func journalMissingFromAnExistingDatabaseIsCreatedAgain() async throws {
        try await withTempDatabase { url in
            try GrdbDatabaseFactory.open(at: url).close()
            try FileManager.default.removeItem(at: journal(of: url))
            try GrdbDatabaseFactory.open(at: url).close()
            #expect(try size(journal(of: url)) == 0)
            #expect(try excluded(journal(of: url)))
        }
    }

    /// Migration transactions write to these files, so protection cannot wait until the migration is done.
    @Test func filesAreProtectedBeforeTheMigrationRuns() async throws {
        try await withTempDatabase { url in
            let queue = try GrdbDatabaseFactory.open(at: url)
            try await queue.write { try GrdbDatabaseFactory.writeVersion($0, Schema.version + 1) }
            try queue.close()
            for file in [url, GrdbDatabaseFactory.journalURL(for: url)] {
                var target = file
                var values = URLResourceValues()
                values.isExcludedFromBackup = false
                try target.setResourceValues(values)
            }
            #expect(throws: DatabaseOpenError.self) { try GrdbDatabaseFactory.open(at: url) }
            #expect(try excluded(url))
            #expect(try excluded(GrdbDatabaseFactory.journalURL(for: url)))
        }
    }

    /// A writer killed mid-transaction leaves a journal with content; the open must replay it, not replace it.
    @Test(arguments: [false, true])
    func hotJournalFromAKilledWriterIsReplayed(alsoNeedsMigration: Bool) async throws {
        try await withTempDatabase { url in
            let queue = try GrdbDatabaseFactory.open(at: url)
            try await queue.write { db in
                for id in 1...50 {
                    try db.execute(
                        sql: """
                            INSERT INTO documents (id, display_label, pdf_bytes, byte_count, page_count, imported_at_epoch_ms)
                            VALUES (?, 'd', randomblob(20000), 20000, 1, 0)
                            """, arguments: [id])
                }
                if alsoNeedsMigration {
                    try db.execute(sql: "DROP TABLE pass_archives")
                    try db.execute(
                        sql: "DELETE FROM schema_meta WHERE key = ?", arguments: [Schema.MetaKeys.freePagesWiped])
                    try GrdbDatabaseFactory.writeVersion(db, 8)
                }
            }
            let before = try Data(contentsOf: url)
            let crashed = url.deletingLastPathComponent()
                .appendingPathComponent("walt_passes_crashed_\(UUID().uuidString).db")
            defer {
                for file in GrdbDatabaseFactory.protectedFileURLs(for: crashed) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            // A small cache that spills, set before the transaction, makes SQLite finalise the journal.
            try await queue.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA cache_size = 2")
                try db.execute(sql: "PRAGMA cache_spill = 1")
                try db.execute(sql: "BEGIN")
                try db.execute(sql: "DELETE FROM documents")
                // The image a killed process leaves: database and journal mid-transaction, no locks held.
                try FileManager.default.copyItem(at: url, to: crashed)
                try FileManager.default.copyItem(at: journal(of: url), to: journal(of: crashed))
                try db.execute(sql: "ROLLBACK")
            }
            try queue.close()
            let magic = Data([0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7])
            #expect(try Data(contentsOf: journal(of: crashed)).prefix(8) == magic, "a finalised, hot journal")
            #expect(try Data(contentsOf: crashed) != before, "the database file must need the replay")

            let reopened = try GrdbDatabaseFactory.open(at: crashed)
            #expect(try await reopened.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM documents") } == 50)
            #expect(try await reopened.read { try String.fetchOne($0, sql: "PRAGMA integrity_check") } == "ok")
            #expect(try await reopened.read { try GrdbDatabaseFactory.readVersion($0) } == Schema.version)
            #expect(try size(journal(of: crashed)) == 0)
            #expect(try excluded(journal(of: crashed)))
        }
    }
}
