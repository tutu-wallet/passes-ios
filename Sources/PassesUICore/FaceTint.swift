/// Whether a card face or document frame takes `faceTint`: not for `nil` or a fully transparent one,
/// which would leave ink derived from luminance 0 over host paint. Mirror of Android's `faceIsTinted`.
public func faceIsTinted(_ faceTint: ArgbColor?) -> Bool {
    guard let faceTint else { return false }
    // Partial alpha is accepted, as on Android; hosts pass an opaque colour.
    return faceTint.alpha > 0
}
