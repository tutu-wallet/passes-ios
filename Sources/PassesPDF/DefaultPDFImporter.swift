import CoreGraphics
import Foundation
import PassesPDFCore

/// Reads bounded, sniffs, renders every page, closes the session, then asks and persists. Arms: `rendererFailed`
/// for connect to render, `encoderFailed` for PNG encoding, `storageHandoffFailed` for `confirm` or `persist`.
package final class DefaultPDFImporter: PDFImporter {
    /// Test seams; the public factory builds the importer with these defaults.
    package struct Deps: Sendable {
        package let sessionFactory: any RendererSessionFactory
        package let thumbnailEncoder: any ThumbnailEncoder
        package let now: @Sendable () -> Int64
        package let idGenerator: @Sendable () -> String
        package let clockEpochMs: @Sendable () -> Int64
        package let maxTotalRasterBytes: Int64

        package init(
            sessionFactory: any RendererSessionFactory = PDFKitRendererSessionFactory(),
            thumbnailEncoder: any ThumbnailEncoder = PNGThumbnailEncoder(),
            now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
            idGenerator: @escaping @Sendable () -> String = { UUID().uuidString },
            clockEpochMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
            maxTotalRasterBytes: Int64 = DefaultPDFImporter.maxTotalRasterBytes
        ) {
            self.sessionFactory = sessionFactory
            self.thumbnailEncoder = thumbnailEncoder
            self.now = now
            self.idGenerator = idGenerator
            self.clockEpochMs = clockEpochMs
            self.maxTotalRasterBytes = maxTotalRasterBytes
        }
    }

    /// 600 x 800 is well inside the renderer's 4 MP cap and near the 4:3 tile it fills.
    package static let thumbWidthPx: Int = 600
    package static let thumbHeightPx: Int = 800

    /// Pixel budget per stored page raster, a literal because `PDFKitRenderer.maxPixels` is behind
    /// `canImport(PDFKit)`; `pageRasterBudgetMatchesRendererCap` pins the two equal.
    package static let pageRasterMaxPixels: Int64 = 4 * 1024 * 1024

    /// What storage accepts for one document's page rasters together, a literal because this module
    /// does not depend on `PassesStorage`; a test pins the two equal.
    package static let maxTotalRasterBytes: Int64 = 100 * 1024 * 1024

    package static let headerBytes: Int = 8
    /// Read buffer for the materialization loop. 64 KiB matches a typical
    /// `InputStream.copyTo` default and keeps allocation overhead low.
    package static let copyBufferSize: Int = 64 * 1024

    private let config: PDFImportConfig
    private let deps: Deps

    package init(config: PDFImportConfig, deps: Deps = Deps()) {
        self.config = config
        self.deps = deps
    }

    public func `import`(
        source: PDFImportSource,
        displayLabel: String,
        persist:
            @Sendable (
                _ label: String, _ pdfBytes: Data, _ pageCount: Int, _ thumbnailBytes: Data,
                _ pageRasters: [StoredPageRaster]
            ) async throws -> Void
    ) async throws -> PDFImportResult {
        try await `import`(source: source, displayLabel: displayLabel, confirm: nil, persist: persist)
    }

    /// `import` with a question, asked once after every render, whose answer is the label
    /// to store. Its preview is page 0's raster inside `DocumentPreviewBounds`.
    package func `import`(
        source: PDFImportSource,
        displayLabel: String,
        confirm: (@Sendable (_ pageCount: Int, _ preview: CGImage) async throws -> String)?,
        persist:
            @Sendable (
                _ label: String, _ pdfBytes: Data, _ pageCount: Int, _ thumbnailBytes: Data,
                _ pageRasters: [StoredPageRaster]
            ) async throws -> Void
    ) async throws -> PDFImportResult {
        let startedAt = deps.now()
        config.telemetryGuard.onImportStarted()

        let bytes: Data
        switch materialize(source: source, startedAt: startedAt) {
        case .ok(let b):
            bytes = b
        case .reject(let result):
            return result
        }

        let drawn: Drawn
        switch try await connectAndDraw(bytes: bytes, withPreview: confirm != nil) {
        case .rejected(let kind):
            return rejectAndReport(kind, startedAt: startedAt)
        case .ok(let pages):
            drawn = pages
        }

        // The user's own time over the question is no part of an import's duration.
        var waited: Int64 = 0
        var label = displayLabel
        do {
            // The renders return values, so a cancellation raised during them surfaces here.
            try Task.checkCancellation()
            if let confirm, let preview = drawn.preview {
                let askedAt = deps.now()
                defer { waited = deps.now() - askedAt }
                label = try await confirm(drawn.pageCount, preview)
                try Task.checkCancellation()
            }
            try await persist(label, bytes, drawn.pageCount, drawn.thumbnailBytes, drawn.pageRasters)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return rejectAndReport(.storageHandoffFailed, startedAt: startedAt + waited)
        }

        let doc = PDFDocument(
            id: PDFDocumentId(deps.idGenerator()),
            displayLabel: label,
            byteCount: Int64(bytes.count),
            pageCount: drawn.pageCount,
            importedAtEpochMs: deps.clockEpochMs()
        )
        config.telemetryGuard.onImportSucceeded(
            event: DocumentImportSucceededEvent(
                byteCount: doc.byteCount,
                pageCount: doc.pageCount,
                durationMillis: deps.now() - startedAt - waited
            )
        )
        return .imported(doc: doc)
    }

    // MARK: - Materialization

    private enum Materialized {
        case ok(Data)
        case reject(PDFImportResult)
    }

    private func materialize(source: PDFImportSource, startedAt: Int64) -> Materialized {
        let read: BoundedRead
        switch source {
        case .fileURL(let url):
            read = readBoundedURL(url, maxBytes: config.maxBytes)
        case .data(let data):
            read = readBoundedData(data, maxBytes: config.maxBytes)
        }
        let bytes: Data
        switch read {
        case .bytes(let b):
            bytes = b
        case .oversized:
            return .reject(rejectAndReport(.oversizedAtImport, startedAt: startedAt))
        case .sourceUnavailable:
            return .reject(rejectAndReport(.notAPdf, startedAt: startedAt))
        }
        let headerBytes = Self.headerBytes
        if bytes.count < headerBytes || !isPDFHeader(bytes.prefix(headerBytes)) {
            return .reject(rejectAndReport(.notAPdf, startedAt: startedAt))
        }
        return .ok(bytes)
    }

    private enum BoundedRead {
        case bytes(Data)
        case oversized
        case sourceUnavailable
    }

    private func readBoundedURL(_ url: URL, maxBytes: Int64) -> BoundedRead {
        guard url.isFileURL else { return .sourceUnavailable }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .sourceUnavailable
        }
        defer { try? handle.close() }
        let ceiling = maxBytes + 1
        var total: Int64 = 0
        var buffer = Data()
        while total < ceiling {
            let want = min(Int64(Self.copyBufferSize), ceiling - total)
            let chunk: Data
            do {
                guard let read = try handle.read(upToCount: Int(want)) else { break }
                chunk = read
            } catch {
                return .sourceUnavailable
            }
            if chunk.isEmpty { break }
            buffer.append(chunk)
            total += Int64(chunk.count)
        }
        return total > maxBytes ? .oversized : .bytes(buffer)
    }

    private func readBoundedData(_ data: Data, maxBytes: Int64) -> BoundedRead {
        if Int64(data.count) > maxBytes {
            return .oversized
        }
        return .bytes(data)
    }

    // MARK: - Render

    private struct Drawn {
        let pageCount: Int
        let thumbnailBytes: Data
        let pageRasters: [StoredPageRaster]
        let preview: CGImage?
    }

    private enum DrawOutcome {
        case ok(Drawn)
        case rejected(DocumentRejectedKind)
    }

    /// The session lives no longer than this call: nothing holds it while the user thinks.
    private func connectAndDraw(bytes: Data, withPreview: Bool) async throws -> DrawOutcome {
        let session = await deps.sessionFactory.connect()
        defer { session.close() }

        let pages: Int
        switch await session.client.probe(pdf: bytes) {
        case .rejected(let kind):
            return .rejected(kind)
        case .ok(let count):
            pages = count
        }

        let renderResult = await session.client.render(
            pdf: bytes,
            page: 0,
            widthPx: Self.thumbWidthPx,
            heightPx: Self.thumbHeightPx,
            sourceRect: .fullPage
        )
        if case .rejected(let kind) = renderResult {
            return .rejected(kind)
        }

        let thumbnailBytes: Data
        do {
            thumbnailBytes = try deps.thumbnailEncoder.encode(render: renderResult)
        } catch is CancellationError {
            // Folding this into `encoderFailed` would hide the parent's cancel from it.
            throw CancellationError()
        } catch {
            return .rejected(.encoderFailed)
        }

        let rasterPass = try await renderPageRasters(
            client: session.client, bytes: bytes, pages: pages, withPreview: withPreview)
        switch rasterPass {
        case .rejected(let kind):
            return .rejected(kind)
        case .ok(let rasters, let preview):
            // A caller with a question is never skipped past it.
            if withPreview, preview == nil { return .rejected(.rendererFailed) }
            return .ok(
                Drawn(
                    pageCount: pages, thumbnailBytes: thumbnailBytes, pageRasters: rasters,
                    preview: preview))
        }
    }

    private enum RasterPassOutcome {
        case ok([StoredPageRaster], preview: CGImage?)
        case rejected(DocumentRejectedKind)
    }

    /// Every page is rasterised once, at import, so display never parses the original again; each raw
    /// buffer is released before the next render, and a failure on any page rejects the whole import.
    private func renderPageRasters(
        client: any PDFRendererBinder,
        bytes: Data,
        pages: Int,
        withPreview: Bool
    ) async throws -> RasterPassOutcome {
        let batch = BatchRasterState()
        let encoder = deps.thumbnailEncoder
        let maxTotal = deps.maxTotalRasterBytes
        await client.renderAllFitted(
            pdf: bytes,
            pageCount: pages,
            maxPixels: Self.pageRasterMaxPixels
        ) { page, result in
            // A cancelled import renders no further page.
            if Task.isCancelled {
                batch.cancelled = true
                return false
            }
            guard case .ok(let pixels, let widthPx, let heightPx, _) = result else {
                if case .rejected(let kind) = result {
                    batch.rejection = kind
                } else {
                    batch.rejection = .rendererFailed
                }
                return false
            }
            do {
                let pngBytes = try encoder.encode(render: result)
                batch.rasters.append(
                    StoredPageRaster(pngBytes: pngBytes, widthPx: widthPx, heightPx: heightPx)
                )
                // Storage would refuse the set anyway, so nobody is asked about it.
                batch.totalBytes += Int64(pngBytes.count)
                if batch.totalBytes > maxTotal {
                    batch.rejection = .oversizedAtImport
                    return false
                }
                // The preview is page 0's stored pixels, taken before they are released.
                if withPreview, page == 0 {
                    let raster = try rasterImage(pixels: pixels, widthPx: widthPx, heightPx: heightPx)
                    batch.preview = scaledToPreview(raster, turnToFit: false)
                }
                return true
            } catch is CancellationError {
                batch.cancelled = true
                return false
            } catch {
                batch.rejection = .encoderFailed
                return false
            }
        }
        if batch.cancelled {
            throw CancellationError()
        }
        if let kind = batch.rejection {
            return .rejected(kind)
        }
        guard batch.rasters.count == pages else {
            return .rejected(.rendererFailed)
        }
        return .ok(batch.rasters, preview: batch.preview)
    }

    /// `@unchecked Sendable`: `renderAllFitted` delivers pages serially, so the state is never
    /// touched concurrently.
    private final class BatchRasterState: @unchecked Sendable {
        var rasters: [StoredPageRaster] = []
        var rejection: DocumentRejectedKind?
        var cancelled = false
        var totalBytes: Int64 = 0
        var preview: CGImage?
    }

    private func rejectAndReport(
        _ kind: DocumentRejectedKind,
        startedAt: Int64
    ) -> PDFImportResult {
        config.telemetryGuard.onImportFailed(
            event: DocumentImportFailedEvent(
                outcome: kind,
                durationMillis: deps.now() - startedAt
            )
        )
        return .rejected(kind: kind)
    }
}
