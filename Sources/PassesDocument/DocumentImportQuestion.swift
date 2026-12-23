import CoreGraphics
import PassesCore

/// What `DocumentImporter.import` asks before anything is stored.
public struct DocumentImportQuestion: Sendable {
    /// The name `import` was called with, to show until the user changes it.
    public let label: String
    public let byteCount: Int64
    /// Page 0 of a PDF, or the image, inside `DocumentPreviewBounds` unless it could not
    /// be scaled. Never stored.
    public let preview: CGImage
    public let content: Content

    public enum Content: Sendable {
        case pdf(pageCount: Int)
        /// `widthPx` and `heightPx` are the document's, not the preview's.
        case image(format: ImageFormat, widthPx: Int, heightPx: Int, code: CodeOffer)
    }

    public init(label: String, byteCount: Int64, preview: CGImage, content: Content) {
        self.label = label
        self.byteCount = byteCount
        self.preview = preview
        self.content = content
    }
}

/// The code an image holds, or why there is none to offer.
public enum CodeOffer: Sendable {
    /// The decoder's reading, untrimmed: a view draws only the card the validator built from it,
    /// which is what was checked against the encoder.
    case found(payload: String, format: ScannableFormat)
    /// The reason is never `declined`, which only an answer makes.
    case none(BarcodeExtractionOutcome)
}

extension CodeOffer: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .found(let payload, let format):
            return "CodeOffer.found(payload: <redacted \(payload.count) chars>, format: \(format))"
        case .none(let reason):
            return "CodeOffer.none(\(reason))"
        }
    }

    public var debugDescription: String { description }
}

/// The name to store the document under, and whether to keep the code offered, which is
/// moot where none was.
public struct DocumentImportAnswer: Sendable {
    public let label: String
    public let keepCode: Bool

    public init(label: String, keepCode: Bool) {
        self.label = label
        self.keepCode = keepCode
    }
}
