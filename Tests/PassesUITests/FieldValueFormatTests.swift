import Foundation
import PassesCore
import Testing

@testable import PassesUI

private let oslo = "Europe/Oslo"
private let eveningInNewYork = "2026-12-04T19:30:00-05:00"
/// 2026-12-04T12:00:00Z.
private let noon: Int64 = 1_796_385_600_000
private let day: Int64 = 86_400_000

/// The text with every kind of space as a plain one, since the OS picks which it writes.
private func plain(_ text: String) -> String {
    String(text.map { $0.isWhitespace ? " " : $0 })
}

private func style(
    date: DateStyle = .none, time: DateStyle = .none, relative: Bool = false, ignoresTimeZone: Bool = false
) -> FieldValueStyle {
    FieldValueStyle(dateStyle: date, timeStyle: time, isRelative: relative, ignoresTimeZone: ignoresTimeZone)
}

private func context(_ locale: String = "en-US", zone: String = oslo, now: Int64 = noon) -> FieldValueContext {
    FieldValueContext(locale: PassLocale(locale), timeZone: TimeZone(identifier: zone) ?? .gmt, nowEpochMillis: now)
}

private func format(
    _ value: String, _ style: FieldValueStyle, _ locale: String = "en-US", zone: String = oslo, now: Int64 = noon
) -> String {
    plain(
        formatFieldValue(
            PassField(key: "k", value: value, valueStyle: style), strings: .empty,
            context: context(locale, zone: zone, now: now)))
}

/// The same date through a formatter built here, so no text of Apple's is pinned.
private func expected(
    _ instant: String, _ date: DateFormatter.Style, _ time: DateFormatter.Style, _ locale: String = "en-US",
    zone: String = oslo
) throws -> String {
    let parsed = try #require(ISO8601DateFormatter().date(from: instant))
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: locale)
    formatter.calendar = Locale(identifier: locale).calendar
    formatter.timeZone = TimeZone(identifier: zone)
    formatter.dateStyle = date
    formatter.timeStyle = time
    return plain(formatter.string(from: parsed))
}

@Suite("Field value dates")
struct FieldValueDateTests {
    private let styles: [(DateStyle, DateFormatter.Style)] = [
        (.short, .short), (.medium, .medium), (.long, .long), (.full, .full),
    ]

