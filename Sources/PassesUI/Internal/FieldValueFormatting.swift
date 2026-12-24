import Foundation
import PassesCore

/// `value` as `style` formats it, or nil when the style sets no key or the value does not read as the keys need.
/// A value is bounded in length, digits and year before a formatter sees it, and nothing here traps.
func formatStyledValue(
    _ value: String, style: FieldValueStyle, context: FieldValueContext, cache: FormatterCache = .shared
) -> String? {
    // No locale work for an unstyled field. Neither parser reads non-ASCII text, so bytes are the units.
    if style == .none || value.utf8.count > maxStyledValueBytes { return nil }
    let formatting = Formatting(tag: formattingTag(context.locale), cache: cache)
    let text =
        formatDate(value, style, context, formatting)
        ?? formatNumber(value, style, formatting)
    return text?.isEmpty == false ? text : nil
}

/// The day of `epochMillis` as `locale` writes a medium date in `timeZone`; nil past the year 9999.
func formatMediumDate(
    _ epochMillis: Int64, locale: PassLocale, timeZone: TimeZone, cache: FormatterCache = .shared
) -> String? {
    // Checked before a formatter sees it: a calendar can count up to a huge year one by one.
    guard epochMillis >= 0, epochMillis < endOfYear9999Millis else { return nil }
    let tag = formattingTag(locale)
    let zone = TimeZone(identifier: timeZone.identifier) ?? timeZone
    let key = FormatterCache.Key.date(locale: tag, dateStyle: .medium, timeStyle: .none, zone: zone.identifier)
    let date = Date(timeIntervalSince1970: Double(epochMillis) / 1000)
    let build = { dateFormatter(tag, .medium, .none, zone) }
    let text = cache.use(key, build: build) { $0.string(from: date) }
    return text.isEmpty ? nil : text
}

/// An identifier rebuilt from the tag's checked parts, so nothing else in a tag reaches a formatter.
/// An over-long or unreadable tag is the root locale. Calendars and numbering systems come from the lists below.
private func formattingTag(_ locale: PassLocale) -> String {
    guard locale.tag.utf8.count <= maxLocaleTagBytes else { return "" }
    let read = Locale.Components(identifier: locale.tag.replacingOccurrences(of: "_", with: "-"))
    let language = read.languageComponents
    guard let code = language.languageCode, isLetters(code.identifier, 2...3) else { return "" }
    var kept = Locale.Components(
        languageCode: code, script: language.script.flatMap { isLetters($0.identifier, 4...4) ? $0 : nil },
        languageRegion: language.region.flatMap(checked))
    kept.region = read.region.flatMap(checked)
    kept.calendar = read.calendar.flatMap { datedCalendars.contains($0) ? $0 : nil }
    kept.hourCycle = read.hourCycle
    kept.numberingSystem = read.numberingSystem.flatMap { digitSystems.contains($0.identifier) ? $0 : nil }
    return Locale(components: kept).identifier
}

private func isLetters(_ text: String, _ count: ClosedRange<Int>) -> Bool {
    count.contains(text.utf8.count) && text.allSatisfy { $0.isASCII && $0.isLetter }
}

/// Two letters, or three digits.
private func checked(_ region: Locale.Region) -> Locale.Region? {
    let code = region.identifier
    let digits = code.utf8.count == 3 && code.allSatisfy { $0.isASCII && $0.isNumber }
    return digits || isLetters(code, 2...2) ? region : nil
}

/// The locale a value formats in, and where its formatters are kept.
private struct Formatting {
    let tag: String
    let cache: FormatterCache
}

// MARK: - Dates

private func formatDate(
    _ value: String, _ style: FieldValueStyle, _ context: FieldValueContext, _ formatting: Formatting
) -> String? {
    // An offset is required, as PassKit requires a time zone; a date alone or a naked local time stays raw.
    guard style.dateStyle != .none || style.timeStyle != .none, let parsed = parseOffsetDateTime(value),
        formattedYears.contains(parsed.year)
    else { return nil }
    // The value's own offset is drawn as its wall time in GMT, so no zone a pass names becomes a cache key.
    let ownOffset = style.ignoresTimeZone
    // A held formatter keeps its zone, so an auto-updating one is fixed to the zone it names now.
    let zone = ownOffset ? .gmt : TimeZone(identifier: context.timeZone.identifier) ?? context.timeZone
    let shift = ownOffset ? parsed.offsetSeconds * 1000 : 0
    let time = parsed.epochMillis + shift
    // GMT is not the value's zone, so a long or full time drops the zone name it would print.
    let timeStyle = ownOffset ? style.timeStyle.withoutZoneName : style.timeStyle

    let relativeDay =
        style.isRelative && style.dateStyle != .none
        ? relativeDayName(time, now: context.nowEpochMillis, shift: shift, zone: zone, formatting) : nil
    let date = Date(timeIntervalSince1970: Double(time) / 1000)
    func text(_ dateStyle: DateStyle, _ timeStyle: DateStyle) -> String {
        let tag = formatting.tag
        let key = FormatterCache.Key.date(
            locale: tag, dateStyle: dateStyle, timeStyle: timeStyle, zone: zone.identifier)
        let build = { dateFormatter(tag, dateStyle, timeStyle, zone) }
        return formatting.cache.use(key, build: build) { $0.string(from: date) }
    }
    guard let relativeDay else { return text(style.dateStyle, timeStyle) }
    if timeStyle == .none { return relativeDay }
    // The locale's own joining of a medium date and a time, with the word where the date stood.
    let both = text(.medium, timeStyle)
    let dateText = text(.medium, .none)
    guard both.contains(dateText) else { return "\(relativeDay), \(text(.none, timeStyle))" }
    return both.replacingOccurrences(of: dateText, with: relativeDay)
}

