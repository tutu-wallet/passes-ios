import PassesCore
import PassesUICore
import SwiftUI

/// Scan surface for a `ScannableCard`: its code on white, label and payload, and no provenance (`SECURITY.md`).
/// An opaque `faceTint` colours a card face, never the code panel; `showLabel` gates the label alone.
public struct ScannableCardScreen: View {
    let card: ScannableCard
    let showLabel: Bool
    let faceTint: ArgbColor?

    public init(card: ScannableCard, showLabel: Bool = true, faceTint: ArgbColor? = nil) {
        self.card = card
        self.showLabel = showLabel
        self.faceTint = faceTint
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let paint = Self.facePaint(faceTint) {
                tintedCodeCard(paint)
                    .padding(Self.screenMargin)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                untintedBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Label above, code and payload on the white backing.
    @ViewBuilder
    private var untintedBody: some View {
        if showLabel {
            Text(isolated(card.label))
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.tail)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
        }
        VStack(spacing: 12) {
            // The payload below announces the code.
            ScannableCodeImage(card: card, imageDescription: nil)
            Text(isolated(card.payload))
                .font(.system(.footnote, design: .monospaced))
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
        }
        .padding(Self.codePadding)
        .background(Self.scanCodePanel, in: RoundedRectangle(cornerRadius: Self.panelRadius))
        .environment(\.colorScheme, .light)
        .padding(Self.screenMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The tinted card (Android `CodeCard`): tinted face, white code panel,
    /// then label and payload readback ON the face in luminance-derived ink.
    private func tintedCodeCard(_ paint: FacePaint) -> some View {
        VStack(spacing: Self.panelToTextGap) {
            // The label and payload below announce this card (`nil` hides only
            // the rendered image; an encode failure keeps its label).
            ScannableCodeImage(card: card, imageDescription: nil)
                .padding(Self.codePadding)
                .background(
                    Self.scanCodePanel, in: RoundedRectangle(cornerRadius: Self.panelRadius)
                )
                // Defensive: keeps the white panel a light-scheme island if
                // anything scheme-aware is ever added inside it.
                .environment(\.colorScheme, .light)
            VStack(spacing: Self.labelToPayloadGap) {
                if showLabel {
                    Text(isolated(card.label))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(paint.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
                // POS-scan fallback (GH #102) on the face, not the code panel,
                // so the panel stays a pure scan target. Full ink on a tint:
                // the flip's worst case leaves no headroom for alpha.
                Text(isolated(card.payload))
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(paint.ink)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
        }
        .padding(Self.cardPadding)
        .background(paint.face, in: RoundedRectangle(cornerRadius: Self.cardRadius))
    }

    /// The tinted face's resolved paint pair.
    struct FacePaint: Equatable {
        let face: Color
        let ink: Color
    }

    /// Pure paint decision for the face, routed through the shared
    /// `faceIsTinted` gate so the body cannot skip it — `nil` means "render
    /// the untinted surface". Internal so a test pins BOTH directions (the
    /// wpass-80y.5 lesson: pinning only the fallback leaves "ignores faceTint
    /// entirely" green).
    static func facePaint(_ faceTint: ArgbColor?) -> FacePaint? {
        guard faceIsTinted(faceTint), let faceTint else { return nil }
        return FacePaint(face: faceTint.swiftUIColor, ink: inkOn(faceTint))
    }

    /// White padding around the code; the scan quiet zone is in the raster.
    static let codePadding: CGFloat = 16

    /// Literally white, never a theme token and never the face tint: the code
    /// is real content and must stay theme-independent and scannable in dark
    /// mode. Rerouting the panel off this constant, or letting a tint reach it,
    /// is amending the contract rather than refactoring it.
    static let scanCodePanel = Color.white

    // Shared by BOTH arms deliberately: the screen inset and panel corner
    // predate the tint and the 26.08.08 anatomy assigns them the same values.
    private static let screenMargin: CGFloat = 24
    private static let panelRadius: CGFloat = 16

    // Tinted-face registers (26.08.08 design card anatomy; wpass-80y.1).
    private static let cardRadius: CGFloat = 20
    private static let cardPadding: CGFloat = 18
    private static let panelToTextGap: CGFloat = 16
    private static let labelToPayloadGap: CGFloat = 4
}

/// Contrast-derived ink for text sitting on the tinted face. Consumers may pass
/// any tint, so the flip keeps the label and payload legible rather than
/// assuming a light palette. Neutral black/white by design: `PassesUI` carries
/// no brand values. Internal so a test can pin the guarantee across the tint
/// range rather than at whichever swatches a smoke test picks.
func inkOn(_ tint: ArgbColor) -> Color {
    relativeLuminance(tint) > inkFlipLuminance ? .black : .white
}

/// WCAG relative luminance of the tint's nominal (alpha-ignored) sRGB value.
private func relativeLuminance(_ color: ArgbColor) -> Double {
    func channel(_ value: UInt8) -> Double {
        let c = Double(value) / 255.0
        return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channel(color.red) + 0.7152 * channel(color.green)
        + 0.0722 * channel(color.blue)
}

/// Where black and white ink tie on WCAG contrast: black scores `(L + 0.05) / 0.05`
/// and white `1.05 / (L + 0.05)`, which cross at `L = sqrt(0.0525) - 0.05 ≈ 0.179`.
/// Flipping at the intuitive 0.5 would hand every mid-tone tint the WORSE of the
/// two inks. The tie point is also the worst case: no tint scores below ~4.58:1
/// against the ink chosen here.
private let inkFlipLuminance = 0.179
