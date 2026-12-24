import CoreGraphics
import PassesCore
import PassesUICore
import SwiftUI
import Testing

@testable import PassesUI

/// What the card's scan surface draws under the code: the payload, and no provenance caption.
@MainActor
@Suite("ScannableCardScreen under the code")
struct ScannableCardNoCaptionTests {

    private nonisolated static let tints: [ArgbColor?] = [nil, ArgbColor(argb: 0xFF90_C090)]

    @Test(arguments: tints)
    func thePayloadStandsBelowTheCode(_ faceTint: ArgbColor?) throws {
        let page = try Self.render(faceTint, showLabel: false, scale: 2)
        let code = try #require(page.code())
        // Clear of the code by the gap that `Raster.code` stops at.
        let below = Raster.Box(left: 0, right: page.width - 1, top: code.bottom + 16, bottom: page.height - 1)
        #expect(page.darkBox(in: below) != nil)
    }

    @Test(arguments: tints)
    func nothingIsDrawnAtTheFootOfTheScreen(_ faceTint: ArgbColor?) throws {
        let page = try Self.render(faceTint, showLabel: true, scale: 1)
        let foot = Raster.Box(left: 0, right: page.width - 1, top: page.height - 100, bottom: page.height - 1)
        #expect(page.isBare(foot))
    }

    private static func render(_ faceTint: ArgbColor?, showLabel: Bool, scale: CGFloat) throws -> Raster {
        let result = ScannableCardInputValidator.validate(
            input: ScannableCardCreateInput(payload: "LOCKER-0042", format: .qr, label: "Card"),
            id: ScannableCardId("card-1"), createdAt: PassInstant(epochMillis: 0))
        guard case .success(let card) = result else {
            Issue.record("rejected fixture")
            throw CancellationError()
        }
        let renderer = ImageRenderer(
            content: ScannableCardScreen(card: card, showLabel: showLabel, faceTint: faceTint)
                .frame(width: 360, height: 900)
                .background(Color(white: 0.6))
                .environment(\.colorScheme, .light))
        renderer.scale = scale
        return try Raster(try #require(renderer.cgImage))
    }
}
