import PassesCore
import PassesUICore
import SwiftUI

/// Origin and destination at the ends of one row, their values at one size and on one baseline, with the route
/// line between. A lone field is drawn without the line, and fields past the second are not drawn.
struct BoardingRoute: View {
    let origin: FaceField
    let destination: FaceField?
    let face: FaceContext

    var body: some View {
        let from = end(origin)
        if let destination {
            if face.largeType {
                stacked(from, end(destination))
            } else {
                sideBySide(from, end(destination))
            }
        } else {
            DisplayFieldCell(field: from, face: face)
        }
    }

    /// A route's ends stand where the route puts them, whatever alignment they state.
    private func end(_ stated: FaceField) -> FaceField {
        var field = stated
        field.alignment = .natural
        return field
    }

    private func stacked(_ from: FaceField, _ to: FaceField) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            DisplayFieldCell(field: from, face: face)
            RouteLine(transit: face.pass.transitType ?? .generic, color: face.colors.label)
            DisplayFieldCell(field: to, face: face)
        }
    }

    // The labels have a row of their own, so that only the values decide the size; each value's element says its
    // label.
    private func sideBySide(_ from: FaceField, _ to: FaceField) -> some View {
        VStack(spacing: 0) {
            if from.label != nil || to.label != nil {
                EqualColumns(spacing: FaceMetrics.routeLineMinWidth) {
                    label(from, .leading)
                    label(to, .trailing)
                }
            }
            if hasLineBreak(from.value) || hasLineBreak(to.value) {
                values(from, to, size: .title2, lines: face.valueLines)
            } else {
                ViewThatFits(in: .horizontal) {
                    values(from, to, size: .route, lines: 1)
                    values(from, to, size: .largeTitle, lines: 1)
                    values(from, to, size: .title, lines: 1)
                    values(from, to, size: .title2, lines: 1)
                    values(from, to, size: .title2, lines: face.valueLines)
                }
            }
        }
    }

    private func label(_ field: FaceField, _ alignment: SwiftUI.TextAlignment) -> some View {
        IssuerText(
            text: field.label ?? "", font: .caption2, colors: face.colors, color: face.colors.label, lines: 2,
            alignment: alignment
        )
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .trailing)
        .accessibilityHidden(true)
    }

    private func values(_ from: FaceField, _ to: FaceField, size: PrimarySize, lines: Int) -> some View {
        RouteColumns(lineMinWidth: FaceMetrics.routeLineMinWidth) {
            value(from, size, lines, .leading)
            RouteLine(transit: face.pass.transitType ?? .generic, color: face.colors.label)
            value(to, size, lines, .trailing)
        }
    }

    private func value(
        _ field: FaceField, _ size: PrimarySize, _ lines: Int, _ alignment: SwiftUI.TextAlignment
    ) -> some View {
        PrimaryValue(field: field, size: size, face: face, lines: lines, alignment: alignment)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: field.speech.label))
            .accessibilityValue(Text(verbatim: field.speech.value))
    }
}

/// Origin, line and destination. Each end takes its own width while both fit beside the line, else half of what
/// the line's least width leaves; the values stand on the baseline of their last lines, and the line stands on it.
private struct RouteColumns: Layout {
    let lineMinWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let ideal = idealWidths(subviews)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal.0 + lineMinWidth + ideal.1
        return CGSize(width: width, height: arrange(width, subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let row = arrange(bounds.width, subviews)
        let starts = [bounds.minX, bounds.minX + row.widths[0], bounds.maxX - row.widths[2]]
        for (index, subview) in subviews.enumerated() {
            let at = CGPoint(x: starts[index], y: bounds.minY + row.tops[index])
            subview.place(at: at, proposal: ProposedViewSize(width: row.widths[index], height: nil))
        }
    }

    private func idealWidths(_ subviews: Subviews) -> (CGFloat, CGFloat) {
        (subviews[0].sizeThatFits(.unspecified).width, subviews[2].sizeThatFits(.unspecified).width)
    }

    private struct Row {
        let widths: [CGFloat]
        let tops: [CGFloat]
        let height: CGFloat
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> Row {
        let ideal = idealWidths(subviews)
        let fits = ideal.0 + lineMinWidth + ideal.1 <= width
        let half = max(0, (width - lineMinWidth) / 2)
        let ends = fits ? ideal : (half, half)
        let widths = [ends.0, max(0, width - ends.0 - ends.1), ends.1]
        let dimensions = [0, 1, 2].map { index in
            subviews[index].dimensions(in: ProposedViewSize(width: widths[index], height: nil))
        }
        let line = dimensions[1].height
        let baselines = [dimensions[0][.lastTextBaseline], line, dimensions[2][.lastTextBaseline]]
        let baseline = baselines.max() ?? 0
        let tops = baselines.map { baseline - $0 }
        let height = zip(tops, dimensions).map { $0 + $1.height }.max() ?? 0
        return Row(widths: widths, tops: tops, height: height)
    }
}

/// A rule from each end towards the transit pictogram, in the pass's label colour. A system symbol, so no asset of
/// the host's replaces it; it says nothing to VoiceOver.
private struct RouteLine: View {
    let transit: TransitType
    let color: Color

    var body: some View {
        RouteRules()
            .overlay {
                Image(systemName: transit.symbolName)
                    .font(.system(size: 16))
                    // The pictogram faces the destination, which a right-to-left layout puts on the left.
                    .flipsForRightToLeftLayoutDirection(true)
            }
            .frame(height: 24)
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }
}

/// A rule from each end towards the pictogram at the middle; none where one would be a stub.
private struct RouteRules: Shape {
    func path(in rect: CGRect) -> Path {
        // The pictogram's 20 points, 4 beside it and 12 at each end.
        let length = (rect.width - 20) / 2 - 16
        var path = Path()
        guard length >= 12 else { return path }
        for x in [rect.minX + 12, rect.maxX - 12 - length] {
            path.addRect(CGRect(x: x, y: rect.midY - 1, width: length, height: 2))
        }
        return path
    }
}

extension TransitType {
    var symbolName: String {
        switch self {
        case .air: return "airplane"
        case .boat: return "ferry.fill"
        case .bus: return "bus.fill"
        case .train: return "tram.fill"
        case .generic: return "arrow.right"
        }
    }
}