private func dateFormatter(_ tag: String, _ date: DateStyle, _ time: DateStyle, _ zone: TimeZone) -> DateFormatter {
    let locale = Locale(identifier: tag)
    var calendar = locale.calendar
    calendar.locale = locale
    calendar.timeZone = zone
    let formatter = DateFormatter()
    formatter.locale = locale
    // Set, or the device's calendar is used.
    formatter.calendar = calendar
    formatter.timeZone = zone
    formatter.dateStyle = date.foundation
    formatter.timeStyle = time.foundation
    return formatter
}

/// "Today", "Tomorrow" and the like, counted in `zone`; nil past the locale's words.
private func relativeDayName(
    _ time: Int64, now: Int64, shift: Int64, zone: TimeZone, _ formatting: Formatting
) -> String? {
    // `now` is the caller's and can be any Int64, so it is bounded before any arithmetic on it.
    let (apart, overflow) = now.subtractingReportingOverflow(time - shift)
    guard !overflow, apart.magnitude <= relativeReachMillis else { return nil }
    func day(_ millis: Int64) -> Int64 {
        let seconds = millis >= 0 ? millis / 1000 : (millis - 999) / 1000
        let local = seconds + Int64(zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(seconds))))
        return (local >= 0 ? local : local - 86_399) / 86_400
    }
    let offset = Int(day(time) - day(now + shift))
    guard (-2...2).contains(offset) else { return nil }
    let build = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: formatting.tag)
        formatter.unitsStyle = .full
        formatter.formattingContext = .beginningOfSentence
        return formatter
    }
    return formatting.cache.use(.relative(locale: formatting.tag), build: build) { formatter in
        // A locale with no word for a day counts it either way.
        func word(_ offset: Int) -> String? {
            let components = DateComponents(day: offset)
            formatter.dateTimeStyle = .numeric
            let counted = formatter.localizedString(from: components)
            formatter.dateTimeStyle = .named
            let named = formatter.localizedString(from: components)
            return named == counted || named.isEmpty ? nil : named
        }
        let found = word(offset)
        // Some locales say yesterday and tomorrow alike.
        return offset != 0 && found == word(-offset) ? nil : found
    }
}

// MARK: - Numbers

/// A currency code wins over a number style, so an amount never loses its currency.
private func formatNumber(_ value: String, _ style: FieldValueStyle, _ formatting: Formatting) -> String? {
    let tag = formatting.tag
    guard style.currencyCode != nil || style.numberStyle != nil, let number = BoundedNumber(value) else { return nil }
    let decimal = NSDecimalNumber(string: number.canonical, locale: Locale(identifier: "en_US_POSIX"))
    let text = { (formatter: NumberFormatter) in formatter.string(from: decimal) }
    if let stated = style.currencyCode {
        // Refuses anything but three ASCII letters before it is hashed, for a style the parser did not make.
        guard let code = FieldValueStyle.currencyCode(from: stated) else { return nil }
        let build = {
            let formatter = numberFormatter(tag, .currency)
            formatter.currencyCode = code
            return formatter
        }
        return formatting.cache.use(.currency(locale: tag, code: code), build: build, text)
    }
    guard let numberStyle = style.numberStyle else { return nil }
    if numberStyle == .spellOut {
        // Whole numbers only: the spelling rules are not sound for fractions.
        guard let whole = number.whole else { return nil }
        let key = FormatterCache.Key.number(locale: tag, style: .spellOut)
        let build = { SpellOut(tag) }
        return formatting.cache.use(key, build: build) { $0.formatter?.string(from: NSNumber(value: whole)) }
    }
    let build = { numberFormatter(tag, numberStyle.foundation) }
    return formatting.cache.use(.number(locale: tag, style: numberStyle), build: build, text)
}

