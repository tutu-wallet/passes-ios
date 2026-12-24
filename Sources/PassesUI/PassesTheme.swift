import PassesUICore
import SwiftUI

/// SwiftUI environment key carrying the host-supplied `PassesSemantics`.
/// Reading this outside a `passesTheme(_:)` scope returns a hard-coded fail
/// fixture so a forgotten wrapper is visible in development.
public struct PassesSemanticsKey: EnvironmentKey {
    public static let defaultValue: PassesSemantics? = nil
}

extension EnvironmentValues {
    public var passesSemantics: PassesSemantics? {
        get { self[PassesSemanticsKey.self] }
        set { self[PassesSemanticsKey.self] = newValue }
    }
}

extension View {
    /// The host's entry point into PassesUI. Wraps `content` so every PassesUI view
    /// can read `\.passesSemantics`. Mirror of Android's `PassesTheme` composable
    /// and `LocalPassesSemantics` CompositionLocal. `displayFace` reaches the pass face alone.
    public func passesTheme(_ semantics: PassesSemantics, displayFace: DisplayFace? = nil) -> some View {
        environment(\.passesSemantics, semantics)
            .environment(\.passesDisplayFace, displayFace)
    }
}

/// Not public, so `passesTheme` is the one way in.
struct PassesDisplayFaceKey: EnvironmentKey {
    static let defaultValue: DisplayFace? = nil
}

extension EnvironmentValues {
    var passesDisplayFace: DisplayFace? {
        get { self[PassesDisplayFaceKey.self] }
        set { self[PassesDisplayFaceKey.self] = newValue }
    }
}

extension ArgbColor {
    /// Convert a packed-ARGB color to a SwiftUI `Color`. Forwards a sRGB
    /// component triplet plus alpha; mirrors `passes-ui-core::toComposeColor`.
    public var swiftUIColor: Color {
        Color(
            .sRGB,
            red: Double(red) / 255.0,
            green: Double(green) / 255.0,
            blue: Double(blue) / 255.0,
            opacity: Double(alpha) / 255.0
        )
    }
}
