import Foundation

/// Opaque identifier for a stored `PDFDocument`. Wrapped in a struct so calling code
/// cannot accidentally substitute a `String` from another domain (a pass id, a filename,
/// a user input) into APIs that expect a document id.
public struct PDFDocumentId: Sendable, Hashable, Equatable {
    public let value: String

    public init(_ value: String) {
        self.value = value
    }
}

/// The pure-Swift model for a successfully-imported PDF. Mirrors the role `Pass` plays in
/// `PassesCore` for pkpass archives, but is deliberately a *sibling* concept (per ADR 0005
/// D1) - `PDFDocument` and `Pass` share no superclass. Documents are not signature-verified
/// (D5); their trust caption is sourced from `provenance`, which has a single arm by design.
///
/// The displayed `displayLabel` is supplied at import time by the consumer; the model layer
/// never derives it from PDF metadata, because metadata is part of the
/// no-extraction-from-content discipline (D4). Callers should pass a filename if they have
/// one and a date-based fallback ("PDF, added <date>") otherwise.
public struct PDFDocument: Sendable, Equatable {
    public let id: PDFDocumentId
    public let displayLabel: String
    public let byteCount: Int64
    public let pageCount: Int
    public let importedAtEpochMs: Int64
    public let provenance: Provenance

    public init(
        id: PDFDocumentId,
        displayLabel: String,
        byteCount: Int64,
        pageCount: Int,
        importedAtEpochMs: Int64,
        provenance: Provenance = .userProvided
    ) {
        self.id = id
        self.displayLabel = displayLabel
        self.byteCount = byteCount
        self.pageCount = pageCount
        self.importedAtEpochMs = importedAtEpochMs
        self.provenance = provenance
    }
}

/// Where a `PDFDocument` came from. Single arm by design: the only legitimate source today
/// is the user importing a file from their device. The arm exists not because there are
/// alternatives but because *not having* this enum would let a future contributor add a
/// silent "downloaded by Walt" provenance without a code-review trail.
///
/// The presence of this enum also signals the policy in ADR 0005 D5: PDFs are NEVER
/// signature-verified. There is no `SignatureStatus` analogue for documents, by design.
/// Adding a second arm here is a security-policy change requiring re-review.
public enum Provenance: Sendable, CaseIterable {
    case userProvided
}

/// Why a PDF import was rejected, telemetry-safe: a string-bearing arm would be a security-policy change.
/// Each arm pins a control of ADR 0005.
public enum DocumentRejectedKind: Sendable, CaseIterable {
    /// D7: the source, or its page rasters together, is over the size cap.
    case oversizedAtImport
    /// The header sniff, before any decoding work.
    case notAPdf
    /// D6: encrypted PDFs are rejected at import.
    case encrypted
    /// D7: the page cap.
    case tooManyPages
    /// The renderer failed or timed out; its error string is never reported.
    case rendererFailed
    /// Android's runtime gate, never produced on iOS; kept so the enum mirrors Android's.
    case unsupportedAndroidVersion
    /// PNG encoding failed after a render.
    case encoderFailed
    /// The host's `confirm` or `persist` threw after a successful render.
    case storageHandoffFailed
}
