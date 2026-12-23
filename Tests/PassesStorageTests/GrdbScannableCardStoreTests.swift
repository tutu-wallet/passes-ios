import Foundation
import GRDB
import PassesCore
import Testing

@testable import PassesStorage

/// Behavioral coverage for the scannable-card lane of `GrdbPassRepository` (ios-b1f.4) — the
/// storage behind the "Create a code" feature. Covers: create persists trimmed/normalized
/// values and returns the row id, the validator rejection bubbles up as
/// `.scannableCardRejected` with the typed reason (row never reaches disk), load/observe
/// reconstruct cards via the validator, the stream re-emits, delete is irreversible, and —
/// the headline acceptance — a created card survives a reopen of the database.
@Suite("GrdbScannableCardStore")
struct GrdbScannableCardStoreTests {

    private func makeRepository(
        at url: URL? = nil,
        now: @escaping @Sendable () -> Int64 = { 1_000 }
    ) throws -> GrdbPassRepository {
        let path =
            url
            ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("walt_cards_\(UUID().uuidString).db")
        return try GrdbPassRepository(dbQueue: try GrdbDatabaseFactory.open(at: path), clock: now)
    }

    @Test func createPersistsAndAppearsInStream() async throws {
        let repo = try makeRepository()
        var iterator = repo.observeScannableCards().makeAsyncIterator()
        #expect(await iterator.next()?.isEmpty == true)

        let input = ScannableCardCreateInput(payload: "  loyalty-123  ", format: .code128, label: "  Cafe  ")
        guard case .success(let id) = await repo.createScannableCard(input: input) else {
            Issue.record("create failed")
            return
        }
        #expect(id.value == 1)

        let emitted = await iterator.next()
        #expect(emitted?.count == 1)
        // Trimmed values are persisted, not the raw padded input.
        #expect(emitted?.first?.payload == "loyalty-123")
        #expect(emitted?.first?.label == "Cafe")
        #expect(emitted?.first?.format == .code128)
        // The consumer-visible id is the stringified row id.
        #expect(emitted?.first?.id == ScannableCardId("1"))
    }

    @Test func loadReturnsCreatedCard() async throws {
        let repo = try makeRepository()
        guard
            case .success(let id) = await repo.createScannableCard(
                input: ScannableCardCreateInput(payload: "https://x.example", format: .qr, label: "Site")
            )
        else {
            Issue.record("create failed")
            return
        }
        guard case .success(let card) = await repo.loadScannableCard(id: id) else {
            Issue.record("load failed")
            return
        }
        #expect(card.payload == "https://x.example")
        #expect(card.format == .qr)
    }

    @Test func emptyLabelRejectedBeforeDisk() async throws {
        let repo = try makeRepository()
        let result = await repo.createScannableCard(
            input: ScannableCardCreateInput(payload: "1234", format: .qr, label: "   ")
        )
        #expect(result == .failure(error: .scannableCardRejected(reason: .invalidLabel(reason: .empty))))
        #expect(await repo.observeScannableCardsFirstSnapshot().isEmpty)
    }

    @Test func wrongLengthPayloadRejectedWithTypedReason() async throws {
        let repo = try makeRepository()
        // EAN-13 requires exactly 13 digits; 5 digits is a wrongLength rejection.
        let result = await repo.createScannableCard(
            input: ScannableCardCreateInput(payload: "12345", format: .ean13, label: "Card")
        )
        guard case .failure(.scannableCardRejected(.invalidPayload(let reason))) = result else {
            Issue.record("expected invalidPayload rejection, got \(result)")
            return
        }
        guard case .wrongLength(let actual, let required, let format) = reason else {
            Issue.record("expected wrongLength, got \(reason)")
            return
        }
        #expect(actual == 5)
        #expect(required == 13)
        #expect(format == .ean13)
    }

