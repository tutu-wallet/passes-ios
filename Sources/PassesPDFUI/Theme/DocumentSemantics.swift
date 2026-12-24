import Foundation
import PassesUICore

/// Colour and copy slots a host supplies to `PassesPDFUI`, independent of `PassesUI`'s `PassesSemantics`.
public struct DocumentSemantics: Sendable, Equatable {
    /// Behind the page render or decoded image, inline and full screen.
    public let frameBackground: ArgbColor
    /// The "open full screen" banner and the full-screen close control.
    public let fullScreenBannerBackground: ArgbColor
    public let fullScreenBannerForeground: ArgbColor
    public let fullScreenBannerLabel: String
    public let closeFullScreenLabel: String

    /// The labels default to English placeholders; a production host supplies localised copy.
    public init(
        frameBackground: ArgbColor,
        fullScreenBannerBackground: ArgbColor,
        fullScreenBannerForeground: ArgbColor,
        fullScreenBannerLabel: String = "Tap for full screen",
        closeFullScreenLabel: String = "Close"
    ) {
        self.frameBackground = frameBackground
        self.fullScreenBannerBackground = fullScreenBannerBackground
        self.fullScreenBannerForeground = fullScreenBannerForeground
        self.fullScreenBannerLabel = fullScreenBannerLabel
        self.closeFullScreenLabel = closeFullScreenLabel
    }
}
