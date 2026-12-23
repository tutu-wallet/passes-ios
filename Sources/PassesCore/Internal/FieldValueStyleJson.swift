import Foundation

/// A field's formatting keys; a key missing, of the wrong type or an unknown name reads as absent.
internal func parseValueStyle(_ obj: [String: Any]) -> FieldValueStyle {
    let dateStyle = { (name: String) -> DateStyle in
        stringField(obj, name).flatMap { TextBounds.lookup(dateStyleMap, $0) } ?? .none
    }
    return FieldValueStyle(
        dateStyle: dateStyle(fieldDateStyle),
        timeStyle: dateStyle(fieldTimeStyle),
        isRelative: booleanField(obj, fieldIsRelative),
        ignoresTimeZone: booleanField(obj, fieldIgnoresTimeZone),
        numberStyle: stringField(obj, fieldNumberStyle).flatMap { TextBounds.lookup(numberStyleMap, $0) },
        currencyCode: FieldValueStyle.currencyCode(from: stringField(obj, fieldCurrencyCode))
    )
}

/// True only for a JSON `true`; a number or the string "true" reads as false.
private func booleanField(_ obj: [String: Any], _ name: String) -> Bool {
    guard let number = obj[name] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
    return number.boolValue
}

private let dateStyleMap: [String: DateStyle] = [
    "PKDateStyleNone": .none,
    "PKDateStyleShort": .short,
    "PKDateStyleMedium": .medium,
    "PKDateStyleLong": .long,
    "PKDateStyleFull": .full,
]

private let numberStyleMap: [String: NumberStyle] = [
    "PKNumberStyleDecimal": .decimal,
    "PKNumberStylePercent": .percent,
    "PKNumberStyleScientific": .scientific,
    "PKNumberStyleSpellOut": .spellOut,
]

private let fieldDateStyle = "dateStyle"
private let fieldTimeStyle = "timeStyle"
private let fieldIsRelative = "isRelative"
private let fieldIgnoresTimeZone = "ignoresTimeZone"
private let fieldNumberStyle = "numberStyle"
private let fieldCurrencyCode = "currencyCode"
