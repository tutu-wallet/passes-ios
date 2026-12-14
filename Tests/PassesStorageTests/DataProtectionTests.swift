import Foundation
import GRDB
import Testing

@testable import PassesStorage

/// The at-rest protection `GrdbDatabaseFactory` applies, as `DataProtectionAssertion` reports it.
/// File protection is iOS-only and vacuously satisfied on macOS; backup exclusion is checked everywhere.
@Suite("DataProtection")
struct DataProtectionTests {

    private func withTempDatabase<R>(_ body: (URL) throws -> R) rethrows -> R {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("walt_protect_\(UUID().uuidString).db")
        defer {
            for url in GrdbDatabaseFactory.protectedFileURLs(for: url) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        return try body(url)
    }

    @Test func openedDatabaseIsExcludedFromBackup() throws {
        try withTempDatabase { url in
            _ = try GrdbDatabaseFactory.open(at: url)
            let report = DataProtectionAssertion.assert(databaseURL: url)
            // The main DB file exists and must be backup-excluded.
            let main = report.states.first { $0.fileName == url.lastPathComponent }
            #expect(main?.exists == true)
            #expect(main?.excludedFromBackup == true)
            #expect(report.allExistingExcludedFromBackup)
            #expect(report.holds)
        }
    }

    @Test func journalExistsAfterOpenAndIsProtected() throws {
        try withTempDatabase { url in
            _ = try GrdbDatabaseFactory.open(at: url)
            let report = DataProtectionAssertion.assert(databaseURL: url)
            let journal = report.states.first { $0.fileName.hasSuffix("-journal") }
            #expect(journal?.exists == true)
            #expect(journal?.excludedFromBackup == true)
        }
    }

    @Test func databaseAndJournalAreProtectedBeforeTheConnectionOpens() throws {
        try withTempDatabase { url in
            try GrdbDatabaseFactory.prepareFiles(at: url)
            let report = DataProtectionAssertion.assert(databaseURL: url)
            for state in report.states
            where state.fileName == url.lastPathComponent || state.fileName.hasSuffix("-journal") {
                #expect(state.exists)
                #expect(state.excludedFromBackup)
            }
        }
    }

    @Test func protectedFileURLsCoverDbAndSidecars() {
        withTempDatabase { url in
            let names = GrdbDatabaseFactory.protectedFileURLs(for: url).map(\.lastPathComponent)
            let base = url.lastPathComponent
            #expect(names == [base, base + "-wal", base + "-shm", base + "-journal"])
        }
    }

    @Test func assertionReportsAbsentSidecarsAsNonblocking() throws {
        try withTempDatabase { url in
            _ = try GrdbDatabaseFactory.open(at: url)
            let report = DataProtectionAssertion.assert(databaseURL: url)
            // The database is not in WAL mode, so no -wal sidecar exists; absent files are vacuously fine.
            let wal = report.states.first { $0.fileName.hasSuffix("-wal") }
            #expect(wal?.exists == false)
            #expect(report.holds)
        }
    }

    @Test func assertionFlagsAFileThatIsNotExcluded() throws {
        try withTempDatabase { url in
            // Create a bare file WITHOUT excluding it; the assertion must report holds == false.
            try Data([0x00]).write(to: url)
            let report = DataProtectionAssertion.assert(databaseURL: url)
            #expect(report.allExistingExcludedFromBackup == false)
            #expect(report.holds == false)
        }
    }
}