    // Written to the table as an earlier version would have, past what a save now accepts.
    @Test func aCardStoredOverTheCapStillLoadsAndDraws() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).db")
        let queue = try GrdbDatabaseFactory.open(at: url)
        let label = String(repeating: "\u{1F600}", count: 64)
        let id = try await queue.write { db in
            try GrdbScannableCardStore.insert(
                payload: "stored", format: .qr, label: label, nowEpochMs: 1, db)
        }
        let repo = try GrdbPassRepository(dbQueue: queue, clock: { 1 })
        guard case .success(let card) = await repo.loadScannableCard(id: id) else {
            Issue.record("expected the card")
            return
        }
        #expect(card.label == label)
        if case .failure = BarcodeEncoder.encode(payload: card.payload, format: .qr) {
            Issue.record("expected a code")
        }
    }

    @Test func aCardStoredOverTheCapCanBeRenamedAndReformatted() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).db")
        let queue = try GrdbDatabaseFactory.open(at: url)
        let long = String(repeating: "\u{1F600}", count: 40)
        let id = try await queue.write { db in
            try GrdbScannableCardStore.insert(payload: "stored", format: .qr, label: long, nowEpochMs: 1, db)
        }
        let repo = try GrdbPassRepository(dbQueue: queue, clock: { 1 })
        func update(_ payload: String, _ format: ScannableFormat, _ label: String) async -> Bool {
            let input = ScannableCardCreateInput(payload: payload, format: format, label: label)
            if case .success = await repo.updateScannableCard(id: id, input: input) { return true }
            return false
        }
        // Label unchanged over the cap: the format may change.
        #expect(await update("stored", .aztec, long))
        // A changed label meets the cap, and a shorter one is taken.
        #expect(await update("stored", .aztec, long + "a") == false)
        #expect(await update("stored", .aztec, "renamed"))
        // Once shortened, the old label is a change like any other.
        #expect(await update("stored", .aztec, long) == false)
        let new = ScannableCardCreateInput(payload: "stored", format: .qr, label: long)
        if case .success = await repo.createScannableCard(input: new) {
            Issue.record("a new card meets the cap")
        }
    }

    @Test func aPayloadStoredOverTheCapSurvivesARename() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).db")
        let queue = try GrdbDatabaseFactory.open(at: url)
        // 2,000 `Character`s and 2,100 UTF-16 units, within what a QR holds.
        let long = String(repeating: "a", count: 1900) + String(repeating: "e\u{0301}", count: 100)
        let id = try await queue.write { db in
            try GrdbScannableCardStore.insert(payload: long, format: .qr, label: "old", nowEpochMs: 1, db)
        }
        let repo = try GrdbPassRepository(dbQueue: queue, clock: { 1 })
        let input = ScannableCardCreateInput(payload: long, format: .qr, label: "new")
        guard case .success = await repo.updateScannableCard(id: id, input: input) else {
            Issue.record("expected the rename")
            return
        }
    }

    @Test func deleteRemovesCardAndAbsentIdIsIntegrityViolation() async throws {
        let repo = try makeRepository()
        guard
            case .success(let id) = await repo.createScannableCard(
                input: ScannableCardCreateInput(payload: "abc", format: .code128, label: "L")
            )
        else {
            Issue.record("create failed")
            return
        }
        guard case .success = await repo.deleteScannableCard(id: id) else {
            Issue.record("delete failed")
            return
        }
        #expect(await repo.observeScannableCardsFirstSnapshot().isEmpty)

        guard case .failure(let error) = await repo.deleteScannableCard(id: id) else {
            Issue.record("expected failure")
            return
        }
        #expect(error == .integrityViolation(recordId: .scannableCard(id)))
    }

    /// The headline acceptance for the epic: a created code survives an app relaunch.
    @Test func cardSurvivesReopen() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("walt_cards_persist_\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: url) }

        let first = try makeRepository(at: url, now: { 42 })
        _ = await first.createScannableCard(
            input: ScannableCardCreateInput(payload: "persist-me", format: .code128, label: "Keep")
        )
        first.close()

        let second = try makeRepository(at: url, now: { 42 })
        let cards = await second.observeScannableCardsFirstSnapshot()
        #expect(cards.map(\.payload) == ["persist-me"])
        #expect(cards.first?.createdAt == PassInstant(epochMillis: 42))
    }

    @Test func updateScannableCardOverwritesFields() async throws {
        let repo = try makeRepository()
        guard
            case .success(let id) = await repo.createScannableCard(
                input: ScannableCardCreateInput(payload: "old-1234", format: .qr, label: "Old")
            )
        else {
            Issue.record("create failed")
            return
        }
        guard
            case .success = await repo.updateScannableCard(
                id: id, input: ScannableCardCreateInput(payload: "new-payload", format: .code128, label: "New")
            )
        else {
            Issue.record("update failed")
            return
        }
        guard case .success(let card) = await repo.loadScannableCard(id: id) else {
            Issue.record("load failed")
            return
        }
        #expect(card.payload == "new-payload")
        #expect(card.format == .code128)
        #expect(card.label == "New")
    }

    @Test func updateScannableCardInvalidInputRejectedAndRowUnchanged() async throws {
        let repo = try makeRepository()
        guard
            case .success(let id) = await repo.createScannableCard(
                input: ScannableCardCreateInput(payload: "keep-me", format: .code128, label: "Keep")
            )
        else {
            Issue.record("create failed")
            return
        }
        // Empty payload fails the validator, before any write.
        guard
            case .failure(let error) = await repo.updateScannableCard(
                id: id, input: ScannableCardCreateInput(payload: "", format: .code128, label: "X")
            )
        else {
            Issue.record("expected rejection")
            return
        }
        guard case .scannableCardRejected = error else {
            Issue.record("expected .scannableCardRejected, got \(error)")
            return
        }
        guard case .success(let card) = await repo.loadScannableCard(id: id) else {
            Issue.record("load failed")
            return
        }
        #expect(card.payload == "keep-me")
    }

    @Test func updateScannableCardRejectionPrecedesUnknownId() async throws {
        let repo = try makeRepository()
        // Invalid input on a nonexistent id surfaces as scannableCardRejected, not integrity.
        guard
            case .failure(let error) = await repo.updateScannableCard(
                id: ScannableCardRecordId(404), input: ScannableCardCreateInput(payload: "", format: .qr, label: "X")
            )
        else {
            Issue.record("expected rejection")
            return
        }
        guard case .scannableCardRejected = error else {
            Issue.record("expected .scannableCardRejected, got \(error)")
            return
        }
    }

    @Test func updateScannableCardUnknownIdIsIntegrityViolation() async throws {
        let repo = try makeRepository()
        guard
            case .failure(let error) = await repo.updateScannableCard(
                id: ScannableCardRecordId(404),
                input: ScannableCardCreateInput(payload: "valid", format: .qr, label: "L")
            )
        else {
            Issue.record("expected failure")
            return
        }
        #expect(error == .integrityViolation(recordId: .scannableCard(ScannableCardRecordId(404))))
    }

    @Test func updateScannableCardPreservesCreatedAt() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("walt_cards_update_\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try makeRepository(at: url, now: { 1_000 })
        guard
            case .success(let id) = await first.createScannableCard(
                input: ScannableCardCreateInput(payload: "abc", format: .code128, label: "L")
            )
        else {
            Issue.record("create failed")
            return
        }
        first.close()
        // Reopen under a later clock and update; created_at must not move.
        let second = try makeRepository(at: url, now: { 9_000 })
        _ = await second.updateScannableCard(
            id: id, input: ScannableCardCreateInput(payload: "abc2", format: .code128, label: "L2")
        )
        guard case .success(let card) = await second.loadScannableCard(id: id) else {
            Issue.record("load failed")
            return
        }
        #expect(card.payload == "abc2")
        #expect(card.createdAt == PassInstant(epochMillis: 1_000))
    }
}

extension GrdbPassRepository {
    /// Test helper: the first (current) snapshot from the scannable-card stream.
    fileprivate func observeScannableCardsFirstSnapshot() async -> [ScannableCard] {
        var iterator = observeScannableCards().makeAsyncIterator()
        return await iterator.next() ?? []
    }
}
