import PassesCore
import PassesUICore
import SwiftUI

/// What every part of one face draws with.
struct FaceContext {
    let pass: Pass
    let colors: FaceColors
    let locale: PassLocale
    let strings: LocalizedStrings
    let texts: FaceTexts
    let cache: PassImageCache?
    let telemetry: any UiTelemetryGuard
    let displayFace: DisplayFace?
    let scale: CGFloat
    let typeSize: DynamicTypeSize

    var largeType: Bool { typeSize.isAccessibilitySize }

    func image(_ kind: ImageKind) -> ImageBytes? {
        pass.faceImage(kind, locale: locale, scale: scale)
    }

    /// Columns of a secondary or auxiliary row, fewer as the type grows so that words stay whole.
    var fieldsPerRow: Int {
        if largeType { return 1 }
        return typeSize >= .xxLarge ? 2 : FrontText.fieldsPerRow
    }

    var valueLines: Int { largeType ? 12 : 6 }
}

/// Where a field's text sits: what it states, left and right as the file says them, else `natural`.
struct FieldAlignment {
    let text: SwiftUI.TextAlignment
    let stack: HorizontalAlignment
    let frame: Alignment

    init(_ stated: PassesCore.TextAlignment, natural: SwiftUI.TextAlignment, direction: LayoutDirection) {
        let mirrored = direction == .rightToLeft
        switch stated {
        case .natural: text = natural
        case .left: text = mirrored ? .trailing : .leading
        case .center: text = .center
        case .right: text = mirrored ? .leading : .trailing
        }
        switch text {
        case .leading: (stack, frame) = (.leading, .leading)
        case .center: (stack, frame) = (.center, .center)
        case .trailing: (stack, frame) = (.trailing, .trailing)
        }
    }
}

/// A field's label over its value, read by VoiceOver as one element.
struct FieldCell<Value: View>: View {
    let field: FaceField
    let face: FaceContext
    var natural: SwiftUI.TextAlignment = .leading
    var labelLines = 2
    /// Off for a header's cell, which takes its own width.
    var fills = true
    @ViewBuilder let value: (FieldAlignment) -> Value

    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let alignment = FieldAlignment(field.alignment, natural: natural, direction: direction)
        VStack(alignment: alignment.stack, spacing: 0) {
            if let label = field.label {
                IssuerText(
                    text: label, font: .caption2, colors: face.colors, color: face.colors.label, lines: labelLines,
                    alignment: alignment.text)
            }
            value(alignment)
        }
        .frame(maxWidth: fills ? .infinity : nil, alignment: alignment.frame)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: field.speech.label))
        .accessibilityValue(Text(verbatim: field.speech.value))
    }
}

/// A cell whose value is in the face's regular type.
struct PlainFieldCell: View {
    let field: FaceField
    let face: FaceContext
    let font: Font
    var lines: Int
    var natural: SwiftUI.TextAlignment = .leading
    var labelLines = 2
    var fills = true

    var body: some View {
        FieldCell(field: field, face: face, natural: natural, labelLines: labelLines, fills: fills) { alignment in
            IssuerText(
                text: field.value, font: font, colors: face.colors, color: face.colors.ink, lines: lines,
                alignment: alignment.text)
        }
    }
}

/// One kind's fields in rows of equal columns, so a pass with many still draws each one.
struct FieldRows: View {
    let fields: [FaceField]
    let face: FaceContext

    var body: some View {
        ForEach(Array(fields.rows(of: face.fieldsPerRow).enumerated()), id: \.offset) { _, row in
            EqualColumns(spacing: 16) {
                ForEach(Array(row.enumerated()), id: \.offset) { _, field in
                    PlainFieldCell(field: field, face: face, font: .subheadline, lines: face.valueLines)
                }
            }
        }
    }
}

/// Its subviews side by side, each as wide as the others, so that no text takes a neighbour's room.
struct EqualColumns: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth(subviews)
        let offer = ProposedViewSize(width: column(width, subviews.count), height: nil)
        let height = subviews.map { $0.sizeThatFits(offer).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let width = column(bounds.width, subviews.count)
        for (index, subview) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index) * (width + spacing)
            subview.place(
                at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: nil))
        }
    }

    private func column(_ width: CGFloat, _ count: Int) -> CGFloat {
        max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(max(count, 1)))
    }

    private func idealWidth(_ subviews: Subviews) -> CGFloat {
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let count = CGFloat(subviews.count)
        return widest * count + spacing * max(0, count - 1)
    }
}
