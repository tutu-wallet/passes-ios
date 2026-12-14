import Foundation
import GRDB
@_spi(Testing) import PassesCore
import Testing

@testable import PassesStorage

/// Reads the database file itself: deleted or replaced content must not be left in its free pages.
@Suite("Secure delete")
struct SecureDeleteTests {

    private static let mark = Data("DELETED-CONTENT!".utf8)
    /// Large enough to fill pages of its own, the ones SQLite's default leaves unwiped.
    private static let blob = Data((0..<20_000).flatMap { _ in mark })

    private func withTempDatabase(_ body: (URL) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("walt_passes_wipe_\(UUID().uuidString).db")
        defer {
            for file in GrdbDatabaseFactory.protectedFileURLs(for: url) {
                try? FileManager.default.removeItem(at: file)
            }
        }
        try await body(url)
    }

    private func fileHoldsMark(_ url: URL) throws -> Bool {
        try GrdbDatabaseFactory.protectedFileURLs(for: url)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .contains { try Data(contentsOf: $0).range(of: Self.mark) != nil }
    }

    private func parsed(image: Data, archive: Data) -> ParsedPass {
        let pass = Pass(
            type: .generic, serialNumber: "SN", description: "D", organizationName: "O",
            colors: PassColors(), frontFields: PassFields(), backFields: [],
            images: [.logo: ImageBytes(bytes: image)])
        return ParsedPass(pass: pass, signatureStatus: .unsigned, archiveBytes: archive)
    }

    @Test func deletedPassLeavesNoImageOrArchiveBytes() async throws {
        try await withTempDatabase { url in
            let repo = try GrdbPassRepository(dbQueue: GrdbDatabaseFactory.open(at: url))
            guard case .success(let id) = await repo.upsert(parsed(image: Self.blob, archive: Self.blob)) else {
                Issue.record("upsert failed")
                return
            }
            #expect(try fileHoldsMark(url))
            _ = await repo.delete(id: id)
            #expect(try !fileHoldsMark(url))
        }
    }

    @Test func replacedPassLeavesNoneOfTheOldBytes() async throws {
        try await withTempDatabase { url in
            let repo = try GrdbPassRepository(dbQueue: GrdbDatabaseFactory.open(at: url))
            _ = await repo.upsert(parsed(image: Self.blob, archive: Self.blob))
            _ = await repo.upsert(parsed(image: Data([1]), archive: Data([2])))
            #expect(try !fileHoldsMark(url))
        }
    }

    @Test func deletedDocumentLeavesNoBytes() async throws {
        try await withTempDatabase { url in
            let repo = try GrdbPassRepository(dbQueue: GrdbDatabaseFactory.open(at: url))
            let insert = DocumentInsert.image(
                label: "Doc", bytes: Self.blob, thumbnailBytes: Self.blob, format: .png, widthPx: 1, heightPx: 1)
            guard case .success(let id) = await repo.insertDocument(insert) else {
                Issue.record("insert failed")
                return
            }
            #expect(try fileHoldsMark(url))
            _ = await repo.deleteDocument(id: id)
            #expect(try !fileHoldsMark(url))
        }
    }

    /// A file written by the previous schema, with exactly `freePages` free pages holding `mark`.
    private func makeV8File(at url: URL, freePages: Int) async throws {
        _ = try GrdbDatabaseFactory.open(at: url).close()
        let earlier = try DatabaseQueue(path: url.path)
        try await earlier.write { db in
            try db.execute(sql: "DROP TABLE pass_archives")
            try db.execute(
                sql: "DELETE FROM schema_meta WHERE key = ?", arguments: [Schema.MetaKeys.freePagesWiped])
            try GrdbDatabaseFactory.writeVersion(db, 8)
        }
        try await earlier.writeWithoutTransaction { try $0.execute(sql: "VACUUM") }
        if freePages > 0 {
            try await earlier.write { db in
                let pageSize = try #require(try Int.fetchOne(db, sql: "PRAGMA page_size"))
                // A row spills to overflow pages past its local payload; each overflow page holds size - 4.
                // The local part is zeros, so the row's leaf keeps nothing recognisable once it is deleted.
                let local = (pageSize - 12) * 32 / 255 - 23
                let length = local + (pageSize - 4) * freePages + 60
                let blob = Data(count: local + 200) + Self.mark.repeated(to: length - local - 200)
                try db.execute(sql: "CREATE TABLE leftovers (x BLOB)")
                try db.execute(sql: "INSERT INTO leftovers VALUES (?)", arguments: [blob])
            }
            // A later transaction, so the content has reached the file before its pages are freed.
            try await earlier.write { try $0.execute(sql: "DELETE FROM leftovers") }
        }
        let free = try await earlier.read { try Int.fetchOne($0, sql: "PRAGMA freelist_count") }
        #expect(free == freePages, "the test file must have the free pages it claims")
        try earlier.close()
    }

