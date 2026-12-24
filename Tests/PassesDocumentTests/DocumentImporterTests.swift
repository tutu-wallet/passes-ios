import CoreGraphics
import Foundation
import PassesCore
import PassesPDFCore
import Testing

@testable import PassesDocument

// MARK: - Shared fixtures + seams (also used by DocumentImporterSourceReadTests)

let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4])
let pdfBytes = Data("%PDF-1.7\n%binary".utf8)
let webpBytes = Data("RIFF".utf8) + Data([0, 0, 0, 0]) + Data("WEBP".utf8) + Data([9, 9])
let secretPayload = "M1DOE/JANE       EABC123 SFOJFK"
let fixedWallClockMs: Int64 = 1_700_000_000_000

/// A blank bitmap standing in for a raster Walt produced.
func blankImage(width: Int = 4, height: Int = 3) -> CGImage {
    CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!.makeImage()!
}

/// Call-recording seams with benign defaults; each test overrides only the
/// arm it exercises (Android's importer() helper).
final class Seams: @unchecked Sendable {
    let lock = NSLock()
    var pdfCalls: [(bytes: Data, label: String)] = []
    var imageCalls: [(bytes: Data, maxPx: Int, withPreview: Bool)] = []
    var extractCalls: [Data] = []
    var persisted: [DocumentPersist] = []
    var telemetry: [String] = []
    var questions: [DocumentImportQuestion] = []
    var storedBeforeAsking = false
    var durations: [Int64] = []
    var clockMs: Int64 = 0
    var cancelsDuring: Stage?

    enum Stage: CaseIterable { case imageDecode, barcodeExtract }

    func cancelTask(if stage: Stage) {
        if cancelsDuring == stage { withUnsafeCurrentTask { $0?.cancel() } }
    }

    var pdfResult: PDFImportResult = .rejected(kind: .notAPdf)
    var imageOutcome = ImageDecodeOutcome.decoded(
        thumbnailBytes: Data([0xAA]), widthPx: 800, heightPx: 600, preview: nil)
    let preview = blankImage()
    var extractResult = BarcodeDecodeResult.noBarcodeFound
    var persistError: (any Error)?

    func record(_ line: String) {
        lock.lock()
        telemetry.append(line)
        lock.unlock()
    }
}

struct RecordingGuard: ImageImportTelemetryGuard {
    let seams: Seams
    func onImportStarted() { seams.record("started") }
    func onImportSucceeded(event: ImageImportSucceededEvent) {
        seams.lock.withLock { seams.durations.append(event.durationMillis) }
        seams.record("ok:\(event.format):\(event.widthPx):\(event.heightPx)")
    }
    func onImportFailed(event: ImageImportFailedEvent) {
        seams.lock.withLock { seams.durations.append(event.durationMillis) }
        seams.record("failed:\(event.outcome)")
    }
}

struct RecordingPdfGuard: DocumentTelemetryGuard {
    let seams: Seams
    func onImportStarted() { seams.record("pdf-started") }
    func onImportSucceeded(event: DocumentImportSucceededEvent) {
        seams.record("pdf-ok:\(event.pageCount)")
    }
    func onImportFailed(event: DocumentImportFailedEvent) {
        seams.record("pdf-failed:\(event.outcome)")
    }
    func onConsumerRenderFailed(reason: ConsumerRenderFailure) {
        seams.record("pdf-render-failed:\(reason)")
    }
}

