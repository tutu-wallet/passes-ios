import SwiftUI

/// Sizes its one subview to the image's shape inside what is offered. It is at most twice as tall as the
/// width it is offered and twenty times as wide as the height it is offered.
struct PassImageFit: Layout {
    private static let maxHeightPerWidth: CGFloat = 2
    // A pass footer, the widest image a pass has, is about nineteen to one.
    private static let maxWidthPerHeight: CGFloat = 20

    let image: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout ()) -> CGSize {
        // NaN or an absurd length would reach the size, so such a side counts as left open.
        let usable = { (side: CGFloat?) in side.flatMap { $0 < 1_000_000 ? max(0, $0) : nil } }
        let width = usable(proposal.width)
        let height = usable(proposal.height)
        let unsized = width == nil && height == nil
        let offered = CGSize(
            width: width ?? (unsized ? image.width : .infinity),
            height: height ?? (unsized ? image.height : .infinity))
        let scale = min(
            min(offered.width, offered.height * Self.maxWidthPerHeight) / image.width,
            min(offered.height, offered.width * Self.maxHeightPerWidth) / image.height)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
