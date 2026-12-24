import CoreGraphics
import Foundation
import ImageIO
import PassesBarcode
import PassesCore
import PassesImage
import PassesPDF
import PassesPDFCore
import UniformTypeIdentifiers

/// Production factory. The concrete importer is package-private so the
/// backend seams stay off the public surface (sibling of `makePDFImporter`).
public func makeDocumentImporter(
    config: DocumentImportConfig = DocumentImportConfig()
) -> any DocumentImporter {
    // NO config argument: the §7 allowlists, caps and wait budget stay the
    // defaults (pinned by PassesDocumentGuardTests).
    makeDocumentImporter(config: config, barcodeDecoder: VisionBarcodeImageDecoder())
}

/// Test seam: the same importer over injected decoders.
func makeDocumentImporter(
    config: DocumentImportConfig, barcodeDecoder: any BarcodeImageDecoder,
    imageDecoder: any BoundedImageDecoder = makeBoundedImageDecoder()
) -> any DocumentImporter {
    // The concrete type: the importer's question is not part of the public `PDFImporter`.
    let pdfImporter = DefaultPDFImporter(config: config.pdfConfig)
    let deps = DefaultDocumentImporter.Deps(
        pdfImport: { bytes, label, confirm, persist in
            try await pdfImporter.import(
                source: .data(bytes), displayLabel: label, confirm: confirm,
                persist: { label, pdfBytes, pageCount, thumbnailBytes, pageRasters in
                    try await persist(label, pdfBytes, pageCount, thumbnailBytes, pageRasters)
                })
        },
        imageDecode: { bytes, maxPx, withPreview in
            // The raster is Walt-produced (already decoded and bounded), so the
            // in-process PNG encode never runs a codec over hostile bytes.
            let result = await imageDecoder.decode(
                source: .data(bytes), maxWidthPx: maxPx, maxHeightPx: maxPx)
            switch result {
            case .rejected(let kind):
                return .rejected(kind)
            case .ok(let raster):
                guard let thumbnail = encodePng(raster.image) else {
                    return .rejected(.decodeFailed)
                }
                return .decoded(
                    thumbnailBytes: thumbnail, widthPx: raster.widthPx, heightPx: raster.heightPx,
                    preview: withPreview ? scaledToPreview(raster.image, turnToFit: true) : nil,
                    listThumbnail: makeListThumbnail(of: raster.image))
            }
        },
        barcodeExtract: { bytes in
            // The second decode, over the same once-read bytes, on the bounded barcode read lane.
            await barcodeDecoder.decode(source: .data(bytes))
        }
    )
    return DefaultDocumentImporter(config: config, deps: deps)
}

/// The pdf backend's persist shape, adapted onto `DocumentPersist.pdf`.
typealias PdfPersistAdapter =
    @Sendable (
        _ label: String, _ pdfBytes: Data, _ pageCount: Int, _ thumbnailBytes: Data,
        _ pageRasters: [StoredPageRaster]
    ) async throws -> Void

/// The pdf backend's question, answered with the label to store.
typealias PdfConfirmAdapter = @Sendable (_ pageCount: Int, _ preview: CGImage) async throws -> String

/// The image seam's collapsed value: the encoded Walt-produced thumbnail, the dimensions, the preview
/// where the host is to be asked, and the list's picture where the thumbnail is larger than its box.
enum ImageDecodeOutcome: Sendable {
    case decoded(
        thumbnailBytes: Data, widthPx: Int, heightPx: Int, preview: CGImage?,
        listThumbnail: StoredPageRaster? = nil)
    case rejected(ImageDecodeRejectedKind)
}

/// Only the distilled `(payload, format)` or a payload-free reason crosses the decode seam.
enum BarcodeExtraction {
    case confirmed(payload: String, format: ScannableFormat)
    case degraded(BarcodeExtractionOutcome)
}

extension BarcodeExtraction: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        switch self {
        case .confirmed(let payload, let format):
            return "BarcodeExtraction.confirmed(payload: <redacted \(payload.count) chars>, format: \(format))"
        case .degraded(let outcome):
            return "BarcodeExtraction.degraded(\(outcome))"
        }
    }

    var debugDescription: String { description }
}

