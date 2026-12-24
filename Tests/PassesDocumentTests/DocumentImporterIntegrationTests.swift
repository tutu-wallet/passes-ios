import CoreGraphics
import Foundation
import ImageIO
import PassesBarcode
import PassesCore
import PassesPDFCore
import Testing
import UniformTypeIdentifiers

@testable import PassesDocument
@testable import PassesImage

/// Lanes of its own: a full shared bank refuses at once, and these tests run beside others that decode.
func decoderWithOwnLanes() -> any BoundedImageDecoder {
    DefaultBoundedImageDecoder(
        config: ImageDecodeConfig(decodeTimeout: generousDecodeBudget), lanes: ImageDecodeLanes(lanes: 1))
}

/// These assert what the importer reads, not how fast; a cold Vision start on CI
/// can outrun the production 5 s budget.
private let generousDecodeBudget: Duration = .seconds(120)

/// End to end through the real importer: image decode, Vision extraction and PDF backend, all
/// in process (§7). Fixtures come from the kernel's own `BarcodeEncoder`.
@Suite("Document importer integration")
struct DocumentImporterIntegrationTests {

    private static func makeImporter() -> any DocumentImporter {
        makeDocumentImporter(
            config: DocumentImportConfig(),
            barcodeDecoder: VisionBarcodeImageDecoder(
                config: BarcodeDecodeConfig(decodeTimeout: generousDecodeBudget)),
            imageDecoder: decoderWithOwnLanes())
    }

    @Test func qrBearingPngImportsAsOneCompositeArtifact() async throws {
        let png = try Self.qrPng(payload: "WALT-COMPOSITE-1")
        nonisolated(unsafe) var persisted: [DocumentPersist] = []
        let result = try await Self.makeImporter().import(
            source: .data(png), displayLabel: "Loyalty", lookForCode: true,
            confirm: { question in
                guard case .image(_, _, _, let code) = question.content,
                    case .found(let payload, _) = code
                else { return DocumentImportAnswer(label: question.label, keepCode: false) }
                return DocumentImportAnswer(
                    label: question.label, keepCode: payload == "WALT-COMPOSITE-1")
            },
            persist: { persisted.append($0) })

        guard case .importedBarcodedImage(let doc) = result else {
            Issue.record("expected composite, got \(result)")
            return
        }
        // The SAME single row carries the image bytes AND the barcode.
        #expect(doc.barcodePayload == "WALT-COMPOSITE-1")
        #expect(doc.barcodeFormat == .qr)
        guard case .barcodedImage(_, let bytes, let thumb, let format, _, _, _, _, _) = persisted.first
        else {
            Issue.record("expected barcodedImage persist, got \(persisted)")
            return
        }
        let verbatim = bytes == png
        #expect(verbatim, "original bytes persist verbatim")
        #expect(!thumb.isEmpty, "thumbnail is a Walt-produced PNG")
        #expect(format == .png)
    }

    @Test func aLeftOutCodeImportsAsAPlainImage() async throws {
        let png = try Self.qrPng(payload: "DECLINE-ME")
        nonisolated(unsafe) var persisted: [DocumentPersist] = []
        let result = try await Self.makeImporter().import(
            source: .data(png), displayLabel: "Photo", lookForCode: true,
            confirm: { DocumentImportAnswer(label: $0.label, keepCode: false) },
            persist: { persisted.append($0) })

        guard case .importedImage = result else {
            Issue.record("expected plain image, got \(result)")
            return
        }
        guard case .image(_, _, _, _, _, _, let extraction, _) = persisted.first else {
            Issue.record("expected image persist, got \(persisted)")
            return
        }
        #expect(extraction == .declined)
    }

    @Test func barcodeLessPhotoImportsAsAPlainImage() async throws {
        let png = try Self.plainPng(width: 64, height: 48)
        nonisolated(unsafe) var persisted: [DocumentPersist] = []
        let result = try await Self.makeImporter().import(
            source: .data(png), displayLabel: "Photo", lookForCode: true,
            confirm: { DocumentImportAnswer(label: $0.label, keepCode: true) },
            persist: { persisted.append($0) })

        guard case .importedImage(let doc) = result else {
            Issue.record("expected plain image, got \(result)")
            return
        }
        #expect(doc.widthPx == 64)
        #expect(doc.heightPx == 48)
        guard case .image(_, _, _, _, _, _, let extraction, _) = persisted.first else {
            Issue.record("expected image persist, got \(persisted)")
            return
        }
        #expect(extraction == .noCodeFound)
    }

