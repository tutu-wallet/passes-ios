import Foundation
import GRDB
@_spi(Testing) import PassesCore
import Testing

@testable import PassesStorage

/// The original `.pkpass` bytes kept beside a pass: stored exactly, swapped on replace, gone on delete.
@Suite("Pass archives")
final class PassArchiveTests {

    private let archive = Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    private var databaseURLs: [URL] = []

    deinit {
        for url in databaseURLs {
            for file in GrdbDatabaseFactory.protectedFileURLs(for: url) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func makeQueue() throws -> DatabaseQueue {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("walt_passes_archive_\(UUID().uuidString).db")
        databaseURLs.append(url)
        return try GrdbDatabaseFactory.open(at: url)
    }

    private func parsed(_ archive: Data, serial: String = "SN-1") -> ParsedPass {
        ParsedPass(pass: samplePass(serial: serial), signatureStatus: .unsigned, archiveBytes: archive)
    }

    private func samplePass(serial: String) -> Pass {
        Pass(
            type: .generic, serialNumber: serial, description: "Desc", organizationName: "Org",
            colors: PassColors(), frontFields: PassFields(), backFields: [],
            images: [.icon: ImageBytes(bytes: Data([1, 2, 3]))],
            locales: [PassLocale("en"): LocalizedStrings(entries: ["k": "Key"])])
    }

    private func archiveRows(_ queue: DatabaseQueue) throws -> Int {
        try queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM pass_archives") ?? -1 }
    }

    @Test func archiveRoundTripsByteExact() async throws {
        let repo = try GrdbPassRepository(dbQueue: makeQueue())
        let id = try #require(await repo.upsert(parsed(archive)).value)
        #expect(await repo.loadArchiveBytes(id: id) == .success(value: archive))
    }

    @Test func replacingAPassSwapsItsArchive() async throws {
        let queue = try makeQueue()
        let repo = try GrdbPassRepository(dbQueue: queue)
        let first = try #require(await repo.upsert(parsed(archive)).value)
        let newer = Data("newer".utf8)
        let second = try #require(await repo.upsert(parsed(newer)).value)
        #expect(first == second)
        #expect(await repo.loadArchiveBytes(id: first) == .success(value: newer))
        #expect(try archiveRows(queue) == 1)
    }

    @Test func deletingAPassDeletesItsArchiveAndNoOther() async throws {
        let queue = try makeQueue()
        let repo = try GrdbPassRepository(dbQueue: queue)
        let gone = try #require(await repo.upsert(parsed(archive, serial: "A")).value)
        let kept = try #require(await repo.upsert(parsed(archive, serial: "B")).value)
        _ = await repo.delete(id: gone)
        #expect(try archiveRows(queue) == 1)
        #expect(await repo.loadArchiveBytes(id: kept) == .success(value: archive))
    }

    @Test func unknownIdIsIntegrityViolation() async throws {
        let repo = try GrdbPassRepository(dbQueue: makeQueue())
        let missing = PassRecordId(404)
        #expect(
            await repo.loadArchiveBytes(id: missing)
                == .failure(error: .integrityViolation(recordId: .pass(missing))))
    }

    @Test func loadAfterCloseIsDatabaseLocked() async throws {
        let repo = try GrdbPassRepository(dbQueue: makeQueue())
        let id = try #require(await repo.upsert(parsed(archive)).value)
        repo.close()
        #expect(await repo.loadArchiveBytes(id: id) == .failure(error: .databaseLocked))
    }

    @Test func emptyAndOversizedArchivesAreRefusedAndWriteNothing() async throws {
        let queue = try makeQueue()
        let repo = try GrdbPassRepository(dbQueue: queue)
        let atCap = Data(count: Int(PassArchiveBounds.maxBytes))
        #expect(
            await repo.upsert(parsed(Data())) == .failure(error: .passRejected(kind: .archiveEmpty)))
        #expect(
            await repo.upsert(parsed(atCap + Data([0])))
                == .failure(error: .passRejected(kind: .archiveOversized)))
        #expect(await repo.passes.isEmpty)
        #expect(try archiveRows(queue) == 0)
        #expect(await repo.upsert(parsed(atCap)).value != nil)
    }

    @Test func archiveCapIsTheParserDefault() {
        #expect(PassArchiveBounds.maxBytes == ParserConfig.defaultMaxArchiveBytes)
    }

    /// Archives can be megabytes, so only `loadArchiveBytes` may read the sidecar.
    @Test func listSummaryAndDetailNeverReadTheArchive() async throws {
        let queue = try makeQueue()
        let repo = try GrdbPassRepository(dbQueue: queue)
        let id = try #require(await repo.upsert(parsed(archive)).value)
        let log = SQLLog()
        try await queue.write { db in db.trace { log.append("\($0)") } }
        _ = try await queue.read { try GrdbPassStore.listSummaries($0) }
        _ = await repo.summaryOf(id: id)
        _ = await repo.load(id: id)
        #expect(log.statements.contains { $0.contains("pass_json") })
        #expect(!log.statements.contains { $0.contains("pass_archives") })
        _ = await repo.loadArchiveBytes(id: id)
        #expect(log.statements.contains { $0.contains("pass_archives") })
    }

    /// A pass stored by the previous schema keeps loading, has no archive, and gains one on re-import.
    @Test func passStoredBeforeArchivesMigratesWithNone() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("walt_passes_v8_\(UUID().uuidString).db")
        databaseURLs.append(url)
        let id: PassRecordId
        do {
            let queue = try GrdbDatabaseFactory.open(at: url)
            let repo = try GrdbPassRepository(dbQueue: queue)
            id = try #require(await repo.upsert(parsed(archive)).value)
            try await queue.write { db in
                try db.execute(sql: "DROP TABLE pass_archives")
                try db.execute(
                    sql: "DELETE FROM schema_meta WHERE key = ?", arguments: [Schema.MetaKeys.freePagesWiped])
                try GrdbDatabaseFactory.writeVersion(db, 8)
            }
            repo.close()
        }
        let repo = try GrdbPassRepository(dbQueue: GrdbDatabaseFactory.open(at: url))
        #expect(await repo.load(id: id).value?.pass == samplePass(serial: "SN-1"))
        #expect(await repo.loadArchiveBytes(id: id) == .success(value: nil))
        #expect(await repo.upsert(parsed(archive)).value == id)
        #expect(await repo.loadArchiveBytes(id: id) == .success(value: archive))
    }
}

private final class SQLLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var statements: [String] { lock.withLock { lines } }
}

extension StorageResult {
    fileprivate var value: T? {
        if case .success(let value) = self { return value }
        return nil
    }
}
