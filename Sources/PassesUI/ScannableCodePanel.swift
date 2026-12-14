import PassesCore
import SwiftUI

/// A card's code on a literally white panel, its payload read back under it unless `showReadback` is off.
/// Give it a bounded width and no height bound, in a vertical scroll.
public struct ScannableCodePanel: View {
    let card: ScannableCard
    let showReadback: Bool

    public init(card: ScannableCard, showReadback: Bool = true) {
        self.card = card
        self.showReadback = showReadback
    }

    public var body: some View {
        // A failed encode is nil, never the detail surface's grey placeholder.
        let image = CompactCodeView.renderImage(payload: card.payload, format: card.format)
        CodePanel(
            codeSize: Self.slotSize(format: card.format, image: image),
            text: showReadback ? card.payload : nil,
            codeDescription: Self.codeDescription(format: card.format, encoded: image != nil)
        ) {
            if let image {
                codeImage(image)
            }
        }
    }

    /// The format's minimum, except PDF417: its slot takes the raster's own shape at the minimum
    /// width, so the code is never drawn narrower than that.
    static func slotSize(format: ScannableFormat, image: CGImage?) -> (CGFloat, CGFloat) {
        let minimum = format.minRenderSize
        guard format == .pdf417, let image, image.width > 0, image.height > 0 else { return minimum }
        return (minimum.0, minimum.0 * CGFloat(image.height) / CGFloat(image.width))
    }

    @ViewBuilder
    private func codeImage(_ image: CGImage) -> some View {
        let raster = CodeRaster(image: image)
        switch card.format.renderPolicy {
        // The bars of a 1D symbol carry nothing vertically, so they fill the slot.
        case .stretchToWidth:
            raster
        case .fitSquare, .fitToWidth:
            raster.aspectRatio(contentMode: .fit)
        }
    }

    static func codeDescription(format: ScannableFormat, encoded: Bool) -> String {
        encoded ? spokenName(format) : failureDescription
    }

    static let failureDescription = "Barcode failed to render"

    static func spokenName(_ format: ScannableFormat) -> String {
        switch format {
        case .qr: return "QR code"
        case .aztec: return "Aztec code"
        case .pdf417, .code128, .ean13, .upcA, .code39: return "Barcode"
        }
    }
}
