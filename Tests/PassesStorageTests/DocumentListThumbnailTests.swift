import Foundation
import GRDB
import Testing

@testable import PassesStorage

/// The list thumbnail: what is stored beside a document, what a list is given for one, and the bounds.
@Suite("Document list thumbnail")
struct DocumentListThumbnailTests {

    private let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("walt_list_\(UUID().uuidString).db")
    private let original = Data([0x25, 0x50, 0x44, 0x46, 0x2D])
    private let thumb = Data([1, 2, 3])
    private let small = Data([4, 5, 6])

    private func makeRepository() throws -> GrdbPassRepository {
        try GrdbPassRepository(dbQueue: GrdbDatabaseFactory.open(at: url))
    }

    private func image(
        width: Int, height: Int, list: DocumentPageRasterBlob?, composite: Bool = false
    ) -> DocumentInsert {
        composite
            ? .barcodedImage(
                label: "C", bytes: original, thumbnailBytes: thumb, format: .png, widthPx: width, heightPx: height,
                barcodePayload: "p", barcodeFormat: .qr, listThumbnail: list)
            : .image(
                label: "I", bytes: original, thumbnailBytes: thumb, format: .png, widthPx: width, heightPx: height,
                listThumbnail: list)
    }

    private func pdf(thumbnail: Data) -> DocumentInsert {
        .pdf(
            label: "P", bytes: original, thumbnailBytes: thumbnail, pageCount: 1,
            pageRasters: [DocumentPageRasterBlob(bytes: Data([1]), widthPx: 10, heightPx: 10)])
    }

    private func listThumbnail(of insert: DocumentInsert) async throws -> Data? {
        let repo = try makeRepository()
        guard case .success(let id) = await repo.insertDocument(insert),
            case .success(let picture) = await repo.loadDocumentListThumbnail(id: id)
        else {
            Issue.record("insert or load failed")
            return nil
        }
        return picture
    }

    private func storedRows(_ table: String) throws -> Int {
        try DatabaseQueue(path: url.path).read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? -1 }
    }

    @Test(arguments: [false, true])
    func aLargeImageGivesItsListThumbnailAndKeepsItsRaster(composite: Bool) async throws {
        let repo = try makeRepository()
        let list = DocumentPageRasterBlob(bytes: small, widthPx: 600, heightPx: 450)
        guard
            case .success(let id) = await repo.insertDocument(
                image(width: 2000, height: 1500, list: list, composite: composite))
        else {
            Issue.record("insert failed")
            return
        }
        #expect(await repo.loadDocumentListThumbnail(id: id) == .success(value: small))
        #expect(await repo.loadDocumentThumbnail(id: id) == .success(value: thumb))
    }

    @Test(arguments: [(601, 800), (600, 801), (2048, 2048)])
    func aLargeImageWithoutOneGivesNil(width: Int, height: Int) async throws {
        #expect(try await listThumbnail(of: image(width: width, height: height, list: nil)) == nil)
    }

    @Test func anImageInsideTheBoxGivesItsStoredThumbnail() async throws {
        #expect(try await listThumbnail(of: image(width: 600, height: 800, list: nil)) == thumb)
        #expect(try storedRows("document_list_thumbnails") == 0)
    }

    @Test func aPdfGivesItsThumbnailStoredOnce() async throws {
        #expect(try await listThumbnail(of: pdf(thumbnail: thumb)) == thumb)
        #expect(try storedRows("document_list_thumbnails") == 0)
    }

    @Test func aStoredThumbnailPastTheByteCapIsNoListThumbnail() async throws {
        let large = Data(count: Int(DocumentBounds.maxListThumbnailBytes) + 1)
        #expect(try await listThumbnail(of: pdf(thumbnail: large)) == nil)
    }

    /// What the lookup answers once `sql` has put `value` in the stored row.
    private func listThumbnail(
        of insert: DocumentInsert, after sql: String, _ value: any DatabaseValueConvertible & Sendable
    ) async throws -> Data? {
        let repo = try makeRepository()
        guard case .success(let id) = await repo.insertDocument(insert) else {
            Issue.record("insert failed")
            return nil
        }
        try await DatabaseQueue(path: url.path).write { try $0.execute(sql: sql, arguments: [value]) }
        guard case .success(let picture) = await repo.loadDocumentListThumbnail(id: id) else {
            Issue.record("load failed")
            return nil
        }
        return picture
    }

    @Test func aListRowPastTheByteCapGivesNil() async throws {
        let list = DocumentPageRasterBlob(bytes: small, widthPx: 600, heightPx: 450)
        let picture = try await listThumbnail(
            of: image(width: 2000, height: 1500, list: list), after: "UPDATE document_list_thumbnails SET bytes = ?",
            Data(count: Int(DocumentBounds.maxListThumbnailBytes) + 1))
        #expect(picture == nil)
    }

    @Test func aListRowOfAnotherTypeGivesNil() async throws {
        let list = DocumentPageRasterBlob(bytes: small, widthPx: 600, heightPx: 450)
        let picture = try await listThumbnail(
            of: image(width: 2000, height: 1500, list: list), after: "UPDATE document_list_thumbnails SET bytes = ?", 7)
        #expect(picture == nil)
    }

    @Test func aThumbnailOfAnotherTypeGivesNil() async throws {
        let picture = try await listThumbnail(
            of: pdf(thumbnail: thumb), after: "UPDATE document_thumbnails SET bytes = ?", 7)
        #expect(picture == nil)
    }

    /// The columns after `pdf_bytes` in a row are reached through its whole length.
    @Test func theLookupReadsNoDocumentRow() async throws {
        let repo = try makeRepository()
        repo.close()
        let plan = try await DatabaseQueue(path: url.path).read { db in
            try Row.fetchAll(
                db, sql: "EXPLAIN QUERY PLAN " + GrdbDocumentStore.listThumbnailSQL,
                arguments: [1, "pdf", 600, 800, 1, 1]
            ).map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.contains("d USING COVERING INDEX idx_documents_list_shape") })
    }

    @Test func anUnknownDocumentIsAnIntegrityViolation() async throws {
        let repo = try makeRepository()
        let id = DocumentRecordId(99)
        #expect(
            await repo.loadDocumentListThumbnail(id: id)
                == .failure(error: .integrityViolation(recordId: .document(id))))
    }

    @Test(arguments: [(601, 800, 1), (600, 801, 1), (0, 1, 1), (1, 0, 1), (600, 800, 0), (600, 800, 3 << 20 | 1)])
    func outOfBoundsIsRejectedAndNothingLands(width: Int, height: Int, byteCount: Int) async throws {
        let repo = try makeRepository()
        let list = DocumentPageRasterBlob(bytes: Data(count: byteCount), widthPx: width, heightPx: height)
        for composite in [false, true] {
            let result = await repo.insertDocument(
                image(width: 2000, height: 2000, list: list, composite: composite))
            #expect(result == .failure(error: .documentRejected(kind: .listThumbnailInvalidAtStorage)))
        }
        #expect(try storedRows("documents") == 0)
    }

    @Test func theBoundsAreInclusive() async throws {
        let bytes = Data(count: Int(DocumentBounds.maxListThumbnailBytes))
        let list = DocumentPageRasterBlob(bytes: bytes, widthPx: 600, heightPx: 800)
        let stored = try await listThumbnail(of: image(width: 2000, height: 2000, list: list))
        let same = stored == bytes
        #expect(same)
    }
}
