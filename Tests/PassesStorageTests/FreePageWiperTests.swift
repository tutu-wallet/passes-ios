import Foundation
import GRDB
@_spi(Testing) import PassesCore
import Testing

@testable import PassesStorage

/// The one-time free-page overwrite runs after open, in short transactions, and survives any stop.
extension SecureDeleteTests {

    /// Lets a test act while the wipe is paused between two steps, with no transaction open.
    final class Gate: @unchecked Sendable {
        let reached = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var steps = 0

        func hook(atStep target: Int) -> @Sendable () -> Void {
            { [self] in
                let step = lock.withLock { () -> Int in
                    steps += 1
                    return steps
                }
                if step == target {
                    reached.signal()
                    _ = proceed.wait(timeout: .now() + 120)
                }
            }
        }

        func waitUntilReached() {
            if reached.wait(timeout: .now() + 120) == .timedOut { Issue.record("the wipe never reached its step") }
        }
        func release() { proceed.signal() }
    }

    func tableNames(_ queue: DatabaseQueue) async throws -> [String] {
        try await queue.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table'") }
    }

    /// A v8 file opened by a repository whose wipe is configured, and not started.
    func upgradedRepository(
        at url: URL, freePages: Int, batchPages: Int
    ) async throws -> (GrdbPassRepository, DatabaseQueue) {
        try await makeEarlierFile(at: url, freePages: freePages)
        let queue = try GrdbDatabaseFactory.open(at: url)
        let repo = try GrdbPassRepository(dbQueue: queue)
        repo.wiper.pause = 0
        repo.wiper.batchBytes = batchPages * 4096
        return (repo, queue)
    }

    @Test func repositoryOpenWipesByItselfInTheBackground() async throws {
        try await withTempDatabase { url in
            try await makeEarlierFile(at: url, freePages: 8)
            let repo = try #require(GrdbPassRepository.open(at: url).valueIfSuccess)
            waitForWiper(repo.wiper)
            #expect(try !fileHoldsMark(url))
            #expect(await repo.passes.isEmpty)
            repo.close()
        }
    }

    @Test func freshRepositoryDoesNoWipeWork() async throws {
        try await withTempDatabase { url in
            try GrdbDatabaseFactory.open(at: url).close()
            let bytes = try Data(contentsOf: url)
            let repo = try #require(GrdbPassRepository.open(at: url).valueIfSuccess)
            #expect(!repo.wiper.hasStarted)
            waitForWiper(repo.wiper)
            repo.close()
            let unchanged = try Data(contentsOf: url) == bytes
            #expect(unchanged)
        }
    }

    /// A run stopped after any step, as a kill would, is finished by the next open and leaves nothing.
    @Test(arguments: [0, 1, 2, 3, 4, 5, 7, 9, 12, 20])
    func stoppedRunEndsCleanOnNextOpen(stepsBeforeStop: Int) async throws {
        try await withTempDatabase { url in
            try await makeEarlierFile(at: url, freePages: 24)
            let before = try Data(contentsOf: url).count
            let first = try GrdbDatabaseFactory.open(at: url)
            let wiper = FreePageWiper(queue: first)
            wiper.pause = 0
            wiper.batchBytes = 3 * 4096
            wiper.run(maxSteps: stepsBeforeStop)
            try first.close()

            let second = try GrdbDatabaseFactory.open(at: url)
            #expect(wipe(second, batchBytes: 3 * 4096))
            #expect(try await wipeRecorded(second))
            #expect(try !fileHoldsMark(url))
            #expect(try await !tableNames(second).contains("wipe_free_pages"))
            #expect(try await second.read { try String.fetchOne($0, sql: "PRAGMA integrity_check") } == "ok")
            try second.close()
            #expect(try Data(contentsOf: url).count <= before + 8 * 4096)
        }
    }

    @Test func readsAndWritesAreServedBetweenBatches() async throws {
        try await withTempDatabase { url in
            let (repo, queue) = try await upgradedRepository(at: url, freePages: 40, batchPages: 2)
            let gate = Gate()
            repo.wiper.onStep = gate.hook(atStep: 3)
            repo.wiper.startInBackgroundIfNeeded()
            gate.waitUntilReached()

            #expect(try await queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM passes") } == 0)
            let id = try #require(await repo.upsert(parsed(image: Data([1]), archive: Data([2]))).valueIfSuccess)
            #expect(await repo.passes.count == 1)
            #expect(await repo.delete(id: id).valueIfSuccess != nil)
            #expect(try await !wipeRecorded(queue), "the wipe was still waiting")

            gate.release()
            waitForWiper(repo.wiper)
            #expect(try await wipeRecorded(queue))
            repo.close()
        }
    }

    @Test func aPassSavedAndOneDeletedDuringTheWipeAreCorrect() async throws {
        try await withTempDatabase { url in
            let (repo, queue) = try await upgradedRepository(at: url, freePages: 40, batchPages: 2)
            let goneMark = Data("GONE-CONTENT-HERE".utf8)
            let keptMark = Data("KEPT-CONTENT-HERE".utf8)
            let big = { (mark: Data) in mark.repeated(to: 30_000) }
            let doomed = try #require(
                await repo.upsert(parsedPass("B", image: big(goneMark), archive: big(goneMark))).valueIfSuccess)

            let gate = Gate()
            repo.wiper.onStep = gate.hook(atStep: 4)
            repo.wiper.startInBackgroundIfNeeded()
            gate.waitUntilReached()
            #expect(await repo.delete(id: doomed).valueIfSuccess != nil)
            let kept = try #require(
                await repo.upsert(parsedPass("A", image: big(keptMark), archive: big(keptMark))).valueIfSuccess)
            gate.release()
            waitForWiper(repo.wiper)

