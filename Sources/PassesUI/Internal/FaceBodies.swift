import PassesCore
import PassesUICore
import SwiftUI

/// The sizes a primary value steps through, the largest first: it takes the first that holds it on one line, and
/// wraps at the smallest.
enum PrimarySize {
    case route, largeTitle, title, title2

    var points: CGFloat {
        switch self {
        case .route: return 44
        case .largeTitle: return 34
        case .title: return 28
        case .title2: return 22
        }
    }

    var relativeTo: Font.TextStyle {
        switch self {
        case .route, .largeTitle: return .largeTitle
        case .title: return .title
        case .title2: return .title2
        }
    }

    static let display: [PrimarySize] = [.largeTitle, .title, .title2]
}

/// A primary value at one size, in the host's display face when that draws all of it.
struct PrimaryValue: View {
    let field: FaceField
    let size: PrimarySize
    let face: FaceContext
    let lines: Int
    let alignment: SwiftUI.TextAlignment

    /// The size's points as the type size in use scales its own text style.
    @ScaledMetric private var points: CGFloat

    init(
        field: FaceField, size: PrimarySize, face: FaceContext, lines: Int,
        alignment: SwiftUI.TextAlignment = .leading
    ) {
        (self.field, self.size, self.face, self.lines, self.alignment) = (field, size, face, lines, alignment)
        _points = ScaledMetric(wrappedValue: size.points, relativeTo: size.relativeTo)
    }

    var body: some View {
        let display = face.displayFace.flatMap { $0.covers(field.spokenValue) ? $0 : nil }
        IssuerText(
            text: field.value, font: font(display), colors: face.colors, color: face.colors.ink, lines: lines,
            alignment: alignment, tracking: points * CGFloat(display?.letterSpacing ?? 0))
    }

    private func font(_ display: DisplayFace?) -> Font {
        if let display { return .custom(display.fontName, size: size.points, relativeTo: size.relativeTo) }
        switch size {
        case .route: return .system(size: points)
        case .largeTitle: return .largeTitle
        case .title: return .title
        case .title2: return .title2
        }
    }
}

func hasLineBreak(_ text: String) -> Bool {
    text.unicodeScalars.contains(where: TextBounds.isLineBreak)
}

/// A primary field's cell with its value at the largest of `PrimarySize.display` that holds it on a line.
struct DisplayFieldCell: View {
    let field: FaceField
    let face: FaceContext

    var body: some View {
        FieldCell(field: field, face: face) { alignment in
            if hasLineBreak(field.value) {
                wrapped(alignment)
            } else {
                ViewThatFits(in: .horizontal) {
                    ForEach(PrimarySize.display, id: \.self) { size in
                        PrimaryValue(field: field, size: size, face: face, lines: 1)
                    }
                    wrapped(alignment)
                }
            }
        }
    }

    private func wrapped(_ alignment: FieldAlignment) -> some View {
        PrimaryValue(
            field: field, size: .title2, face: face, lines: face.valueLines, alignment: alignment.text)
    }
}

/// The primary fields as the pass's style sets them: a boarding pass's route; else the first field in display
/// type, over the strip of a pass that has one or beside the thumbnail its style draws, and later ones under it.
struct FacePrimary: View {
    let face: FaceContext

    var body: some View {
        let fields = face.texts.primary
        if face.pass.type == .boardingPass {
            if let origin = fields.first {
                BoardingRoute(origin: origin, destination: fields.dropFirst().first, face: face)
            }
        } else {
            if let strip = face.image(.strip) {
                StripPrimary(strip: strip, first: fields.first, face: face)
            } else {
                DisplayPrimary(first: fields.first, thumbnail: face.image(.thumbnail), face: face)
            }
            ForEach(Array(fields.dropFirst().enumerated()), id: \.offset) { _, field in
                StackedPrimary(field: field, face: face)
            }
        }
    }
}

/// A primary field after the first: the smallest display size, in the host's display face where that draws it.
private struct StackedPrimary: View {
    let field: FaceField
    let face: FaceContext

    var body: some View {
        FieldCell(field: field, face: face) { alignment in
            PrimaryValue(
                field: field, size: .title2, face: face, lines: face.valueLines, alignment: alignment.text)
        }
    }
}

private struct DisplayPrimary: View {
    let first: FaceField?
    let thumbnail: ImageBytes?
    let face: FaceContext

