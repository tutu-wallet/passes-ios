import Foundation
import PassesCore

/// What field values format with. Build one per screen from the user's settings, never from a pass, and read
/// `nowEpochMillis` anew when the screen is drawn again, or "Today" goes stale after midnight.
public struct FieldValueContext: Sendable, Equatable {
    public let locale: PassLocale
    public let timeZone: TimeZone
    public let nowEpochMillis: Int64

    public init(locale: PassLocale, timeZone: TimeZone, nowEpochMillis: Int64) {
        self.locale = locale
        self.timeZone = timeZone
        self.nowEpochMillis = nowEpochMillis
    }
}

/// `field`'s value formatted by its style, else looked up in `strings`. Never scan it for links: `scanFieldValue` does.
/// Numbers round to the style's digits. Not isolated or cut: a host uses `isolated(_:)`, clips and bounds it.
public func formatFieldValue(_ field: PassField, strings: LocalizedStrings, context: FieldValueContext) -> String {
    formatStyledValue(field.value, style: field.valueStyle, context: context) ?? strings.lookupOrSelf(field.value)
}
