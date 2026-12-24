import Foundation
import GRDB
@_spi(Testing) import PassesCore
import Testing

@testable import PassesStorage

/// Reads the database file itself: deleted or replaced content must not be left in its free pages.
@Suite("Secure delete")
struct SecureDeleteTests {

    static let mark = Data("DELETED-CONTENT!".utf8)
    /// Large enough to fill pages of its own, the ones SQLite's default leaves unwiped.
    private static let blob = Data((0..<20_000).flatMap { _ in mark })

    func withTempDatabase(_ body: (URL) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("walt_passes_wipe_\(UUID().uuidString).db")
        defer {
            for file in GrdbDatabaseFactory.protectedFileURLs(for: url) {
                try? FileManager.default.removeItem(at: file)
            }
        }
        try await body(url)
    }

    func fileHoldsMark(_ url: URL, _ pattern: Data = SecureDeleteTests.mark) throws -> Bool {
        try GrdbDatabaseFactory.protectedFileURLs(for: url)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .contains { try Data(contentsOf: $0).range(of: pattern) != nil }
    }

    /// Runs the whole wipe at once, as the repository does in the background.
    @discardableResult
    func wipe(_ queue: DatabaseQueue, batchBytes: Int = 1 << 20) -> Bool {
        let wiper = FreePageWiper(queue: queue)
        wiper.pause = 0
        wiper.batchBytes = batchBytes
        return wiper.run()
    }

    func parsed(image: Data, archive: Data) -> ParsedPass { parsedPass("SN", image: image, archive: archive) }