    @Test(arguments: ["en-US", "de-DE", "ar", "ja-JP"])
    func dateAndTimeStylesAreTheLocalesOwn(locale: String) throws {
        for (ours, theirs) in styles {
            #expect(
                try format(eveningInNewYork, style(date: ours), locale)
                    == expected(eveningInNewYork, theirs, .none, locale))
            #expect(
                try format(eveningInNewYork, style(time: ours), locale)
                    == expected(eveningInNewYork, .none, theirs, locale))
            #expect(
                try format(eveningInNewYork, style(date: ours, time: ours), locale)
                    == expected(eveningInNewYork, theirs, theirs, locale))
        }
    }

    @Test func anUnderscoreTagReadsAsAHyphenOne() {
        let mediumShort = style(date: .medium, time: .short)
        #expect(format(eveningInNewYork, mediumShort, "en_GB") == format(eveningInNewYork, mediumShort, "en-GB"))
    }

    /// The tag is rebuilt before a formatter sees it, so the user's own settings in it must survive.
    @Test(arguments: ["en-US-u-hc-h23", "en-US-u-rg-nozzzz", "en-US-u-ca-japanese"])
    func aSettingInTheTagIsKept(locale: String) throws {
        let value = "2026-12-04T19:30:00+01:00"
        let text = format(value, style(date: .long, time: .short), locale)
        #expect(try text == expected(value, .long, .short, locale))
    }

    @Test func aDateShowsInTheGivenZoneUnlessTheFieldIgnoresZones() throws {
        let mediumShort = style(date: .medium, time: .short)
        let there = format(eveningInNewYork, mediumShort)
        #expect(there.contains("Dec 5, 2026") && there.contains("1:30 AM"), "\(there)")
        let ignoring = style(date: .medium, time: .short, ignoresTimeZone: true)
        let stated = format(eveningInNewYork, ignoring)
        #expect(stated.contains("Dec 4, 2026") && stated.contains("7:30 PM"), "\(stated)")
        let fraction = format("2026-12-04T19:30+05:45", ignoring)
        #expect(fraction.contains("Dec 4, 2026") && fraction.contains("7:30 PM"), "\(fraction)")
    }

    @Test func aLongTimeInTheValuesOwnOffsetNamesNoZone() {
        for time in [DateStyle.long, .full] {
            let own = style(date: .medium, time: time, ignoresTimeZone: true)
            let medium = style(date: .medium, time: .medium, ignoresTimeZone: true)
            #expect(format(eveningInNewYork, own) == format(eveningInNewYork, medium))
        }
        #expect(format(eveningInNewYork, style(time: .long)) != format(eveningInNewYork, style(time: .medium)))
    }

    @Test func aRelativeDateNamesTheDayWhereTheLocaleHasAWord() throws {
        let relative = style(date: .medium, relative: true)
        func days(_ locale: String) -> [String] {
            (2...7).map { format("2026-12-0\($0)T19:30:00+01:00", relative, locale) }
        }
        let english = days("en-US")
        #expect(Array(english[1...3]) == ["Yesterday", "Today", "Tomorrow"])
        for (index, number) in [(0, 2), (4, 6), (5, 7)] {
            #expect(try english[index] == expected("2026-12-0\(number)T18:30:00Z", .medium, .none))
        }
        #expect(Array(days("de-DE")[0...4]) == ["Vorgestern", "Gestern", "Heute", "Morgen", "Übermorgen"])
    }

    @Test func aRelativeDateKeepsItsTime() {
        let relative = style(date: .medium, time: .short, relative: true)
        for dateStyle in [DateStyle.medium, .full] {
            let text = format(
                "2026-12-05T19:30:00+01:00", style(date: dateStyle, time: .short, relative: true))
            #expect(text.hasPrefix("Tomorrow") && text.hasSuffix("7:30 PM"), "\(text)")
            #expect(!text.contains("2026"))
        }
        let french = format("2026-12-04T19:30:00+01:00", relative, "fr-FR")
        #expect(french.hasPrefix("Aujourd") && french.hasSuffix("19:30"), "\(french)")
    }

    @Test func aRelativeDayIsCountedInTheZoneTheDateShowsIn() {
        let value = "2026-12-04T23:30-05:00"
        #expect(format(value, style(date: .medium, relative: true)) == "Tomorrow")
        #expect(format(value, style(date: .medium, relative: true, ignoresTimeZone: true)) == "Today")
    }

    @Test func aRelativeDateCountsFromTheGivenNow() {
        let relative = style(date: .medium, relative: true)
        #expect(format("2026-12-05T19:30:00+01:00", relative, now: noon + day) == "Today")
    }

    @Test func aRelativeFlagWithoutADateStyleShowsTheTimeAlone() {
        let value = "2026-12-04T19:30:00+01:00"
        #expect(format(value, style(time: .short, relative: true)) == format(value, style(time: .short)))
    }

    @Test(arguments: [Int64.min, Int64.min + 1, -1, 0, Int64.max - 1, Int64.max])
    func anyNowIsTaken(now: Int64) {
        for ignores in [false, true] {
            let relative = style(date: .medium, relative: true, ignoresTimeZone: ignores)
            let dated = style(date: .medium, ignoresTimeZone: ignores)
            for value in ["1583-01-01T00:00+18:00", "9999-12-31T23:59-18:00", "2026-12-04T19:30Z"] {
                #expect(format(value, relative, now: now) == format(value, dated, now: now))
            }
        }
    }

    @Test(arguments: [
        "2026-12-04", "2026-12-04T19:30:00", "2026-02-30T10:00:00Z", "tomorrow", "", "+999999999-12-31T23:59:59Z",
        "-999999999-01-01T00:00:00Z", "+10000-06-01T00:00Z", "+5000000-06-01T00:00Z", "0000-06-01T00:00Z",
        "-0001-06-01T00:00Z", "1500-06-15T12:00Z", "1582-10-14T12:00Z", "1582-12-31T12:00Z",
        "2026-12-04T19:30:00+05:30" + String(repeating: " ", count: 64),
    ])
    func aDateTheParserOrTheYearLimitRefusesStaysRaw(value: String) {
        let dated = style(date: .medium, time: .short, relative: true)
        #expect(format(value, dated) == plain(value))
        #expect(format(value, dated, "ar-SA") == plain(value))
    }

    @Test func theYearLimitIsOnTheYearAsStated() {
        let dated = style(date: .medium)
        #expect(format("1583-01-01T12:00Z", dated).contains("1583"))
        #expect(format("9999-06-01T12:00Z", dated).contains("9999"))
        #expect(format("9999-12-31T23:59-18:00", dated).contains("10000"))
    }

    /// Oslo's clocks went forward on 28 March 2027 and back on 31 October.
    @Test(arguments: [
        ("2027-03-27T23:30+01:00", "2027-03-28T23:30+02:00", "Tomorrow"),
        ("2027-03-28T23:30+02:00", "2027-03-28T00:30+01:00", "Today"),
        ("2027-03-28T23:30+02:00", "2027-03-27T23:30+01:00", "Yesterday"),
        ("2027-10-30T23:30+02:00", "2027-10-31T23:30+01:00", "Tomorrow"),
        ("2027-10-31T23:30+01:00", "2027-10-31T00:30+02:00", "Today"),
        ("2027-10-31T23:30+01:00", "2027-10-30T23:30+02:00", "Yesterday"),
    ])
    func relativeDaysHoldAcrossAClockChange(now: String, value: String, word: String) throws {
        let whole = now.replacingOccurrences(of: "30+", with: "30:00+")
        let instant = try #require(ISO8601DateFormatter().date(from: whole))
        let millis = Int64(instant.timeIntervalSince1970 * 1000)
        #expect(format(value, style(date: .medium, relative: true), now: millis) == word)
    }

    @Test func aDateBefore1970Formats() throws {
        let value = "1969-07-20T20:17:00Z"
        let dated = style(date: .medium, time: .short)
        #expect(try format(value, dated) == expected(value, .medium, .short))
        let relative = style(date: .medium, relative: true)
        let landing: Int64 = -14_182_980_000
        #expect(format(value, relative, now: landing) == "Today")
        #expect(format(value, relative, now: landing + day) == "Yesterday")
    }

    @Test(arguments: ["th-TH", "ar-SA-u-ca-islamic-umalqura", "en-US-u-ca-buddhist"])
    func theLocalesCalendarIsUsed(locale: String) throws {
        let text = format(eveningInNewYork, style(date: .medium), locale)
        #expect(try text == expected(eveningInNewYork, .medium, .none, locale))
        #expect(!text.contains("2026") && !text.contains("٢٠٢٦"), "\(text)")
    }

    /// Which locales have one word for both days differs by platform, so the platform is asked.
    @Test(arguments: ["mai", "raj", "rw"])
    func aWordForBothYesterdayAndTomorrowIsNotUsed(locale: String) {
        let platform = RelativeDateTimeFormatter()
        platform.locale = Locale(identifier: locale)
        platform.dateTimeStyle = .named
        let alike =
            platform.localizedString(from: DateComponents(day: -1))
            == platform.localizedString(from: DateComponents(day: 1))
        let values = ["2026-12-03T12:00:00+01:00", "2026-12-05T12:00:00+01:00"]
        let texts = values.map { format($0, style(date: .medium, relative: true), locale) }
        #expect(texts[0] != texts[1], "\(texts)")
        if alike { #expect(texts == values.map { format($0, style(date: .medium), locale) }) }
    }

    @Test(arguments: [
        "gregory", "buddhist", "chinese", "coptic", "ethiopic", "ethioaa", "hebrew", "indian", "islamic",
        "islamic-civil", "islamic-tbla", "islamic-umalqura", "iso8601", "japanese", "persian", "roc",
    ])
    func everyKeptCalendarPrintsDatesYearsApartDifferently(calendar: String) {
        for locale in ["en-US", "th-TH", "ja-JP", "ar-SA", "fa-IR", "kn-IN"] {
            for dateStyle in [DateStyle.short, .medium, .long, .full] {
                let texts = ["2026-12-05T12:00:00Z", "2030-12-05T12:00:00Z"].map {
                    format($0, style(date: dateStyle), "\(locale)-u-ca-\(calendar)")
                }
                #expect(texts[0] != texts[1], "\(locale) \(dateStyle) \(texts)")
            }
        }
    }

    @Test(arguments: [
        "bangla", "gujarati", "kannada", "marathi", "odia", "tamil", "telugu", "vikram", "dangi", "vietnamese",
    ])
    func anyOtherCalendarIsTheLocalesOwn(calendar: String) {
        for locale in ["en-US", "th-TH"] {
            for dateStyle in [DateStyle.short, .medium, .long, .full] {
                let dated = style(date: dateStyle)
                #expect(
                    format(eveningInNewYork, dated, "\(locale)-u-ca-\(calendar)")
                        == format(eveningInNewYork, dated, locale))
            }
        }
    }

    @Test func bothDateStylesNoneLeaveTheValueRaw() {
        #expect(format(eveningInNewYork, style(relative: true, ignoresTimeZone: true)) == eveningInNewYork)
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

private func number(_ style: NumberStyle) -> FieldValueStyle { FieldValueStyle(numberStyle: style) }
private func currency(_ code: String) -> FieldValueStyle { FieldValueStyle(currencyCode: code) }

@Suite("Field value numbers")
struct FieldValueNumberTests {
    @Test func numberStylesFollowTheLocale() {
        let value = "1234567.891"
        #expect(format(value, number(.decimal)) == "1,234,567.891")
        #expect(format(value, number(.decimal), "de-DE") == "1.234.567,891")
        #expect(format(value, number(.decimal), "fr-FR") == "1 234 567,891")
        #expect(format(value, number(.percent)) == "123,456,789%")
        #expect(format(value, number(.percent), "de-DE") == "123.456.789 %")
        #expect(format(value, number(.scientific)) == "1.234567891E6")
        #expect(format(value, number(.scientific), "de-DE") == "1,234567891E6")
        #expect(format("0.25", number(.percent)) == "25%")
    }

    @Test func spellOutWritesTheNumberInWords() {
        #expect(format("42", number(.spellOut)) == "forty-two")
        #expect(format("-3", number(.spellOut)) == "minus three")
        #expect(format("42", number(.spellOut), "fr-FR") == "quarante-deux")
        let german = format("42", number(.spellOut), "de-DE")
        #expect(german.replacingOccurrences(of: "\u{AD}", with: "") == "zweiundvierzig")
    }

    @Test func onlyAWholeNumberOfAtMostFifteenDigitsIsSpelled() {
        #expect(format("12.00", number(.spellOut)) == "twelve")
        #expect(format("1.5e1", number(.spellOut)) == "fifteen")
        #expect(format("0.000", number(.spellOut)) == "zero")
        #expect(format("123456789012345", number(.spellOut)).hasSuffix("three hundred forty-five"))
        for value in ["1.5", "-0.5", "0.25", "1000000000000000", "9007199254740993", "1e18"] {
            #expect(format(value, number(.spellOut)) == value)
        }
    }

    @Test(arguments: ["en", "fr", "de"])
    func aFractionIsNeverSpelled(locale: String) {
        for value in ["0.05", "0.5", "2.25"] {
            #expect(format(value, number(.spellOut), locale) == value)
        }
    }

    @Test(arguments: ["bn", "kn", "ml", "or", "pa", "te", "ur"])
    func aLocaleWhoseRulesNameDaysHasNoSpellOut(locale: String) {
        for value in ["42", "-100", "100"] {
            #expect(format(value, number(.spellOut), locale) == value)
        }
    }

    @Test(arguments: ["en", "de", "fr", "x-bogus"])
    func wholeNumbersStayApart(locale: String) {
        let values = ["42", "-42", "100", "101", "-100"]
        let texts = values.map { format($0, number(.spellOut), locale) }
        #expect(Set(texts).count == values.count, "\(texts)")
    }

    @Test func everyAvailableLocaleKeepsWholeNumbersApart() {
        let values = ["-101", "-100", "-1", "0", "1", "42", "100", "101"]
        let cache = FormatterCache()
        let merged = Locale.availableIdentifiers.sorted().filter { locale in
            let texts = values.map {
                formatStyledValue($0, style: number(.spellOut), context: context(locale), cache: cache) ?? $0
            }
            return Set(texts).count != values.count
        }
        #expect(merged.isEmpty, "\(merged.prefix(20))")
    }

    @Test func theVerdictOnALocaleIsKept() {
        let cache = FormatterCache()
        for value in ["1", "2", "3"] {
            let text = formatStyledValue(value, style: number(.spellOut), context: context("te"), cache: cache)
            #expect(text == nil)
        }
        #expect(cache.builds == 1)
    }

    @Test func aNumberingSystemOfDigitsIsKept() {
        #expect(format("42", number(.decimal), "en-US-u-nu-arab") != "42")
        #expect(format("42", number(.decimal), "en-US-u-nu-deva") != "42")
    }

    @Test(arguments: ["en-US-u-nu-roman", "en-US-u-nu-hebr", "en_US@numbers=roman", "en-US-u-nu-armn"])
    func anyOtherNumberingSystemIsDropped(locale: String) {
        for style in [currency("EUR"), number(.decimal)] {
            #expect(format("-1234.5", style, locale) == format("-1234.5", style))
        }
    }

    @Test func anUnknownNumberingSystemIsDroppedFromARelativeDate() {
        let relative = style(date: .medium, time: .short, relative: true)
        let value = "2026-12-05T19:30:00+01:00"
        #expect(format(value, relative, "en-US-u-nu-bogus") == format(value, relative))
    }

    @Test(arguments: [
        "kxv-IN-u-nu-hans-ca-islamic-rgsa-nu-arab@", "wae-Cyrl-u-nu-grek-ms--nu-wcho@numbers=",
    ])
    func aTagNamingSeveralNumberingSystemsStillPrintsTheDigits(locale: String) {
        let text = format("1234567", number(.decimal), locale)
        #expect(text.compactMap(\.wholeNumberValue) == [1, 2, 3, 4, 5, 6, 7], "\(text)")
    }

    @Test(arguments: [
        ("en-001-u-nu-posix@", "en-001"), ("xh-TH-u-nu-latn-ms-x", "xh-TH"), ("uz-u-cf-dangi-nu-latn\u{0}", "uz"),
    ])
    func aMalformedTagFormatsAsItsReadableParts(tag: String, readable: String) {
        let relative = style(date: .short, relative: true)
        let value = "2026-12-05T19:30:00+01:00"
        #expect(format(value, relative, tag) == format(value, relative, readable))
    }

    @Test func minusZeroIsZero() {
        for value in ["-0", "-0.0"] {
            #expect(format(value, number(.decimal)) == "0")
            #expect(format(value, number(.spellOut)) == "zero")
            #expect(format(value, currency("EUR")) == "€0.00")
        }
    }

    @Test func eurosInJapanese() {
        #expect(format("1234.5", currency("EUR"), "ja-JP") == "€1,234.50")
    }

    @Test func aCurrencyCodeFormatsTheAmountInThatCurrency() {
        #expect(format("1234.5", currency("EUR")) == "€1,234.50")
        #expect(format("1234.5", currency("eur")) == "€1,234.50")
        #expect(format("1234.5", currency("EUR"), "de-DE") == "1.234,50 €")
        #expect(format("1234.5", currency("JPY")) == "¥1,234")
    }

    @Test func aCurrencyCodeWinsOverANumberStyle() {
        let both = FieldValueStyle(numberStyle: .percent, currencyCode: "NOK")
        #expect(format("12.50", both) == "NOK 12.50")
    }

    @Test func dateKeysOnANumberFallThroughToTheNumberKeys() {
        let both = FieldValueStyle(dateStyle: .short, numberStyle: .decimal)
        #expect(format("1234", both) == "1,234")
        #expect(format("1234", style(date: .short)) == "1234")
    }

    @Test func longNumbersKeepEveryDigit() {
        #expect(
            format("9999999999999999999999999999999999", number(.decimal))
                == "9,999,999,999,999,999,999,999,999,999,999,999")
        #expect(format("9007199254740993", number(.decimal)) == "9,007,199,254,740,993")
        #expect(format("9007199254740993.25", currency("USD")) == "$9,007,199,254,740,993.25")
        #expect(format("90071992547409.93", number(.percent)) == "9,007,199,254,740,993%")
        #expect(format("1234567890.1234567891", number(.scientific)) == "1.2345678901234567891E9")
        #expect(
            format("1234567890123456789012345678901234.5678", number(.decimal))
                == "1,234,567,890,123,456,789,012,345,678,901,234.568")
        #expect(format("1e33", number(.decimal)) == "1,000,000,000,000,000,000,000,000,000,000,000")
        #expect(format("1E5", number(.decimal)) == "100,000")
        let padded = "1" + String(repeating: "0", count: 33) + ".000000000000000000000000"
        #expect(format(padded, number(.decimal)).count == 45)
    }

    @Test(arguments: [
        "1e999999999", "1e2147483647", "1e99999999999999999999999999", "0e999999999", "1e-40", "1e34",
        "1" + String(repeating: "0", count: 34), "007", " 42", "42 ", "+42", "NaN", "Infinity", "0x10", "1.", ".5",
        "1,5", "١٢", "-", "", "1e", "1e+", "--1", "1.5.5", String(repeating: "1", count: 65),
        "1234567890123456789012345.123456789012345",
    ])
    func aNumberPastABoundOrNotAJsonNumberStaysRaw(value: String) {
        for style in [number(.decimal), currency("EUR")] {
            #expect(format(value, style) == plain(value))
        }
    }

    @Test(arguments: ["DOLLAR", "", "E1R", "€€€", String(repeating: "é", count: 100_000)])
    func aCodeThatIsNotThreeLettersLeavesTheValueRawAndBuildsNothing(code: String) {
        let cache = FormatterCache()
        let text = formatStyledValue(
            "1", style: currency(code), context: context(), cache: cache)
        #expect(text == nil)
        #expect(cache.builds == 0)
    }

    @Test func aValueNoKeyFormatsIsLookedUp() {
        let strings = LocalizedStrings(entries: ["#SEAT#": "Window"])
        let seat = PassField(key: "k", value: "#SEAT#", valueStyle: number(.decimal))
        let text = formatFieldValue(seat, strings: strings, context: context())
        #expect(text == "Window")
    }

    @Test func nothingTrapsOnArbitraryValues() {
        var random = SeededGenerator(state: 20_261_204)
        let alphabet = Array("0123456789eE.-+:TZ ")
        let styles = [
            style(date: .full, time: .full, relative: true), style(date: .short, ignoresTimeZone: true),
            number(.spellOut), number(.scientific), currency("EUR"),
        ]
        for _ in 0..<200 {
            let length = Int.random(in: 1...40, using: &random)
            let value = String((0..<length).map { _ in alphabet.randomElement(using: &random)! })
            for style in styles {
                for locale in ["en-US", "ar-EG", "x-bogus", ""] { _ = format(value, style, locale) }
            }
        }
    }
}

