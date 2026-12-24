import PassesCore
import PassesUICore
import SwiftUI

/// The card's code alone, described by its label; a code that cannot be drawn leaves a described blank.
/// It draws no provenance signal: `SECURITY.md`, "What a host must do".
public struct ScannableCardView: View {
    let card: ScannableCard

    public init(card: ScannableCard) {
        self.card = card
    }

    public var body: some View {
        ScannableCodeImage(card: card, imageDescription: card.label)
    }
}

/// The code raster or its failure placeholder. A nil `imageDescription` hides the rendered image only,
/// where the caller's text announces it; the failure arm always keeps its label.
struct ScannableCodeImage: View {
    let card: ScannableCard
    let imageDescription: String?

    var body: some View {
        let (minWidth, minHeight) = card.format.minRenderSize
        Group {
            if let cgImage = BarcodeRenderer.cgImage(payload: card.payload, format: card.format) {
                if let imageDescription {
                    codeImage(cgImage).accessibilityLabel(Text(imageDescription))
                } else {
                    codeImage(cgImage).accessibilityHidden(true)
                }
            } else {
                Color.clear
                    .frame(minWidth: minWidth, minHeight: minHeight)
                    .accessibilityElement()
                    .accessibilityLabel(Text("Barcode failed to render"))
            }
        }
    }

    /// Applies the format's render policy. 1D symbols are stretched to the width at a fixed bar
    /// height: scaled by aspect they overflow the viewport (`.fill`) or get too short (`.fit`).
    @ViewBuilder
    private func codeImage(_ cgImage: CGImage) -> some View {
        let image = Image(decorative: cgImage, scale: 1, orientation: .up)
            .interpolation(.none)
            .resizable()
        switch card.format.renderPolicy {
        case .fitSquare(let minSide):
            image
                .aspectRatio(contentMode: .fit)
                .frame(minWidth: minSide, minHeight: minSide)
        case .stretchToWidth(let barHeight):
            image
                .frame(maxWidth: .infinity)
                .frame(height: barHeight)
        case .fitToWidth(let minHeight):
            image
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity)
                .frame(minHeight: minHeight)
        }
    }
}

/// How a symbology's raster is sized on the detail surfaces.
enum CodeRenderPolicy: Equatable {
    /// Square symbol: preserve aspect, never smaller than `minSide`.
    case fitSquare(minSide: CGFloat)
    /// 1D symbol: fill the available width, fixed `barHeight`. Never wider
    /// than its parent, so the surrounding layout cannot be dragged
    /// off-screen (ios-ra9).
    case stretchToWidth(barHeight: CGFloat)
    /// Wide 2D symbol (PDF417): keep the aspect, since data rides both axes, within the parent's width
    /// and at least `minHeight` tall.
    case fitToWidth(minHeight: CGFloat)
}

extension ScannableFormat {
    /// Derived from `minRenderSize` so the pinned gate-distance numbers stay
    /// the single source of truth.
    var renderPolicy: CodeRenderPolicy {
        switch self {
        case .qr, .aztec: return .fitSquare(minSide: minRenderSize.0)
        case .code128, .ean13, .upcA, .code39:
            return .stretchToWidth(barHeight: minRenderSize.1)
        case .pdf417: return .fitToWidth(minHeight: minRenderSize.1)
        }
    }

    var minRenderSize: (CGFloat, CGFloat) {
        switch self {
        // Square 2D symbols share the QR gate-distance floor. PDF417's height floor
        // follows the writer's measured aspect (see `fitToWidth`), not the 1D bar band.
        case .qr, .aztec: return (240, 240)
        case .code128, .ean13, .upcA, .code39: return (320, 96)
        case .pdf417: return (320, 90)
        }
    }

}