func makeImporter(
    _ seams: Seams, maxBytes: Int = Int(PDFImportConfig.defaultMaxBytes)
) -> DefaultDocumentImporter {
    var config = DocumentImportConfig()
    config.maxBytes = maxBytes
    config.pdfConfig = PDFImportConfig(telemetryGuard: RecordingPdfGuard(seams: seams))
    config.imageTelemetryGuard = RecordingGuard(seams: seams)
    let deps = DefaultDocumentImporter.Deps(
        pdfImport: { bytes, label, confirm, persist in
            seams.lock.withLock { seams.pdfCalls.append((bytes, label)) }
            guard case .imported(let doc) = seams.pdfResult else { return seams.pdfResult }
            var chosen = label
            if let confirm { chosen = try await confirm(3, seams.preview) }
            try await persist(chosen, bytes, 3, Data([0xBB]), [])
            return .imported(
                doc: PDFDocument(
                    id: doc.id, displayLabel: chosen, byteCount: Int64(bytes.count), pageCount: 3,
                    importedAtEpochMs: doc.importedAtEpochMs))
        },
        imageDecode: { bytes, maxPx, withPreview in
            seams.lock.withLock { seams.imageCalls.append((bytes, maxPx, withPreview)) }
            seams.cancelTask(if: .imageDecode)
            guard case .decoded(let thumbnail, let width, let height, _, _) = seams.imageOutcome
            else { return seams.imageOutcome }
            return .decoded(
                thumbnailBytes: thumbnail, widthPx: width, heightPx: height,
                preview: withPreview ? seams.preview : nil)
        },
        barcodeExtract: { bytes in
            seams.lock.withLock { seams.extractCalls.append(bytes) }
            seams.cancelTask(if: .barcodeExtract)
            return seams.extractResult
        },
        now: { seams.lock.withLock { seams.clockMs } },
        wallClock: { fixedWallClockMs },
        idGenerator: { "fixed-id" }
    )
    return DefaultDocumentImporter(config: config, deps: deps)
}

func persistRecorder(_ seams: Seams) -> @Sendable (DocumentPersist) async throws -> Void {
    { value in
        if let error = seams.persistError { throw error }
        seams.lock.withLock { seams.persisted.append(value) }
    }
}

/// Records each question and answers it; `label` nil answers with the suggested name.
func answering(
    _ seams: Seams, label: String? = nil, keepCode: Bool = true
) -> @Sendable (DocumentImportQuestion) async throws -> DocumentImportAnswer {
    { question in
        seams.lock.withLock {
            seams.questions.append(question)
            seams.storedBeforeAsking = seams.storedBeforeAsking || !seams.persisted.isEmpty
        }
        return DocumentImportAnswer(label: label ?? question.label, keepCode: keepCode)
    }
}

extension DocumentImporter {
    /// `import` with a host that keeps what it is offered.
    func importKeeping(
        _ source: DocumentImportSource, seams: Seams, label: String = "P",
        lookForCode: Bool = true, keepCode: Bool = true
    ) async throws -> DocumentImportResult {
        try await `import`(
            source: source, displayLabel: label, lookForCode: lookForCode,
            confirm: answering(seams, keepCode: keepCode), persist: persistRecorder(seams))
    }
}

/// Sniff-and-branch orchestration (mirror of Android `DocumentImporterTest`): routing, rejection
/// mapping, the second decode over the same bytes, exactly-once persist and the degrade reasons.
@Suite("Document importer")
struct DocumentImporterTests {

    // MARK: - Branch routing

    @Test func pdfMagicRoutesToThePdfBackendAndForwardsOriginalBytesToPersist() async throws {
        let seams = Seams()
        seams.pdfResult = .imported(
            doc: PDFDocument(
                id: PDFDocumentId("p"), displayLabel: "Doc", byteCount: 16, pageCount: 3,
                importedAtEpochMs: 1))
        let result = try await makeImporter(seams).importKeeping(
            .data(pdfBytes), seams: seams, label: "Doc")

        guard case .importedPdf = result else {
            Issue.record("expected importedPdf, got \(result)")
            return
        }
        #expect(seams.pdfCalls.first?.bytes == pdfBytes)
        #expect(seams.pdfCalls.first?.label == "Doc")
        guard case .pdf(let label, let bytes, let thumb, let pageCount, _) = seams.persisted.first
        else {
            Issue.record("expected pdf persist, got \(seams.persisted)")
            return
        }
        #expect(label == "Doc")
        #expect(bytes == pdfBytes)
        #expect(thumb == Data([0xBB]))
        #expect(pageCount == 3)
        #expect(seams.imageCalls.isEmpty)
    }

    @Test func pdfBackendStorageHandoffFailureHoistsToTheSharedArm() async throws {
        let seams = Seams()
        seams.pdfResult = .rejected(kind: .storageHandoffFailed)
        let result = try await makeImporter(seams).importKeeping(
            .data(pdfBytes), seams: seams, label: "D")
        guard case .storageHandoffFailed = result else {
            Issue.record("expected storageHandoffFailed, got \(result)")
            return
        }
    }

    @Test func pdfBackendOtherRejectionMapsToPdfRejectedWithTheSameKind() async throws {
        let seams = Seams()
        seams.pdfResult = .rejected(kind: .rendererFailed)
        let result = try await makeImporter(seams).importKeeping(
            .data(pdfBytes), seams: seams, label: "D")
        guard case .pdfRejected(let kind) = result else {
            Issue.record("expected pdfRejected, got \(result)")
            return
        }
        #expect(kind == .rendererFailed)
    }

