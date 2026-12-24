/// A field's formatting keys: the date keys for an ISO 8601 date-time with an offset, the number keys for a number.
/// Kept as the file states them, with the value unchanged; `formatFieldValue` in PassesUI applies them.
public struct FieldValueStyle: Sendable, Equatable {
    public let dateStyle: DateStyle
    public let timeStyle: DateStyle
    public let isRelative: Bool
    public let ignoresTimeZone: Bool
    public let numberStyle: NumberStyle?
    /// Three ASCII letters in upper case; the parser reads any other `currencyCode` as absent.
    public let currencyCode: String?

    public init(
        dateStyle: DateStyle = .none,
        timeStyle: DateStyle = .none,
        isRelative: Bool = false,
        ignoresTimeZone: Bool = false,
        numberStyle: NumberStyle? = nil,
        currencyCode: String? = nil
    ) {
        self.dateStyle = dateStyle
        self.timeStyle = timeStyle
        self.isRelative = isRelative
        self.ignoresTimeZone = ignoresTimeZone
        self.numberStyle = numberStyle
        self.currencyCode = currencyCode
    }

    /// No formatting key, or none this package reads.
    public static let none = FieldValueStyle()
}

/// `PKDateStyle*`, the names `dateStyle` and `timeStyle` share. An absent or unknown name reads as `none`.
public enum DateStyle: Sendable, CaseIterable {
    case none
    case short
    case medium
    case long
    case full
}

/// `PKNumberStyle*`.
public enum NumberStyle: Sendable, CaseIterable {
    case decimal
    case percent
    case scientific
    case spellOut
}

extension FieldValueStyle {
    /// An ISO 4217 code in upper case, or nil for anything but three ASCII letters.
    package static func currencyCode(from raw: String?) -> String? {
        guard let raw, raw.utf8.prefix(4).count == 3,
            raw.utf8.allSatisfy({ (0x41...0x5A).contains($0 & ~0x20) })
        else { return nil }
        return raw.uppercased()
    }

    fileprivate var withoutCurrencyCode: FieldValueStyle {
        FieldValueStyle(
            dateStyle: dateStyle, timeStyle: timeStyle, isRelative: isRelative, ignoresTimeZone: ignoresTimeZone,
            numberStyle: numberStyle)
    }
}

extension Pass {
    /// The most distinct currency codes a pass keeps; each one is a formatter a renderer would have to build.
    package static let maxCurrencyCodes = 4

    /// The pass with its first four distinct currency codes, in field order; a later field's reads as absent.
    package func boundingCurrencyCodes() -> Pass {
        var kept = Set<String>()
        return mappingFields { field in
            guard let code = field.valueStyle.currencyCode, !kept.contains(code) else { return field }
            if kept.count < Self.maxCurrencyCodes {
                kept.insert(code)
                return field
            }
            return PassField(
                key: field.key, label: field.label, value: field.value, textAlignment: field.textAlignment,
                valueStyle: field.valueStyle.withoutCurrencyCode)
        }
    }
}