private func numberFormatter(_ tag: String, _ style: NumberFormatter.Style) -> NumberFormatter {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: tag)
    formatter.numberStyle = style
    return formatter
}

/// A locale's spell-out rules, or none: some default to day names, which read 100 and -100 alike.
private final class SpellOut {
    let formatter: NumberFormatter?

    init(_ tag: String) {
        let built = numberFormatter(tag, .spellOut)
        let probes = [100, 101, -100].compactMap { built.string(from: NSNumber(value: $0)) }
        formatter = Set(probes).count == 3 ? built : nil
    }
}

/// A JSON number with at most 34 digits each side of the point and 38 significant ones, all `Decimal` holds.
/// Twelve characters such as `1e999999999` would otherwise print a billion digits.
private struct BoundedNumber {
    /// The same number as significant digits and an exponent.
    let canonical: String
    /// The number where it is whole and has at most 15 digits: spelling reads it as a `Double`.
    let whole: Int64?

    init?(_ value: String) {
        var rest = Substring(value).utf8[...]
        func skip(_ accepted: String) -> Bool {
            guard let first = rest.first, accepted.utf8.contains(first) else { return false }
            rest = rest.dropFirst()
            return true
        }
        func digits() -> [UInt8] {
            let read = rest.prefix { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
            rest = rest.dropFirst(read.count)
            return Array(read)
        }
        let negative = skip("-")
        let integer = digits()
        guard let first = integer.first, integer.count == 1 || first != UInt8(ascii: "0") else { return nil }
        var fraction: [UInt8] = []
        if skip(".") {
            fraction = digits()
            if fraction.isEmpty { return nil }
        }
        var exponent = 0
        if skip("eE") {
            let down = skip("-")
            if !down { _ = skip("+") }
            let read = digits()
            if read.isEmpty { return nil }
            // Held at a size far past both bounds, so it cannot overflow.
            for digit in read { exponent = min(exponent * 10 + Int(digit - UInt8(ascii: "0")), 10_000) }
            if down { exponent = -exponent }
        }
        guard rest.isEmpty else { return nil }
        var significant = (integer + fraction).drop { $0 == UInt8(ascii: "0") }
        let scale = fraction.count - exponent
        guard max(significant.count, 1) - scale <= 34, scale <= 34 else { return nil }
        var power = -scale
        while significant.last == UInt8(ascii: "0") {
            significant = significant.dropLast()
            power += 1
        }
        guard significant.count <= 38 else { return nil }
        // ASCII digits only.
        let text = significant.map { String(Character(Unicode.Scalar($0))) }.joined()
        canonical = text.isEmpty ? "0" : "\(negative ? "-" : "")\(text)E\(power)"
        if text.isEmpty {
            whole = 0
        } else if power >= 0, significant.count + power <= 15 {
            whole = Int64((negative ? "-" : "") + text + String(repeating: "0", count: power))
        } else {
            whole = nil
        }
    }
}

extension NumberStyle {
    fileprivate var foundation: NumberFormatter.Style {
        switch self {
        case .decimal: .decimal
        case .percent: .percent
        case .scientific: .scientific
        case .spellOut: .spellOut
        }
    }
}

extension DateStyle {
    fileprivate var withoutZoneName: DateStyle { self == .long || self == .full ? .medium : self }

    fileprivate var foundation: DateFormatter.Style {
        switch self {
        case .none: .none
        case .short: .short
        case .medium: .medium
        case .long: .long
        case .full: .full
        }
    }
}

/// Room for any ISO 8601 date-time and most bounded numbers; a longer value stays raw.
private let maxStyledValueBytes = 64
private let maxLocaleTagBytes = 128
/// Calendars whose dates carry their year; some newer ones print none.
private let datedCalendars: Set<Calendar.Identifier> = [
    .gregorian, .buddhist, .chinese, .coptic, .ethiopicAmeteMihret, .ethiopicAmeteAlem, .hebrew, .indian,
    .islamic, .islamicCivil, .islamicTabular, .islamicUmmAlQura, .iso8601, .japanese, .persian, .republicOfChina,
]
private let digitSystems: Set<String> = [
    "latn", "arab", "arabext", "beng", "deva", "fullwide", "gujr", "guru", "hanidec", "khmr", "knda", "laoo",
    "mlym", "mong", "mymr", "orya", "tamldec", "telu", "thai", "tibt",
]
/// Foundation turns Julian before 15 October 1582. A calendar can also be slow for a huge year.
private let formattedYears: ClosedRange<Int64> = 1583...9999
/// Past any two days either side, whatever the zone and offset.
private let relativeReachMillis: UInt64 = 5 * 86_400_000
/// 10000-01-01T00:00:00Z.
private let endOfYear9999Millis: Int64 = 253_402_300_800_000
