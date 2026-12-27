import CoreImage
import Foundation
import PassesCore
import Testing

@testable import PassesUI

#if os(macOS)
import Vision
#endif

/// What each symbology is given for each declared charset. Port of passes-android `PassBarcodeMatrixTest`.
@Suite("Pass barcode charsets", .serialized)
struct PassBarcodeCharsetTests {
    private static let formats: [BarcodeFormat] = [.qr, .aztec, .pdf417, .code128]
    private static let latin1 = "café naïve ÀÿÞ±"
    private static let cjk = "Ticket-東京-123"

    private func barcode(_ message: String, _ encoding: String, _ format: BarcodeFormat) -> Barcode {
        Barcode(format: format, message: message, messageEncoding: encoding)
    }

    @Test(arguments: formats)
    func asciiIsDrawnWhateverIsDeclared(format: BarcodeFormat) {
        for encoding in ["utf-8", "iso-8859-1", "us-ascii", "utf-16", "Shift_JIS", ""] {
            #expect(PassBarcodeBytes.bytes(for: barcode("ABC-123", encoding, format)) == Data("ABC-123".utf8))
        }
    }

    @Test(arguments: formats)
    func nothingIsDrawnForAnUnfitOrUnknownCharsetOrAnEmptyMessage(format: BarcodeFormat) {
        #expect(PassBarcodeBytes.bytes(for: barcode(Self.cjk, "iso-8859-1", format)) == nil)
        #expect(PassBarcodeBytes.bytes(for: barcode(Self.latin1, "us-ascii", format)) == nil)
        #expect(PassBarcodeBytes.bytes(for: barcode(Self.latin1, "utf-16", format)) == nil)
        #expect(PassBarcodeBytes.bytes(for: barcode(Self.latin1, "Shift_JIS", format)) == nil)
        #expect(PassBarcodeBytes.bytes(for: barcode("", "utf-8", format)) == nil)
    }

    @MainActor @Test func theBlankIsDescribedAsAFailedRender() {
        #expect(BarcodeView.codeDescription(altText: "alt", drawn: false) == "Barcode failed to render")
        #expect(BarcodeView.codeDescription(altText: "alt", drawn: true) == "alt")
    }

    @Test func nonAsciiIsDrawnInTheDeclaredBytesOrNotAtAll() {
        #expect(PassBarcodeBytes.bytes(for: barcode(Self.cjk, "utf-8", .qr)) == Data(Self.cjk.utf8))
        for format: BarcodeFormat in [.qr, .aztec, .pdf417] {
            #expect(
                PassBarcodeBytes.bytes(for: barcode(Self.latin1, "iso-8859-1", format))
                    == Self.latin1.data(using: .isoLatin1))
        }
        for format: BarcodeFormat in [.aztec, .pdf417] {
            // The format's generator writes no header, so it is given nothing.
            #expect(PassBarcodeBytes.bytes(for: barcode(Self.latin1, "utf-8", format)) == nil)
            #expect(PassBarcodeBytes.headedSymbol(for: barcode(Self.cjk, "UTF8", format)) != nil)
            #expect(PassBarcodeBytes.headedSymbol(for: barcode(Self.latin1, "iso-8859-1", format)) == nil)
            #expect(PassBarcodeBytes.headedSymbol(for: barcode("ABC-123", "utf-8", format)) == nil)
        }
        for format: BarcodeFormat in [.qr, .code128] {
            #expect(PassBarcodeBytes.headedSymbol(for: barcode(Self.latin1, "utf-8", format)) == nil)
        }
        #expect(PassBarcodeBytes.bytes(for: barcode(Self.latin1, "utf-8", .code128)) == nil)
        #expect(PassBarcodeBytes.bytes(for: barcode(Self.latin1, "iso-8859-1", .code128)) == nil)
    }

    #if os(macOS)
    // Vision reads nothing in the simulator, so the round trips run on the host.
    @Test(arguments: formats)
    @MainActor func drawnAsciiReadsBack(format: BarcodeFormat) throws {
        #expect(try readBack(barcode("ABC-123", "utf-8", format)) == "ABC-123")
    }

    @Test @MainActor func drawnNonAsciiReadsBack() throws {
        #expect(try readBack(barcode(Self.cjk, "utf-8", .qr)) == Self.cjk)
        #expect(try readBack(barcode(Self.latin1, "utf-8", .qr)) == Self.latin1)
        for format: BarcodeFormat in [.aztec, .pdf417] {
            #expect(try readBack(barcode(Self.latin1, "iso-8859-1", format)) == Self.latin1)
            #expect(try readBack(barcode(Self.latin1, "utf-8", format)) == Self.latin1)
            #expect(try readBack(barcode(Self.cjk, "utf-8", format)) == Self.cjk)
        }
    }

    /// Why the header and the refusals stand: written without them, each reads back as other text.
    @Test func refusedWritingsReadBackWrong() throws {
        for name in ["CIAztecCodeGenerator", "CIPDF417BarcodeGenerator"] {
            #expect(try #require(try readBack(name, Data(Self.latin1.utf8))) != Self.latin1)
        }
        for name in ["CIQRCodeGenerator", "CIAztecCodeGenerator", "CIPDF417BarcodeGenerator"] {
            let data = try #require("café".data(using: .utf16))
            #expect(try #require(try readBack(name, data)) != "café")
        }
    }

    @MainActor private func readBack(_ barcode: Barcode) throws -> String? {
        try decode(try #require(BarcodeRenderer.cgImage(barcode: barcode)))
    }

    private func readBack(_ filterName: String, _ data: Data) throws -> String? {
        let filter = try #require(CIFilter(name: filterName))
        filter.setValue(data, forKey: "inputMessage")
        let output = try #require(filter.outputImage)
        return try decode(try #require(CIContext().createCGImage(output, from: output.extent)))
    }

    /// Scales the module-per-pixel raster up onto a white margin, then reads it.
    private func decode(_ symbol: CGImage) throws -> String? {
        let scaled = CIImage(cgImage: symbol).samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let page = CIImage(color: .white).cropped(to: scaled.extent.insetBy(dx: -80, dy: -80))
        let image = scaled.composited(over: page)
        let raster = try #require(CIContext().createCGImage(image, from: image.extent))
        let request = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: raster).perform([request])
        return request.results?.first?.payloadStringValue
    }
    #endif
}
