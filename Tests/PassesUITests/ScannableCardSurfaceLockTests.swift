import PassesCore
import PassesUICore
import SwiftUI
import Testing

@testable import PassesUI

/// Pins the parameter-shape discipline of the scannable-card surfaces. Mirror of
/// Android's `ComposableSurfaceLockTest` (scannable-card half).
///
/// Java reflection lets the Android test count parameters via the
/// Compose-compiler-mangled JVM signatures. Swift has no equivalent reflection
/// over function signatures; the iOS analogue is to construct each view through
/// its single declared initialiser with every public parameter, so any
/// added/removed/renamed parameter fails to compile.
@MainActor
@Suite("ScannableCard surface lock")
struct ScannableCardSurfaceLockTests {

    @Test func semanticsExposesExactlyThreeSlots() {
        let lockedInit: (SignatureBadgeColors, ExpiredBadgeStyle, SecuritySheetStyle) -> PassesSemantics =
            PassesSemantics.init(signatureBadge:expiredBadge:securitySheet:)
        _ = lockedInit
    }

    @Test func cardViewExposesOnlyTheCard() {
        // The exact-arity reference fails to compile if any parameter is added, even a defaulted one.
        let lockedInit: (ScannableCard) -> ScannableCardView = ScannableCardView.init(card:)
        _ = lockedInit
    }

    @Test func screenExposesExactlyThreePublicInitialiserParameters() {
        // (card, showLabel, faceTint): none of them hides the code or the payload.
        let lockedInit: (ScannableCard, Bool, ArgbColor?) -> ScannableCardScreen =
            ScannableCardScreen.init(card:showLabel:faceTint:)
        _ = lockedInit
    }

    @Test func codePanelExposesExactlyTwoPublicInitialiserParameters() {
        // (card, showReadback): no margin, label or colour. The exact-arity reference fails to
        // compile if any parameter is added, even a defaulted one.
        let lockedInit: (ScannableCard, Bool) -> ScannableCodePanel =
            ScannableCodePanel.init(card:showReadback:)
        _ = lockedInit
    }

    @Test func screenQuietZoneIsSixteenPoints() {
        // On iOS this white margin doubles as the scan quiet zone (CoreImage
        // bakes little margin into the raster) — shrinking it risks
        // scannability, not just looks (wpass-1wu.2).
        #expect(ScannableCardScreen.codePadding == 16)
    }
}