            #expect(try await wipeRecorded(queue))
            #expect(await repo.passes.map(\.id) == [kept])
            let archiveKept = await repo.loadArchiveBytes(id: kept) == .success(value: big(keptMark))
            #expect(archiveKept)
            #expect(try fileHoldsMark(url, keptMark))
            #expect(try !fileHoldsMark(url, goneMark))
            #expect(try !fileHoldsMark(url))
            #expect(try await !tableNames(queue).contains("wipe_free_pages"))
            repo.close()
        }
    }

    @Test func closeMidWipeStopsItCleanly() async throws {
        try await withTempDatabase { url in
            let (repo, queue) = try await upgradedRepository(at: url, freePages: 40, batchPages: 2)
            let gate = Gate()
            repo.wiper.onStep = gate.hook(atStep: 3)
            repo.wiper.startInBackgroundIfNeeded()
            gate.waitUntilReached()
            repo.close()
            gate.release()
            waitForWiper(repo.wiper)
            #expect(try await !wipeRecorded(queue), "stopped, not finished")
            try queue.close()

            let next = try GrdbDatabaseFactory.open(at: url)
            #expect(wipe(next))
            #expect(try !fileHoldsMark(url))
        }
    }

    /// After close and release, the wiper, its queue and the file descriptors are gone.
    @Test(arguments: ["fresh", "wiped", "half-wiped"])
    func aClosedAndReleasedRepositoryLeavesNothingOpen(kind: String) async throws {
        try await withTempDatabase { url in
            switch kind {
            case "wiped":
                try await makeEarlierFile(at: url, freePages: 8)
                let queue = try GrdbDatabaseFactory.open(at: url)
                #expect(wipe(queue))
                try queue.close()
            case "half-wiped":
                try await makeEarlierFile(at: url, freePages: 40)
                let queue = try GrdbDatabaseFactory.open(at: url)
                let wiper = FreePageWiper(queue: queue)
                wiper.pause = 0
                wiper.batchBytes = 2 * 4096
                wiper.run(maxSteps: 3)
                try queue.close()
            default: break
            }

            weak var weakWiper: FreePageWiper?
            weak var weakQueue: DatabaseQueue?
            var started = false
            do {
                let repo = try #require(GrdbPassRepository.open(at: url).valueIfSuccess)
                weakWiper = repo.wiper
                weakQueue = repo.wiper.queue
                started = repo.wiper.hasStarted
                #expect(openDescriptors(for: url) > 0, "the helper must see the open connection")
                repo.close()
                waitForWiper(repo.wiper)
            }
            #expect(started == (kind == "half-wiped"), "only an unfinished wipe needs the wiper")
            #expect(weakWiper == nil, "the wiper must not outlive the repository")
            #expect(weakQueue == nil, "the connection must be closed")
            #expect(openDescriptors(for: url) == 0)
        }
    }

    @Test func aRepositoryReleasedMidWipeEndsTheRunAndLeavesNothingOpen() async throws {
        try await withTempDatabase { url in
            let gate = Gate()
            weak var weakRepo: GrdbPassRepository?
            weak var weakWiper: FreePageWiper?
            weak var weakQueue: DatabaseQueue?
            var item: DispatchWorkItem?
            do {
                let (repo, _) = try await upgradedRepository(at: url, freePages: 40, batchPages: 2)
                repo.wiper.onStep = gate.hook(atStep: 2)
                repo.wiper.startInBackgroundIfNeeded()
                weakRepo = repo
                weakWiper = repo.wiper
                weakQueue = repo.wiper.queue
                item = repo.wiper.worker
                gate.waitUntilReached()
            }
            #expect(weakRepo == nil, "the wipe must not hold the repository")
            gate.release()
            if item?.wait(timeout: .now() + 120) == .timedOut { Issue.record("the run did not end") }
            #expect(weakWiper == nil)
            #expect(weakQueue == nil)
            #expect(openDescriptors(for: url) == 0)

            let next = try GrdbDatabaseFactory.open(at: url)
            #expect(try await !wipeRecorded(next), "released means stopped")
            #expect(wipe(next))
        }
    }

    /// A step of a closed repository may still hold the write lock when the file is opened again.
    @Test func openingAndClosingRepeatedlyDuringTheWipeNeverFails() async throws {
        try await withTempDatabase { url in
            try await makeEarlierFile(at: url, freePages: 1500)
            for attempt in 0..<40 {
                guard case .success(let repo) = GrdbPassRepository.open(at: url) else {
                    Issue.record("open \(attempt) failed")
                    return
                }
                if attempt == 0 { #expect(repo.wiper.hasStarted, "the first open has a wipe to do") }
                try await Task.sleep(nanoseconds: UInt64(attempt % 4) * 4_000_000)
                repo.close()
            }
            let last = try #require(GrdbPassRepository.open(at: url).valueIfSuccess)
            // On a slow machine the cycles may have finished the wipe, and then nothing starts.
            waitForWiper(last.wiper)
            last.close()
            let queue = try GrdbDatabaseFactory.open(at: url)
            #expect(try await wipeRecorded(queue))
            #expect(try !fileHoldsMark(url))
            #expect(try await !tableNames(queue).contains(Schema.Tables.freePageWipe))
        }
    }
}

extension StorageResult {
    var valueIfSuccess: T? {
        if case .success(let value) = self { return value }
        return nil
    }
}
