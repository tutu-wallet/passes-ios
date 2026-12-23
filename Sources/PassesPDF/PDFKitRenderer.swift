#if canImport(PDFKit)
import Foundation
import CoreGraphics
import PDFKit
import PassesPDFCore

/// PDFKit-backed ``PDFRendererBinder``, the analogue of Android's `PdfRendererService`: page cap,
/// encrypted files refused, dimensions and source rect validated before any draw.
package struct PDFKitRenderer: PDFRendererBinder {
    /// Caps a render at 4 MP (16 MB of pixels) so no caller can ask for an arbitrarily large bitmap.
    package static let maxPixels: Int64 = 4 * 1024 * 1024

    private let maxPages: Int

    package init(maxPages: Int = PDFImportConfig.defaultMaxPages) {
        self.maxPages = maxPages
    }

    package func probe(pdf: Data) async -> ProbeResult {
        guard let doc = PDFDocument(data: pdf) else {
            return .rejected(kind: .notAPdf)
        }
        if doc.isEncrypted, doc.isLocked {
            return .rejected(kind: .encrypted)
        }
        let pages = doc.pageCount
        if pages > maxPages {
            return .rejected(kind: .tooManyPages)
        }
        return .ok(pageCount: pages)
    }

    package func render(
        pdf: Data,
        page: Int,
        widthPx: Int,
        heightPx: Int,
        sourceRect: RenderSourceRect
    ) async -> RenderResult {
        let dimsOk =
            widthPx > 0
            && heightPx > 0
            && Int64(widthPx) * Int64(heightPx) <= Self.maxPixels
        let rectOk = isSourceRectValid(sourceRect)
        guard dimsOk, rectOk else {
            return .rejected(kind: .rendererFailed)
        }
        guard let doc = PDFDocument(data: pdf) else {
            return .rejected(kind: .notAPdf)
        }
        if doc.isEncrypted, doc.isLocked {
            return .rejected(kind: .encrypted)
        }
        guard page >= 0, page < doc.pageCount, page < maxPages else {
            return .rejected(kind: .rendererFailed)
        }
        guard let pdfPage = doc.page(at: page) else {
            return .rejected(kind: .rendererFailed)
        }
        guard let shown = Self.shownPage(pdfPage) else {
            return .rejected(kind: .rendererFailed)
        }
        // `PDFPage.document` is weak: hold the document until the page is drawn.
        return withExtendedLifetime(doc) {
            rasterise(
                shown,
                widthPx: widthPx,
                heightPx: heightPx,
                sourceRect: sourceRect,
                fill: false
            )
        }
    }

    package func renderFitted(
        pdf: Data,
        page: Int,
        maxPixels: Int64
    ) async -> RenderResult {
        switch openForFitted(pdf: pdf, maxPixels: maxPixels) {
        case .rejected(let kind):
            return .rejected(kind: kind)
        case .ok(let doc):
            return fittedRender(doc: doc, page: page, maxPixels: maxPixels)
        }
    }

    package func renderAllFitted(
        pdf: Data,
        pageCount: Int,
        maxPixels: Int64,
        onPage: @Sendable (Int, RenderResult) -> Bool
    ) async {
        // One parse of the untrusted bytes for the whole pass, the reason this batch entry exists.
        switch openForFitted(pdf: pdf, maxPixels: maxPixels) {
        case .rejected(let kind):
            _ = onPage(0, .rejected(kind: kind))
        case .ok(let doc):
            for page in 0..<max(pageCount, 0) {
                let result = fittedRender(doc: doc, page: page, maxPixels: maxPixels)
                let wantsMore = onPage(page, result)
                if case .rejected = result { return }
                if !wantsMore { return }
            }
        }
    }

    private enum OpenedForFitted {
        // Qualified: PassesPDFCore also exports a `PDFDocument`.
        case ok(PDFKit.PDFDocument)
        case rejected(DocumentRejectedKind)
    }

    private func openForFitted(pdf: Data, maxPixels: Int64) -> OpenedForFitted {
        guard maxPixels > 0, maxPixels <= Self.maxPixels else {
            return .rejected(.rendererFailed)
        }
        guard let doc = PDFDocument(data: pdf) else {
            return .rejected(.notAPdf)
        }
        if doc.isEncrypted, doc.isLocked {
            return .rejected(.encrypted)
        }
        return .ok(doc)
    }

    private func fittedRender(doc: PDFKit.PDFDocument, page: Int, maxPixels: Int64) -> RenderResult {
        guard page >= 0, page < doc.pageCount, page < maxPages else {
            return .rejected(kind: .rendererFailed)
        }
        guard let pdfPage = doc.page(at: page) else {
            return .rejected(kind: .rendererFailed)
        }
        guard let shown = Self.shownPage(pdfPage) else {
            return .rejected(kind: .rendererFailed)
        }
        let dims = Self.fittedDimensions(
            pageWidth: Double(shown.size.width),
            pageHeight: Double(shown.size.height),
            maxPixels: maxPixels
        )
        // Belt over the fit math: never hand rasterise dimensions outside the budget.
        guard Int64(dims.widthPx) * Int64(dims.heightPx) <= maxPixels else {
            return .rejected(kind: .rendererFailed)
        }
        // `PDFPage.document` is weak: hold the document until the page is drawn.
        return withExtendedLifetime(doc) {
            rasterise(
                shown,
                widthPx: dims.widthPx,
                heightPx: dims.heightPx,
                sourceRect: .fullPage,
                // The fit rounds to whole pixels; filling leaves no sliver of white at an edge.
                fill: true
            )
        }
    }

    /// Aspect-correct dimensions within `maxPixels`. Page geometry is hostile: each side is clamped
    /// before `Int` conversion (which traps) and width comes from the budget, never a loop (O(1)).
    package static func fittedDimensions(
        pageWidth: Double,
        pageHeight: Double,
        maxPixels: Int64
    ) -> (widthPx: Int, heightPx: Int) {
        let budget = Double(maxPixels)
        let aspect = pageWidth / pageHeight
        guard aspect.isFinite, aspect > 0 else { return (1, 1) }
        let height = (budget / aspect).squareRoot()
        let width = height * aspect
        let h = clampToBudget(height, maxPixels: maxPixels)
        let w = min(clampToBudget(width, maxPixels: maxPixels), max(Int(maxPixels) / h, 1))
        return (w, h)
    }

    /// Floored into `[1, maxPixels]` in Double space, so the `Int` conversion cannot trap.
    private static func clampToBudget(_ side: Double, maxPixels: Int64) -> Int {
        guard side.isFinite, side >= 1 else { return 1 }
        return Int(min(side, Double(maxPixels)))
    }

    /// The part of a page a viewer shows, and its size in points as shown.
    private struct ShownPage {
        let page: PDFPage
        let box: PDFDisplayBox
        let size: CGSize
        let aspect: Float
    }

    /// The one reading of a page's shape: the crop box (the media box where a crop side is under 1 pt),
    /// turned by /Rotate. All come from the file, so sides and aspect must be finite and positive.
    private static func shownPage(_ page: PDFPage) -> ShownPage? {
        let crop = page.bounds(for: .cropBox)
        let box: PDFDisplayBox = crop.width >= 1 && crop.height >= 1 ? .cropBox : .mediaBox
        let bounds = page.bounds(for: box)
        // PDFKit reports /Rotate as a quarter turn, and `draw` applies the same one.
        let sideways = page.rotation % 180 != 0
        let width = sideways ? bounds.height : bounds.width
        let height = sideways ? bounds.width : bounds.height
        let aspect = Float(width / height)
        guard width > 0, height > 0, width.isFinite, height.isFinite, aspect > 0, aspect.isFinite
        else { return nil }
        return ShownPage(page: page, box: box, size: CGSize(width: width, height: height), aspect: aspect)
    }

    /// `.fullPage` fits the page inside the output, centred on white, unless `fill` is set.
    private func rasterise(
        _ shown: ShownPage,
        widthPx: Int,
        heightPx: Int,
        sourceRect: RenderSourceRect,
        fill: Bool
    ) -> RenderResult {
        let bytesPerPixel = 4
        let bytesPerRow = widthPx * bytesPerPixel
        var pixels = Data(count: bytesPerRow * heightPx)
        let success = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo: UInt32 = CGImageAlphaInfo.premultipliedLast.rawValue
            guard
                let ctx = CGContext(
                    data: base,
                    width: widthPx,
                    height: heightPx,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                )
            else {
                return false
            }
            // `draw` paints no background: white first, or the host's dark frame shows through.
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: widthPx, height: heightPx))
            // CGContext is y-up, the space `draw` targets, so no UIKit-style flip.
            let size = shown.size
            switch sourceRect {
            case .fullPage:
                var scaleX = CGFloat(widthPx) / size.width
                var scaleY = CGFloat(heightPx) / size.height
                if !fill {
                    scaleX = min(scaleX, scaleY)
                    scaleY = scaleX
                    ctx.translateBy(
                        x: (CGFloat(widthPx) - size.width * scaleX) / 2,
                        y: (CGFloat(heightPx) - size.height * scaleY) / 2
                    )
                }
                ctx.scaleBy(x: scaleX, y: scaleY)
            case .subRect(let left, let top, let right, let bottom):
                let srcLeft = CGFloat(left) * size.width
                let srcTop = CGFloat(top) * size.height
                let srcW = CGFloat(right - left) * size.width
                let srcH = CGFloat(bottom - top) * size.height
                ctx.scaleBy(
                    x: CGFloat(widthPx) / srcW,
                    y: CGFloat(heightPx) / srcH
                )
                // `top` is measured from the page top; convert to the y-up bottom edge.
                ctx.translateBy(x: -srcLeft, y: -(size.height - srcTop - srcH))
            }
            // `draw` turns the page and moves the box to the origin, but clips no annotation to it.
            ctx.clip(to: CGRect(origin: .zero, size: size))
            shown.page.draw(with: shown.box, to: ctx)
            return true
        }
        guard success else {
            return .rejected(kind: .rendererFailed)
        }
        return .ok(
            pixels: pixels,
            widthPx: widthPx,
            heightPx: heightPx,
            pageAspect: shown.aspect
        )
    }
}
#endif
