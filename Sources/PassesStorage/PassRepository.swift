import Foundation
import PassesCore

/// The storage contract a host binds against: passes, documents and scannable cards, with
/// at-rest protection, backup exclusion and irreversible deletion behind it.
public protocol PassRepository: Sendable {
    /// Current snapshot of pass summaries, sorted by `created_at_epoch_ms` descending.
    /// Backed by the `passes` row's query columns; image and locale data are NOT loaded
    /// here.
    var passes: [PassSummary] { get async }

    /// Hot stream of pass summaries. Emits the current snapshot on subscribe and re-emits
    /// on every `upsert` / `delete`. Mirrors Android's `StateFlow<List<PassSummary>>`
    /// collect path; the value side is exposed separately via `passes`.
    var passesStream: AsyncStream<[PassSummary]> { get }

    /// Stores a pass and its archive, replacing the row with the same type, serial number and organisation
    /// name. Refuses an archive outside `PassArchiveBounds` or text over `PassTextBounds`.
    func upsert(_ parsed: ParsedPass) async -> StorageResult<PassRecordId>

    /// A stored pass with images and locales, its text held to the default parser caps; lists use
    /// `summaryOf`. The archive is not read here; see `loadArchiveBytes`.
    func load(id: PassRecordId) async -> StorageResult<StoredPass>

    /// The original `.pkpass` byte for byte, `nil` for a pass stored before archives were kept. It can carry
    /// the issuer's update credential: never log it or send it to telemetry, and tell the user before sharing.
    func loadArchiveBytes(id: PassRecordId) async -> StorageResult<Data?>

    /// Single-pass summary lookup without materializing image/locale rows.
    func summaryOf(id: PassRecordId) async -> StorageResult<PassSummary>

    /// Deletes the pass with its images, locales and archive in one transaction and overwrites their
    /// bytes in the file. No undo; asking the user first is the caller's job.
    func delete(id: PassRecordId) async -> StorageResult<Void>

    /// Set or clear the user-supplied display-label override on the pass with `id`. The
    /// override is stored beside the signed `pass_json` and never alters the signed
    /// identity. Normalization (mirrors passes-android):
    /// - the label is trimmed of leading/trailing whitespace before storage;
    /// - a `nil` or blank-after-trim label clears the override (writes SQL NULL);
    /// - a trimmed label longer than `PassUserLabelBounds.maxUserLabelChars` is rejected
    ///   with `StorageError.passRejected(.labelTooLong)` — the bound is checked before the
    ///   row lookup, so this takes precedence over `integrityViolation` for an unknown id.
    ///
    /// Does not bump `updated_at` (the signed pass content is unchanged). Returns
    /// `integrityViolation` when no row matches `id` and the label was within bounds.
    func updatePassUserLabel(id: PassRecordId, label: String?) async -> StorageResult<Void>

    /// Insert a stored document — a PDF, a still image, or a composite (image + extracted
    /// barcode) per the sealed `DocumentInsert` arms (mirror of Android wpass-i9x /
    /// wpass-8lu). Bytes and thumbnail bytes are written into the `documents` and
    /// `document_thumbnails` tables in the same transaction, an image's `listThumbnail` with them;
    /// the assigned row id is returned. The repository never decodes `bytes` or `thumbnailBytes`; they
    /// round-trip as opaque blobs. The persisted `byte_count` is `bytes.count` — derived
    /// rather than caller-asserted, so a stale or zero size header from a future caller
    /// cannot bypass the cap. An image persists as a single page (`page_count` 1), so the
    /// page cap binds only the PDF arm; the composite's barcode pair lands on the same
    /// row (a row is a composite iff BOTH barcode columns are non-null).
    ///
    /// Defense in depth (ADR 0005 D7): rejects documents whose size exceeds
    /// `DocumentBounds.maxBytes` with `DocumentStorageRejectedKind.oversizedAtStorage`,
    /// page counts exceeding `DocumentBounds.maxPages` with
    /// `DocumentStorageRejectedKind.tooManyPagesAtStorage`, and labels longer than
    /// `DocumentBounds.maxLabelChars` with
    /// `DocumentStorageRejectedKind.labelTooLongAtStorage`. The label is trimmed of
    /// leading/trailing whitespace before the cap check and before storage; a
    /// blank-after-trim label stores the empty string (same normalization as
    /// `updateDocumentLabel`). The renderer service in
    /// `PassesPDFCore` already enforces the size and page caps; storage carries them
    /// again so a future caller bug cannot land an oversized row. The label cap exists
    /// only at this layer.
    ///
    /// Returns `StorageError.documentRejected` when any cap is violated; the typed arm
    /// lets callers distinguish a defensive-rejection from a transient infra failure
    /// without listening to telemetry.
    /// Since ios-dts.16 (render-once), the PDF arm's complete per-page raster set is
    /// inserted in the same transaction: `pageRasters[i]` is page `i`'s Walt-produced
    /// PNG. The set must have exactly `pageCount` entries and every raster must be within
    /// `DocumentBounds.maxRasterPixels`, else the insert is rejected with
    /// `DocumentStorageRejectedKind.pageRastersInvalidAtStorage` and nothing lands. A `listThumbnail`
    /// outside `DocumentBounds`' list box or byte cap is `listThumbnailInvalidAtStorage`. The
    /// image arms carry no raster set — their thumbnail IS the display raster.
    func insertDocument(_ insert: DocumentInsert) async -> StorageResult<DocumentRecordId>

