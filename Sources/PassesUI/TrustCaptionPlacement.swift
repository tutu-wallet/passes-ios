import Foundation

/// Where the provenance signal is carried on a `ScannableCard` detail surface
/// (`ScannableCardScreen`).
///
///  - `docked`: the kernel renders the `ScannableCardTrustCaption` ("Created by you") at the bottom
///    of the surface. The default.
///  - `hostedTypeRow`: the kernel renders no caption. The host carries the claim as a "Pass type"
///    row in its own details section ("Scanned" for a card), which may sit in a collapsed foldout.
///
/// The bound (`SECURITY.md`, "What a host must do"): the host's list tells the classes apart
/// (`docs/adr/passes-ui-6.md`), and the detail surface is reached only after it. The kernel cannot
/// see that the row renders, so the host pins that with its own test.
///
/// Mirror of Android's `is.walt.passes.ui.TrustCaptionPlacement`.
public enum TrustCaptionPlacement: Sendable {
    /// Kernel renders the verbatim caption docked at the bottom of the surface (default).
    case docked

    /// Kernel renders no caption; the host carries provenance via its own "Pass type" row
    /// (a neutral type label is an accepted carrier, and the row may be collapsed by
    /// default). See the type doc.
    case hostedTypeRow
}
