import Foundation
import Testing
import X509

@testable import PassesCore

/// What one pass may keep after parse, at and over each cap. Port of passes-android `PassContentBoundsTest`.
@Suite("Pass content bounds")
struct PassContentBoundsTests {
    private static let name = ParserConfig.defaultMaxNameChars
    private static let value = ParserConfig.defaultMaxValueChars

    @Test func namesAtTheCapParse() throws {
        let name = String(repeating: "n", count: Self.name)
        let text = PassText(serial: name, organization: name, description: name, key: name, label: name)
        let pass = try parseOk(text.json)
        #expect(pass.serialNumber == name)
        #expect(pass.backFields.first?.label == name)
    }

    @Test func everyNameOverTheCapFailsThePass() {
        let long = String(repeating: "n", count: Self.name + 1)
        let shapes = [
            PassText(serial: long), PassText(organization: long), PassText(description: long),
            PassText(key: long), PassText(label: long), PassText(altText: long),
        ]
        for shape in shapes {
            #expect(parse(shape.json) == limit(.nameLength))
        }
    }

    @Test func capsCountUtf16UnitsAsAndroidCountsChars() throws {
        let atCap = String(repeating: "\u{1F3AB}", count: Self.name / 2)
        #expect(try parseOk(PassText(label: atCap).json).backFields.first?.label == atCap)
        #expect(parse(PassText(label: atCap + "n").json) == limit(.nameLength))
    }

    @Test(arguments: ["headerFields", "primaryFields", "secondaryFields", "auxiliaryFields"])
    func frontFieldsAreCappedLikeBackFields(row: String) {
        let long = String(repeating: "n", count: Self.name + 1)
        let json = PassText(label: long).json.replacingOccurrences(of: "backFields", with: row)
        #expect(parse(json) == limit(.nameLength))
    }

    @Test func aLocaleTagOverTheNameCapFailsThePass() {
        let atCap = String(repeating: "t", count: Self.name)
        guard case .success(let parsed) = parseWithStrings([(atCap, "\"k\" = \"v\";")]) else {
            Issue.record("a tag at the cap should parse")
            return
        }
        #expect(Array(parsed.pass.locales.keys) == [PassLocale(atCap)])
        #expect(parseWithStrings([(atCap + "t", "")]) == limit(.nameLength))
    }

    @Test func valuesAtTheCapParse() throws {
        let value = String(repeating: "v", count: Self.value)
        let pass = try parseOk(PassText(value: "\"\(value)\"", message: value).json)
        #expect(pass.backFields.first?.value == value)
        #expect(pass.barcode?.message == value)
    }

    @Test func aFieldValueOrBarcodeMessageOverTheCapFailsThePass() {
        let long = String(repeating: "v", count: Self.value + 1)
        #expect(parse(PassText(value: "\"\(long)\"").json) == limit(.valueLength))
        #expect(parse(PassText(message: long).json) == limit(.valueLength))
    }

    @Test func aNumericFieldValueIsCappedLikeAString() {
        let tight = ParserConfig(maxValueChars: 4)
        #expect(parse(PassText(value: "123456789").json, config: tight) == limit(.valueLength))
    }

    @Test func aStringsKeyOrValueOverTheCapFailsThePass() {
        let atCap = String(repeating: "x", count: Self.value)
        let long = atCap + "x"
        if case .success = parseWithStrings([("en", "\"\(atCap)\" = \"\(atCap)\";")]) {
        } else {
            Issue.record("a key and value at the cap should parse")
        }
        #expect(parseWithStrings([("en", "\"\(long)\" = \"v\";")]) == limit(.valueLength))
        #expect(parseWithStrings([("en", "\"k\" = \"\(long)\";")]) == limit(.valueLength))
    }

    @Test func stringsEntriesAtTheCapParseAndOneMoreFailsThePass() {
        let max = ParserConfig.defaultMaxStringsEntries
        guard case .success(let parsed) = parseWithStrings([("en", entries(max))]) else {
            Issue.record("entries at the cap should parse")
            return
        }
        #expect(parsed.pass.locales[PassLocale("en")]?.entries.count == max)
        #expect(parseWithStrings([("en", entries(max + 1))]) == limit(.stringsEntryCount))
    }

