import PassesUICore
import SwiftUI

extension FaceColors {
    /// The host's wash, one ink for every string; a fixed light grey and near-black without a theme.
    init(wash style: ExpiredBadgeStyle?) {
        let washInk = style?.washInk ?? ArgbColor(argb: 0xFF202020)
        let ink = washInk.swiftUIColor
        let ground = (style?.washGround ?? ArgbColor(argb: 0xFFE6E6E6)).swiftUIColor
        self.init(ground: ground, ink: ink, label: ink, washInk: washInk)
    }
}

/// The kernel's label on a washed face, on a row of its own over the header, so that no issuer text or image is
/// beside it. It wraps and is never cut, and the host's text paint does not reach it.
struct ExpiredLabel: View {
    let words: ExpiredWords
    let ink: Color

    var body: some View {
        Text(verbatim: words.onOneLine)
            .font(.headline)
            .foregroundStyle(ink)
            .italic(false)
            .underline(false)
            .strikethrough(false)
            .textCase(nil)
            .lineLimit(nil)
            .multilineTextAlignment(.leading)
            .textSelection(.disabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Whether `text` may draw a glyph in colours of its own: an emoji or a part of one past ASCII, a private-use
/// scalar, or one the system's Unicode does not know.
func mayDrawInColour(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
        guard scalar.value >= 0x80 else { return false }
        let properties = scalar.properties
        let category = properties.generalCategory
        if properties.isEmoji || category == .unassigned || category == .privateUse { return true }
        // Joiner, keycap, presentation selector and tags.
        let parts: Set<UInt32> = [0x200D, 0x20E3, 0xFE0F]
        return parts.contains(scalar.value) || (0xE0020...0xE007F).contains(scalar.value)
    }
}

/// Draws `content`, black on nothing, in `ink` alone, as much of it in each pixel as the pixel is dark. The
/// drawing is a picture, so `spoken` is what VoiceOver reads for it.
struct InOneInk<Content: View>: View {
    let ink: ArgbColor
    let spoken: String
    @ViewBuilder let content: Content

    var body: some View {
        content
            .hidden()
            .overlay {
                // Past the text on each side by the slot's reach, evenly, so that either direction places it alike.
                GeometryReader { proxy in
                    canvas(CGSize(width: proxy.size.width - 8, height: proxy.size.height - 16))
                }
                .padding(EdgeInsets(top: -8, leading: -4, bottom: -8, trailing: -4))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: spoken))
    }

    private func canvas(_ size: CGSize) -> some View {
        Canvas { context, drawn in
            context.addFilter(.colorMatrix(inkMask(ink)))
            context.drawLayer { layer in
                guard let symbol = layer.resolveSymbol(id: 0) else { return }
                layer.draw(symbol, at: CGPoint(x: drawn.width / 2, y: drawn.height / 2))
            }
        } symbols: {
            content
                .frame(width: size.width, height: size.height)
                .padding(EdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4))
                .tag(0)
        }
    }
}

/// Every pixel becomes `ink`, as opaque as it was less its lightness: black keeps its alpha and white goes clear.
func inkMask(_ ink: ArgbColor) -> ColorMatrix {
    var matrix = ColorMatrix()
    (matrix.r1, matrix.g2, matrix.b3) = (0, 0, 0)
    matrix.r5 = Float(ink.red) / 255
    matrix.g5 = Float(ink.green) / 255
    matrix.b5 = Float(ink.blue) / 255
    (matrix.a1, matrix.a2, matrix.a3, matrix.a4) = (-0.2126, -0.7152, -0.0722, 1)
    return matrix
}
