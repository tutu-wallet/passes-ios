import Foundation
import Testing

@testable import PassesCore

/// `logoText`, `transitType` and a field's formatting keys.
@Suite("Pass face fields")
struct PassFaceFieldsTests {
    private func decode(style: String = "boardingPass", node: String = "", root: String = "") -> Pass? {
        let json =
            #"{"formatVersion":1,"serialNumber":"s","description":"d","organizationName":"o","\#(style)":{\#(node)}"#
            + root + "}"
        let result = decodePassJson([(name: passJsonFileName, bytes: [UInt8](json.utf8))], config: ParserConfig())
        if case .ok(let pass) = result { return pass }
        return nil
    }

    private func style(_ keys: String) -> FieldValueStyle? {
        decode(node: #""primaryFields":[{"key":"k","value":1,\#(keys)}]"#)?.frontFields.primary.first?.valueStyle
    }

    @Test func logoTextIsAString() {
        #expect(decode(root: #","logoText":"Example Air""#)?.logoText == "Example Air")
        #expect(decode(root: #","logoText":7"#)?.logoText == nil)
        #expect(decode()?.logoText == nil)
    }

    @Test func logoTextIsHeldToTheNameCapAndItsRunsShortened() {
        let long = String(repeating: "n", count: ParserConfig.defaultMaxNameChars + 1)
        #expect(decode(root: #","logoText":"\#(long)""#) == nil)
        let run = "a" + String(repeating: "\u{0301}", count: 40) + "b"
        let kept = "a" + String(repeating: "\u{0301}", count: TextBounds.maxAttachedRun) + "b"
        #expect(decode(root: #","logoText":"\#(run)""#)?.logoText?.utf8.elementsEqual(kept.utf8) == true)
    }

    @Test(arguments: [
        ("PKTransitTypeAir", TransitType.air), ("PKTransitTypeBoat", .boat), ("PKTransitTypeBus", .bus),
        ("PKTransitTypeTrain", .train), ("PKTransitTypeGeneric", .generic), ("PKTransitTypeRocket", .generic),
        ("PKTransitTypeAir ", .generic), ("pktransittypeair", .generic),
    ])
    func transitTypeOnABoardingPass(name: String, type: TransitType) {
        #expect(decode(node: #""transitType":"\#(name)""#)?.transitType == type)
    }

    @Test func transitTypeIsGenericWhenMissingAndAbsentOnOtherStyles() {
        #expect(decode()?.transitType == .generic)
        #expect(decode(node: #""transitType":1"#)?.transitType == .generic)
        #expect(decode(style: "eventTicket", node: #""transitType":"PKTransitTypeAir""#) != nil)
        #expect(decode(style: "eventTicket", node: #""transitType":"PKTransitTypeAir""#)?.transitType == nil)
    }

    @Test func everyFormattingKeyIsRead() {
        let read = style(
            #""dateStyle":"PKDateStyleShort","timeStyle":"PKDateStyleFull","isRelative":true,"#
                + #""ignoresTimeZone":true,"numberStyle":"PKNumberStyleSpellOut","currencyCode":"eur""#)
        #expect(
            read
                == FieldValueStyle(
                    dateStyle: .short, timeStyle: .full, isRelative: true, ignoresTimeZone: true,
                    numberStyle: .spellOut, currencyCode: "EUR"))
    }

    @Test(arguments: [
        #""dateStyle":"PKDateStyleHuge""#, #""dateStyle":1"#, #""isRelative":"true""#, #""isRelative":1"#,
        #""ignoresTimeZone":null"#, #""numberStyle":"PKNumberStyleRoman""#, #""currencyCode":"EURO""#,
        #""currencyCode":"E1R""#, #""currencyCode":"ſek""#, #""currencyCode":978"#,
    ])
    func aWrongTypeOrUnknownNameReadsAsAbsent(_ keys: String) {
        #expect(style(keys) == FieldValueStyle.none)
    }

    @Test func everyStyleNameMaps() {
        for (name, value) in zip(["None", "Short", "Medium", "Long", "Full"], DateStyle.allCases) {
            #expect(style(#""dateStyle":"PKDateStyle\#(name)""#)?.dateStyle == value)
        }
        for (name, value) in zip(["Decimal", "Percent", "Scientific", "SpellOut"], NumberStyle.allCases) {
            #expect(style(#""numberStyle":"PKNumberStyle\#(name)""#)?.numberStyle == value)
        }
    }

    /// Swift string equality takes U+212A for `K`; the lookup must not.
    @Test func aCanonicalEquivalentOfAnAsciiNameIsUnknown() {
        #expect(style(#""dateStyle":"P\#u{212A}DateStyleShort""#) == FieldValueStyle.none)
        #expect(decode(node: #""transitType":"P\#u{212A}TransitTypeAir""#)?.transitType == .generic)
    }

    @Test func aPassKeepsItsFirstFourCurrencyCodes() {
        let field = { (code: String) in #"{"key":"\#(code)","value":1,"currencyCode":"\#(code)"}"# }
        let node =
            #""headerFields":[\#(field("AAA"))],"primaryFields":[\#(field("BBB"))],"#
            + #""secondaryFields":[\#(field("CCC"))],"auxiliaryFields":[\#(field("DDD")),\#(field("aaa"))],"#
            + #""backFields":[\#(field("EEE")),\#(field("BBB"))]"#
        let codes = decode(node: node)?.allFields.map(\.valueStyle.currencyCode)
        #expect(codes == ["AAA", "BBB", "CCC", "DDD", "AAA", nil, "BBB"])
    }
}