    @Test func imageMagicPersistsOriginalBytesWithDimensions() async throws {
        let seams = Seams()
        let result = try await makeImporter(seams).importKeeping(
            .data(pngBytes), seams: seams, label: "Pic")

        guard case .importedImage(let doc) = result else {
            Issue.record("expected importedImage, got \(result)")
            return
        }
        #expect(doc.widthPx == 800)
        #expect(doc.heightPx == 600)
        #expect(doc.byteCount == Int64(pngBytes.count))
        #expect(doc.importedAtEpochMs == fixedWallClockMs)
        #expect(doc.id.value == "fixed-id")
        #expect(seams.imageCalls.first?.maxPx == DocumentImportConfig.defaultMaxImageDecodePx)
        guard
            case .image(let label, let bytes, _, let format, let width, let height, let extraction, _) =
                seams.persisted.first
        else {
            Issue.record("expected image persist, got \(seams.persisted)")
            return
        }
        #expect(label == "Pic")
        #expect(bytes == pngBytes)
        #expect(format == .png)
        #expect(width == 800)
        #expect(height == 600)
        #expect(extraction == .noCodeFound)
        #expect(seams.telemetry == ["started", "ok:png:800:600"])
    }

    @Test func unrecognizedBytesReturnUnrecognizedAndTouchNoBackend() async throws {
        let seams = Seams()
        let result = try await makeImporter(seams).importKeeping(
            .data(Data([1, 2, 3, 4, 5, 6, 7, 8])), seams: seams, label: "X")
        guard case .unrecognized = result else {
            Issue.record("expected unrecognized, got \(result)")
            return
        }
        #expect(seams.pdfCalls.isEmpty)
        #expect(seams.imageCalls.isEmpty)
        #expect(seams.telemetry.isEmpty)
    }

    /// The §7 term: webp is enforced-unreachable AT THE SNIFF, the bytes never
    /// touch a codec (the image seam is not called), rejecting before any decode.
    @Test func webpSniffsButIsRejectedBeforeAnyDecode() async throws {
        let seams = Seams()
        let result = try await makeImporter(seams).importKeeping(
            .data(webpBytes), seams: seams, label: "W")
        guard case .imageRejected(let kind) = result else {
            Issue.record("expected imageRejected, got \(result)")
            return
        }
        #expect(kind == .notAnImage)
        #expect(seams.imageCalls.isEmpty)
        #expect(seams.extractCalls.isEmpty)
        #expect(seams.persisted.isEmpty)
        #expect(seams.telemetry == ["started", "failed:decode"])
    }

    // MARK: - Failure mapping + telemetry

    @Test func imageDecodeRejectionMapsToImageRejectedAndEmitsDecodeTelemetry() async throws {
        let seams = Seams()
        seams.imageOutcome = .rejected(.dimensionsTooLarge)
        let result = try await makeImporter(seams).importKeeping(
            .data(pngBytes), seams: seams, label: "P")
        guard case .imageRejected(let kind) = result else {
            Issue.record("expected imageRejected, got \(result)")
            return
        }
        #expect(kind == .dimensionsTooLarge)
        #expect(seams.persisted.isEmpty)
        #expect(seams.telemetry == ["started", "failed:decode"])
    }

    @Test func imagePersistFailureHoistsToStorageHandoffAndEmitsStorageTelemetry() async throws {
        struct Boom: Error {}
        let seams = Seams()
        seams.persistError = Boom()
        let result = try await makeImporter(seams).importKeeping(
            .data(pngBytes), seams: seams, label: "P")
        guard case .storageHandoffFailed = result else {
            Issue.record("expected storageHandoffFailed, got \(result)")
            return
        }
        #expect(seams.telemetry == ["started", "failed:storageHandoff"])
    }

    // MARK: - Composite