    func parsedPass(_ serial: String, image: Data, archive: Data) -> ParsedPass {
        let pass = Pass(
            type: .generic, serialNumber: serial, description: "D", organizationName: "O",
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
                label: "Doc", bytes: Self.blob, thumbnailBytes: Self.blob, format: .png, widthPx: 1, heightPx: 1,
                listThumbnail: nil)
            guard case .success(let id) = await repo.insertDocument(insert) else {
                Issue.record("insert failed")
                return
            }
            #expect(try fileHoldsMark(url))
            _ = await repo.deleteDocument(id: id)
            #expect(try !fileHoldsMark(url))
        }
    }

    @Test func deletedDocumentLeavesNoListThumbnailBytes() async throws {
        try await withTempDatabase { url in
            let repo = try GrdbPassRepository(dbQueue: GrdbDatabaseFactory.open(at: url))
            let insert = DocumentInsert.image(
                label: "Doc", bytes: Data([1]), thumbnailBytes: Data([2]), format: .png, widthPx: 700, heightPx: 1,
                listThumbnail: DocumentPageRasterBlob(bytes: Self.blob, widthPx: 600, heightPx: 1))
            guard case .success(let id) = await repo.insertDocument(insert) else {
                Issue.record("insert failed")
                return
            }
            #expect(try fileHoldsMark(url))
            _ = await repo.deleteDocument(id: id)
            #expect(try !fileHoldsMark(url))
        }
    }

    /// A file written by schema 8 or 9, with exactly `freePages` free pages holding `mark`.
    func makeEarlierFile(at url: URL, version: Int = 8, freePages: Int) async throws {
        _ = try GrdbDatabaseFactory.open(at: url).close()
        let earlier = try DatabaseQueue(path: url.path)
        try await earlier.write { db in
            try db.execute(sql: "DROP TABLE document_list_thumbnails")
            try db.execute(sql: "DROP TABLE pass_localized_images")
            if version < 9 { try db.execute(sql: "DROP TABLE pass_archives") }
            try db.execute(
                sql: "DELETE FROM schema_meta WHERE key = ?", arguments: [Schema.MetaKeys.freePagesWiped])
            try GrdbDatabaseFactory.writeVersion(db, version)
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

    /// Earlier kernels deleted without wiping; the wipe overwrites every free page, whatever their number.
    @Test(arguments: [8, 9], 0...8)
    func upgradeWipesEveryFreePage(version: Int, freePages: Int) async throws {
        try await withTempDatabase { url in
            try await makeEarlierFile(at: url, version: version, freePages: freePages)
            #expect(try fileHoldsMark(url) == (freePages > 0), "the earlier behaviour must be reproduced")

            let upgraded = try GrdbDatabaseFactory.open(at: url)
            // The migration takes a few free pages itself, so only the largest file is sure to keep some.
            if freePages == 8 { #expect(try fileHoldsMark(url), "open must not wipe") }
            #expect(try await !wipeRecorded(upgraded))
            #expect(wipe(upgraded))
            // A page the migration reused can keep a fragment (SECURITY.md); no free page may.
            #expect(try !freePagesHoldMark(url))
            let marked = try markedBytesByPage(url)
            #expect(marked.count <= 1)
            #expect(marked.allSatisfy { $0 < 512 })
            let journal = try Data(contentsOf: GrdbDatabaseFactory.journalURL(for: url))
            let journalHoldsMark = journal.range(of: Self.mark) != nil
            #expect(!journalHoldsMark)
            #expect(try await upgraded.read { try Int.fetchOne($0, sql: "PRAGMA secure_delete") } == 1)
            #expect(try await wipeRecorded(upgraded))
        }
    }

    /// The bytes of whole marks in each page that has any.
    private func markedBytesByPage(_ url: URL) throws -> [Int] {
        let bytes = try Data(contentsOf: url)
        let pageSize = Int(bytes[16]) << 8 | Int(bytes[17])
        return stride(from: 0, to: bytes.count, by: pageSize).compactMap { start in
            var from = start
            var total = 0
            while let found = bytes.range(of: Self.mark, in: from..<min(start + pageSize, bytes.count)) {
                total += found.count
                from = found.upperBound
            }
            return total == 0 ? nil : total
        }
    }

    private func freePagesHoldMark(_ url: URL) throws -> Bool {
        let bytes = try Data(contentsOf: url)
        func be32(_ at: Int) -> Int { (0..<4).reduce(0) { $0 << 8 | Int(bytes[at + $1]) } }
        let pageSize = be32(16) >> 16
        func holds(_ page: Int) -> Bool {
            bytes[((page - 1) * pageSize)..<(page * pageSize)].range(of: Self.mark) != nil
        }
        var trunk = be32(32)
        while trunk != 0 {
            let offset = (trunk - 1) * pageSize
            if holds(trunk) || (0..<be32(offset + 4)).contains(where: { holds(be32(offset + 8 + 4 * $0)) }) {
                return true
            }
            trunk = be32(offset)
        }
        return false
    }

    @Test func upgradeDoesNotGrowTheFileMuch() async throws {
        try await withTempDatabase { url in
            try await makeEarlierFile(at: url, freePages: 8)
            let before = try Data(contentsOf: url).count
            let upgraded = try GrdbDatabaseFactory.open(at: url)
            wipe(upgraded)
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
            try await makeEarlierFile(at: url, freePages: 4)
            let first = try GrdbDatabaseFactory.open(at: url)
            wipe(first)
            try first.close()
            let before = try Data(contentsOf: url)
            try GrdbDatabaseFactory.open(at: url).close()
            let unchanged = try Data(contentsOf: url) == before
            #expect(unchanged)
        }
    }

    /// A broken free list stops the wipe before it takes a page: pages already taken would leave the rest
    /// of the list too short for a later save.
    @Test func damagedFreeListDoesNotStopTheOpen() async throws {
        try await withTempDatabase { url in
            try await makeEarlierFile(at: url, freePages: 60)
            try Self.overstateTheFreeListCount(url)

            let queue = try GrdbDatabaseFactory.open(at: url)
            let repo = try GrdbPassRepository(dbQueue: queue)
            repo.wiper.pause = 0
            repo.wiper.batchBytes = 8 * 4096
            let freeBefore = try await queue.read { try Int.fetchOne($0, sql: "PRAGMA freelist_count") }
            repo.wiper.startInBackgroundIfNeeded()
            waitForWiper(repo.wiper)

            #expect(repo.wiper.hasStarted)
            #expect(try await !wipeRecorded(queue))
            #expect(try fileHoldsMark(url), "the stopped wipe must have written nothing")
            #expect(try await queue.read { try Int.fetchOne($0, sql: "PRAGMA freelist_count") } == freeBefore)
            #expect(try await !tableNames(queue).contains(Schema.Tables.freePageWipe))
            #expect(try await queue.read { try GrdbDatabaseFactory.readVersion($0) } == Schema.version)
            let big = Data(repeating: 7, count: 100_000)
            guard case .success = await repo.upsert(parsed(image: big, archive: Data([2]))) else {
                Issue.record("a 100 KB save failed after the wipe stopped")
                return
            }
            repo.close()
            try queue.close()

            try Self.repairTheFreeListCount(url)
            let retried = try GrdbDatabaseFactory.open(at: url)
            #expect(wipe(retried))
            #expect(try await wipeRecorded(retried))
            #expect(try !fileHoldsMark(url))
        }
    }

    func waitForWiper(_ wiper: FreePageWiper) {
        if !wiper.waitUntilFinished(timeout: 120) { Issue.record("the wipe did not finish in 120 s") }
    }

    /// How many descriptors this process holds on the database or one of its sidecar files.
    func openDescriptors(for url: URL) -> Int {
        // F_GETPATH reports the real path, so resolve the directory (/var is /private/var on a Mac).
        let targets = Set(
            GrdbDatabaseFactory.protectedFileURLs(for: url).compactMap { file -> String? in
                guard let directory = realpath(file.deletingLastPathComponent().path, nil) else { return nil }
                defer { free(directory) }
                return String(cString: directory) + "/" + file.lastPathComponent
            })
        var count = 0
        for descriptor in 0..<min(getdtablesize(), 4096) {
            #if canImport(Darwin)
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &buffer) != -1 else { continue }
            let path = String(bytes: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8) ?? ""
            #else
            guard
                let path = try? FileManager.default.destinationOfSymbolicLink(
                    atPath: "/proc/self/fd/\(descriptor)")
            else { continue }
            #endif
            if targets.contains(path) { count += 1 }
        }
        return count
    }

    func wipeRecorded(_ queue: DatabaseQueue) async throws -> Bool {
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
    func repeated(to length: Int) -> Data {
        var out = Data(capacity: length)
        while out.count < length { out.append(self.prefix(length - out.count)) }
        return out
    }
}