    /// Earlier kernels deleted without wiping; opening overwrites every free page, whatever their number.
    @Test(arguments: 0...8)
    func upgradeWipesEveryFreePage(freePages: Int) async throws {
        try await withTempDatabase { url in
            try await makeV8File(at: url, freePages: freePages)
            #expect(try fileHoldsMark(url) == (freePages > 0), "the earlier behaviour must be reproduced")

            let upgraded = try GrdbDatabaseFactory.open(at: url)
            #expect(try !fileHoldsMark(url))
            #expect(try await upgraded.read { try Int.fetchOne($0, sql: "PRAGMA secure_delete") } == 1)
            #expect(try await wipeRecorded(upgraded))
        }
    }

    @Test func upgradeDoesNotGrowTheFileMuch() async throws {
        try await withTempDatabase { url in
            try await makeV8File(at: url, freePages: 8)
            let before = try Data(contentsOf: url).count
            let upgraded = try GrdbDatabaseFactory.open(at: url)
            try upgraded.close()
            #expect(try Data(contentsOf: url).count <= before + 4 * 4096)
        }
    }

    @Test func freshDatabaseNeedsNoWipeButIsRecordedAsDone() async throws {
        try await withTempDatabase { url in
            let queue = try GrdbDatabaseFactory.open(at: url)
            #expect(try await wipeRecorded(queue))
        }
    }

    @Test func reopeningAWipedFileChangesNothing() async throws {
        try await withTempDatabase { url in
            try await makeV8File(at: url, freePages: 4)
            try GrdbDatabaseFactory.open(at: url).close()
            let before = try Data(contentsOf: url)
            try GrdbDatabaseFactory.open(at: url).close()
            #expect(try Data(contentsOf: url) == before)
        }
    }

    /// A broken free list makes the wipe fail; the open must still succeed, and retry next time.
    @Test func damagedFreeListDoesNotStopTheOpen() async throws {
        try await withTempDatabase { url in
            try await makeV8File(at: url, freePages: 8)
            try Self.overstateTheFreeListCount(url)

            let queue = try GrdbDatabaseFactory.open(at: url)
            #expect(try await !wipeRecorded(queue))
            #expect(try fileHoldsMark(url), "the failed wipe must have written nothing")
            #expect(try await queue.read { try GrdbDatabaseFactory.readVersion($0) } == Schema.version)
            let repo = try GrdbPassRepository(dbQueue: queue)
            guard case .success = await repo.upsert(parsed(image: Data([1]), archive: Data([2]))) else {
                Issue.record("upsert failed after a failed wipe")
                return
            }
            repo.close()
            try queue.close()

            try Self.repairTheFreeListCount(url)
            let retried = try GrdbDatabaseFactory.open(at: url)
            #expect(try await wipeRecorded(retried))
            #expect(try !fileHoldsMark(url))
        }
    }

    private func wipeRecorded(_ queue: DatabaseQueue) async throws -> Bool {
        try await queue.read {
            try Int.fetchOne(
                $0, sql: "SELECT COUNT(*) FROM schema_meta WHERE key = ?",
                arguments: [Schema.MetaKeys.freePagesWiped]) == 1
        }
    }

    /// Raises the header's free-page count by one past the real chain: the migration takes one page and
    /// is fine, the wipe runs off the end of the chain. A larger excess fails the open itself.
    private static func overstateTheFreeListCount(_ url: URL) throws {
        var bytes = try Data(contentsOf: url)
        let count = (36..<40).reduce(0) { $0 << 8 | Int(bytes[$1]) }
        let raised = UInt32(count + 1)
        for i in 0..<4 { bytes[36 + i] = UInt8(truncatingIfNeeded: raised >> UInt32(24 - 8 * i)) }
        try bytes.write(to: url)
    }

    /// Sets the header's free-page count to the length of the real chain again.
    private static func repairTheFreeListCount(_ url: URL) throws {
        var bytes = try Data(contentsOf: url)
        func be32(_ at: Int) -> Int { (0..<4).reduce(0) { $0 << 8 | Int(bytes[at + $1]) } }
        let pageSize = be32(16) >> 16 == 1 ? 65536 : be32(16) >> 16
        var trunk = be32(32)
        var total = 0
        while trunk != 0 {
            let offset = (trunk - 1) * pageSize
            total += 1 + be32(offset + 4)
            trunk = be32(offset)
        }
        for i in 0..<4 { bytes[36 + i] = UInt8(truncatingIfNeeded: total >> (24 - 8 * i)) }
        try bytes.write(to: url)
    }
}

extension Data {
    fileprivate func repeated(to length: Int) -> Data {
        var out = Data(capacity: length)
        while out.count < length { out.append(self.prefix(length - out.count)) }
        return out
    }
}
