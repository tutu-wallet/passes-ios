import Foundation
import PassesPDFCore

/// The import entry point for `PassesPDF` (mirror of Android `PdfImporter`, ADR 0005 G.1). Storage is a
/// callback, so this module and `PassesStorage` stay independent peers.
public protocol PDFImporter: Sendable {
    /// Calls `persist` once with the label verbatim, after rendering, never on a rejection; its throw is
    /// `storageHandoffFailed`. A cancellation is rethrown, and a cancelled task throws `CancellationError`.
    func `import`(
        source: PDFImportSource,
        displayLabel: String,
        persist:
            @Sendable (
                _ label: String, _ pdfBytes: Data, _ pageCount: Int, _ thumbnailBytes: Data,
                _ pageRasters: [StoredPageRaster]
            ) async throws -> Void
    ) async throws -> PDFImportResult
}

/// Production factory; `DefaultPDFImporter` stays package-private so its seams are not public.
public func makePDFImporter(
    config: PDFImportConfig = PDFImportConfig()
) -> PDFImporter {
    DefaultPDFImporter(config: config)
}
