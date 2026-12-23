import Foundation

/// Which part of a page is rasterised, as on Android. The importer renders `.fullPage` only;
/// `.subRect` stays for parity, and its validation stays live for any caller.
public enum RenderSourceRect: Sendable, Equatable {
    /// The entire page, fitted inside the requested size with its aspect kept, centred on white.
    case fullPage

    /// Normalised to the page as shown, `(0, 0)` top-left; the region fills the requested size, so ask
    /// in its shape. Empty, reversed, non-finite or outside the unit square: `.rendererFailed`.
    case subRect(left: Float, top: Float, right: Float, bottom: Float)
}

/// Strict ordering rules out zero-area rects (would produce a degenerate
/// transform); the unit-square bound keeps consumer failures visible
/// instead of silently blank. Mirrors Android's `isSourceRectValid`.
public func isSourceRectValid(_ sourceRect: RenderSourceRect) -> Bool {
    switch sourceRect {
    case .fullPage:
        return true
    case .subRect(let left, let top, let right, let bottom):
        let finite = left.isFinite && top.isFinite && right.isFinite && bottom.isFinite
        return finite
            && (0.0...1.0).contains(left)
            && (0.0...1.0).contains(top)
            && (0.0...1.0).contains(right)
            && (0.0...1.0).contains(bottom)
            && left < right
            && top < bottom
    }
}
