#if canImport(PDFKit)
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import PassesPDFCore
import Testing

@testable import PassesPDF

private enum Ink: Equatable {
    case red, green, blue, black, magenta, white, other
}

/// One page written by hand, so that /Rotate, the page boxes and annotations take any value.
/// Annotations are numbered from object 5, and may name the objects after them.
private func handwrittenPDF(
    media: String, crop: String? = nil, rotate: String? = nil, content: String,
    annotations: [String] = [], resources: [String] = []
) -> Data {
    var entries = "/MediaBox [\(media)]"
    if let crop { entries += " /CropBox [\(crop)]" }
    if let rotate { entries += " /Rotate \(rotate)" }
    if !annotations.isEmpty {
        let references = annotations.indices.map { "\($0 + 5) 0 R" }.joined(separator: " ")
        entries += " /Annots [\(references)]"
    }
    let objects =
        [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R \(entries) /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
        ] + annotations + resources
    var file = "%PDF-1.7\n"
    var offsets: [Int] = []
    for (index, object) in objects.enumerated() {
        offsets.append(file.utf8.count)
        file += "\(index + 1) 0 obj\n\(object)\nendobj\n"
    }
    let xref = file.utf8.count
    file += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
    file += offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
    file += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
    return Data(file.utf8)
}

/// A square in each corner of `area` and one in its middle.
private func markedPDF(
    media: String, crop: String? = nil, rotate: String? = nil,
    area: CGRect, background: String? = nil
) -> Data {
    func square(_ rgb: String, _ x: CGFloat, _ y: CGFloat, _ side: CGFloat) -> String {
        "\(rgb) rg \(Int(x)) \(Int(y)) \(Int(side)) \(Int(side)) re f"
    }
    let fill = background.map { "\($0) rg -9999 -9999 99999 99999 re f " } ?? ""
    let marks = [
        square("1 0 0", area.minX, area.maxY - 40, 40),
        square("0 1 0", area.maxX - 40, area.maxY - 40, 40),
        square("0 0 1", area.minX, area.minY, 40),
        square("0 0 0", area.maxX - 40, area.minY, 40),
        square("1 0 1", area.midX - 30, area.midY - 30, 60),
    ].joined(separator: " ")
    return handwrittenPDF(media: media, crop: crop, rotate: rotate, content: fill + marks)
}

private struct Raster {
    let bytes: [UInt8]
    let width: Int
    let height: Int

    func ink(_ x: Int, _ y: Int) -> Ink {
        let i = (y * width + x) * 4
        switch (bytes[i] > 200, bytes[i + 1] > 200, bytes[i + 2] > 200) {
        case (true, true, true): return .white
        case (true, false, true): return .magenta
        case (true, false, false): return .red
        case (false, true, false): return .green
        case (false, false, true): return .blue
        case (false, false, false): return bytes[i] < 60 ? .black : .other
        default: return .other
        }
    }

    /// The brightest of red, green and blue.
    func level(_ x: Int, _ y: Int) -> UInt8 {
        let i = (y * width + x) * 4
        return max(bytes[i], bytes[i + 1], bytes[i + 2])
    }

    /// Width and height of the magenta square, read along the middle row and column of `centre`.
    func squareSides(centreX: Int, centreY: Int) -> (width: Int, height: Int) {
        let across = (0..<width).filter { ink($0, centreY) == .magenta }.count
        let down = (0..<height).filter { ink(centreX, $0) == .magenta }.count
        return (across, down)
    }
}

private func raster(_ result: RenderResult) -> Raster? {
    guard case .ok(let pixels, let width, let height, _) = result else {
        Issue.record("expected .ok, got \(result)")
        return nil
    }
    return Raster(bytes: [UInt8](pixels), width: width, height: height)
}