    @Test func imageWithBarcodeRoutesToCompositeAndPersistsPayloadAndFormat() async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: "LOYAL-42", format: .qr)
        let result = try await makeImporter(seams).importKeeping(
            .data(pngBytes), seams: seams, label: "Card")

        guard case .importedBarcodedImage(let doc) = result else {
            Issue.record("expected composite, got \(result)")
            return
        }
        #expect(doc.barcodePayload == "LOYAL-42")
        #expect(doc.barcodeFormat == .qr)
        #expect(doc.widthPx == 800)
        #expect(doc.byteCount == Int64(pngBytes.count))
        // The barcode seam saw the SAME once-read bytes the image seam did.
        #expect(seams.extractCalls.first == pngBytes)
        #expect(seams.imageCalls.first?.bytes == pngBytes)
        guard
            case .barcodedImage(_, let bytes, _, let format, _, _, let payload, let symbology, _) =
                seams.persisted.first
        else {
            Issue.record("expected barcodedImage persist, got \(seams.persisted)")
            return
        }
        #expect(bytes == pngBytes)
        #expect(format == .png)
        #expect(payload == "LOYAL-42")
        #expect(symbology == .qr)
    }

    @Test func imageWithNoBarcodeDegradesToPlainImage() async throws {
        let seams = Seams()
        seams.extractResult = .noBarcodeFound
        let result = try await makeImporter(seams).importKeeping(
            .data(pngBytes), seams: seams, label: "P")
        guard case .importedImage = result else {
            Issue.record("expected plain image, got \(result)")
            return
        }
        #expect(seams.persisted.first?.imageExtraction == .noCodeFound)
    }

    @Test func barcodeExtractionFailureDegradesToPlainImageRatherThanFailingImport() async throws {
        let seams = Seams()
        seams.extractResult = .decodeFailed(reason: .imageDecodeFailed)
        let result = try await makeImporter(seams).importKeeping(
            .data(pngBytes), seams: seams, label: "P")
        guard case .importedImage = result else {
            Issue.record("expected plain image, got \(result)")
            return
        }
        #expect(seams.persisted.first?.imageExtraction == .failed(reason: .imageDecodeFailed))
    }

    // MARK: - Degrade-reason distinctness

    @Test func timedOutAndOversizeExtractionsProduceDistinguishableReasonsAtTheSeam() async throws {
        let timedOut = await persistedImageExtraction(for: .decodeTimedOut)
        let oversize = await persistedImageExtraction(for: .imageTooLarge)
        #expect(timedOut == .failed(reason: .decodeTimedOut))
        #expect(oversize == .failed(reason: .imageTooLarge))
        #expect(timedOut != oversize)
        #expect(timedOut != .noCodeFound)
    }

    @Test func everyDecodeFailureReasonReachesTheSeamVerbatim() async throws {
        for reason in DecodeFailureReason.allCases {
            let extraction = await persistedImageExtraction(for: reason)
            #expect(extraction == .failed(reason: reason), "reason \(reason) was folded")
        }
    }

    @Test func aDeclinedReadDegradesToAPlainImageNamingItselfAndCarryingNoPayload() async throws {
        let seams = Seams()
        seams.extractResult = .decodedBarcode(payload: secretPayload, format: .pdf417)
        let result = try await makeImporter(seams).importKeeping(
            .data(pngBytes), seams: seams, label: "P", keepCode: false)
        guard case .importedImage = result else {
            Issue.record("expected plain image, got \(result)")
            return
        }
        let persisted = try #require(seams.persisted.first)
        #expect(persisted.imageExtraction == .declined)
        // Structural PII lock: the degrade seam never carries the payload (a BCBP
        // payload holds passenger name + PNR).
        #expect(!String(describing: persisted).contains(secretPayload))
    }

    @Test func pdfWithEmbeddedBytesNeverRunsBarcodeExtraction() async throws {
        let seams = Seams()
        seams.pdfResult = .rejected(kind: .rendererFailed)
        _ = try await makeImporter(seams).importKeeping(.data(pdfBytes), seams: seams)
        #expect(seams.extractCalls.isEmpty)
    }

    // MARK: - Helpers

    private func persistedImageExtraction(
        for reason: DecodeFailureReason
    ) async -> BarcodeExtractionOutcome? {
        let seams = Seams()
        seams.extractResult = .decodeFailed(reason: reason)
        _ = try? await makeImporter(seams).importKeeping(
            .data(pngBytes), seams: seams, label: "P")
        return seams.persisted.first?.imageExtraction
    }
}

extension DocumentPersist {
    /// The image arm's extraction outcome, for assertions.
    fileprivate var imageExtraction: BarcodeExtractionOutcome? {
        if case .image(_, _, _, _, _, _, let extraction, _) = self { return extraction }
        return nil
    }
}