    /// Cold stream of document list-view rows, sorted by `imported_at_epoch_ms`
    /// descending. Emits the current snapshot on subscribe and re-emits when documents
    /// are inserted or deleted. The document and thumbnail blobs are NOT loaded by this
    /// stream; consumers fetch them with `loadDocumentBytes` / `loadDocumentThumbnail`
    /// on demand.
    func observeDocuments() -> AsyncStream<[DocumentRow]>

    /// Loads the raw document bytes (PDF or image) for the document with `id`. The bytes
    /// are returned to the caller untouched; the storage layer never parses, sniffs,
    /// decodes, or otherwise inspects them (ADR 0005 D4).
    func loadDocumentBytes(id: DocumentRecordId) async -> StorageResult<Data>

    /// Loads the rendered thumbnail bytes for the document with `id`. Thumbnails are
    /// generated upstream by the isolated renderer service (ADR 0005 D3) and stored as
    /// opaque blobs.
    func loadDocumentThumbnail(id: DocumentRecordId) async -> StorageResult<Data>

    /// The picture a list may draw for a document of either kind, a PNG inside the list box. Nil where there
    /// is none, as for an image stored before schema 11 whose raster is larger than the box.
    func loadDocumentListThumbnail(id: DocumentRecordId) async -> StorageResult<Data?>

    /// Loads one stored page raster for the document with `id` (ios-dts.16 render-once).
    /// Returns `.success(nil)` when the document exists but has no raster for `page` —
    /// the expected state for documents imported before v6; the consumer's self-heal
    /// wrapper performs one bounded re-render and backfills via the per-page
    /// `insertDocumentPageRaster`. Returns `integrityViolation` only when no document
    /// row matches `id`. The blob round-trips opaque; storage never decodes it.
    func loadDocumentPageRaster(
        id: DocumentRecordId,
        page: Int
    ) async -> StorageResult<DocumentPageRasterBlob?>

    /// Backfills (insert-or-replace) ONE page's raster — the lazy self-heal path for
    /// pre-v6 rows, where pages recover one open at a time and a full set is never
    /// available in one call (`RerenderOnMissPageSource.persistRaster` wires here).
    /// Validates that the row is a PDF (`pageRastersInvalidAtStorage` otherwise —
    /// rasters are the PDF lane's render-once artifacts; an image row's display raster
    /// is its thumbnail, ios-dts.1), `0 <= page < page_count`, and the per-raster
    /// pixel/byte bounds
    /// (`pageRastersInvalidAtStorage` on violation, checked in the same transaction as
    /// the stored `page_count` read); `integrityViolation` when no document matches `id`.
    func insertDocumentPageRaster(
        id: DocumentRecordId,
        page: Int,
        raster: DocumentPageRasterBlob
    ) async -> StorageResult<Void>

    /// Irreversible delete of a document row and its cascaded thumbnails and page rasters,
    /// in one transaction (ADR 0002 D6). Mirrors `delete` for passes: no undo, no
    /// soft-delete, no VACUUM. After the transaction commits, the document stream is
    /// updated and `onDocumentDeleted` is emitted.
    func deleteDocument(id: DocumentRecordId) async -> StorageResult<Void>

    /// Overwrites the `display_label` of an existing document row. The label is trimmed
    /// of leading/trailing whitespace before the cap check and before storage; empty and
    /// blank-after-trim labels are accepted and store the empty string (mirrors the create
    /// path). A trimmed label longer than `DocumentBounds.maxLabelChars`
    /// is rejected with `StorageError.documentRejected(.labelTooLongAtStorage)` and no row is
    /// touched — the cap is checked before the row lookup, so a too-long label on an unknown
    /// id surfaces as `documentRejected`, not `integrityViolation`. Returns `integrityViolation`
    /// when no row matches `id` and the label is within bounds. `imported_at` is preserved.
    func updateDocumentLabel(id: DocumentRecordId, label: String) async -> StorageResult<Void>

    /// Mints a `ScannableCard` from raw `input` and persists it. Storage owns the id and
    /// `createdAt` timestamp; the consumer-visible `ScannableCardId` is the stringified
    /// row id. The kernel's `ScannableCardInputValidator` is the single insert-time choke
    /// point: a validation rejection bubbles up as `StorageError.scannableCardRejected`
    /// with the typed reason preserved, never as a generic infra failure, and the row
    /// never reaches disk.
    ///
    /// An approved input is then trial-encoded with the kernel's `BarcodeEncoder` before
    /// the write, and an encoder refusal is rejected the same way, under
    /// `ScannableCardRejectionReason.encoderFailure`. The length caps cannot decide this
    /// on their own (`ScannableFormatConstraints`' ceiling doc derives why), and without
    /// the encode such a card persists and renders blank with no reason attached.
    func createScannableCard(
        input: ScannableCardCreateInput
    ) async -> StorageResult<ScannableCardRecordId>

