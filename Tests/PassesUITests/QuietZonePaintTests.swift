import CoreGraphics
import PassesCore
import PassesUICore
import SwiftUI
import Testing

@testable import PassesUI

/// The white each card view paints beside its code, in the code's own modules, read from rendered
/// pixels on a black page so that only the view's own white counts.
@MainActor
@Suite("Painted quiet zones")
struct QuietZonePaintTests {

    private static let payloads: [ScannableFormat: String] = [
        .qr: "https://a.example/LOCKER-0042", .aztec: "LOCKER-0042", .pdf417: "LOCKER-0042",
        .code128: "21000456782", .ean13: "4006381333931", .upcA: "036000291452", .code39: "LOCKER-1",
    ]

    // One character makes the widest modules, against which fixed padding counts least.
    private static let shortest: [ScannableFormat: String] = [.code128: "A", .code39: "A"]

    @Test func scannableCardView() throws {
        try expectQuietZones("ScannableCardView", widths: [320, 700]) { card, _ in
            AnyView(ScannableCardView(card: card))
        }
    }

    @Test func untintedCardScreen() throws {
        try expectQuietZones("ScannableCardScreen", widths: [360, 800]) { card, _ in
            AnyView(ScannableCardScreen(card: card, showLabel: false, trustCaption: .hostedTypeRow))
        }
    }

    @Test func tintedCardScreen() throws {
        try expectQuietZones("ScannableCardScreen tinted", widths: [360, 800]) { card, _ in
            AnyView(
                ScannableCardScreen(
                    card: card, showLabel: false, trustCaption: .hostedTypeRow,
                    faceTint: ArgbColor(argb: 0xFF90_C090)))
        }
    }

    @Test func codePanel() throws {
        try expectQuietZones("ScannableCodePanel", widths: [152, 700]) { card, _ in
            AnyView(ScannableCodePanel(card: card))
        }
    }

    @Test func compactCodeView() throws {
        try expectQuietZones("CompactCodeView", widths: [120, 600]) { card, width in
            let square = card.format == .qr || card.format == .aztec
            return AnyView(
                CompactCodeView(payload: card.payload, format: card.format)
                    .frame(width: width, height: square ? width : width * 0.6))
        }
    }

    /// A pass's own code.
    @Test func barcodeView() throws {
        let formats: [BarcodeFormat] = [.qr, .aztec, .pdf417, .code128]
        try expectQuietZones(
            "BarcodeView", widths: [320, 700], formats: formats.map(\.symbology)
        ) { card, _ in
            let format = formats.first { $0.symbology == card.format } ?? .qr
            return AnyView(
                BarcodeView(barcode: Barcode(format: format, message: card.payload, messageEncoding: "utf-8")))
        }
    }

    // The densest codes a card holds, where a module is smallest against any fixed padding.
    @Test func theLargestQrAndPdf417KeepTheirQuietZone() throws {
        let largest: [ScannableFormat: String] = [
            .qr: String(repeating: "https://a.example/Zq7-", count: 91).prefix(2000).description,
            .pdf417: String(repeating: "https://a.example/Zq7-", count: 37).prefix(800).description,
        ]
        try expectQuietZones(
            "CompactCodeView largest", widths: [700], formats: [.qr, .pdf417], fixtures: largest
        ) { card, width in
            AnyView(
                CompactCodeView(payload: card.payload, format: card.format)
                    .frame(width: width, height: card.format == .qr ? width : width * 0.6))
        }
    }

    private func expectQuietZones(
        _ name: String, widths: [CGFloat], formats: [ScannableFormat] = ScannableFormat.allCases,
        fixtures: [ScannableFormat: String]? = nil, view: (ScannableCard, CGFloat) -> AnyView
    ) throws {
        for format in formats {
            let payload = try #require(fixtures?[format] ?? Self.shortest[format] ?? Self.payloads[format])
            let card = try Self.card(payload, format)
            // From the encoder itself, so the measure does not rest on what the views add.
            let modules = try Self.symbolWidth(payload, format)
            for width in widths {
                let renderer = ImageRenderer(
                    content: view(card, width).frame(width: width, height: 900).background(Color.black)
                        .environment(\.colorScheme, .light))
                renderer.scale = 2
                let page = try Raster(try #require(renderer.cgImage))
                let code = try #require(page.code(), "\(name) \(format) at \(width) draws no code")
                let module = Double(code.right - code.left + 1) / Double(modules)
                let beside = Double(page.whiteBeside(code)) / module
                let stacked = Double(page.whiteAboveAndBelow(code)) / module
                // Nearest-neighbour scaling rounds each edge by up to a pixel.
                let needed = Double(format.quietZoneModules) - 1 / module
                #expect(beside >= needed, "\(name) \(format) at \(width): \(beside) modules beside")
                if [.qr, .pdf417].contains(format) {
                    #expect(stacked >= needed, "\(name) \(format) at \(width): \(stacked) above and below")
                }
            }
        }
    }

    private static func card(_ payload: String, _ format: ScannableFormat) throws -> ScannableCard {
        let result = ScannableCardInputValidator.validate(
            input: ScannableCardCreateInput(payload: payload, format: format, label: "Card"),
            id: ScannableCardId("card-1"), createdAt: PassInstant(epochMillis: 0))
        guard case .success(let card) = result else {
            Issue.record("rejected fixture \(payload) \(format)")
            throw CancellationError()
        }
        return card
    }

    /// From the first dark column to the last, in modules.
    private static func symbolWidth(_ payload: String, _ format: ScannableFormat) throws -> Int {
        guard case .success(let symbol) = BarcodeEncoder.encode(payload: payload, format: format) else {
            throw CancellationError()
        }
        let image: CGImage
        switch symbol {
        case .image(let generated): image = generated
        case .matrix(let matrix): image = try #require(BarcodeRenderer.cgImage(matrix: matrix))
        }
        let raster = try Raster(image)
        let box = try #require(raster.darkBox(in: raster.bounds))
        return box.right - box.left + 1
    }
}
