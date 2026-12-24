import Foundation
import PassesCore
import SwiftUI
import Testing

@testable import PassesUI

private final class Measured: @unchecked Sendable {
    var size = CGSize.zero
}

/// Offers its one subview `proposal` and records the size it takes.
private struct Probe: Layout {
    let proposal: ProposedViewSize
    let measured: Measured

    func sizeThatFits(proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        measured.size = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: 1, height: 1)
    }

    func placeSubviews(in _: CGRect, proposal _: ProposedViewSize, subviews _: Subviews, cache _: inout ()) {}
}

/// An opaque `width` x `height` image, already decoded into a cache so it is there in the first frame.
@MainActor
func picture(_ width: Int, _ height: Int) -> BoundedImage {
    let bytes = rgbaPng(width, height, [UInt8](repeating: 255, count: width * height * 4))
    let cache = PassImageCache()
    _ = cache.lookup(bytes, bounds: .default).keep(decodePassImage(bytes, bounds: .default))
    return BoundedImage(
        bytes: ImageBytes(bytes: bytes), contentDescription: nil, telemetry: NoopUiTelemetryGuard(), cache: cache)
}

/// Bytes that are refused, or with no cache not yet decoded: either way there is no image.
@MainActor
private func blank(refused: Bool) -> BoundedImage {
    let bytes = Data([1, 2, 3])
    let cache = PassImageCache()
    if refused { _ = cache.lookup(bytes, bounds: .default).keep(decodePassImage(bytes, bounds: .default)) }
    return BoundedImage(
        bytes: ImageBytes(bytes: bytes), contentDescription: nil, telemetry: NoopUiTelemetryGuard(), cache: cache)
}

@MainActor
private func size(_ view: some View, offered proposal: ProposedViewSize = .unspecified) -> CGSize {
    let measured = Measured()
    _ = ImageRenderer(content: Probe(proposal: proposal, measured: measured) { view }).cgImage
    return measured.size
}

private func isClose(_ a: CGSize, _ width: CGFloat, _ height: CGFloat) -> Bool {
    abs(a.width - width) < 0.01 && abs(a.height - height) < 0.01
}

@Suite("BoundedImage layout")
@MainActor
struct BoundedImageLayoutTests {
    @Test func anImageIsFittedInItsFrameAndNotStretched() {
        let offered = ProposedViewSize(width: 10, height: 10)
        #expect(isClose(size(picture(40, 10), offered: offered), 10, 2.5))
        #expect(isClose(size(picture(10, 40), offered: offered), 2.5, 10))
    }

    @Test func aVeryTallImageCannotAskForMoreThanTwoWidthsOfHeight() {
        let tall = picture(1, 1920)
        let byWidth = size(tall.frame(width: 48))
        #expect(isClose(byWidth, 48, 96), "\(byWidth)")
        let byHeight = size(tall.frame(height: 48))
        #expect(isClose(byHeight, 0.025, 48), "\(byHeight)")
    }

    @Test func aVeryWideImageCannotAskForMoreThanTwentyHeightsOfWidth() {
        let wide = picture(1920, 1)
        let byHeight = size(wide.frame(height: 48))
        #expect(isClose(byHeight, 960, 48), "\(byHeight)")
        let byWidth = size(wide.frame(width: 48))
        #expect(isClose(byWidth, 48, 0.025), "\(byWidth)")
    }

    @Test func anImageOfAnUsualShapeTakesTheSideLeftOpen() {
        #expect(isClose(size(picture(40, 10).frame(width: 20)), 20, 5))
        #expect(isClose(size(picture(286, 15).frame(height: 15)), 286, 15))
        #expect(isClose(size(picture(40, 60).frame(width: 20)), 20, 30))
        #expect(isClose(size(picture(40, 10)), 40, 10))
    }

    @Test(arguments: [true, false])
    func aViewWithoutAnImageIsASquareAndNotAllItIsOffered(refused: Bool) {
        let tall = size(blank(refused: refused), offered: .init(width: 48, height: 800))
        #expect(isClose(tall, 48, 48), "\(tall)")
        let open = size(blank(refused: refused).frame(width: 48))
        #expect(isClose(open, 48, 48), "\(open)")
    }

    @Test func theProposalsAStackProbesWithAreAnswered() {
        #expect(isClose(size(picture(40, 10), offered: .zero), 0, 0))
        #expect(isClose(size(picture(40, 10), offered: .infinity), 40, 10))
        #expect(isClose(size(blank(refused: true), offered: .zero), 0, 0))
    }

    @Test func anExtremeImageOfferedNeitherSideIsScaledDown() {
        let tall = size(picture(1, 1920))
        #expect(isClose(tall, 2.0 / 1920, 2), "\(tall)")
        let wide = size(picture(1920, 1))
        #expect(isClose(wide, 20, 20.0 / 1920), "\(wide)")
    }

    @Test func anOfferOutOfRangeStillGetsASizeInsideTheBounds() {
        let most = CGFloat.greatestFiniteMagnitude
        let cases: [(CGFloat?, CGFloat?, tall: CGSize, wide: CGSize)] = [
            (-5, 100, .zero, .zero),
            (nil, most, CGSize(width: 2.0 / 1920, height: 2), CGSize(width: 20, height: 20.0 / 1920)),
            (.nan, 100, CGSize(width: 100.0 / 1920, height: 100), CGSize(width: 2000, height: 2000.0 / 1920)),
            (48, .nan, CGSize(width: 96.0 / 1920, height: 96), CGSize(width: 48, height: 48.0 / 1920)),
            (.nan, .nan, CGSize(width: 2.0 / 1920, height: 2), CGSize(width: 20, height: 20.0 / 1920)),
        ]
        for (width, height, tall, wide) in cases {
            let offered = ProposedViewSize(width: width, height: height)
            for (view, expected) in [(picture(1, 1920), tall), (picture(1920, 1), wide)] {
                let taken = size(view, offered: offered)
                #expect(isClose(taken, expected.width, expected.height), "\(offered) gave \(taken)")
            }
        }
    }

    @Test func aHostCanStillFillATileAndCropIt() {
        let filled = picture(40, 10).scaledToFill().frame(width: 10, height: 10).clipped()
            .contentShape(Rectangle())
        #expect(isClose(size(filled), 10, 10))
        #expect(isClose(size(picture(40, 10).scaledToFill(), offered: .init(width: 10, height: 10)), 40, 10))
    }
}