    var body: some View {
        if first != nil || thumbnail != nil {
            // At the accessibility sizes the thumbnail goes under the value, which needs the whole row.
            let layout =
                face.largeType
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(alignment: .bottom, spacing: 16))
            layout {
                if let first {
                    DisplayFieldCell(field: first, face: face)
                } else {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                }
                if let thumbnail { thumbnailSlot(thumbnail) }
            }
        }
    }

    private func thumbnailSlot(_ bytes: ImageBytes) -> some View {
        let size = FaceSlot.thumbnailSize(bytes)
        let bounds = FaceSlot.bounds(FaceSlot.thumbnail.width, FaceSlot.thumbnail.height, scale: face.scale)
        return LoadedPassImage(bytes: bytes, bounds: bounds, cache: face.cache, telemetry: face.telemetry) { image in
            FacePicture(image: image, fill: true, washed: face.colors.washed)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// The strip from edge to edge of the card, cut to a slot as high as PassKit's box for the style, with the first
/// primary field over its foot. A value too long for the slot runs on under it, on the ground.
private struct StripPrimary: View {
    let strip: ImageBytes
    let first: FaceField?
    let face: FaceContext

    var body: some View {
        let height = FaceSlot.stripHeight(face.pass.type)
        let bounds = FaceSlot.bounds(FaceSlot.stripWidth, height, scale: face.scale)
        LoadedPassImage(bytes: strip, bounds: bounds, cache: face.cache, telemetry: face.telemetry) { image in
            // A washed face's field over a picture is white; with no picture it is on the ground, in the ink.
            let whiteText = face.colors.washed && first != nil && image?.isDecoded == true
            field(height, whiteAbove: whiteText)
                // A least height reads as flexible to a column, which would then give the field less than it takes.
                .fixedSize(horizontal: false, vertical: true)
                // Behind the text and no taller than the slot, so no text can make the picture larger.
                .background(alignment: .top) { picture(image, height, capped: whiteText) }
        }
        .padding(.horizontal, -FaceMetrics.padding)
    }

    /// With `whiteAbove`, the field is white down to `height` and in the face's ink below it.
    @ViewBuilder private func field(_ height: CGFloat, whiteAbove: Bool) -> some View {
        if face.colors.washed {
            cell(face, height)
                .mask(alignment: .top) {
                    VStack(spacing: 0) {
                        Color.black.opacity(whiteAbove ? 0 : 1).frame(height: height)
                        Color.black
                    }
                }
                .overlay(alignment: .top) {
                    if whiteAbove {
                        cell(face.overStrip, height)
                            .mask(alignment: .top) { Color.black.frame(height: height) }
                            .accessibilityHidden(true)
                    }
                }
        } else {
            cell(face, height)
        }
    }

    @ViewBuilder private func cell(_ face: FaceContext, _ height: CGFloat) -> some View {
        if let first {
            DisplayFieldCell(field: first, face: face)
                .padding(.horizontal, FaceMetrics.padding)
                .padding(.vertical, FaceMetrics.stripTextInset)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .bottomLeading)
        } else {
            Color.clear.frame(height: height)
        }
    }

    @ViewBuilder private func picture(_ image: PassImage?, _ height: CGFloat, capped: Bool) -> some View {
        let picture = FacePicture(image: image, fill: true, washed: face.colors.washed).frame(height: height)
        if capped {
            // No pixel lighter than white text reads on; darker ones, and a dark strip, are left as they are.
            ZStack {
                face.colors.ground
                picture
            }
            .frame(height: height)
            .overlay { Color.washedStripCap.blendMode(.darken) }
            .compositingGroup()
        } else {
            picture
        }
    }
}

extension FaceContext {
    /// The same face with every text white, for what stands on a washed strip.
    fileprivate var overStrip: FaceContext {
        var copy = self
        copy.colors = FaceColors(
            ground: colors.ground, ink: .white, label: .white, washInk: ArgbColor(argb: 0xFFFF_FFFF))
        return copy
    }
}

extension Color {
    /// The lightest grey that white reads on at 4.5 to 1.
    fileprivate static let washedStripCap = Color(.sRGB, white: 118.0 / 255)
}

enum FaceMetrics {
    static let radius: CGFloat = 20
    static let padding: CGFloat = 18
    static let topPadding: CGFloat = 16
    static let rowGap: CGFloat = 12
    static let codeGap: CGFloat = 16
    static let routeLineMinWidth: CGFloat = 44
    /// Above and below a field over a strip: more than the cut around its text, so no mark rises out of the strip.
    static let stripTextInset: CGFloat = 10
}
