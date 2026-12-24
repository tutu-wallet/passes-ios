import Foundation
import PassesCore
import PassesUICore

/// The kernel's words for an expired or voided pass, drawn by the face's label and the overlay's pill.
struct ExpiredWords: Equatable {
    let word: String
    let date: String?

    /// The date in an isolate: in a right-to-left layout its first digits would else join the Latin word.
    var onOneLine: String { date.map { "\(word) \(isolated($0))" } ?? word }
}

/// The words for `state`, or nil for a current pass. A voided pass has no date, and a date before 1970,
/// past 9999 or over `maxExpiredDateUnits` is left out.
func expiredWords(_ state: ExpiredOverlayState, locale: PassLocale, timeZone: TimeZone) -> ExpiredWords? {
    switch state {
    case .none: return nil
    case .voided: return ExpiredWords(word: "Voided", date: nil)
    case .expired(let at):
        return expiredOn(formatMediumDate(at.epochMillis, locale: locale, timeZone: timeZone))
    }
}

func expiredOn(_ date: String?) -> ExpiredWords {
    let kept = date.flatMap { $0.utf16.count <= maxExpiredDateUnits ? $0 : nil }
    return ExpiredWords(word: "Expired", date: kept)
}

/// Far past any locale's medium date, so no instant makes the label long.
let maxExpiredDateUnits = 32