struct DefaultDocumentImporter: DocumentImporter {
    /// The backend and clock seams in one record, like `DefaultPDFImporter.Deps`.
    /// The backends have no defaults: they are built from the config.
    struct Deps: Sendable {
        let pdfImport:
            @Sendable (Data, String, PdfConfirmAdapter?, @escaping PdfPersistAdapter) async throws
                -> PDFImportResult
        let imageDecode: @Sendable (Data, Int, Bool) async -> ImageDecodeOutcome
        let barcodeExtract: @Sendable (Data) async -> BarcodeDecodeResult
        /// Monotonic millis, for telemetry durations only.
        let now: @Sendable () -> Int64
        /// Epoch millis, for `importedAtEpochMs` only.
        let wallClock: @Sendable () -> Int64
        let idGenerator: @Sendable () -> String

        init(
            pdfImport:
                @escaping @Sendable (Data, String, PdfConfirmAdapter?, @escaping PdfPersistAdapter)
                async throws -> PDFImportResult,
            imageDecode: @escaping @Sendable (Data, Int, Bool) async -> ImageDecodeOutcome,
            barcodeExtract: @escaping @Sendable (Data) async -> BarcodeDecodeResult,
            now: @escaping @Sendable () -> Int64 = { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) },
            wallClock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
            idGenerator: @escaping @Sendable () -> String = { UUID().uuidString }
        ) {
            self.pdfImport = pdfImport
            self.imageDecode = imageDecode
            self.barcodeExtract = barcodeExtract
            self.now = now
            self.wallClock = wallClock
            self.idGenerator = idGenerator
        }
    }

    let config: DocumentImportConfig
    let deps: Deps

    func `import`(
        source: DocumentImportSource,
        displayLabel: String,
        lookForCode: Bool,
        confirm: @escaping @Sendable (DocumentImportQuestion) async throws -> DocumentImportAnswer,
        persist: @escaping @Sendable (DocumentPersist) async throws -> Void
    ) async throws -> DocumentImportResult {
        try await route(
            source: source, displayLabel: displayLabel,
            decider: .host(lookForCode: lookForCode, confirm: confirm), persist: persist)
    }

    func restore(
        source: DocumentImportSource,
        displayLabel: String,
        expectedCode: ExpectedCode?,
        persist: @escaping @Sendable (DocumentPersist) async throws -> Void
    ) async throws -> DocumentImportResult {
        try await route(
            source: source, displayLabel: displayLabel, decider: .walletFile(expectedCode),
            persist: persist)
    }

    /// Who says what is kept: the host, asked once, or the wallet file being restored.
    private enum Decider {
        case host(
            lookForCode: Bool,
            confirm: @Sendable (DocumentImportQuestion) async throws -> DocumentImportAnswer)
        case walletFile(ExpectedCode?)
    }

    private func route(
        source: DocumentImportSource, displayLabel: String, decider: Decider,
        persist: @escaping @Sendable (DocumentPersist) async throws -> Void
    ) async throws -> DocumentImportResult {
        // One bounded read: a backend receives this exact buffer, never a second read of the source.
        let startedAt = deps.now()
        let bytes: Data
        switch await readBounded(source) {
        case .unavailable:
            return .sourceUnreadable
        case .oversized(let prefix):
            return rejectOversized(prefix: prefix, durationMillis: deps.now() - startedAt)
        case .bytes(let read):
            bytes = read
        }
        if isPDFHeader(bytes) {
            return try await importPdf(
                bytes: bytes, displayLabel: displayLabel, decider: decider, persist: persist)
        }
        if let format = sniffImageFormat(bytes) {
            return try await importImage(
                bytes: bytes, format: format, displayLabel: displayLabel, decider: decider,
                persist: persist)
        }
        return .unrecognized
    }

    /// Over-cap sources are refused here by their prefix's sniff: a backend with a higher cap would
    /// store truncated bytes as the original. Each arm emits its backend's own oversize events.
    private func rejectOversized(prefix: Data, durationMillis: Int64) -> DocumentImportResult {
        if isPDFHeader(prefix) {
            let pdfGuard = config.pdfConfig.telemetryGuard
            pdfGuard.onImportStarted()
            pdfGuard.onImportFailed(
                event: DocumentImportFailedEvent(
                    outcome: .oversizedAtImport, durationMillis: durationMillis))
            return .pdfRejected(.oversizedAtImport)
        }
        if let format = sniffImageFormat(prefix) {
            let guardHook = config.imageTelemetryGuard
            guardHook.onImportStarted()
            guardHook.onImportFailed(
                event: ImageImportFailedEvent(outcome: .decode, durationMillis: durationMillis))
            // An over-cap webp reports the same arm its under-cap path does.
            return .imageRejected(format == .webp ? .notAnImage : .oversizedAtImport)
        }
        return .oversizedUnrecognized
    }

    // MARK: - PDF branch

    private func importPdf(
        bytes: Data, displayLabel: String, decider: Decider,
        persist: @escaping @Sendable (DocumentPersist) async throws -> Void
    ) async throws -> DocumentImportResult {
        let adapter: PdfPersistAdapter = { label, pdfBytes, pageCount, thumbnailBytes, pageRasters in
            try await persist(
                .pdf(
                    label: label, bytes: pdfBytes, thumbnailBytes: thumbnailBytes,
                    pageCount: pageCount, pageRasters: pageRasters))
        }
        var question: PdfConfirmAdapter?
        if case .host(_, let confirm) = decider {
            let byteCount = Int64(bytes.count)
            question = { pageCount, preview in
                try await confirm(
                    DocumentImportQuestion(
                        label: displayLabel, byteCount: byteCount, preview: preview,
                        content: .pdf(pageCount: pageCount))
                ).label
            }
        }
        let result = try await deps.pdfImport(bytes, displayLabel, question, adapter)
        switch result {
        case .imported(let doc):
            return .importedPdf(doc)
        case .rejected(let kind):
            // The one translated kind, so a storage failure reads identically
            // across document kinds; everything else rides through verbatim.
            return kind == .storageHandoffFailed ? .storageHandoffFailed : .pdfRejected(kind)
        }
    }

    // MARK: - Image branch

    private func importImage(
        bytes: Data, format: ImageFormat, displayLabel: String, decider: Decider,
        persist: @escaping @Sendable (DocumentPersist) async throws -> Void
    ) async throws -> DocumentImportResult {
        let startedAt = deps.now()
        let guardHook = config.imageTelemetryGuard
        guardHook.onImportStarted()

        // §7: webp is refused at the sniff, so its bytes never reach a codec.
        if format == .webp {
            guardHook.onImportFailed(
                event: ImageImportFailedEvent(outcome: .decode, durationMillis: deps.now() - startedAt))
            return .imageRejected(.notAnImage)
        }

        let asksHost: Bool
        if case .host = decider { asksHost = true } else { asksHost = false }
        let decoded: DecodedImage
        switch await deps.imageDecode(bytes, config.maxImageDecodePx, asksHost) {
        case .rejected(let kind):
            guardHook.onImportFailed(
                event: ImageImportFailedEvent(outcome: .decode, durationMillis: deps.now() - startedAt))
            return .imageRejected(kind)
        // A host is never skipped past its question.
        case .decoded(_, _, _, nil, _) where asksHost:
            guardHook.onImportFailed(
                event: ImageImportFailedEvent(outcome: .decode, durationMillis: deps.now() - startedAt))
            return .imageRejected(.decodeFailed)
        case .decoded(let thumbnailBytes, let widthPx, let heightPx, let preview, let listThumbnail):
            decoded = DecodedImage(
                thumbnailBytes: thumbnailBytes, widthPx: widthPx, heightPx: heightPx,
                preview: preview, listThumbnail: listThumbnail)
        }

        // The code is read before anyone is asked, so the question can carry it.
        let offer: CodeOffer
        var extraction: BarcodeExtraction
        switch decider {
        case .host(let lookForCode, _):
            offer = lookForCode ? offerOf(await deps.barcodeExtract(bytes)) : .none(.notAttempted)
            extraction = kept(offer, keepCode: false)
        case .walletFile(let expected):
            offer = .none(.notAttempted)
            extraction = await matchWalletFile(expected, bytes: bytes)
        }

        let byteCount = Int64(bytes.count)
        // The user's own time over the question is no part of an import's duration.
        var waited: Int64 = 0
        var label = displayLabel
        do {
            // The bounded waits above return values rather than throwing, so a
            // cancellation raised during them is surfaced here.
            try Task.checkCancellation()
            if case .host(_, let confirm) = decider, let preview = decoded.preview {
                let question = DocumentImportQuestion(
                    label: displayLabel, byteCount: byteCount, preview: preview,
                    content: .image(
                        format: format, widthPx: decoded.widthPx, heightPx: decoded.heightPx,
                        code: offer))
                let askedAt = deps.now()
                defer { waited = deps.now() - askedAt }
                let answer = try await confirm(question)
                label = answer.label
                extraction = kept(offer, keepCode: answer.keepCode)
                try Task.checkCancellation()
            }
            try await persist(
                buildPersist(
                    extraction: extraction, label: label, bytes: bytes, decoded: decoded,
                    format: format))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guardHook.onImportFailed(
                event: ImageImportFailedEvent(
                    outcome: .storageHandoff, durationMillis: deps.now() - startedAt - waited))
            return .storageHandoffFailed
        }

        guardHook.onImportSucceeded(
            event: ImageImportSucceededEvent(
                byteCount: byteCount, format: format, widthPx: decoded.widthPx,
                heightPx: decoded.heightPx, durationMillis: deps.now() - startedAt - waited))
        return buildImportedResult(
            extraction: extraction, label: label, byteCount: byteCount, decoded: decoded)
    }

    private struct DecodedImage {
        let thumbnailBytes: Data
        let widthPx: Int
        let heightPx: Int
        let preview: CGImage?
        let listThumbnail: StoredPageRaster?
    }

    /// A host can keep or leave the code offered, and cannot keep one that was not.
    private func kept(_ offer: CodeOffer, keepCode: Bool) -> BarcodeExtraction {
        switch offer {
        case .none(let reason):
            return .degraded(reason)
        case .found(let payload, let format):
            return keepCode ? .confirmed(payload: payload, format: format) : .degraded(.declined)
        }
    }

    // A code the validator refuses is kept too: a backup comes back as it was.
    private func matchWalletFile(_ expected: ExpectedCode?, bytes: Data) async -> BarcodeExtraction {
        guard let expected else { return .degraded(.notAttempted) }
        switch await deps.barcodeExtract(bytes) {
        case .noBarcodeFound:
            return .degraded(.noCodeFound)
        case .decodeFailed(let reason):
            return .degraded(.failed(reason: reason))
        case .decodedBarcode(let payload, let format):
            // Bytes, since `String ==` calls canonically equivalent text equal.
            guard format == expected.format, payload.utf8.elementsEqual(expected.payload.utf8)
            else { return .degraded(.declined) }
            return .confirmed(payload: payload, format: format)
        }
    }

    private func buildPersist(
        extraction: BarcodeExtraction, label: String, bytes: Data, decoded: DecodedImage,
        format: ImageFormat
    ) -> DocumentPersist {
        switch extraction {
        case .confirmed(let payload, let symbology):
            return .barcodedImage(
                label: label, bytes: bytes, thumbnailBytes: decoded.thumbnailBytes,
                format: format, widthPx: decoded.widthPx, heightPx: decoded.heightPx,
                barcodePayload: payload, barcodeFormat: symbology,
                listThumbnail: decoded.listThumbnail)
        case .degraded(let outcome):
            return .image(
                label: label, bytes: bytes, thumbnailBytes: decoded.thumbnailBytes,
                format: format, widthPx: decoded.widthPx, heightPx: decoded.heightPx,
                barcodeExtraction: outcome, listThumbnail: decoded.listThumbnail)
        }
    }

    /// Id and importedAt are stamped POST-persist; the consumer's storage layer
    /// assigns its own row identity, this id names the returned model only.
    private func buildImportedResult(
        extraction: BarcodeExtraction, label: String, byteCount: Int64, decoded: DecodedImage
    ) -> DocumentImportResult {
        switch extraction {
        case .confirmed(let payload, let symbology):
            return .importedBarcodedImage(
                BarcodedImageDocument(
                    id: BarcodedImageDocumentId(deps.idGenerator()), displayLabel: label,
                    byteCount: byteCount, widthPx: decoded.widthPx, heightPx: decoded.heightPx,
                    barcodePayload: payload, barcodeFormat: symbology,
                    importedAtEpochMs: deps.wallClock()))
        case .degraded:
            return .importedImage(
                ImageDocument(
                    id: ImageDocumentId(deps.idGenerator()), displayLabel: label,
                    byteCount: byteCount, widthPx: decoded.widthPx, heightPx: decoded.heightPx,
                    importedAtEpochMs: deps.wallClock()))
        }
    }

    // MARK: - Bounded read

    /// Reads at most `maxBytes + 1` bytes, so an over-cap source is seen but never buffered whole.
    /// `.fileURL` is read off the cooperative pool under `config.sourceReadTimeout`.
    private func readBounded(_ source: DocumentImportSource) async -> BoundedSourceRead {
        let maxBytes = config.maxBytes
        switch source {
        case .data(let data):
            return data.count > maxBytes
                ? .oversized(prefix: data.prefix(maxBytes + 1)) : .bytes(data)
        case .fileURL(let url):
            // The arm's name is a claim `URL` cannot enforce (the sibling
            // importers' guard); a non-file scheme is refused before any open.
            guard url.isFileURL else { return .unavailable }
            return await withSourceReadDeadline(
                config.sourceReadTimeout, timeoutValue: .unavailable
            ) {
                Self.blockingFileRead(url: url, maxBytes: maxBytes)
            }
        }
    }

    private static func blockingFileRead(url: URL, maxBytes: Int) -> BoundedSourceRead {
        // O_NONBLOCK so a FIFO cannot park the thread at open(); only a regular file proceeds, then
        // the flag is cleared so it reads normally under the deadline.
        let fd = open(url.path, O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else { return .unavailable }
        var status = stat()
        guard fstat(fd, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            return .unavailable
        }
        _ = fcntl(fd, F_SETFL, 0)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        // Saturating: a Int.max cap cannot trap the +1 into a crash.
        let ceiling = maxBytes < Int.max ? maxBytes + 1 : Int.max
        let chunkSize = 64 * 1024
        var bytes = Data()
        do {
            while bytes.count < ceiling {
                guard
                    let chunk = try handle.read(upToCount: min(chunkSize, ceiling - bytes.count)),
                    !chunk.isEmpty
                else { break }
                bytes.append(chunk)
            }
        } catch {
            return .unavailable
        }
        return bytes.count > maxBytes ? .oversized(prefix: bytes) : .bytes(bytes)
    }
}

/// The raster scaled into the list box, the one page 0 of a PDF is drawn into, aspect kept. Nil where the
/// raster already fits, or cannot be scaled: a list picture never fails an import.
private func makeListThumbnail(of raster: CGImage) -> StoredPageRaster? {
    let width = DefaultPDFImporter.thumbWidthPx
    let height = DefaultPDFImporter.thumbHeightPx
    guard raster.width > width || raster.height > height,
        let scaled = scaledToFit(raster, maxWidth: width, maxHeight: height),
        let png = encodePng(scaled)
    else { return nil }
    return StoredPageRaster(pngBytes: png, widthPx: scaled.width, heightPx: scaled.height)
}

/// PNG-encode a Walt-produced raster (never hostile bytes) for the thumbnail.
private func encodePng(_ image: CGImage) -> Data? {
    let out = NSMutableData()
    guard
        let destination = CGImageDestinationCreateWithData(
            out, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return out as Data
}
