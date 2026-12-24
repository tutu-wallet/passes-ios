import PassesCore
import PassesUICore
import SwiftUI

/// Non-suppressible expired/voided overlay over the parent. Mirror of Android's
/// `is.walt.passes.ui.ExpiredOverlay`. The view has no `enabled` parameter and
/// no caller-supplied flag that would hide the overlay - a pass whose validity
/// window has closed cannot present as valid through any path in this API.
///
/// The pill reads "Expired" with the day as `locale` writes it in the environment's `timeZone`, or "Voided".
public struct ExpiredOverlay: View {
    let state: ExpiredOverlayState
    let locale: PassLocale

    public init(state: ExpiredOverlayState, locale: PassLocale = PassLocale("en")) {
        self.state = state
        self.locale = locale
    }

    @Environment(\.passesSemantics) private var semantics
    @Environment(\.timeZone) private var timeZone

    public var body: some View {
        if let words = expiredWords(state, locale: locale, timeZone: timeZone) {
            content(words)
        }
    }

    private func content(_ words: ExpiredWords) -> some View {
        let style = semantics?.expiredBadge
        let scrimAlpha = (style?.scrimAlpha ?? 96).clamped(to: 0...255)
        return ZStack {
            Color.black.opacity(Double(scrimAlpha) / 255.0)
            Text(verbatim: words.onOneLine)
                .foregroundColor(
                    (style?.pillForeground ?? Self.unthemedPillForeground).swiftUIColor
                )
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 100)
                        .fill(
                            (style?.pillBackground ?? Self.unthemedPillBackground).swiftUIColor)
                )
        }
    }

    private static let unthemedPillForeground = ArgbColor(argb: 0xFF202020)
    private static let unthemedPillBackground = ArgbColor(argb: 0xFFF2F2F2)
}

extension Comparable {
    fileprivate func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