@Suite("Field value formatter cache")
struct FieldValueFormatterCacheTests {
    private let cache = FormatterCache()

    private func text(
        _ value: String, _ style: FieldValueStyle, _ locale: String = "de-DE", zone: String = oslo
    ) -> String? {
        formatStyledValue(value, style: style, context: context(locale, zone: zone), cache: cache)
    }

    @Test func theValuesOwnOffsetIsNeverAKey() {
        let own = style(date: .short, time: .long, relative: true, ignoresTimeZone: true)
        _ = text("2026-12-04T19:30+00:00", own)
        let before = cache.builds
        for minutes in 1...500 {
            let offset = "+\(minutes / 600)\(minutes / 60 % 10):\(minutes % 60 / 10)\(minutes % 10)"
            _ = text("2026-12-04T19:30\(offset)", own)
        }
        #expect(cache.builds == before)
    }

    /// Every style one locale can ask for, with a pass's four currency codes, stays held.
    @Test func everyStyleOfOneLocaleStaysHeld() {
        let dateStyles = DateStyle.allCases
        var styles = dateStyles.flatMap { date in
            dateStyles.flatMap { time in
                [false, true].flatMap { relative in
                    [false, true].map { style(date: date, time: time, relative: relative, ignoresTimeZone: $0) }
                }
            }
        }
        styles += NumberStyle.allCases.map(number) + ["EUR", "USD", "NOK", "JPY"].map(currency)
        func all() {
            for style in styles {
                for value in [eveningInNewYork, "1234.5"] { _ = text(value, style) }
            }
        }
        all()
        let before = cache.builds
        all()
        #expect(cache.builds == before)
    }

