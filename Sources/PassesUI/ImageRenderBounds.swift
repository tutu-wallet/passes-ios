/// The largest image `BoundedImage` produces. A larger source is decoded at its size divided by the
/// smallest whole number that fits the box: between half the box and the box on its tighter axis.
public struct ImageRenderBounds: Sendable, Equatable {
    public let maxWidthPx: Int
    public let maxHeightPx: Int

    public init(maxWidthPx: Int, maxHeightPx: Int) {
        precondition(maxWidthPx > 0, "maxWidthPx must be positive, was \(maxWidthPx)")
        precondition(maxHeightPx > 0, "maxHeightPx must be positive, was \(maxHeightPx)")
        self.maxWidthPx = maxWidthPx
        self.maxHeightPx = maxHeightPx
    }

    /// 1920 x 1920, above every image size Apple documents for a pass and too large for a list tile.
    public static let `default` = ImageRenderBounds(maxWidthPx: 1920, maxHeightPx: 1920)
}
