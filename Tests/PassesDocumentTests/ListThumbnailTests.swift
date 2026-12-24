import CoreGraphics
import Foundation
import ImageIO
import PassesBarcode
import PassesCore
import PassesPDFCore
import PassesStorage
import Testing
import UniformTypeIdentifiers

@testable import PassesDocument
@testable import PassesPDF
@testable import PassesUI

/// Vision has no decoder in the simulator, so the code is read by a stand-in.
private struct ReadsList: BarcodeImageDecoder {
    func decode(source: BarcodeImageSource) async -> BarcodeDecodeResult {
        .decodedBarcode(payload: "LIST", format: .qr)
    }
}

/// What the real importer hands `persist` for a list.
@Suite("Document importer list thumbnail")
struct ImporterListThumbnailTests {

    @Test(arguments: [(1200, 3000, 320, 800), (2000, 1000, 600, 300), (601, 800, 600, 799)])
    func aLargeImageGetsAPictureInsideTheBox(
        width: Int, height: Int, listWidth: Int, listHeight: Int
    ) async throws {
        let source = try DocumentImporterIntegrationTests.plainPng(width: width, height: height)
        let stored = try await Self.persisted(source)
        let list = try #require(stored.list)
        #expect(list.widthPx == listWidth)
        #expect(list.heightPx == listHeight)
        // The kernel's own PNG reader takes it, at the size declared.
        let decoded = try #require(Self.decode(list.pngBytes))
        #expect(decoded.width == listWidth)
        #expect(decoded.height == listHeight)
        #expect(stored.thumbnail != list.pngBytes)
    }

    @Test(arguments: [(64, 48), (600, 800)])
    func anImageInsideTheBoxGetsNoSecondPicture(width: Int, height: Int) async throws {
        let source = try DocumentImporterIntegrationTests.plainPng(width: width, height: height)
        let stored = try await Self.persisted(source)
        #expect(stored.list == nil)
    }

    @Test func thePictureIsTheRasterTheSameWayUp() async throws {
        let stored = try await Self.persisted(try Self.topHalfRedPng(width: 1000, height: 1600))
        let list = try #require(stored.list)
        let image = try #require(Self.decode(list.pngBytes))
        #expect(Self.redAndBlue(image, x: 250, y: 100) == [255, 0])
        #expect(Self.redAndBlue(image, x: 250, y: 700) == [0, 255])
    }

    @Test func aCompositeAndARestoreGetOneToo() async throws {
        let source = try DocumentImporterIntegrationTests.plainPng(width: 1000, height: 1000)
        nonisolated(unsafe) var persisted: [DocumentPersist] = []
        let importer = Self.importer()
        _ = try await importer.restore(
            source: .data(source), displayLabel: "R", expectedCode: ExpectedCode(payload: "LIST", format: .qr),
            persist: { persisted.append($0) })
        guard case .barcodedImage(_, _, _, _, _, _, _, _, let list) = persisted.first else {
            Issue.record("expected barcodedImage persist, got \(persisted)")
            return
        }
        #expect(list?.widthPx == 600)
        #expect(list?.heightPx == 600)
    }

    @Test(arguments: [(SourceKind.wideGamut, 192), (.smallImage, 200), (.pdf, 200)])
    func boundedImageReadsThePictureAtTileBounds(kind: SourceKind, height: Int) async throws {
        let stored = try await Self.persisted(try Self.source(of: kind))
        // What a list is given: the picture of its own where there is one, else the thumbnail.
        let picture = stored.list?.pngBytes ?? stored.thumbnail
        let bounds = ImageRenderBounds(maxWidthPx: 150, maxHeightPx: 200)
        guard case .decoded(let image) = decodePassImage(picture, bounds: bounds) else {
            Issue.record("refused")
            return
        }
        #expect(image.width == 150)
        #expect(image.height == height)
    }

    @Test func aRasterThatCannotBeScaledGivesNil() throws {
        let context = try Self.context(width: 4, height: 4)
        let image = try #require(context.makeImage())
        #expect(scaledToFit(image, maxWidth: 0, maxHeight: 0) == nil)
    }

    @Test func storageAndTheKernelAgreeOnTheBox() {
        #expect(DocumentBounds.maxListThumbnailWidthPx == DefaultPDFImporter.thumbWidthPx)
        #expect(DocumentBounds.maxListThumbnailHeightPx == DefaultPDFImporter.thumbHeightPx)
    }

    // MARK: - Fixtures

    private static func importer() -> any DocumentImporter {
        makeDocumentImporter(
            config: DocumentImportConfig(), barcodeDecoder: ReadsList(), imageDecoder: decoderWithOwnLanes())
    }

    enum SourceKind {
        case wideGamut, smallImage, pdf
    }

    private static func source(of kind: SourceKind) throws -> Data {
        switch kind {
        case .smallImage: return try DocumentImporterIntegrationTests.plainPng(width: 600, height: 800)
        case .pdf: return try DocumentImporterIntegrationTests.onePagePdf()
        case .wideGamut: return try wideGamutPng(width: 700, height: 900)
        }
    }

    private static func wideGamutPng(width: Int, height: Int) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(try #require(CGColor(colorSpace: space, components: [1, 0.2, 0.1, 1])))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try png(context)
    }

    private static func persisted(_ source: Data) async throws -> (thumbnail: Data, list: StoredPageRaster?) {
        nonisolated(unsafe) var persisted: [DocumentPersist] = []
        let importer = Self.importer()
        _ = try await importer.import(
            source: .data(source), displayLabel: "Photo", lookForCode: false,
            confirm: { DocumentImportAnswer(label: $0.label, keepCode: false) },
            persist: { persisted.append($0) })
        switch persisted.first {
        case .image(_, _, let thumbnail, _, _, _, _, let list): return (thumbnail, list)
        case .pdf(_, _, let thumbnail, _, _): return (thumbnail, nil)
        default: throw DocumentImporterIntegrationTests.FixtureUnsupported()
        }
    }

    private static func decode(_ png: Data) -> PngPixels? {
        let result = PngDecoder.decode(png, maxWidthPx: 600, maxHeightPx: 800, maxSourcePixels: 600 * 800)
        guard case .decoded(let pixels) = result else { return nil }
        return pixels
    }

    private static func context(width: Int, height: Int) throws -> CGContext {
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw DocumentImporterIntegrationTests.FixtureUnsupported() }
        return context
    }

    private static func png(_ context: CGContext) throws -> Data {
        let out = NSMutableData()
        guard let image = context.makeImage(),
            let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)
        else { throw DocumentImporterIntegrationTests.FixtureUnsupported() }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw DocumentImporterIntegrationTests.FixtureUnsupported()
        }
        return out as Data
    }

    private static func topHalfRedPng(width: Int, height: Int) throws -> Data {
        let context = try context(width: width, height: height)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        return try png(context)
    }

    /// Red and blue at (x, y) from the top left.
    private static func redAndBlue(_ pixels: PngPixels, x: Int, y: Int) -> [UInt8] {
        let at = (y * pixels.width + x) * 4
        return [pixels.premultipliedRgba[at], pixels.premultipliedRgba[at + 2]]
    }
}