    @Test func theCacheIsBounded() {
        for index in 0..<200 {
            let letters = ["A", "B", "C"]
            let code = letters[index % 3] + "A" + letters[index / 3 % 3]
            _ = text("1", currency(code), "en-\(100 + index)")
        }
        #expect(cache.count == FormatterCache.capacity)
    }

    @Test func localeZoneAndStyleNeverMix() {
        let dated = style(date: .medium, time: .short)
        let calls: [(FieldValueStyle, String, String, String)] = [
            (dated, "en-US", oslo, eveningInNewYork), (dated, "de-DE", oslo, eveningInNewYork),
            (dated, "en-US", "Asia/Tokyo", eveningInNewYork), (style(date: .long), "en-US", oslo, eveningInNewYork),
            (number(.decimal), "en-US", oslo, "0.5"), (number(.percent), "en-US", oslo, "0.5"),
            (currency("EUR"), "en-US", oslo, "0.5"), (currency("USD"), "en-US", oslo, "0.5"),
        ]
        let first = calls.map { text($0.3, $0.0, $0.1, zone: $0.2) }
        #expect(Set(first).count == calls.count)
        #expect(calls.map { text($0.3, $0.0, $0.1, zone: $0.2) } == first)
    }

    @Test func threadsShareTheCacheSafely() async {
        let styles = [number(.decimal), number(.spellOut), currency("EUR"), style(date: .full, relative: true)]
        let expected = styles.map { text($0.dateStyle == .none ? "42" : eveningInNewYork, $0) }
        await withTaskGroup(of: Bool.self) { group in
            for task in 0..<64 {
                group.addTask {
                    let index = task % styles.count
                    let value = styles[index].dateStyle == .none ? "42" : eveningInNewYork
                    return text(value, styles[index]) == expected[index]
                }
            }
            for await same in group { #expect(same) }
        }
    }
}
