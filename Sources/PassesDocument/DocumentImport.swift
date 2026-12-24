import Foundation
import PassesCore
import PassesImage
import PassesPDFCore

/// The single import entry point for user documents (mirror of Android `DocumentImporter`): one bounded
/// read, a byte-0 sniff, the PDF or image backend, then one `persist` on success and none on a rejection.
public protocol DocumentImporter: Sendable {
    /// Asks `confirm` once, then `persist`s the answer; `lookForCode` has an image read for a code, not a PDF.
    /// A cancellation, the task's own included, is rethrown; any other throw from either is `storageHandoffFailed`.
    func `import`(
        source: DocumentImportSource,
        displayLabel: String,
        lookForCode: Bool,
        confirm: @escaping @Sendable (DocumentImportQuestion) async throws -> DocumentImportAnswer,
        persist: @escaping @Sendable (DocumentPersist) async throws -> Void
    ) async throws -> DocumentImportResult

    /// For a wallet file, asking nobody: a code is kept only where the decoder reads the payload, byte
    /// for byte, and format of `expectedCode`; with nil none is looked for. Otherwise as `import`.
    func restore(
        source: DocumentImportSource,
        displayLabel: String,
        expectedCode: ExpectedCode?,
        persist: @escaping @Sendable (DocumentPersist) async throws -> Void
    ) async throws -> DocumentImportResult
}

/// The code a wallet file says its image carries.
public struct ExpectedCode: Sendable {
    public let payload: String
    public let format: ScannableFormat

    public init(payload: String, format: ScannableFormat) {
        self.payload = payload
        self.format = format
    }
}

extension ExpectedCode: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "ExpectedCode(payload: <redacted \(payload.count) chars>, format: \(format))"
    }

    public var debugDescription: String { description }
}

/// The caller owns the source, security-scoped access to a picker URL included. An over-cap source is
/// read to `maxBytes + 1` and refused by the importer, so truncated bytes never reach `persist`.
public enum DocumentImportSource: Sendable {
    case fileURL(URL)
    case data(Data)
}

public struct DocumentImportConfig: Sendable {
    /// Ceiling for the single bounded source read; matches the backends' caps.
    public var maxBytes: Int
    public var pdfConfig: PDFImportConfig
    public var imageTelemetryGuard: any ImageImportTelemetryGuard
    /// Square bound on the display raster: aspect kept, never upscaled, and 2048 x 2048 is the
    /// decoder's own 4 MP ceiling.
    public var maxImageDecodePx: Int
    /// How long the caller waits for a `.fileURL` read before `sourceUnreadable`. Generous next to
    /// the 5 s decode budgets, since a cold file-provider read is I/O.
    public var sourceReadTimeout: Duration

    public init(
        maxBytes: Int = Int(PDFImportConfig.defaultMaxBytes),
        pdfConfig: PDFImportConfig = PDFImportConfig(),
        imageTelemetryGuard: any ImageImportTelemetryGuard = ImageImportTelemetryGuardNoOp.shared,
        maxImageDecodePx: Int = Self.defaultMaxImageDecodePx,
        sourceReadTimeout: Duration = Self.defaultSourceReadTimeout
    ) {
        precondition(maxBytes > 0, "a non-positive read cap would reject or trap on every source")
        self.maxBytes = maxBytes
        self.pdfConfig = pdfConfig
        self.imageTelemetryGuard = imageTelemetryGuard
        self.maxImageDecodePx = maxImageDecodePx
        self.sourceReadTimeout = sourceReadTimeout
    }

    public static let defaultMaxImageDecodePx = 2048
    public static let defaultSourceReadTimeout: Duration = .seconds(10)
}

/// The unified import outcome. The two reject arms reuse each backend's own taxonomy;
/// the rest are kind-agnostic.
public enum DocumentImportResult: Sendable {
    case importedPdf(PDFDocument)
    case importedImage(ImageDocument)
    case importedBarcodedImage(BarcodedImageDocument)
    case pdfRejected(DocumentRejectedKind)
    case imageRejected(ImageDecodeRejectedKind)
    /// The source was read and is of no known kind.
    case unrecognized
    /// The source could not be read: unreadable, not a file URL, or past the read deadline.
    case sourceUnreadable
    /// The source is over the size cap and is neither a PDF nor an image.
    case oversizedUnrecognized
    /// `confirm` or `persist` threw something other than a cancellation.
    case storageHandoffFailed
}

