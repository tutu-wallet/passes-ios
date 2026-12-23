import Foundation
import Testing

@testable import PassesCore

/// A field value is its text in the file, as Android's `JsonPrimitive.content` gives it.
@Suite("Field value text")
struct FieldValueTextTests {
    private static func json(_ fields: String) -> String {
        #"{"formatVersion":1,"serialNumber":"s","description":"d","organizationName":"o","#
            + #""generic":{"primaryFields":["# + fields + "]}}"
    }

    private func decode(_ bytes: [UInt8], config: ParserConfig = ParserConfig()) -> PassJsonDecodeResult {
        decodePassJson([(name: passJsonFileName, bytes: bytes)], config: config)
    }

    private func values(_ fields: String) -> [String]? {
        guard case .ok(let pass) = decode([UInt8](Self.json(fields).utf8)) else { return nil }
        return pass.frontFields.primary.map(\.value)
    }

    @Test(arguments: [
        "12.50", "0.0", "-0", "-0.0", "1e5", "1E+05", "2.5e-3", "100", "-7",
        "9223372036854775807", "9223372036854775808", "18446744073709551616",
        "123456789012345678901234567890", "3.14159265358979323846264338327950288",
    ])
    func aNumberKeepsItsText(_ text: String) {
        #expect(values(#"{"key":"k","value":\#(text)}"#) == [text])
    }

    @Test func booleansAreTheirNamesAndNullAndContainersDropTheField() {
        let fields = #"""
            {"key":"a","value":true},{"key":"b","value":false},{"key":"c","value":null},
            {"key":"d","value":{"n":1}},{"key":"e","value":[1]},{"key":"f"},{"key":"g","value":"1.50"}
            """#
        #expect(values(fields) == ["true", "false", "1.50"])
    }

    @Test func aNumberIsOnlyAValue() {
        #expect(values(#"{"key":1,"value":2},{"key":"k","label":3,"value":4.0}"#) == ["4.0"])
    }

    @Test func numbersInStringsAndElsewhereAreNotTouched() {
        let fields = #"""
            {"key":"a \" 1.50 \\","value":"say \"2.50\" \\","label":"3.0"},{"key":"b","x":[1,[2,{"value":9}]],"value":4.50}
            """#
        #expect(values(fields) == [#"say "2.50" \"#, "4.50"])
    }

    /// Whichever of two equal keys the parser keeps, the text comes from that one.
    @Test(arguments: [
        #""value":1.50,"value":2.50"#, #""value":1.50,"value":"x""#, #""value":"x","value":2.50"#,
        #""value":1.50,"value":true"#, #""value":true,"value":2.50"#, #""value":1.50,"val\u0075e":2.50"#,
        #""val\u0075e":1.50,"value":2.50"#,
    ])
    func duplicateKeysFollowTheParser(_ pair: String) throws {
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data("{\(pair)}".utf8)) as? [String: Any])
        let kept = try #require(object["value"])
        let expected: String
        if let string = kept as? String {
            expected = string
        } else if let number = kept as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            expected = "true"
        } else {
            // The same digits with the trailing zero the file has.
            expected = String(format: "%.2f", try #require(kept as? Double))
        }
        #expect(values(#"{"key":"k",\#(pair)}"#) == [expected])
    }

    @Test func duplicateListsAndStylesFollowTheParser() throws {
        let json = #"""
            {"formatVersion":1,"serialNumber":"s","description":"d","organizationName":"o",
             "generic":{"primaryFields":[{"key":"a","value":1.10},{"key":"b","value":2.20}],
                        "primaryFields":[{"key":"c","value":3.30}]},
             "generic":{"primaryFields":[{"key":"d","value":4.40}]}}
            """#
        guard case .ok(let pass) = decode([UInt8](json.utf8)) else {
            Issue.record("not decoded")
            return
        }
        let texts = ["a": "1.10", "b": "2.20", "c": "3.30", "d": "4.40"]
        #expect(!pass.frontFields.primary.isEmpty)
        for field in pass.frontFields.primary { #expect(field.value == texts[field.key]) }
    }

    @Test func anEscapedValueKeyIsRead() {
        #expect(values(#"{"key":"k","v\u0061lue":12.50}"#) == ["12.50"])
    }

    @Test(arguments: [
        (String.Encoding.utf8, [UInt8]()), (.utf8, [0xEF, 0xBB, 0xBF]),
        (.utf16LittleEndian, []), (.utf16LittleEndian, [0xFF, 0xFE]),
        (.utf16BigEndian, []), (.utf16BigEndian, [0xFE, 0xFF]),
        (.utf32LittleEndian, [0xFF, 0xFE, 0, 0]), (.utf32BigEndian, [0, 0, 0xFE, 0xFF]),
    ])
    func everyAcceptedEncodingKeepsTheText(encoding: String.Encoding, mark: [UInt8]) throws {
        let text = Self.json(#"{"key":"é 1","value":-12.50e+1}"#)
        let bytes = mark + [UInt8](try #require(text.data(using: encoding)))
        guard case .ok(let pass) = decode(bytes) else {
            Issue.record("not decoded")
            return
        }
        #expect(pass.frontFields.primary.map(\.value) == ["-12.50e+1"])
    }

    @Test(arguments: [
        "01", "+1", "1.", ".5", "1e", "- 1", "1 2", "0x10", "1true", "--1", "NaN", "Infinity", "-Infinity", "1e400",
    ])
    func malformedNumbersNeverYieldAnotherValue(_ text: String) {
        // Refused whole, or the parser's own reading of a token it accepts.
        if let values = values(#"{"key":"k","value":\#(text)}"#) { #expect(values == [text]) }
    }

    @Test(arguments: [#"{"key":"k","value":1"#, #"{"key":"k","value":"1}"#, #"{"key":"k" "value":1}"#])
    func malformedJsonIsRefused(_ fields: String) {
        #expect(decode([UInt8](Self.json(fields).utf8)) == .failed(.invalidJson))
    }

    @Test func aLongNumberIsOverTheValueCap() {
        let digits = "1." + String(repeating: "0", count: ParserConfig.defaultMaxValueChars)
        let result = decode([UInt8](Self.json(#"{"key":"k","value":\#(digits)}"#).utf8))
        #expect(result == .failed(.textTooLong(limit: .valueLength)))
    }
}