private func raster(_ image: CGImage) -> Raster {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { raw in
        let context = CGContext(
            data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return Raster(bytes: bytes, width: image.width, height: image.height)
}

private func raster(png: Data) -> Raster? {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
        Issue.record("not a PNG")
        return nil
    }
    return raster(image)
}

/// A marked page and what a viewer shows of it.
private struct Shown: Sendable, CustomTestStringConvertible {
    let name: String
    let pdf: Data
    /// Points, as shown.
    let width: Int
    let height: Int
    /// Top-left, top-right, bottom-left, bottom-right.
    let corners: [Ink]

    var testDescription: String { name }

    /// The ink `inset` points in from each corner of the page as fitted into `raster`.
    func found(in raster: Raster, inset: Int) -> [Ink] {
        let scale = min(Double(raster.width) / Double(width), Double(raster.height) / Double(height))
        let dx = (Double(raster.width) - Double(width) * scale) / 2
        let dy = (Double(raster.height) - Double(height) * scale) / 2
        let right = width - 1 - inset
        let bottom = height - 1 - inset
        let points = [(inset, inset), (right, inset), (inset, bottom), (right, bottom)]
        return points.map { x, y in
            raster.ink(Int(dx + Double(x) * scale), Int(dy + Double(y) * scale))
        }
    }

    /// The page shown whole and centred in `raster`, on white where the raster is another shape.
    func check(_ raster: Raster, _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
        let scale = min(Double(raster.width) / Double(width), Double(raster.height) / Double(height))
        let dx = (Double(raster.width) - Double(width) * scale) / 2
        let dy = (Double(raster.height) - Double(height) * scale) / 2
        #expect(found(in: raster, inset: 20) == corners, comment, sourceLocation: sourceLocation)
        // The marks reach the page's edges, so nothing is cut off or shifted.
        #expect(found(in: raster, inset: 2) == corners, comment, sourceLocation: sourceLocation)
        let square = raster.squareSides(
            centreX: raster.width / 2, centreY: raster.height / 2)
        let side = 60 * scale
        #expect(abs(Double(square.width) - side) <= 2, comment, sourceLocation: sourceLocation)
        #expect(abs(Double(square.height) - side) <= 2, comment, sourceLocation: sourceLocation)
        if dx >= 2 {
            let bars = [raster.ink(0, raster.height / 2), raster.ink(raster.width - 1, raster.height / 2)]
            #expect(bars == [.white, .white], comment, sourceLocation: sourceLocation)
        }
        if dy >= 2 {
            let bars = [raster.ink(raster.width / 2, 0), raster.ink(raster.width / 2, raster.height - 1)]
            #expect(bars == [.white, .white], comment, sourceLocation: sourceLocation)
        }
    }

    /// `raster` has the page's own shape, to the pixel the fit rounds off.
    func checkShape(_ raster: Raster, sourceLocation: SourceLocation = #_sourceLocation) {
        let expected = Double(raster.height) * Double(width) / Double(height)
        #expect(
            abs(Double(raster.width) - expected) <= 2,
            "\(raster.width) x \(raster.height) for a \(width) x \(height) page",
            sourceLocation: sourceLocation)
    }
}

private let asDrawn: [Ink] = [.red, .green, .blue, .black]
private let quarterTurn: [Ink] = [.blue, .red, .black, .green]
private let halfTurn: [Ink] = [.black, .blue, .green, .red]
private let threeQuarterTurn: [Ink] = [.green, .black, .red, .blue]

private func rotated(_ name: String, _ rotate: String?, turns: Int, landscape: Bool) -> Shown {
    let width = landscape ? 300 : 200
    let height = landscape ? 200 : 300
    let area = CGRect(x: 0, y: 0, width: width, height: height)
    let odd = turns % 2 == 1
    return Shown(
        name: "\(landscape ? "landscape" : "portrait") \(name)",
        pdf: markedPDF(media: "0 0 \(width) \(height)", rotate: rotate, area: area),
        width: odd ? height : width, height: odd ? width : height,
        corners: [asDrawn, quarterTurn, halfTurn, threeQuarterTurn][turns])
}

/// /Rotate as written and the quarter turns clockwise it shows as.
private let rotations: [(String?, Int)] = [
    (nil, 0), ("90", 1), ("180", 2), ("270", 3), ("-90", 3), ("-180", 2), ("-270", 1), ("450", 1),
]

private let rotatedPages: [Shown] = rotations.flatMap { rotate, turns in
    [false, true].map {
        rotated("/Rotate \(rotate ?? "absent")", rotate, turns: turns, landscape: $0)
    }
}

