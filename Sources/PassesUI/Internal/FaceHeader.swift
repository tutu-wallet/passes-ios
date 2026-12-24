import PassesCore
import PassesUICore
import SwiftUI

/// The logo, icon or letter tile, then `logoText`, then up to three header fields. Every issuer text here has a
/// line limit, so no pass can push the signed name far down the face.
struct FaceHeader: View {
    let face: FaceContext

    @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 17

    var body: some View {
        if face.largeType {
            // All of the header follows the name line and the badge at these sizes.
            HStack(spacing: 10) {
                FaceLogo(face: face)
                title
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HeaderColumns(gap: 10, hasTitle: face.texts.logoText != nil) {
                FaceLogo(face: face)
                title
                HStack(alignment: .top, spacing: 16) {
                    ForEach(Array(face.texts.header.enumerated()), id: \.offset) { _, field in
                        HeaderCell(field: field, face: face, natural: .trailing, lines: 1)
                    }
                }
            }
            .modifier(TwoTitleLines(display: face.displayFace))
        }
    }

    @ViewBuilder private var title: some View {
        if let logoText = face.texts.logoText {
            let display = face.displayFace.flatMap { $0.covers(logoText.whole) ? $0 : nil }
            IssuerText(
                text: logoText.drawn, font: titleFont(display), colors: face.colors, color: face.colors.ink, lines: 2,
                tracking: titleSize * CGFloat(display?.letterSpacing ?? 0), spoken: logoText.whole)
        } else {
            Color.clear.frame(width: 0, height: 0)
        }
    }
}

private func titleFont(_ display: DisplayFace?) -> Font {
    display.map { .custom($0.fontName, size: 17, relativeTo: .headline) } ?? .headline
}

/// The header as tall as two title lines at least, in either face the title may take.
private struct TwoTitleLines: ViewModifier {
    let display: DisplayFace?

    func body(content: Content) -> some View {
        ZStack {
            Group {
                Text(verbatim: "\u{00A0}\n\u{00A0}").font(titleFont(nil))
                Text(verbatim: "\u{00A0}\n\u{00A0}").font(titleFont(display))
            }
            .hidden()
            .accessibilityHidden(true)
            content
        }
    }
}

private struct HeaderCell: View {
    let field: FaceField
    let face: FaceContext
    let natural: SwiftUI.TextAlignment
    let lines: Int
    var fills = false

    var body: some View {
        PlainFieldCell(
            field: field, face: face, font: .headline, lines: lines,
            natural: natural, labelLines: lines, fills: fills)
    }
}

/// The header's fields at the accessibility sizes, each on a row so that its words stay whole.
struct HeaderFieldRows: View {
    let face: FaceContext

    var body: some View {
        let fields = face.texts.header
        if !fields.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                    HeaderCell(field: field, face: face, natural: .leading, lines: 2, fills: true)
                }
            }
        }
    }
}

/// The logo, the title and the header fields: with a title, the fields take at most half of what follows the logo.
private struct HeaderColumns: Layout {
    let gap: CGFloat
    let hasTitle: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth(subviews)
        let sizes = sizes(width, subviews)
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let sizes = sizes(bounds.width, subviews)
        let left = bounds.minX
        let starts = [left, left + sizes[0].width + gap, bounds.maxX - sizes[2].width]
        for (index, subview) in subviews.enumerated() {
            let y = bounds.midY - sizes[index].height / 2
            subview.place(at: CGPoint(x: starts[index], y: y), proposal: ProposedViewSize(sizes[index]))
        }
    }

    private func sizes(_ width: CGFloat, _ subviews: Subviews) -> [CGSize] {
        let logo = subviews[0].sizeThatFits(.unspecified)
        let rest = max(0, width - logo.width - gap)
        let share = hasTitle ? rest / 2 : rest
        let fields = subviews[2].sizeThatFits(ProposedViewSize(width: share, height: nil))
        let room = max(0, rest - fields.width - gap)
        let title = subviews[1].sizeThatFits(ProposedViewSize(width: room, height: nil))
        let fieldsSize = CGSize(width: min(fields.width, share), height: fields.height)
        return [logo, CGSize(width: room, height: title.height), fieldsSize]
    }

    private func idealWidth(_ subviews: Subviews) -> CGFloat {
        subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(2 * gap, +)
    }
}

/// The pass's logo; without one, or when it is refused, its icon; without either, the letter tile.
private struct FaceLogo: View {
    let face: FaceContext

    var body: some View {
        if let logo = face.image(.logo) {
            picture(logo) { icon }
        } else {
            icon
        }
    }

    @ViewBuilder private var icon: some View {
        if let icon = face.image(.icon) {
            picture(icon) { tile }
        } else {
            tile
        }
    }

    private func picture(_ bytes: ImageBytes, @ViewBuilder otherwise: @escaping () -> some View) -> some View {
        let bounds = FaceSlot.bounds(FaceSlot.logoMaxWidth, FaceSlot.logoHeight, scale: face.scale)
        return LoadedPassImage(bytes: bytes, bounds: bounds, cache: face.cache, telemetry: face.telemetry) { image in
            ZStack {
                if case .refused = image {
                    otherwise()
                } else {
                    FacePicture(image: image, washed: face.colors.washed, alignment: .leading)
                        .frame(width: FaceSlot.logoWidth(bytes), height: FaceSlot.logoHeight)
                }
            }
        }
    }

    private var tile: some View {
        let letter = tileLetter(face.strings.lookupName(face.pass.organizationName))
        return Text(verbatim: isolated(letter))
            // Sized in points: the tile does not grow with the type size, so its letter must not either.
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(face.colors.ink)
            .lineLimit(1)
            .frame(width: FaceSlot.logoHeight, height: FaceSlot.logoHeight)
            .background(face.colors.ink.opacity(0.16))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
    }
}

/// The letter a pass's tile shows for `name`: its first letter or digit, composed with an accent that follows
/// it, or empty. Never a symbol or an emoji, which would draw in colours of its own.
func tileLetter(_ name: String) -> String {
    let scalars = name.unicodeScalars
    let found = scalars.indices.first { index in
        let properties = scalars[index].properties
        let letter = properties.isAlphabetic || properties.generalCategory == .decimalNumber
        // An ASCII digit is an emoji only as a keycap's base.
        return letter && !mark(properties.generalCategory) && (scalars[index].isASCII || !properties.isEmoji)
    }
    guard let found else { return "" }
    // The letter and the few marks that can compose with it.
    let window = String(String.UnicodeScalarView(scalars[found...].prefix(8)))
    return window.precomposedStringWithCanonicalMapping.unicodeScalars.first.map { String($0) } ?? ""
}

private func mark(_ category: Unicode.GeneralCategory) -> Bool {
    category == .nonspacingMark || category == .spacingMark || category == .enclosingMark
}