    @Test func stringsTextIsBudgetedAcrossEveryLocale() {
        let config = ParserConfig(maxStringsChars: 10)
        let over = [("de", "\"ab\" = \"cd\";"), ("en", "\"ef\" = \"gh\";"), ("fr", "\"ij\" = \"kl\";")]
        #expect(parseWithStrings(over, config: config) == limit(.stringsSize))
        let atBudget = [("de", "\"ab\" = \"cd\";"), ("en", "\"e\" = \"fghij\";")]
        guard case .success = parseWithStrings(atBudget, config: config) else {
            Issue.record("text at the budget should parse")
            return
        }
    }

    @Test func certificatesAtTheCapVerifyAndOneMoreFailsThePass() throws {
        let max = ParserConfig.defaultMaxCertificates
        guard case .success(let parsed) = try parseSigned(certificates: max) else {
            Issue.record("certificates at the cap should verify")
            return
        }
        #expect(parsed.signatureStatus == .selfSigned)
        #expect(try parseSigned(certificates: max + 1) == limit(.certificateCount))
        #expect(try parseSigned(certificates: 2, config: ParserConfig(maxCertificates: 1)) == limit(.certificateCount))
    }

    @Test(arguments: ["iso-8859-1", "ISO-8859-1", "latin1", "utf-8", "UTF8", "us-ascii", "ASCII", "UTF-16"])
    func allowlistedBarcodeEncodingsAreKeptAsDeclared(encoding: String) throws {
        #expect(try parseOk(PassText(encoding: encoding).json).barcode?.messageEncoding == encoding)
    }

    private static let otherEncodings = ["Shift_JIS", "GB18030", "windows-1252", "UTF-32", "", "utf-8 "]

    @Test(arguments: otherEncodings)
    func aNonAsciiBarcodeWithAnyOtherEncodingIsDropped(encoding: String) throws {
        #expect(try parseOk(PassText(message: "café", encoding: encoding).json).barcode == nil)
    }

    @Test(arguments: otherEncodings)
    func anAsciiBarcodeIsKeptWhateverItDeclares(encoding: String) throws {
        #expect(try parseOk(PassText(encoding: encoding).json).barcode?.messageEncoding == encoding)
    }

    @Test func anEncodingNameOverTheNameCapDropsTheBarcode() throws {
        let atCap = String(repeating: "e", count: Self.name)
        #expect(try parseOk(PassText(encoding: atCap).json).barcode != nil)
        #expect(try parseOk(PassText(encoding: atCap + "e").json).barcode == nil)
    }

    @Test func aDroppedBarcodeFallsBackToTheNextAllowedOne() throws {
        let json = barcodes([("PKBarcodeFormatQR", "née", "Shift_JIS"), ("PKBarcodeFormatQR", "second", "latin1")])
        #expect(try parseOk(json).barcode?.message == "second")
    }

    @Test func theFirstBarcodeThatCanBeDrawnWins() throws {
        let undrawable = ("PKBarcodeFormatCode128", "née", "iso-8859-1")
        let drawable = ("PKBarcodeFormatQR", "née", "utf-8")
        #expect(try parseOk(barcodes([undrawable, drawable])).barcode?.format == .qr)
        #expect(try parseOk(barcodes([undrawable], legacy: drawable)).barcode?.format == .qr)
    }

    @Test func aBarcodeDrawnBehindAnEciHeaderWinsOverALaterQr() throws {
        let json = barcodes([("PKBarcodeFormatAztec", "née", "utf-8"), ("PKBarcodeFormatQR", "née", "utf-8")])
        #expect(try parseOk(json).barcode?.format == .aztec)
    }

    @Test func withNoneDrawableTheFirstAllowedBarcodeIsKept() throws {
        let json = barcodes(
            [("PKBarcodeFormatQR", "née", "Shift_JIS"), ("PKBarcodeFormatCode128", "née", "latin1")],
            legacy: ("PKBarcodeFormatAztec", "née", "utf-16"))
        #expect(try parseOk(json).barcode?.format == .code128)
    }