private func boxed(
    _ name: String, media: String, crop: String?, rotate: String? = nil,
    area: CGRect, turns: Int = 0
) -> Shown {
    let odd = turns % 2 == 1
    return Shown(
        name: name, pdf: markedPDF(media: media, crop: crop, rotate: rotate, area: area),
        width: Int(odd ? area.height : area.width), height: Int(odd ? area.width : area.height),
        corners: [asDrawn, quarterTurn, halfTurn, threeQuarterTurn][turns])
}

/// `area` is the part of the page a viewer shows: the crop box inside the media box.
private let boxedPages: [Shown] = [
    boxed(
        "smaller crop box", media: "0 0 400 500", crop: "60 80 360 280",
        area: CGRect(x: 60, y: 80, width: 300, height: 200)),
    boxed(
        "smaller crop box, /Rotate 90", media: "0 0 400 500", crop: "60 80 360 280", rotate: "90",
        area: CGRect(x: 60, y: 80, width: 300, height: 200), turns: 1),
    boxed(
        "offset origin", media: "50 70 250 370", crop: nil,
        area: CGRect(x: 50, y: 70, width: 200, height: 300)),
    boxed(
        "offset origin, /Rotate 270", media: "-50 -70 150 230", crop: nil, rotate: "270",
        area: CGRect(x: -50, y: -70, width: 200, height: 300), turns: 3),
    boxed(
        "crop box past the media box", media: "0 0 300 200", crop: "-100 -100 900 900",
        area: CGRect(x: 0, y: 0, width: 300, height: 200)),
    boxed(
        "crop box half outside", media: "0 0 400 300", crop: "100 100 900 900", rotate: "180",
        area: CGRect(x: 100, y: 100, width: 300, height: 200), turns: 2),
    // No usable crop box: the whole media box is shown.
    boxed(
        "empty crop box", media: "0 0 200 300", crop: "10 10 10 10",
        area: CGRect(x: 0, y: 0, width: 200, height: 300)),
    boxed(
        "crop box outside the media box", media: "0 0 200 300", crop: "500 500 600 600",
        area: CGRect(x: 0, y: 0, width: 200, height: 300)),
    boxed(
        "crop box under a point wide", media: "0 0 200 300", crop: "199.9999 0 400 300",
        area: CGRect(x: 0, y: 0, width: 200, height: 300)),
    boxed(
        "crop box under a point high", media: "0 0 200 300", crop: "0 299.5 200 400",
        area: CGRect(x: 0, y: 0, width: 200, height: 300)),
]

private let shownPages = rotatedPages + boxedPages

/// Media box, crop box and the shown page's origin.
private let barPages: [(String, String?, CGPoint)] = [
    ("0 0 900 900", "300 350 600 550", CGPoint(x: 300, y: 350)),
    ("0 0 300 200", nil, CGPoint.zero),
]

/// Media and crop boxes that are empty, inverted, enormous or vanishing.
private let degenerateBoxes: [(String, String?)] = [
    ("0 0 0 0", nil), ("200 300 0 0", nil), ("0 0 1e38 300", nil), ("0 0 300 1e38", nil),
    ("0 0 0.000001 1000000", nil), ("0 0 1000000 0.000001", nil), ("-1e38 -1e38 1e38 1e38", nil),
    ("0 0 200 300", "500 500 600 600"), ("0 0 200 300", "10 10 10 10"),
    ("0 0 200 300", "0 0 0.000001 300"), ("0 0 200 300", "1e38 1e38 -1e38 -1e38"),
]

struct PDFKitRendererPageShapeTests {

    @Test(arguments: shownPages)
    fileprivate func fittedRenderHasTheShownShape(page: Shown) async {
        let result = await PDFKitRenderer().renderFitted(pdf: page.pdf, page: 0, maxPixels: 60_000)
        guard case .ok(_, _, _, let aspect) = result, let raster = raster(result) else {
            Issue.record("expected .ok, got \(result)")
            return
        }
        page.checkShape(raster)
        page.check(raster, "renderFitted")
        #expect(abs(aspect - Float(page.width) / Float(page.height)) < 0.001)
    }

    @Test(arguments: shownPages)
    fileprivate func batchRenderHasTheShownShape(page: Shown) async {
        let results = Results()
        await PDFKitRenderer().renderAllFitted(pdf: page.pdf, pageCount: 1, maxPixels: 60_000) {
            results.append($1)
            return true
        }
        guard let first = results.all.first, let raster = raster(first) else { return }
        page.checkShape(raster)
        page.check(raster, "renderAllFitted")
    }