    @Test func aLargeImageIsAskedAboutWithAPreviewInsideTheBounds() async throws {
        let png = try Self.plainPng(width: 1200, height: 3000)
        nonisolated(unsafe) var preview: CGImage?
        nonisolated(unsafe) var thumbnail = Data()
        _ = try await Self.makeImporter().import(
            source: .data(png), displayLabel: "Photo", lookForCode: false,
            confirm: { question in
                preview = question.preview
                return DocumentImportAnswer(label: question.label, keepCode: false)
            },
            persist: { thumbnail = $0.thumbnailBytes })
        // The bounded raster is 819 x 2048 here: already inside the box, so never enlarged.
        #expect(preview?.width == 819)
        #expect(preview?.height == 2048)
        #expect(!thumbnail.isEmpty)
    }

    @Test func aSquareImageIsScaledDownForThePreviewOnly() async throws {
        let png = try Self.plainPng(width: 2000, height: 2000)
        nonisolated(unsafe) var preview: CGImage?
        nonisolated(unsafe) var stored: Int?
        _ = try await Self.makeImporter().import(
            source: .data(png), displayLabel: "Photo", lookForCode: false,
            confirm: { question in
                preview = question.preview
                return DocumentImportAnswer(label: question.label, keepCode: false)
            },
            persist: {
                if case .image(_, _, _, _, let width, _, _, _) = $0 { stored = width }
            })
        #expect(preview?.width == 1536)
        #expect(preview?.height == 1536)
        #expect(stored == 2000)
    }

    @Test func aLandscapeImageGetsTheBoxTurnedItsWayUp() async throws {
        let png = try Self.plainPng(width: 2000, height: 1000)
        nonisolated(unsafe) var preview: CGImage?
        _ = try await Self.makeImporter().import(
            source: .data(png), displayLabel: "Photo", lookForCode: false,
            confirm: { question in
                preview = question.preview
                return DocumentImportAnswer(label: question.label, keepCode: false)
            },
            persist: { _ in })
        // An upright box would make it 1536 x 768.
        #expect(preview?.width == 2000)
        #expect(preview?.height == 1000)
    }

    /// The real PDF backend: the question carries page 0 and the answered name sticks.
    @Test func aRealPdfIsAskedAboutWithItsFirstPage() async throws {
        nonisolated(unsafe) var preview: CGImage?
        nonisolated(unsafe) var labels: [String] = []
        let result = try await Self.makeImporter().import(
            source: .data(try Self.onePagePdf()), displayLabel: "Suggested", lookForCode: true,
            confirm: { question in
                preview = question.preview
                return DocumentImportAnswer(label: "Chosen", keepCode: false)
            },
            persist: { labels.append($0.label) })
        guard case .importedPdf(let doc) = result else {
            Issue.record("expected importedPdf, got \(result)")
            return
        }
        #expect(doc.displayLabel == "Chosen")
        #expect(labels == ["Chosen"])
        let width = try #require(preview?.width)
        let height = try #require(preview?.height)
        #expect(width <= DocumentPreviewBounds.shortSidePx)
        #expect(height <= DocumentPreviewBounds.longSidePx)
        #expect(height > width, "upright page, upright preview")
    }

    // MARK: - Fixtures

    static func onePagePdf() throws -> Data {
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 500)
        guard let consumer = CGDataConsumer(data: out),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { throw FixtureUnsupported() }
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 20, y: 20, width: 100, height: 100))
        context.endPDFPage()
        context.closePDF()
        return out as Data
    }

    struct FixtureUnsupported: Error {}

    /// A real QR symbol from the kernel's own encoder, drawn onto a white
    /// quiet-zone canvas and PNG-encoded.
    static func qrPng(payload: String) throws -> Data {
        guard case .success(let symbol) = BarcodeEncoder.encode(payload: payload, format: .qr),
            case .image(let qr) = symbol
        else { throw FixtureUnsupported() }
        let scale = 8
        let quiet = 32
        let width = qr.width * scale + quiet * 2
        let height = qr.height * scale + quiet * 2
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { throw FixtureUnsupported() }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .none
        context.draw(
            qr,
            in: CGRect(
                x: quiet, y: quiet, width: qr.width * scale, height: qr.height * scale))
        guard let image = context.makeImage() else { throw FixtureUnsupported() }
        return try encodePngFixture(image)
    }

    static func plainPng(width: Int, height: Int) throws -> Data {
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { throw FixtureUnsupported() }
        context.setFillColor(CGColor(red: 0.4, green: 0.7, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw FixtureUnsupported() }
        return try encodePngFixture(image)
    }

    private static func encodePngFixture(_ image: CGImage) throws -> Data {
        let out = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                out, UTType.png.identifier as CFString, 1, nil)
        else { throw FixtureUnsupported() }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw FixtureUnsupported() }
        return out as Data
    }
}