    private func barcodes(_ list: [(String, String, String)], legacy: (String, String, String)? = nil) -> String {
        let entry = { (node: (String, String, String)) in
            #"{"format":"\#(node.0)","message":"\#(node.1)","messageEncoding":"\#(node.2)"}"#
        }
        let scalar = legacy.map { ",\"barcode\":\(entry($0))" } ?? ""
        return """
            {"formatVersion":1,"serialNumber":"S","organizationName":"O","description":"D","generic":{},
             "barcodes":[\(list.map(entry).joined(separator: ","))]\(scalar)}
            """
    }

    @Test func barcodeMessageEncodingNamesOnlyTheAllowlist() {
        #expect(BarcodeMessageEncoding.of("ISO-8859-1") == .iso88591)
        #expect(BarcodeMessageEncoding.of("Latin1") == .iso88591)
        #expect(BarcodeMessageEncoding.of("utf-8") == .utf8)
        #expect(BarcodeMessageEncoding.of("US-ASCII") == .usAscii)
        #expect(BarcodeMessageEncoding.of("utf-16") == .utf16)
        #expect(BarcodeMessageEncoding.of("Shift_JIS") == nil)
    }

    // MARK: - Helpers

    private func parse(_ json: String, config: ParserConfig = ParserConfig()) -> ParseResult {
        parsePass([ZipBuilder.File(passJsonFileName, json)], config: config)
    }

    private func parseOk(_ json: String) throws -> Pass {
        guard case .success(let parsed) = parse(json) else {
            throw ParseFailed(result: parse(json))
        }
        return parsed.pass
    }

    private func parseSigned(certificates: Int, config: ParserConfig = ParserConfig()) throws -> ParseResult {
        let signer = try SignatureTestSupport.makeRoot(commonName: "Signer")
        let extra = try (1..<certificates).map {
            try SignatureTestSupport.makeRoot(commonName: "Extra\($0)").certificate
        }
        let archive = try PkpassFixtures.signedArchive(
            payload: [ZipBuilder.File(passJsonFileName, PkpassFixtures.passJson())],
            signer: signer, intermediates: extra
        ).archive
        return PassParserFactory.create(config: config).parse(source: .bytes(Data(archive)))
    }

    private func entries(_ count: Int) -> String {
        (0..<count).map { "\"k\($0)\" = \"v\";" }.joined(separator: "\n")
    }
}

/// The strings of a one-field, one-barcode pass; `value` is a JSON literal.
struct PassText {
    var serial = "S-1"
    var organization = "Org"
    var description = "Desc"
    var key = "k"
    var label = "Label"
    var value = "\"v\""
    var message = "M"
    var encoding = "iso-8859-1"
    var altText = "Alt"
    var alignment = "PKTextAlignmentCenter"
    var format = "PKBarcodeFormatQR"
    var extra = ""

    var json: String {
        """
        {"formatVersion":1,"serialNumber":"\(serial)","organizationName":"\(organization)",
         "description":"\(description)",
         "barcode":{"format":"\(format)","message":"\(message)","messageEncoding":"\(encoding)",
                    "altText":"\(altText)"},
         "generic":{"backFields":[{"key":"\(key)","label":"\(label)","value":\(value),
                                   "textAlignment":"\(alignment)"}]}\(extra)}
        """
    }
}

struct ParseFailed: Error {
    let result: ParseResult
}

func passArchive(_ payload: [ZipBuilder.File]) -> Data {
    Data(PkpassFixtures.unsignedArchive(payload: payload))
}

func stringsArchive(_ strings: [(String, String)]) -> Data {
    passArchive(
        [ZipBuilder.File(passJsonFileName, PkpassFixtures.passJson())]
            + strings.map { ZipBuilder.File("\($0.0).lproj/pass.strings", $0.1) })
}

func parsePass(_ payload: [ZipBuilder.File], config: ParserConfig = ParserConfig()) -> ParseResult {
    PassParserFactory.create(config: config).parse(source: .bytes(passArchive(payload)))
}

func parseWithStrings(_ strings: [(String, String)], config: ParserConfig = ParserConfig()) -> ParseResult {
    PassParserFactory.create(config: config).parse(source: .bytes(stringsArchive(strings)))
}

func limit(_ limit: ResourceLimit) -> ParseResult {
    .malformed(reason: .resourceLimitExceeded(limit: limit))
}