    @Test(arguments: shownPages)
    fileprivate func fullPageRenderFitsThePageInsideTheBox(page: Shown) async {
        for (width, height) in [(page.width, page.height), (240, 320), (320, 240)] {
            let result = await PDFKitRenderer().render(
                pdf: page.pdf, page: 0, widthPx: width, heightPx: height, sourceRect: .fullPage)
            guard let raster = raster(result) else { return }
            #expect(raster.width == width && raster.height == height)
            page.check(raster, "render \(width) x \(height)")
        }
    }

    @Test(arguments: shownPages)
    fileprivate func subRectIsMeasuredOnTheShownPage(page: Shown) async {
        let renderer = PDFKitRenderer()
        let quadrants: [(Float, Float)] = [(0, 0), (0.5, 0), (0, 0.5), (0.5, 0.5)]
        for (index, (left, top)) in quadrants.enumerated() {
            let result = await renderer.render(
                pdf: page.pdf, page: 0, widthPx: page.width / 2, heightPx: page.height / 2,
                sourceRect: .subRect(left: left, top: top, right: left + 0.5, bottom: top + 0.5))
            guard let raster = raster(result) else { return }
            for inset in [20, 2] {
                let x = left == 0 ? inset : raster.width - 1 - inset
                let y = top == 0 ? inset : raster.height - 1 - inset
                #expect(raster.ink(x, y) == page.corners[index], "quadrant \(index), \(inset) px in")
            }
        }
    }

