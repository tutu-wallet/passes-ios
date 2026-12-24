import SwiftUI

/// The host's face for `logoText` and primary values: a registered font's PostScript name, its spacing in ems.
/// A string takes it only when `draws` accepts its every scalar, line feeds aside; no trust signal rests on it.
public struct DisplayFace: Sendable {
    public let fontName: String
    public let letterSpacing: Double
    public let draws: @Sendable (Unicode.Scalar) -> Bool

    public init(fontName: String, letterSpacing: Double = 0, draws: @escaping @Sendable (Unicode.Scalar) -> Bool) {
        self.fontName = fontName
        self.letterSpacing = letterSpacing
        self.draws = draws
    }

    func covers(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0 == "\n" || draws($0) }
    }
}
