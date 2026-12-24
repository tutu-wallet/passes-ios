import CoreGraphics
import Foundation
import PassesCore
import PassesPDFCore
import Testing

@testable import PassesDocument

private struct HostCrashed: Error {}

private let importedPdfResult = PDFImportResult.imported(
    doc: PDFDocument(
        id: PDFDocumentId("p"), displayLabel: "Doc", byteCount: 16, pageCount: 3,
        importedAtEpochMs: 1))

/// The one question `import` asks: when, with what, and what its answer decides.
@Suite("Document import question")
struct DocumentImportQuestionTests {

    @Test func anImageIsAskedAboutOnceWithEverythingBeforeAnythingIsStored() async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: "LOYAL-42", format: .qr)
        _ = try await makeImporter(seams).importKeeping(.data(pngBytes), seams: seams, label: "Card")

        #expect(seams.questions.count == 1)
        #expect(!seams.storedBeforeAsking)
        #expect(seams.imageCalls.map(\.withPreview) == [true])
        let question = try #require(seams.questions.first)
        #expect(question.label == "Card")
        #expect(question.byteCount == Int64(pngBytes.count))
        #expect(question.preview === seams.preview)
        guard case .image(let format, let width, let height, let code) = question.content,
            case .found(let payload, let symbology) = code
        else {
            Issue.record("expected an image question with a code, got \(question.content)")
            return
        }
        #expect(format == .png)
        #expect(width == 800)
        #expect(height == 600)
        #expect(payload == "LOYAL-42")
        #expect(symbology == .qr)
    }

    @Test func aPdfIsAskedAboutOnceWithItsPageCount() async throws {
        let seams = Seams()
        seams.pdfResult = importedPdfResult
        _ = try await makeImporter(seams).importKeeping(.data(pdfBytes), seams: seams, label: "Doc")

        #expect(seams.questions.count == 1)
        #expect(!seams.storedBeforeAsking)
        let question = try #require(seams.questions.first)
        #expect(question.label == "Doc")
        #expect(question.byteCount == Int64(pdfBytes.count))
        #expect(question.preview === seams.preview)
        guard case .pdf(let pageCount) = question.content else {
            Issue.record("expected a pdf question, got \(question.content)")
            return
        }
        #expect(pageCount == 3)
    }

    @Test(arguments: [pngBytes, pdfBytes])
    func theAnsweredNameIsWhatIsStoredAndReturned(bytes: Data) async throws {
        let seams = Seams()
        seams.pdfResult = importedPdfResult
        let result = try await makeImporter(seams).import(
            source: .data(bytes), displayLabel: "Suggested", lookForCode: true,
            confirm: answering(seams, label: "Chosen"), persist: persistRecorder(seams))

        #expect(seams.persisted.map(\.label) == ["Chosen"])
        switch result {
        case .importedPdf(let doc): #expect(doc.displayLabel == "Chosen")
        case .importedImage(let doc): #expect(doc.displayLabel == "Chosen")
        default: Issue.record("expected an imported arm, got \(result)")
        }
    }

    @Test func theAnsweredNameReachesACompositeToo() async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: "LOYAL-42", format: .qr)
        let result = try await makeImporter(seams).import(
            source: .data(pngBytes), displayLabel: "Suggested", lookForCode: true,
            confirm: answering(seams, label: "Chosen"), persist: persistRecorder(seams))
        guard case .importedBarcodedImage(let doc) = result else {
            Issue.record("expected composite, got \(result)")
            return
        }
        #expect(doc.displayLabel == "Chosen")
        #expect(seams.persisted.map(\.label) == ["Chosen"])
    }

    @Test func aRejectionIsNeverAskedAbout() async throws {
        let seams = Seams()
        seams.imageOutcome = .rejected(.dimensionsTooLarge)
        seams.pdfResult = .rejected(kind: .encrypted)
        let importer = makeImporter(seams, maxBytes: 64)
        var oversized = pngBytes
        oversized.append(Data(repeating: 0, count: 100))
        let sources: [DocumentImportSource] = [
            .data(pngBytes), .data(pdfBytes), .data(webpBytes), .data(oversized),
            .data(Data([1, 2, 3])), .fileURL(URL(fileURLWithPath: "/nonexistent/x")),
        ]
        for source in sources {
            _ = try await importer.importKeeping(source, seams: seams)
        }
        #expect(seams.questions.isEmpty)
        #expect(seams.persisted.isEmpty)
    }

    // MARK: - The code offered

    @Test func withoutLookingForACodeNoBarcodeDecodeRuns() async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: "WOULD-BE-FOUND", format: .qr)
        let result = try await makeImporter(seams).importKeeping(
            .data(pngBytes), seams: seams, lookForCode: false)

        #expect(seams.extractCalls.isEmpty)
        #expect(offeredReason(seams) == .notAttempted)
        #expect(storedReason(seams) == .notAttempted)
        guard case .importedImage = result else {
            Issue.record("expected plain image, got \(result)")
            return
        }
    }

    @Test func leavingTheCodeOutOfTheAnswerStoresAPlainImage() async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: secretPayload, format: .pdf417)
        let result = try await makeImporter(seams).importKeeping(
            .data(pngBytes), seams: seams, keepCode: false)
        guard case .importedImage = result else {
            Issue.record("expected plain image, got \(result)")
            return
        }
        #expect(storedReason(seams) == .declined)
    }

    @Test(arguments: [
        BarcodeDecodeResult.noBarcodeFound, .decodeFailed(reason: .decodeTimedOut),
    ])
    func keepingACodeThatWasNotOfferedKeepsNothing(read: BarcodeDecodeResult) async throws {
        let seams = Seams()
        seams.extractResult = read
        _ = try await makeImporter(seams).importKeeping(.data(pngBytes), seams: seams)
        let expected: BarcodeExtractionOutcome =
            read == .noBarcodeFound ? .noCodeFound : .failed(reason: .decodeTimedOut)
        #expect(offeredReason(seams) == expected)
        #expect(storedReason(seams) == expected)
    }

    /// A control and a bidi character the card validator refuses, and a QR payload it
    /// admits whose 3000 bytes the encoder cannot hold.
    @Test(arguments: [
        ("A\u{0}B", ScannableFormat.qr), ("A\u{202E}B", .qr), ("   ", .qr),
        (String(repeating: "é", count: 1500), .qr), ("12AB", .ean13),
    ])
    func aCodeNoSurfaceCouldDrawIsNotOfferedAndCannotBeKept(
        payload: String, format: ScannableFormat
    ) async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: payload, format: format)
        let result = try await makeImporter(seams).importKeeping(.data(pngBytes), seams: seams)

        #expect(offeredReason(seams) == .cannotBeDrawn)
        #expect(storedReason(seams) == .cannotBeDrawn)
        guard case .importedImage = result else {
            Issue.record("expected plain image, got \(result)")
            return
        }
    }

    @Test func theOfferIsTheDecodersReadingUntrimmed() async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: "  MEMBER 7 \n", format: .code128)
        // The validator judges the trimmed payload, so the newline at the end does not refuse it.
        let result = try await makeImporter(seams).importKeeping(.data(pngBytes), seams: seams)
        guard case .importedBarcodedImage(let doc) = result else {
            Issue.record("expected composite, got \(result)")
            return
        }
        #expect(doc.barcodePayload == "  MEMBER 7 \n")
    }

    // MARK: - Stopping

    @Test(arguments: [pngBytes, pdfBytes])
    func cancellingFromTheQuestionIsRethrownAndStoresNothing(bytes: Data) async {
        let seams = Seams()
        seams.pdfResult = importedPdfResult
        await #expect(throws: CancellationError.self) {
            _ = try await makeImporter(seams).import(
                source: .data(bytes), displayLabel: "P", lookForCode: true,
                confirm: { _ in throw CancellationError() }, persist: persistRecorder(seams))
        }
        #expect(seams.persisted.isEmpty)
    }

    /// The PDF arm's own handling is the PDF importer's, tested there.
    @Test func anyOtherThrowFromTheQuestionIsAStorageHandoffFailure() async throws {
        let seams = Seams()
        let result = try await makeImporter(seams).import(
            source: .data(pngBytes), displayLabel: "P", lookForCode: true,
            confirm: { _ in throw HostCrashed() }, persist: persistRecorder(seams))
        guard case .storageHandoffFailed = result else {
            Issue.record("expected storageHandoffFailed, got \(result)")
            return
        }
        #expect(seams.persisted.isEmpty)
        #expect(seams.telemetry == ["started", "failed:storageHandoff"])
    }

    @Test(arguments: Seams.Stage.allCases)
    func aTaskCancelledBeforeTheQuestionIsNeverAskedAndStoresNothing(stage: Seams.Stage) async {
        let seams = Seams()
        seams.cancelsDuring = stage
        let task = Task {
            try await makeImporter(seams).importKeeping(.data(pngBytes), seams: seams)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(seams.questions.isEmpty)
        #expect(seams.persisted.isEmpty)
    }

    @Test func aTaskCancelledWhileTheUserThinksStoresNothing() async {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: secretPayload, format: .pdf417)
        let task = Task {
            try await makeImporter(seams).import(
                source: .data(pngBytes), displayLabel: "P", lookForCode: true,
                confirm: { question in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return DocumentImportAnswer(label: question.label, keepCode: true)
                },
                persist: persistRecorder(seams))
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(seams.persisted.isEmpty)
    }

    @Test func aCancellationFromPersistIsRethrown() async {
        let seams = Seams()
        seams.persistError = CancellationError()
        await #expect(throws: CancellationError.self) {
            _ = try await makeImporter(seams).importKeeping(.data(pngBytes), seams: seams)
        }
    }

    @Test(arguments: [false, true])
    func theTimeOverTheQuestionIsNoPartOfTheDuration(persistFails: Bool) async throws {
        let seams = Seams()
        seams.persistError = persistFails ? HostCrashed() : nil
        _ = try await makeImporter(seams).import(
            source: .data(pngBytes), displayLabel: "P", lookForCode: true,
            confirm: { question in
                seams.lock.withLock { seams.clockMs += 60_000 }
                return DocumentImportAnswer(label: question.label, keepCode: true)
            },
            persist: { value in
                seams.lock.withLock { seams.clockMs += 7 }
                try await persistRecorder(seams)(value)
            })
        #expect(seams.durations == [7])
    }

    // MARK: - Payload redaction

    @Test func noTypeThatCanHoldAPayloadPrintsIt() async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: secretPayload, format: .pdf417)
        let result = try await makeImporter(seams).importKeeping(.data(pngBytes), seams: seams)
        let question = try #require(seams.questions.first)
        let persisted = try #require(seams.persisted.first)
        guard case .image(_, _, _, let offer) = question.content,
            case .importedBarcodedImage(let doc) = result
        else {
            Issue.record("expected a composite, got \(result)")
            return
        }
        #expect(doc.barcodePayload == secretPayload, "the VALUE still carries it")

        let holders: [(String, Any)] = [
            ("CodeOffer", offer), ("Content", question.content), ("Question", question),
            ("ExpectedCode", ExpectedCode(payload: secretPayload, format: .pdf417)),
            ("Result", result), ("Persist", persisted), ("Document", doc),
            ("nested", [Optional(offer)]),
            ("Extraction", BarcodeExtraction.confirmed(payload: secretPayload, format: .pdf417)),
            ("Decode", BarcodeDecodeResult.decodedBarcode(payload: secretPayload, format: .pdf417)),
        ]
        for (name, value) in holders {
            #expect(!String(describing: value).contains(secretPayload), "\(name) describing")
            #expect(!String(reflecting: value).contains(secretPayload), "\(name) reflecting")
            #expect(!"\(value)".contains(secretPayload), "\(name) interpolated")
        }
        let expected = ExpectedCode(payload: secretPayload, format: .pdf417)
        #expect(!"\(offer) \(expected) \(result)".contains(secretPayload))
    }

    // MARK: - Helpers

    private func offeredReason(_ seams: Seams) -> BarcodeExtractionOutcome? {
        guard case .image(_, _, _, let code)? = seams.questions.first?.content,
            case .none(let reason) = code
        else { return nil }
        return reason
    }

    private func storedReason(_ seams: Seams) -> BarcodeExtractionOutcome? {
        guard case .image(_, _, _, _, _, _, let reason, _)? = seams.persisted.first else { return nil }
        return reason
    }
}
