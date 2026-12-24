import Foundation
import PassesCore
import Testing

@testable import PassesUI

private let now: Int64 = 1_796_385_600_000

private let departs = PassField(
    key: "departs", label: "Departs", value: "2026-12-05T19:30:00+01:00",
    valueStyle: FieldValueStyle(dateStyle: .medium, timeStyle: .short, isRelative: true))
private let fare = PassField(
    key: "fare", label: "Fare", value: "1234567.5", valueStyle: FieldValueStyle(currencyCode: "EUR"))

private func context(_ locale: String) -> FieldValueContext {
    FieldValueContext(
        locale: PassLocale(locale), timeZone: TimeZone(identifier: "Europe/Stockholm") ?? .gmt, nowEpochMillis: now)
}

private func scanned(_ field: PassField, _ locale: String, strings: LocalizedStrings = .empty) -> ScannedFieldValue {
    FieldLinkScanner.scanFieldValue(
        field, strings: strings, context: context(locale), source: linkScannerTestSource)
}

@Suite("Field values with their links")
struct ScannedFieldValueTests {
    /// Swedish writes a short date as `2026-12-05`, which the link scan reads as a phone number.
    @Test func aFormattedValueIsNeverALink() {
        let shortDate = PassField(
            key: "date", value: "2026-12-05T12:00:00+01:00", valueStyle: FieldValueStyle(dateStyle: .short))
        let formatted = scanned(shortDate, "sv-SE")
        #expect(formatted == ScannedFieldValue(text: "2026-12-05", links: []))
        // The same text as the issuer's own is linked, so the check above is not vacuous.
        let unstyled = scanned(PassField(key: "raw", value: "2026-12-05"), "sv-SE")
        let call = PhoneIntent(phoneNumber: "2026-12-05", sourceField: linkScannerTestSource)
        #expect(unstyled.links.map(\.intent) == [.phone(call)])
    }

    @Test func aValueTheStyleDoesNotReadIsLookedUpAndScanned() {
        let strings = LocalizedStrings(entries: ["#SITE#": "https://a.example/x"])
        let field = PassField(key: "k", value: "#SITE#", valueStyle: FieldValueStyle(numberStyle: .decimal))
        let result = scanned(field, "en-US", strings: strings)
        #expect(result.text == "https://a.example/x")
        #expect(result.links == FieldLinkScanner.scan(result.text, source: linkScannerTestSource))
        #expect(result.links.count == 1)
    }

    @Test func aScannedValueIsTheTextFormatFieldValueGives() {
        let strings = LocalizedStrings(entries: ["#KEY#": "Schlüssel"])
        for field in [departs, fare, PassField(key: "plain", value: "#KEY#")] {
            let text = formatFieldValue(field, strings: strings, context: context("de-DE"))
            #expect(scanned(field, "de-DE", strings: strings).text == text)
        }
    }

    @Test func aFormattedValueIsNotLookedUp() {
        let strings = LocalizedStrings(entries: ["42": "looked up"])
        let count = PassField(key: "k", value: "42", valueStyle: FieldValueStyle(numberStyle: .decimal))
        #expect(scanned(count, "en-US", strings: strings).text == "42")
        #expect(scanned(PassField(key: "k", value: "42"), "en-US", strings: strings).text == "looked up")
    }
}
