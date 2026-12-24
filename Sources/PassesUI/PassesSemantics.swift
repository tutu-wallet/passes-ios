import Foundation
import PassesUICore

/// The theming contract the host supplies to `PassesUI`. Mirror of Android's
/// `is.walt.passes.ui.theme.PassesSemantics`.
///
/// PassesUI deliberately does NOT define its own SwiftUI palette or typography.
/// The host's surrounding theme (system colors, the app's color set, dynamic type)
/// supplies the chrome. `PassesSemantics` adds the slots that have no system
/// analogue and are specific to pass rendering and security confirmation.
public struct PassesSemantics: Sendable, Equatable {
    public let signatureBadge: SignatureBadgeColors
    public let expiredBadge: ExpiredBadgeStyle
    public let securitySheet: SecuritySheetStyle

    public init(
        signatureBadge: SignatureBadgeColors,
        expiredBadge: ExpiredBadgeStyle,
        securitySheet: SecuritySheetStyle
    ) {
        self.signatureBadge = signatureBadge
        self.expiredBadge = expiredBadge
        self.securitySheet = securitySheet
    }
}

/// Color slots for the trust badge on every rendered pass. Four slots mirror
/// `SignatureStatusKind`; adding an arm there forces a corresponding addition here.
public struct SignatureBadgeColors: Sendable, Equatable {
    public let unsignedBackground: ArgbColor
    public let unsignedForeground: ArgbColor
    public let selfSignedBackground: ArgbColor
    public let selfSignedForeground: ArgbColor
    public let appleVerifiedBackground: ArgbColor
    public let appleVerifiedForeground: ArgbColor
    public let certChainIncompleteBackground: ArgbColor
    public let certChainIncompleteForeground: ArgbColor

    public init(
        unsignedBackground: ArgbColor,
        unsignedForeground: ArgbColor,
        selfSignedBackground: ArgbColor,
        selfSignedForeground: ArgbColor,
        appleVerifiedBackground: ArgbColor,
        appleVerifiedForeground: ArgbColor,
        certChainIncompleteBackground: ArgbColor,
        certChainIncompleteForeground: ArgbColor
    ) {
        self.unsignedBackground = unsignedBackground
        self.unsignedForeground = unsignedForeground
        self.selfSignedBackground = selfSignedBackground
        self.selfSignedForeground = selfSignedForeground
        self.appleVerifiedBackground = appleVerifiedBackground
        self.appleVerifiedForeground = appleVerifiedForeground
        self.certChainIncompleteBackground = certChainIncompleteBackground
        self.certChainIncompleteForeground = certChainIncompleteForeground
    }
}

/// An expired or voided pass's colours, the host's: the face's wash, the overlay's pill and scrim (`scrimAlpha` 0...255).
/// Traps unless the wash pair is opaque and 4.5 to 1 or more apart: check a pair computed at run time first.
public struct ExpiredBadgeStyle: Sendable, Equatable {
    public let pillBackground: ArgbColor
    public let pillForeground: ArgbColor
    public let scrimAlpha: Int
    public let washGround: ArgbColor
    public let washInk: ArgbColor

    public init(
        pillBackground: ArgbColor, pillForeground: ArgbColor, scrimAlpha: Int, washGround: ArgbColor,
        washInk: ArgbColor
    ) {
        let refusal = washRefusal(ground: washGround, ink: washInk)
        precondition(refusal == nil, refusal ?? "")
        self.pillBackground = pillBackground
        self.pillForeground = pillForeground
        self.scrimAlpha = scrimAlpha
        self.washGround = washGround
        self.washInk = washInk
    }
}

/// Why a wash pair is refused, or nil when it is taken.
func washRefusal(ground: ArgbColor, ink: ArgbColor) -> String? {
    let pair = "wash ground \(String(ground.argb, radix: 16)), wash ink \(String(ink.argb, radix: 16))"
    guard ground.alpha == 255, ink.alpha == 255 else { return "Both wash colours must be opaque: \(pair)." }
    let contrast = wcagContrast(ground, ink)
    guard contrast < minWashContrast else { return nil }
    return "The wash ink must stand \(minWashContrast) to 1 on its ground: \(pair) is \(contrast)."
}

/// WCAG 2's contrast ratio between two opaque colours, from 1 to 21.
func wcagContrast(_ first: ArgbColor, _ second: ArgbColor) -> Double {
    let (one, two) = (relativeLuminance(first), relativeLuminance(second))
    return (max(one, two) + 0.05) / (min(one, two) + 0.05)
}

private func relativeLuminance(_ color: ArgbColor) -> Double {
    let red: Double = 0.2126 * linear(color.red)
    let green: Double = 0.7152 * linear(color.green)
    let blue: Double = 0.0722 * linear(color.blue)
    return red + green + blue
}

/// One sRGB channel as linear light.
private func linear(_ channel: UInt8) -> Double {
    let encoded = Double(channel) / 255
    return encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
}

private let minWashContrast = 4.5

/// Styling for the URL / phone / email confirmation sheets. The sheets visibly
/// depart from neutral chrome so muscle-memory dismissal is harder.
public struct SecuritySheetStyle: Sendable, Equatable {
    public let sheetBackground: ArgbColor
    public let emphasisBackground: ArgbColor
    public let emphasisForeground: ArgbColor
    public let bodyForeground: ArgbColor
    public let confirmContainer: ArgbColor
    public let confirmForeground: ArgbColor
    public let cancelForeground: ArgbColor
    public let eyebrowForeground: ArgbColor
    public let mutedForeground: ArgbColor

    public init(
        sheetBackground: ArgbColor,
        emphasisBackground: ArgbColor,
        emphasisForeground: ArgbColor,
        bodyForeground: ArgbColor,
        confirmContainer: ArgbColor,
        confirmForeground: ArgbColor,
        cancelForeground: ArgbColor,
        eyebrowForeground: ArgbColor = ArgbColor(argb: 0xFF73777F),
        mutedForeground: ArgbColor = ArgbColor(argb: 0xFFC4C7C5)
    ) {
        self.sheetBackground = sheetBackground
        self.emphasisBackground = emphasisBackground
        self.emphasisForeground = emphasisForeground
        self.bodyForeground = bodyForeground
        self.confirmContainer = confirmContainer
        self.confirmForeground = confirmForeground
        self.cancelForeground = cancelForeground
        self.eyebrowForeground = eyebrowForeground
        self.mutedForeground = mutedForeground
    }
}
