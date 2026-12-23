import CoreGraphics
import PassesCore
import SwiftUI
import Testing
import Vision

@testable import PassesUI

/// `CompactCodeView`: a real raster through the kernel encoder on a literally white backing, its
/// symbology's quiet zone at any size, and a failure tile where the encoder refuses.
@MainActor
@Suite("Compact code view")
struct CompactCodeViewTests {

    private static let payloads: [ScannableFormat: String] = [
        .qr: "https://a.example/LOCKER-0042", .aztec: "LOCKER-0042", .pdf417: "LOCKER-0042",
        .code128: "21000456782", .ean13: "4006381333931", .upcA: "036000291452", .code39: "LOCKER-1",
    ]

    @Test func theViewTakesAPayloadAFormatAndADescriptionOnly() {
        // The exact-arity reference fails to compile if any parameter is added, even a defaulted one.
        let locked: (String, ScannableFormat, String?) -> CompactCodeView =
            CompactCodeView.init(payload:format:contentDescription:)
        _ = locked
    }

    @Test func backingIsLiterallyWhiteNotAThemeToken() {
        #expect(compactCodeBacking == Color.white)
    }

    @Test func eachSymbologyAsksForTheWhiteItsSpecificationNames() {
        let expected: [ScannableFormat: Int] = [
            .code128: 10, .code39: 10, .ean13: 11, .upcA: 9, .qr: 4, .pdf417: 2, .aztec: 0,
        ]
        for format in ScannableFormat.allCases {
            #expect(format.quietZoneModules == expected[format], "\(format)")
        }
        #expect(expected.count == ScannableFormat.allCases.count)
    }

    @Test func everyFormatsRasterHoldsItsQuietZone() throws {
        for format in ScannableFormat.allCases {
            let payload = try #require(Self.payloads[format])
            let image = try #require(CompactCodeView.renderImage(payload: payload, format: format))
            let raster = try Raster(image)
            let box = try #require(raster.darkBox(in: raster.bounds))
            let zone = format.quietZoneModules
            #expect(box.left >= zone, "\(format) left")
            #expect(raster.width - 1 - box.right >= zone, "\(format) right")
            if [.qr, .aztec, .pdf417].contains(format) {
                #expect(box.top >= zone, "\(format) above")
                #expect(raster.height - 1 - box.bottom >= zone, "\(format) below")
            }
        }
    }

    @Test func theDetailViewsRasterHoldsItToo() throws {
        for format in ScannableFormat.allCases {
            let payload = try #require(Self.payloads[format])
            let detail = try Raster(try #require(BarcodeRenderer.cgImage(payload: payload, format: format)))
            let compact = try Raster(try #require(CompactCodeView.renderImage(payload: payload, format: format)))
            #expect(detail.width == compact.width, "\(format)")
            #expect(detail.darkBox(in: detail.bounds)?.left == compact.darkBox(in: compact.bounds)?.left, "\(format)")
        }
    }

    #if !targetEnvironment(simulator)
    @Test func everyFormatScansAtAFormsWidth() throws {
        for format in ScannableFormat.allCases {
            let payload = try #require(Self.payloads[format])
            let request = VNDetectBarcodesRequest()
            try VNImageRequestHandler(cgImage: try Self.paintedImage(payload, format, width: 313))
                .perform([request])
            var read = (request.results ?? []).compactMap(\.payloadStringValue)
            // Vision reads UPC-A as EAN-13 with a leading zero.
            if format == .upcA { read = read.map { String($0.drop { $0 == "0" }) } }
            let expected = format == .upcA ? String(payload.drop { $0 == "0" }) : payload
            #expect(read == [expected], "\(format)")
        }
    }
    #endif

    @Test func encodeFailuresRouteToFailureTileNotPlaceholder() {
        #expect(CompactCodeView.renderImage(payload: "4006381333930", format: .ean13) == nil)
        #expect(CompactCodeView.renderImage(payload: "not-digits", format: .upcA) == nil)
        #expect(CompactCodeView.renderImage(payload: "lowercase", format: .code39) == nil)
    }

    @Test func compactFloorsSitBelowGateDistanceMinimums() {
        #expect(ScannableFormat.qr.compactMinSize == (48, 48))
        for oneDimensional: ScannableFormat in [.code128, .ean13, .upcA, .code39] {
            #expect(oneDimensional.compactMinSize == (96, 32))
        }
        // The detail-surface minimums must stay untouched above the floors.
        #expect(ScannableFormat.qr.minRenderSize == (240, 240))
        #expect(ScannableFormat.code128.minRenderSize == (320, 96))
    }

    private static func paintedImage(_ payload: String, _ format: ScannableFormat, width: CGFloat) throws -> CGImage {
        let square = format == .qr || format == .aztec
        let renderer = ImageRenderer(
            content: CompactCodeView(payload: payload, format: format)
                .frame(width: width, height: square ? width : width * 0.6)
                .padding(24)
                .background(Color.black))
        renderer.scale = 2
        return try #require(renderer.cgImage)
    }
}