    /// Page content and annotations past the box stay out of the bars; a plain media box too.
    @Test(arguments: barPages)
    func nothingOutsideThePageReachesTheBars(media: String, crop: String?, origin: CGPoint) async {
        func rect(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> String {
            let left = Int(origin.x) + x
            let bottom = Int(origin.y) + y
            return "[\(left) \(bottom) \(left + width) \(bottom + height)]"
        }
        // A square across the page's top edge and a stamp across its bottom edge.
        let paint = "0 0 0 rg 0 0 100 60 re f"
        let pdf = handwrittenPDF(
            media: media, crop: crop,
            content: crop == nil ? "" : "0 1 1 rg -9999 -9999 99999 99999 re f",
            annotations: [
                "<< /Type /Annot /Subtype /Square /F 4 /C [0 0 0] /IC [0 0 0] /Rect \(rect(50, 180, 100, 60)) >>",
                "<< /Type /Annot /Subtype /Stamp /F 4 /AP << /N 7 0 R >> /Rect \(rect(150, -40, 100, 60)) >>",
            ],
            resources: [
                "<< /Type /XObject /Subtype /Form /BBox [0 0 100 60] /Length \(paint.utf8.count) >>\n"
                    + "stream\n\(paint)\nendstream"
            ])
        let result = await PDFKitRenderer().render(
            pdf: pdf, page: 0, widthPx: 300, heightPx: 400, sourceRect: .fullPage)
        guard let raster = raster(result) else { return }
        // The page covers rows 100..<300.
        #expect([raster.ink(100, 110), raster.ink(200, 290)] == [.black, .black], "inside the page")
        #expect(raster.ink(100, 80) == .white, "square, above the page")
        #expect(raster.ink(200, 320) == .white, "stamp, below the page")
        #expect(raster.ink(10, 110) == (crop == nil ? .white : .other))
    }

    /// PDFKit picks the quarter turn, which this leaves open.
    @Test(arguments: ["45", "135", "-45", "271", "90.5"])
    func aTurnThatIsNoQuarterStillShowsAWholeUnsquashedPage(rotate: String) async {
        for landscape in [false, true] {
            let pages = (0..<4).map { rotated(rotate, rotate, turns: $0, landscape: landscape) }
            let result = await PDFKitRenderer().renderFitted(pdf: pages[0].pdf, page: 0, maxPixels: 60_000)
            guard let raster = raster(result) else { return }
            guard let page = pages.first(where: { $0.found(in: raster, inset: 2) == $0.corners }) else {
                Issue.record("no quarter turn matches \(raster.width) x \(raster.height)")
                return
            }
            page.checkShape(raster)
            page.check(raster, "renderFitted")
        }
    }

    /// The fit rounds to whole pixels, and no white shows at an edge for it.
    @Test(arguments: [nil, "90"] as [String?])
    func aFittedRasterIsFilledToItsEdges(rotate: String?) async {
        let pdf = handwrittenPDF(
            media: "0 0 211 307", rotate: rotate, content: "0 0 0 rg 0 0 211 307 re f")
        let result = await PDFKitRenderer().renderFitted(pdf: pdf, page: 0, maxPixels: 60_000)
        guard let raster = raster(result) else { return }
        let top = (0..<raster.width).map { ($0, 0) }
        let bottom = (0..<raster.width).map { ($0, raster.height - 1) }
        let left = (0..<raster.height).map { (0, $0) }
        let right = (0..<raster.height).map { (raster.width - 1, $0) }
        let pale = (top + bottom + left + right).filter { raster.level($0.0, $0.1) > 8 }.count
        #expect(pale == 0)
    }

    @Test(arguments: degenerateBoxes)
    func degenerateBoxesStayBounded(media: String, crop: String?) async {
        let budget: Int64 = 10_000
        for rotate in [nil, "90", "180", "270", "45"] {
            let pdf = markedPDF(
                media: media, crop: crop, rotate: rotate,
                area: CGRect(x: 0, y: 0, width: 200, height: 300))
            let renderer = PDFKitRenderer()
            let results = [
                await renderer.renderFitted(pdf: pdf, page: 0, maxPixels: budget),
                await renderer.render(
                    pdf: pdf, page: 0, widthPx: 60, heightPx: 80, sourceRect: .fullPage),
                await renderer.render(
                    pdf: pdf, page: 0, widthPx: 60, heightPx: 80,
                    sourceRect: .subRect(left: 0, top: 0, right: 0.5, bottom: 0.5)),
            ]
            for result in results {
                guard case .ok(_, let width, let height, let aspect) = result else { continue }
                #expect(width > 0 && height > 0 && Int64(width) * Int64(height) <= budget)
                #expect(aspect.isFinite && aspect > 0)
            }
        }
    }

    /// The thumbnail, the stored raster and the question's preview of one import.
    @Test(arguments: [
        rotated("unrotated", nil, turns: 0, landscape: true),
        rotated("/Rotate 90", "90", turns: 1, landscape: false),
    ])
    fileprivate func importKeepsTheShownShape(page: Shown) async throws {
        let kept = Kept()
        let importer = DefaultPDFImporter(config: PDFImportConfig())
        let result = try await importer.import(
            source: .data(page.pdf), displayLabel: "x",
            confirm: { _, preview in
                kept.keep(preview: preview)
                return "x"
            },
            persist: { _, _, _, thumbnail, rasters in kept.keep(thumbnail: thumbnail, rasters: rasters) })
        guard case .imported = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        guard let thumbnail = raster(png: kept.thumbnail), let stored = kept.rasters.first,
            let storedRaster = raster(png: stored.pngBytes), let preview = kept.preview
        else {
            Issue.record("nothing kept")
            return
        }
        #expect(thumbnail.width == 600 && thumbnail.height == 800)
        page.check(thumbnail, "thumbnail")
        #expect(stored.widthPx == storedRaster.width && stored.heightPx == storedRaster.height)
        page.checkShape(storedRaster)
        page.check(storedRaster, "stored raster")
        let previewRaster = raster(preview)
        page.checkShape(previewRaster)
        page.check(previewRaster, "preview")
    }
}

private final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [RenderResult] = []
    var all: [RenderResult] { syncLocked(lock) { _all } }
    func append(_ result: RenderResult) { syncLocked(lock) { _all.append(result) } }
}

private final class Kept: @unchecked Sendable {
    private let lock = NSLock()
    private var _preview: CGImage?
    private var _thumbnail = Data()
    private var _rasters: [StoredPageRaster] = []
    var preview: CGImage? { syncLocked(lock) { _preview } }
    var thumbnail: Data { syncLocked(lock) { _thumbnail } }
    var rasters: [StoredPageRaster] { syncLocked(lock) { _rasters } }
    func keep(preview: CGImage) { syncLocked(lock) { _preview = preview } }
    func keep(thumbnail: Data, rasters: [StoredPageRaster]) {
        syncLocked(lock) {
            _thumbnail = thumbnail
            _rasters = rasters
        }
    }
}
#endif