    /// Overwrites the payload / format / label of an existing scannable-card row. Runs the same
    /// validate-then-trial-encode gate as `createScannableCard` on the new `input`, persisting the
    /// validator's normalized values; either rejection bubbles up as `StorageError.scannableCardRejected`
    /// with the typed reason preserved, and the row is not modified on rejection — an edit cannot
    /// turn a rendering card into a blank one. The gate runs before the row lookup, so an invalid
    /// input on an unknown id surfaces as `scannableCardRejected`, not `integrityViolation` (mirrors
    /// `updateDocumentLabel`). Returns `integrityViolation` when no row matches `id` and the input
    /// cleared the gate. `created_at` is preserved.
    func updateScannableCard(
        id: ScannableCardRecordId,
        input: ScannableCardCreateInput
    ) async -> StorageResult<Void>

    /// Loads a stored `ScannableCard` by row id. Returns `StorageError.integrityViolation`
    /// if no row matches.
    func loadScannableCard(
        id: ScannableCardRecordId
    ) async -> StorageResult<ScannableCard>

    /// Irreversible delete (ADR 0002 D6). Mirrors `delete` for passes: removes the row in
    /// one transaction, updates the `observeScannableCards` stream, then emits
    /// `onScannableCardDeleted`. No undo, no soft-delete, no VACUUM.
    func deleteScannableCard(
        id: ScannableCardRecordId
    ) async -> StorageResult<Void>

    /// Cold stream of `ScannableCard` rows sorted by `created_at_epoch_ms` descending.
    /// Emits the current snapshot on subscribe and re-emits on insert / delete. Unlike
    /// the pass and document lanes, the full card materializes here — there are no large
    /// blob columns to defer, and a detail surface needs the payload to re-encode the
    /// barcode at render time.
    func observeScannableCards() -> AsyncStream<[ScannableCard]>

    /// Releases the underlying database connection. Idempotent: calling `close` more than
    /// once is a no-op, and method calls after `close` return `StorageError.databaseLocked`
    /// rather than throwing. Intended for consumer paths where the repository's lifetime
    /// is shorter than the process (logout, multi-user switching, instrumentation
    /// tear-down).
    ///
    /// The default singleton wiring in walt-app does not call `close`; the process exit
    /// reclaims the handle. This method exists so the contract permits explicit teardown
    /// rather than relying on process lifetime alone.
    func close()
}

/// The list-view projection of a stored pass. Mirrors the indexed columns of the `passes`
/// table so the wallet list does not pay for image or locale I/O.
public struct PassSummary: Sendable, Equatable {
    public let id: PassRecordId
    public let type: PassType
    public let serialNumber: String
    public let organizationName: String
    public let description: String
    public let expirationDate: PassInstant?
    public let voided: Bool
    public let signatureStatus: SignatureStatus
    public let createdAt: PassInstant
    public let updatedAt: PassInstant
    /// User-supplied display-label override stored beside the signed `pass_json`; `nil`
    /// when unset. Does not alter the signed pass identity.
    public let userLabel: String?

    public init(
        id: PassRecordId,
        type: PassType,
        serialNumber: String,
        organizationName: String,
        description: String,
        expirationDate: PassInstant?,
        voided: Bool,
        signatureStatus: SignatureStatus,
        createdAt: PassInstant,
        updatedAt: PassInstant,
        userLabel: String? = nil
    ) {
        self.id = id
        self.type = type
        self.serialNumber = serialNumber
        self.organizationName = organizationName
        self.description = description
        self.expirationDate = expirationDate
        self.voided = voided
        self.signatureStatus = signatureStatus
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.userLabel = userLabel
    }
}

/// The detail-view projection. The fully materialized `Pass` from `PassesCore`, plus the
/// trust band recorded at import time and the storage timestamps. Re-rendering uses `pass`
/// directly; `signatureStatus` drives the trust badge without re-running PKCS#7
/// verification.
public struct StoredPass: Sendable, Equatable {
    public let id: PassRecordId
    public let pass: Pass
    public let signatureStatus: SignatureStatus
    public let createdAt: PassInstant
    public let updatedAt: PassInstant
    /// User-supplied display-label override (see ``PassSummary/userLabel``); `nil` when unset.
    public let userLabel: String?

    public init(
        id: PassRecordId,
        pass: Pass,
        signatureStatus: SignatureStatus,
        createdAt: PassInstant,
        updatedAt: PassInstant,
        userLabel: String? = nil
    ) {
        self.id = id
        self.pass = pass
        self.signatureStatus = signatureStatus
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.userLabel = userLabel
    }
}
