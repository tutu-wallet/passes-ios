import Foundation
import PassesCore
import PassesPDFCore
import Testing

@testable import PassesDocument

/// `restore`: nobody is asked, and a code is kept only where the decoder reads the very
/// one the wallet file names.
@Suite("Document restore")
struct DocumentRestoreTests: Sendable {

    @Test func theNamedCodeReadFromTheImageIsKept() async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: "LOYAL-42", format: .qr)
        let result = try await restore(seams, expecting: ExpectedCode(payload: "LOYAL-42", format: .qr))

        guard case .importedBarcodedImage(let doc) = result else {
            Issue.record("expected composite, got \(result)")
            return
        }
        #expect(doc.barcodePayload == "LOYAL-42")
        #expect(doc.barcodeFormat == .qr)
        #expect(doc.displayLabel == "Saved name")
        #expect(seams.persisted.map(\.label) == ["Saved name"])
        #expect(seams.imageCalls.map(\.withPreview) == [false], "no preview for a restore")
    }

    @Test(arguments: [
        ExpectedCode(payload: "LOYAL-43", format: .qr),
        ExpectedCode(payload: "LOYAL-42", format: .aztec),
        ExpectedCode(payload: "LOYAL-42 ", format: .qr),
    ])
    func anotherCodeThanTheNamedOneIsDeclined(expected: ExpectedCode) async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: "LOYAL-42", format: .qr)
        _ = try await restore(seams, expecting: expected)
        #expect(storedReason(seams) == .declined)
    }

    /// `String ==` calls these equal; a scanner reads different bytes.
    @Test(arguments: [("Jos\u{E9}", "Jose\u{301}"), ("Jose\u{301}", "Jos\u{E9}")])
    func aCanonicallyEquivalentPayloadIsAnotherCode(read: String, named: String) async throws {
        try #require(read == named)
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: read, format: .qr)
        _ = try await restore(seams, expecting: ExpectedCode(payload: named, format: .qr))
        #expect(storedReason(seams) == .declined)
    }

    @Test(arguments: [
        (BarcodeDecodeResult.noBarcodeFound, BarcodeExtractionOutcome.noCodeFound),
        (.decodeFailed(reason: .imageTooLarge), .failed(reason: .imageTooLarge)),
    ])
    func anImageWithoutAReadingKeepsNoCode(
        read: BarcodeDecodeResult, stored: BarcodeExtractionOutcome
    ) async throws {
        let seams = Seams()
        seams.extractResult = read
        _ = try await restore(seams, expecting: ExpectedCode(payload: "X", format: .qr))
        #expect(storedReason(seams) == stored)
    }

    @Test func withNoNamedCodeNoBarcodeDecodeRuns() async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: "X", format: .qr)
        _ = try await restore(seams, expecting: nil)
        #expect(seams.extractCalls.isEmpty)
        #expect(storedReason(seams) == .notAttempted)
    }

    @Test func aCodeThatCannotBeDrawnComesBackAsItWas() async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: "A\u{202E}B", format: .qr)
        let result = try await restore(seams, expecting: ExpectedCode(payload: "A\u{202E}B", format: .qr))
        guard case .importedBarcodedImage(let doc) = result else {
            Issue.record("expected composite, got \(result)")
            return
        }
        #expect(doc.barcodePayload == "A\u{202E}B")
    }

    @Test func aPdfIsRestoredUnderTheNameGiven() async throws {
        let seams = Seams()
        seams.pdfResult = .imported(
            doc: PDFDocument(
                id: PDFDocumentId("p"), displayLabel: "Saved name", byteCount: 16, pageCount: 3,
                importedAtEpochMs: 1))
        let result = try await restore(seams, bytes: pdfBytes, expecting: nil)
        guard case .importedPdf(let doc) = result else {
            Issue.record("expected importedPdf, got \(result)")
            return
        }
        #expect(doc.displayLabel == "Saved name")
        #expect(seams.persisted.map(\.label) == ["Saved name"])
    }

    @Test(arguments: Seams.Stage.allCases)
    func aTaskCancelledDuringADecodeStoresNothing(stage: Seams.Stage) async {
        let seams = Seams()
        seams.cancelsDuring = stage
        let task = Task {
            try await restore(seams, expecting: ExpectedCode(payload: "X", format: .qr))
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(seams.persisted.isEmpty)
    }

    @Test func aThrowFromPersistIsAStorageHandoffFailureAndACancellationIsRethrown() async throws {
        struct Boom: Error {}
        let seams = Seams()
        seams.persistError = Boom()
        let result = try await restore(seams, expecting: nil)
        guard case .storageHandoffFailed = result else {
            Issue.record("expected storageHandoffFailed, got \(result)")
            return
        }
        seams.persistError = CancellationError()
        await #expect(throws: CancellationError.self) {
            _ = try await restore(seams, expecting: nil)
        }
    }

    // MARK: - Helpers

    private func restore(
        _ seams: Seams, bytes: Data = pngBytes, expecting: ExpectedCode?
    ) async throws -> DocumentImportResult {
        try await makeImporter(seams).restore(
            source: .data(bytes), displayLabel: "Saved name", expectedCode: expecting,
            persist: persistRecorder(seams))
    }

    private func storedReason(_ seams: Seams) -> BarcodeExtractionOutcome? {
        guard case .image(_, _, _, _, _, _, let reason, _)? = seams.persisted.first else { return nil }
        return reason
    }
}
