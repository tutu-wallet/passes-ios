import Foundation
import GRDB

/// Overwrites the free pages of a database written before deletes were wiped, once, in short transactions.
/// Zeroed rows take the free pages a batch at a time, then are deleted and dropped; a stopped run is redone.
final class FreePageWiper: @unchecked Sendable {
    private static let table = Schema.Tables.freePageWipe
    private static let drainingKey = Schema.MetaKeys.freePagesWipeDraining
    /// Emptying journals every batch, so it takes fewer pages at a time than filling.
    private static let maxDrainPages = 32

    let queue: DatabaseQueue
    private let lock = NSLock()
    private var cancelled = false
    private(set) var worker: DispatchWorkItem?

    var batchBytes = 512 << 10
    var pause: TimeInterval = 0.005
    /// Called between steps, with no transaction open.
    var onStep: (@Sendable () -> Void)?

    init(queue: DatabaseQueue) { self.queue = queue }

    func cancel() {
        lock.withLock { cancelled = true }
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    var hasStarted: Bool { worker != nil }

    /// Starts only when completion is not yet recorded; reads that once, so a wiped file costs no thread.
    func startInBackgroundIfNeeded() {
        let done = (try? queue.read { try Self.meta($0, Schema.MetaKeys.freePagesWiped) }) ?? true
        guard !done else { return }
        let item = DispatchWorkItem { [weak self] in _ = self?.run() }
        worker = item
        DispatchQueue(label: "is.walt.passes.free-page-wipe", qos: .utility).async(execute: item)
    }

    /// Returns false on timeout.
    func waitUntilFinished(timeout: TimeInterval) -> Bool {
        guard let worker else { return true }
        return worker.wait(timeout: .now() + timeout) == .success
    }

    /// Returns whether completion was recorded.
    @discardableResult
    func run(maxSteps: Int = .max) -> Bool {
        var steps = 0
        var checked = false
        while steps < maxSteps && !isCancelled {
            do {
                switch try queue.write({ try step($0, checkFreeList: !checked) }) {
                case .done: return true
                case .stop: return false
                case .more: steps += 1
                }
            } catch {
                return false
            }
            checked = true
            onStep?()
            if pause > 0 { Thread.sleep(forTimeInterval: pause) }
        }
        return false
    }

    private enum Outcome { case more, done, stop }

    private func step(_ db: Database, checkFreeList: Bool) throws -> Outcome {
        if try Self.meta(db, Schema.MetaKeys.freePagesWiped) { return .done }
        let pageSize = try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 4096
        let batchRows = max(1, batchBytes / pageSize)
        let hasTable = try db.tableExists(Self.table)

        if try !Self.meta(db, Self.drainingKey) {
            if hasTable == false, try Int.fetchOne(db, sql: "PRAGMA freelist_count") == 0 {
                return try finish(db)
            }
            // A damaged list would be half taken before a batch failed, and the rest could not be allocated.
            if checkFreeList, try !Self.freeListIsSound(db) { return .stop }
            // The table's root takes a free page, so count after creating it.
            try db.execute(sql: "CREATE TABLE IF NOT EXISTS \(Self.table) (zeros BLOB NOT NULL)")
            let free = try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0
            if free == 0 {
                try GrdbDatabaseFactory.writeMeta(db, Self.drainingKey, "1")
                return .more
            }
            try db.execute(
                sql: """
                    WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
                    INSERT INTO \(Self.table) (zeros) SELECT zeroblob(?) FROM n
                    """,
                arguments: [min(batchRows, free), pageSize - 64])
            return .more
        }

        // Every page that held old content is now in the table or overwritten; what it gives back is zeros.
        guard hasTable else { return try finish(db) }
        let drainRows = min(batchRows, Self.maxDrainPages)
        try db.execute(
            sql: "DELETE FROM \(Self.table) WHERE rowid IN (SELECT rowid FROM \(Self.table) LIMIT ?)",
            arguments: [drainRows])
        if db.changesCount < drainRows {
            try db.execute(sql: "DROP TABLE \(Self.table)")
            return try finish(db)
        }
        return .more
    }

    private static func freeListIsSound(_ db: Database) throws -> Bool {
        try String.fetchOne(db, sql: "PRAGMA quick_check(sqlite_master)") == "ok"
    }

    private func finish(_ db: Database) throws -> Outcome {
        try db.execute(
            sql: "DELETE FROM \(Schema.Tables.schemaMeta) WHERE key = ?", arguments: [Self.drainingKey])
        try GrdbDatabaseFactory.writeMeta(db, Schema.MetaKeys.freePagesWiped, "1")
        return .done
    }

    private static func meta(_ db: Database, _ key: String) throws -> Bool {
        try Int.fetchOne(
            db, sql: "SELECT COUNT(*) FROM \(Schema.Tables.schemaMeta) WHERE key = ?", arguments: [key]) == 1
    }
}