/// The containers the sniff can name (mirror of Android `ImageFormat`). `webp` is recognised
/// and refused before any decode; it stays for storage schema parity.
public enum ImageFormat: Sendable, Equatable, CaseIterable {
    case png
    case jpeg
    case webp
}

/// What `persist` receives: the original `bytes`, a Walt-produced PNG (`thumbnailBytes`, page 0 of a
/// PDF or the full bounded raster of an image) and, for a PDF, the render-once `pageRasters`. `listThumbnail`
/// is an image's raster scaled into 600 x 800, nil where the thumbnail already fits (a PDF's does) or could
/// not be scaled. A host passes on to storage what it received.
public enum DocumentPersist: Sendable, Equatable {
    case pdf(
        label: String, bytes: Data, thumbnailBytes: Data, pageCount: Int,
        pageRasters: [StoredPageRaster])
    case image(
        label: String, bytes: Data, thumbnailBytes: Data, format: ImageFormat,
        widthPx: Int, heightPx: Int, barcodeExtraction: BarcodeExtractionOutcome,
        listThumbnail: StoredPageRaster?)
    case barcodedImage(
        label: String, bytes: Data, thumbnailBytes: Data, format: ImageFormat,
        widthPx: Int, heightPx: Int, barcodePayload: String, barcodeFormat: ScannableFormat,
        listThumbnail: StoredPageRaster?)

    public var label: String {
        switch self {
        case .pdf(let label, _, _, _, _),
            .image(let label, _, _, _, _, _, _, _),
            .barcodedImage(let label, _, _, _, _, _, _, _, _):
            return label
        }
    }

    public var bytes: Data {
        switch self {
        case .pdf(_, let bytes, _, _, _),
            .image(_, let bytes, _, _, _, _, _, _),
            .barcodedImage(_, let bytes, _, _, _, _, _, _, _):
            return bytes
        }
    }

    public var thumbnailBytes: Data {
        switch self {
        case .pdf(_, _, let thumbnailBytes, _, _),
            .image(_, _, let thumbnailBytes, _, _, _, _, _),
            .barcodedImage(_, _, let thumbnailBytes, _, _, _, _, _, _):
            return thumbnailBytes
        }
    }
}

/// Prints no payload: a BCBP payload carries passenger name and PNR. Raw Mirror walks and
/// `dump()` still can, and no kernel source uses them.
extension DocumentPersist: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .pdf(let label, let bytes, _, let pageCount, let pageRasters):
            return "DocumentPersist.pdf(label: \(label), bytes: \(bytes.count), "
                + "pageCount: \(pageCount), pageRasters: \(pageRasters.count))"
        case .image(let label, let bytes, _, let format, let widthPx, let heightPx, let extraction, _):
            return "DocumentPersist.image(label: \(label), bytes: \(bytes.count), "
                + "format: \(format), \(widthPx)x\(heightPx), barcodeExtraction: \(extraction))"
        case .barcodedImage(
            let label, let bytes, _, let format, let widthPx, let heightPx, let payload,
            let barcodeFormat, _):
            return "DocumentPersist.barcodedImage(label: \(label), bytes: \(bytes.count), "
                + "format: \(format), \(widthPx)x\(heightPx), "
                + "barcodePayload: <redacted \(payload.count) chars>, "
                + "barcodeFormat: \(barcodeFormat))"
        }
    }

    public var debugDescription: String { description }
}

/// Why an image stayed non-composite, for this import attempt. The host owns the copy.
/// Carries no payload: one leaves only in `CodeOffer.found` and once the code is kept.
public enum BarcodeExtractionOutcome: Sendable, Equatable {
    /// Nothing looked at the image (the caller did not ask, or a restore names no
    /// code), so whether it holds one is unknown, distinct from `noCodeFound`.
    case notAttempted
    case noCodeFound
    case failed(reason: DecodeFailureReason)
    /// A code was read that the card validator refuses or the encoder cannot draw.
    case cannotBeDrawn
    /// The answer left the code out, or a restore read another than the file names.
    case declined
}
