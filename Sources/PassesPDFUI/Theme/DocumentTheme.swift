import PassesUICore
import SwiftUI

/// SwiftUI environment key carrying the host-supplied `DocumentSemantics`.
/// Reading this outside a `documentTheme(_:)` scope returns `nil`; consuming
/// views fall back to a placeholder palette so a forgotten wrapper is visible
/// in development rather than crashing. Mirror of Android's
/// `LocalDocumentSemantics` CompositionLocal.
public struct DocumentSemanticsKey: EnvironmentKey {
    public static let defaultValue: DocumentSemantics? = nil
}

extension EnvironmentValues {
    public var documentSemantics: DocumentSemantics? {
        get { self[DocumentSemanticsKey.self] }
        set { self[DocumentSemanticsKey.self] = newValue }
    }
}

extension View {
    /// Wraps `content` so every PassesPDFUI view can read
    /// `\.documentSemantics`. Mirror of Android's `DocumentTheme` composable.
    public func documentTheme(_ semantics: DocumentSemantics) -> some View {
        environment(\.documentSemantics, semantics)
    }
}

extension DocumentSemantics {
    /// Neutral grayscale for previews and tests. Hosts MUST override in production.
    public static let placeholder = DocumentSemantics(
        frameBackground: ArgbColor(argb: 0xFFEEEEEE),
        fullScreenBannerBackground: ArgbColor(argb: 0xFFD0D0D0),
        fullScreenBannerForeground: ArgbColor(argb: 0xFF202020)
    )
}

extension ArgbColor {
    /// Also in `PassesUI`, since neither UI module imports the other.
    var swiftUIColor: Color {
        Color(
            .sRGB,
            red: Double(red) / 255.0,
            green: Double(green) / 255.0,
            blue: Double(blue) / 255.0,
            opacity: Double(alpha) / 255.0
        )
    }
}
