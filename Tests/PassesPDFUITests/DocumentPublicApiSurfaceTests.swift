import PassesUICore
import Testing

@testable import PassesPDFUI

/// Locks the theme slots of `PassesPDFUI`. Mirror of Android's `DocumentPublicApiSurfaceTest`.
@Suite("DocumentPublicApiSurface")
struct DocumentPublicApiSurfaceTests {

    @Test func documentSemanticsExposesExactlyFiveSlots() {
        // The exact-arity reference fails to compile if a slot is added or removed.
        let lockedInit: (ArgbColor, ArgbColor, ArgbColor, String, String) -> DocumentSemantics =
            DocumentSemantics.init(
                frameBackground:fullScreenBannerBackground:fullScreenBannerForeground:fullScreenBannerLabel:
                closeFullScreenLabel:)
        let frame = ArgbColor(argb: 0xFF000001)
        let banner = ArgbColor(argb: 0xFF000002)
        let ink = ArgbColor(argb: 0xFF000003)
        let semantics = lockedInit(frame, banner, ink, "Open", "Done")
        #expect(semantics.frameBackground == frame)
        #expect(semantics.fullScreenBannerBackground == banner)
        #expect(semantics.fullScreenBannerForeground == ink)
        #expect(semantics.fullScreenBannerLabel == "Open")
        #expect(semantics.closeFullScreenLabel == "Done")
    }

    @Test func labelsHaveEnglishPlaceholderDefaults() {
        let color = ArgbColor(argb: 0xFF000000)
        let semantics = DocumentSemantics(
            frameBackground: color, fullScreenBannerBackground: color, fullScreenBannerForeground: color)
        #expect(semantics.fullScreenBannerLabel == "Tap for full screen")
        #expect(semantics.closeFullScreenLabel == "Close")
    }
}
