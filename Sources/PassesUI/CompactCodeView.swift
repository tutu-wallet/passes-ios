import PassesCore
import PassesUICore
import SwiftUI

/// A `(payload, format)` code at the caller's size: a small preview off a list, or a code form's own
/// code at full width. Never on a list item; `SECURITY.md`, "What a host must do", bounds both uses.
///
/// The code stands on literal white with its symbology's quiet zone at any size, with no label or
/// caption. A code that cannot be encoded draws a blank tile described as a failure.
/// `contentDescription` is the caller's, or nil where a parent element carries it.
public struct CompactCodeView: View {
    let payload: String
    let format: ScannableFormat
    let contentDescription: String?

    public init(payload: String, format: ScannableFormat, contentDescription: String? = nil) {
        self.payload = payload
        self.format = format
        self.contentDescription = contentDescription
    }

    public var body: some View {
        let (minWidth, minHeight) = format.compactMinSize
        ZStack {
            compactCodeBacking
            if let cgImage = CompactCodeView.renderImage(payload: payload, format: format) {
                codeImage(cgImage)
                    .padding(framePadding)
            } else {
                // Same-sized failure tile; silent blank rectangles are the worst
                // a11y failure mode. Wording matches ScannableCardView's placeholder.
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel(Text("Barcode failed to render"))
            }
        }
        .frame(minWidth: minWidth, minHeight: minHeight)
    }

    @ViewBuilder
    private func codeImage(_ cgImage: CGImage) -> some View {
        let image = CodeRaster(image: cgImage)
        Group {
            switch format {
            // 2D symbols carry data on both axes: never stretch.
            case .qr, .aztec, .pdf417:
                image.aspectRatio(contentMode: .fit)
            case .code128, .ean13, .upcA, .code39:
                image
            }
        }
        .modifier(CompactCodeAccessibility(contentDescription: contentDescription))
    }

    /// The raster with its quiet zone. An encode failure returns nil (failure tile), never the
    /// detail surfaces' grey placeholder; internal so tests pin the routing.
    internal static func renderImage(payload: String, format: ScannableFormat) -> CGImage? {
        switch BarcodeEncoder.encode(payload: payload, format: format) {
        case .success(.image(let image)):
            return addingQuietZone(to: image, format: format)
        case .success(.matrix(let matrix)):
            return BarcodeRenderer.cgImage(matrix: matrix)
                .flatMap { addingQuietZone(to: $0, format: format) }
        case .failure:
            return nil
        }
    }
}

/// An encoded code's raster, scaled with nearest-neighbour so its modules stay sharp.
struct CodeRaster: View {
    let image: CGImage

    var body: some View {
        Image(decorative: image, scale: 1, orientation: .up)
            .interpolation(.none)
            .resizable()
    }
}

/// A code's raster as its format is drawn in a slot: a 1D symbol's bars carry nothing vertically and fill it.
struct PolicyRaster: View {
    let image: CGImage
    let format: ScannableFormat

    var body: some View {
        switch format.renderPolicy {
        case .stretchToWidth:
            CodeRaster(image: image)
        case .fitSquare, .fitToWidth:
            CodeRaster(image: image).aspectRatio(contentMode: .fit)
        }
    }
}

/// Applies the caller's merged card description, or marks the render as
/// decorative when a parent accessibility element already carries it.
private struct CompactCodeAccessibility: ViewModifier {
    let contentDescription: String?

    func body(content: Content) -> some View {
        if let contentDescription {
            content.accessibilityLabel(Text(contentDescription))
        } else {
            content.accessibilityHidden(true)
        }
    }
}

/// Literally white, never a theme surface token, so the code scans in dark mode.
internal let compactCodeBacking: Color = .white

private let framePadding: CGFloat = 8

extension ScannableFormat {
    /// Floors far below `ScannableCardView`'s gate-distance minimums: they only stop a collapsed
    /// render when the caller forgets to size the tile.
    internal var compactMinSize: (CGFloat, CGFloat) {
        switch self {
        case .qr, .aztec: return (48, 48)
        case .code128, .ean13, .upcA, .code39, .pdf417: return (96, 32)
        }
    }
}
