import Foundation
import Testing

@testable import PassesCore

/// How `pass.json`, `manifest.json` and `.strings` are read in each encoding, and that the JSON
/// limits hold over the decoded text whatever the encoding.
enum TestEncoding: CaseIterable {
    case utf8, utf8Bom, utf16LE, utf16LEBom, utf16BE, utf16BEBom, utf32LEBom, utf32BEBom

    func encode(_ text: String) -> [UInt8] {
        switch self {
        case .utf8: return Array(text.utf8)
        case .utf8Bom: return [0xEF, 0xBB, 0xBF] + Array(text.utf8)
        case .utf16LE: return TestEncoding.utf16(text, bigEndian: false)
        case .utf16LEBom: return [0xFF, 0xFE] + TestEncoding.utf16(text, bigEndian: false)
        case .utf16BE: return TestEncoding.utf16(text, bigEndian: true)
        case .utf16BEBom: return [0xFE, 0xFF] + TestEncoding.utf16(text, bigEndian: true)
        case .utf32LEBom: return [0xFF, 0xFE, 0, 0] + TestEncoding.utf32(text, bigEndian: false)
        case .utf32BEBom: return [0, 0, 0xFE, 0xFF] + TestEncoding.utf32(text, bigEndian: true)
        }
    }

    static func utf16(_ text: String, bigEndian: Bool) -> [UInt8] {
        text.utf16.flatMap { bigEndian ? [UInt8($0 >> 8), UInt8($0 & 0xFF)] : [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    }

    static func utf32(_ text: String, bigEndian: Bool) -> [UInt8] {
        text.unicodeScalars.flatMap { scalar -> [UInt8] in
            let v = scalar.value
            let be = [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
            return bigEndian ? be : be.reversed()
        }
    }
}

@Suite("Text encodings")
struct TextEncodingTests {

    private let depthCap = ParserConfig.defaultMaxJsonDepth
    // In UTF-16 these hold the byte of a quote, a brace and a backslash.
    private let lookalikes = ["\u{2200}", "\u{7B22}", "\u{225C}"]

    private func passText(_ extra: String = "", description: String = "d") -> String {
        """
        {"formatVersion":1,"serialNumber":"s","description":"\(description)","organizationName":"o",\
        "generic":{}\(extra)}
        """
    }

    private func decode(
        _ bytes: [UInt8],
        config: ParserConfig = ParserConfig()
    ) -> PassJsonDecodeResult {
        decodePassJson([(name: passJsonFileName, bytes: bytes)], config: config)
    }

    // MARK: pass.json

    @Test(arguments: TestEncoding.allCases)
    func ordinaryPassParsesToTheSamePass(_ encoding: TestEncoding) {
        let text = passText(description: "caf\u{E9} \u{1F3AB} \u{2200}")
        let expected = decode(Array(text.utf8))
        guard case .ok(let pass) = expected else {
            Issue.record("UTF-8 baseline failed: \(expected)")
            return
        }
        #expect(pass.description == "caf\u{E9} \u{1F3AB} \u{2200}")
        #expect(decode(encoding.encode(text)) == expected)
    }

    @Test(arguments: TestEncoding.allCases, [0, 1, 2])
    func depthCapHoldsInEveryEncoding(_ encoding: TestEncoding, _ lookalike: Int) {
        let deep = String(repeating: "[", count: depthCap + 1) + String(repeating: "]", count: depthCap + 1)
        let text = passText(",\"s\":\"\(lookalikes[lookalike])\",\"deep\":\(deep)")
        #expect(decode(Array(text.utf8)) == .failed(.jsonDepthExceeded))
        #expect(decode(encoding.encode(text)) == .failed(.jsonDepthExceeded))
    }

    @Test(arguments: TestEncoding.allCases)
    func deepNestingWithNoLookalikeIsRefused(_ encoding: TestEncoding) {
        let deep = String(repeating: "{\"a\":", count: 300) + "1" + String(repeating: "}", count: 300)
        #expect(decode(encoding.encode(passText(",\"deep\":\(deep)"))) == .failed(.jsonDepthExceeded))
    }

    @Test(arguments: TestEncoding.allCases, [0, 1, 2])
    func stringCapHoldsInEveryEncoding(_ encoding: TestEncoding, _ lookalike: Int) {
        let config = ParserConfig(maxJsonStringBytes: 100)
        // 40 characters of 3 UTF-8 bytes each: 120 bytes in UTF-8, over the cap; 80 in UTF-16, under it.
        let long = String(repeating: lookalikes[lookalike], count: 40)
        let text = passText(",\"s\":\"\(long)\"")
        #expect(decode(Array(text.utf8), config: config) == .failed(.jsonStringTooLong))
        #expect(decode(encoding.encode(text), config: config) == .failed(.jsonStringTooLong))
    }

    @Test(arguments: [TestEncoding.utf16LEBom, .utf16BE, .utf32BEBom])
    func longStringIsRefusedByTheDefaultCap(_ encoding: TestEncoding) {
        let text = passText(",\"s\":\"\(String(repeating: "\u{2200}", count: 400_000))\"")
        #expect(decode(encoding.encode(text)) == .failed(.jsonStringTooLong))
    }

    @Test func stringCapCountsUtf8BytesNotEncodedBytes() {
        let config = ParserConfig(maxJsonStringBytes: 24)
        // Twenty ASCII letters are 40 bytes in UTF-16 but 20 in UTF-8.
        let ascii = passText(",\"s\":\"\(String(repeating: "x", count: 20))\"")
        guard case .ok = decode(TestEncoding.utf16LEBom.encode(ascii), config: config) else {
            Issue.record("expected ok")
            return
        }
    }

    @Test func malformedBytesInAValueFailTheFileInEveryEncoding() {
        let text = passText()
        let split = text.range(of: "\"description\":\"")!.upperBound
        let head = String(text[..<split])
        let tail = String(text[split...])
        func spliced(_ mark: [UInt8], _ enc: (String) -> [UInt8], _ bad: [UInt8]) -> [UInt8] {
            mark + enc(head) + bad + enc(tail)
        }
        let u8 = { (t: String) in Array(t.utf8) }
        let u16le = { (t: String) in TestEncoding.utf16(t, bigEndian: false) }
        let u16be = { (t: String) in TestEncoding.utf16(t, bigEndian: true) }
        let u32le = { (t: String) in TestEncoding.utf32(t, bigEndian: false) }
        let u32be = { (t: String) in TestEncoding.utf32(t, bigEndian: true) }
        let cases: [(String, [UInt8])] = [
            ("utf8 bad", spliced([], u8, [0xC3, 0x28])),
            ("utf8 overlong", spliced([], u8, [0xC0, 0xAF])),
            ("utf8 surrogate", spliced([], u8, [0xED, 0xA0, 0x80])),
            ("utf16 lone high", spliced([0xFF, 0xFE], u16le, [0x00, 0xD8])),
            ("utf16 lone low", spliced([0xFE, 0xFF], u16be, [0xDC, 0x00])),
            ("utf16 odd", spliced([0xFF, 0xFE], u16le, [0x20])),
            ("utf32 surrogate", spliced([0xFF, 0xFE, 0, 0], u32le, [0x00, 0xD8, 0x00, 0x00])),
            ("utf32 too big", spliced([0, 0, 0xFE, 0xFF], u32be, [0x00, 0x11, 0x00, 0x00])),
            ("utf32 truncated", spliced([0xFF, 0xFE, 0, 0], u32le, [0x20, 0x00])),
        ]
        for (name, bytes) in cases {
            #expect(decode(bytes) == .failed(.invalidJson), Comment(rawValue: name))
        }
    }

    @Test(arguments: [TestEncoding.utf8Bom, .utf16LEBom, .utf16BEBom, .utf32LEBom, .utf32BEBom])
    func aDoubledMarkIsRefused(_ encoding: TestEncoding) {
        let mark = "\u{FEFF}"
        #expect(decode(encoding.encode(mark + passText())) == .failed(.invalidJson))
        let manifest = encoding.encode(mark + manifestText([("pass.json", String(repeating: "0", count: 40))]))
        let result = verifyManifest([(name: manifestFileName, bytes: manifest)])
        #expect(result == .failed(.invalidJson))
        #expect(
            parseStrings(encoding.encode(mark + "\"k\" = \"v\";"), config: ParserConfig()) == .failed(.badStructure))
    }

    @Test func utf32WithoutAMarkIsRefused() {
        let text = passText()
        for bigEndian in [false, true] {
            #expect(decode(TestEncoding.utf32(text, bigEndian: bigEndian)) == .failed(.invalidJson))
        }
    }

    @Test func aMarkThatDoesNotMatchTheContentIsRefused() {
        let text = passText()
        let utf8 = Array(text.utf8)
        let mismatches: [(String, [UInt8])] = [
            ("utf16LE mark, utf8 body", [0xFF, 0xFE] + utf8),
            ("utf16BE mark, utf8 body", [0xFE, 0xFF] + utf8),
            ("utf32LE mark, utf8 body", [0xFF, 0xFE, 0, 0] + utf8),
            ("utf8 mark, utf16 body", [0xEF, 0xBB, 0xBF] + TestEncoding.utf16(text, bigEndian: false)),
            ("utf16BE mark, utf16LE body", [0xFE, 0xFF] + TestEncoding.utf16(text, bigEndian: false)),
            ("utf16LE mark, utf16BE body", [0xFF, 0xFE] + TestEncoding.utf16(text, bigEndian: true)),
            ("utf32 mark, utf16 body", [0, 0, 0xFE, 0xFF] + TestEncoding.utf16(text, bigEndian: true)),
            ("utf16 mark, utf32 body", [0xFF, 0xFE] + TestEncoding.utf32(text, bigEndian: false)),
        ]
        for (name, bytes) in mismatches {
            #expect(decode(bytes) == .failed(.invalidJson), Comment(rawValue: name))
        }
    }

    @Test func aMarkOnlyFileIsInvalidJson() {
        for encoding in TestEncoding.allCases where encoding != .utf8 && encoding != .utf16LE && encoding != .utf16BE {
            #expect(decode(encoding.encode("")) == .failed(.invalidJson))
        }
    }

    // MARK: manifest.json

    private func manifestText(_ pairs: [(String, String)]) -> String {
        "{" + pairs.map { "\"\($0.0)\":\"\($0.1)\"" }.joined(separator: ",") + "}"
    }

    @Test(arguments: TestEncoding.allCases)
    func manifestVerifiesInEveryEncodingAndKeepsItsBytes(_ encoding: TestEncoding) {
        let pass = (name: "pass.json", bytes: Array(passText().utf8))
        let manifestBytes = encoding.encode(manifestText([("pass.json", PkpassFixtures.sha1Hex(pass.bytes))]))
        let result = verifyManifest([pass, (name: manifestFileName, bytes: manifestBytes)])
        #expect(result == .ok(manifestBytes: manifestBytes))
    }

    @Test(arguments: TestEncoding.allCases)
    func manifestFailuresNameTheFirstKeyInSourceOrder(_ encoding: TestEncoding) {
        let entries = ["z.json", "a.json", "m.json"].map { (name: $0, bytes: [UInt8]($0.utf8)) }
        let wrong = String(repeating: "0", count: 40)
        let manifest = encoding.encode(manifestText(entries.map { ($0.name, wrong) }))
        let result = verifyManifest(entries + [(name: manifestFileName, bytes: manifest)])
        #expect(result == .failed(.hashMismatch(entryName: "z.json")))
    }

    @Test(arguments: TestEncoding.allCases)
    func aMarkTheDeclaredHashDoesNotCoverIsTampering(_ encoding: TestEncoding) {
        let plain = Array(passText().utf8)
        let manifest = manifestText([("pass.json", PkpassFixtures.sha1Hex(plain))])
        let shipped: [UInt8] = [0xEF, 0xBB, 0xBF] + plain
        let result = verifyManifest([
            (name: "pass.json", bytes: shipped), (name: manifestFileName, bytes: encoding.encode(manifest)),
        ])
        #expect(result == .failed(.hashMismatch(entryName: "pass.json")))
    }

    @Test func undecodableManifestIsInvalidJson() {
        let bad: [[UInt8]] = [
            Array("{}".utf8) + [0xC3, 0x28],
            [0xFF, 0xFE, 0x7B],
            [0, 0, 0xFE, 0xFF, 0, 0, 0xD8, 0],
            TestEncoding.utf32("{}", bigEndian: true),
        ]
        for bytes in bad {
            #expect(verifyManifest([(name: manifestFileName, bytes: bytes)]) == .failed(.invalidJson))
        }
    }

    // MARK: through the parser

    private func archive(manifestIn: TestEncoding, passIn: TestEncoding, passText: String) -> [UInt8] {
        let pass = passIn.encode(passText)
        let manifest = manifestIn.encode(manifestText([("pass.json", PkpassFixtures.sha1Hex(pass))]))
        return ZipBuilder.build([
            ZipBuilder.File(passJsonFileName, pass), ZipBuilder.File(manifestFileName, manifest),
        ])
    }

    @Test(arguments: TestEncoding.allCases)
    func parserReadsAWholePassInEachEncoding(_ encoding: TestEncoding) {
        let text = passText(description: "caf\u{E9}")
        let parser = PassParserFactory.create()
        guard
            case .success(let base) = parser.parse(
                source: .bytes(Data(archive(manifestIn: .utf8, passIn: .utf8, passText: text)))),
            case .success(let parsed) = parser.parse(
                source: .bytes(Data(archive(manifestIn: encoding, passIn: encoding, passText: text))))
        else {
            Issue.record("expected success")
            return
        }
        #expect(parsed.pass == base.pass)
    }

    @Test(arguments: TestEncoding.allCases)
    func parserRefusesADeepPassInEachEncoding(_ encoding: TestEncoding) {
        let deep = String(repeating: "[", count: 300) + String(repeating: "]", count: 300)
        let bytes = archive(manifestIn: encoding, passIn: encoding, passText: passText(",\"deep\":\(deep)"))
        let result = PassParserFactory.create().parse(source: .bytes(Data(bytes)))
        #expect(result == .malformed(reason: .resourceLimitExceeded(limit: .jsonDepth)))
    }

    // MARK: .strings

    private func strings(_ result: StringsResult) -> [String: String]? {
        if case .ok(let value) = result { return value.entries }
        return nil
    }

    @Test(arguments: TestEncoding.allCases)
    func stringsReadInEveryEncoding(_ encoding: TestEncoding) {
        let bytes = encoding.encode("\"k\" = \"caf\\U00E9 \u{1F3AB}\";")
        #expect(strings(parseStrings(bytes, config: ParserConfig())) == ["k": "caf\u{E9} \u{1F3AB}"])
    }

    @Test func stringsMarkOnlyIsEmpty() {
        #expect(strings(parseStrings([0xEF, 0xBB, 0xBF], config: ParserConfig())) == [:])
        #expect(strings(parseStrings([0, 0, 0xFE, 0xFF], config: ParserConfig())) == [:])
    }

    @Test func stringsUtf8WithAStrayNulStaysUtf8() {
        // Twelve bytes with one NUL at an odd index: too few NULs to read as UTF-16.
        let bytes: [UInt8] = Array("\"a\" = \"bc".utf8) + [0x00] + Array("\";".utf8)
        #expect(strings(parseStrings(bytes, config: ParserConfig())) == ["a": "bc\u{0}"])
    }

    @Test func stringsLoneSurrogatesAreRefused() {
        let utf32: [UInt8] = [0, 0, 0xFE, 0xFF, 0, 0, 0xD8, 0x00]
        #expect(parseStrings(utf32, config: ParserConfig()) == .failed(.invalidEncoding))
        let utf16: [UInt8] = [0xFF, 0xFE, 0x00, 0xD8]
        #expect(parseStrings(utf16, config: ParserConfig()) == .failed(.invalidEncoding))
    }
}

@Suite("Top-level key order")
struct TopLevelKeyOrderTests {
    private func keys(_ json: String) -> [String] { topLevelJsonKeys(Array(json.utf8)) }

    @Test func sourceOrderWithNestedAndDuplicateKeys() {
        #expect(keys(#"{"b":{"x":1,"a":2},"a":[{"c":1},"q"],"d":"b","b":3}"#) == ["b", "a", "d"])
    }

    @Test func escapedKeysAreDecodedInPlace() {
        #expect(keys(#"{"z":1,"\u0061b":2,"q\"\\\/\n":3,"\ud83c\udfab":4}"#) == ["z", "ab", "q\"\\/\n", "\u{1F3AB}"])
        #expect(keys(#"{"\u007a":1,"z":2}"#) == ["z"])
    }

    @Test func keyTextInsideAValueIsNotAKey() {
        #expect(keys(#"{"a":"\"z\"","y":"\",\"z\":1","z":1}"#) == ["a", "y", "z"])
        #expect(keys(#"{"a":["b","c"],"d":{"e":"f"}}"#) == ["a", "d"])
    }

    @Test func manifestNamesTheFirstFailureInSourceOrder() {
        let wrong = String(repeating: "0", count: 40)
        let entries: [(name: String, bytes: [UInt8])] = [
            (name: "z.json", bytes: [1]), (name: "a.json", bytes: [2]),
        ]
        let json = "{\"\\u007a.json\":\"\(wrong)\",\"a.json\":\"\(wrong)\"}"
        let result = verifyManifest(entries + [(name: manifestFileName, bytes: Array(json.utf8))])
        #expect(result == .failed(.hashMismatch(entryName: "z.json")))
        let inValue = "{\"m.json\":\"\(wrong)\",\"a.json\":\"\\\"m.json\\\"\"}"
        let second = [(name: "m.json", bytes: [UInt8]([1])), (name: "a.json", bytes: [UInt8]([2]))]
        let again = verifyManifest(second + [(name: manifestFileName, bytes: Array(inValue.utf8))])
        #expect(again == .failed(.hashMismatch(entryName: "m.json")))
    }

    private static let keyCount = 5_000

    // Plain, escaped and long-shared-prefix keys; `wire` is the JSON spelling, `decoded` what the scan returns.
    private static let wire: [String] = (0..<keyCount).map { i in
        switch i % 3 {
        case 0: return "k\(i)"
        case 1: return "e\\u0041\(i)"
        default: return String(repeating: "p", count: 100) + "\(i)"
        }
    }
    private static let decoded = wire.map { $0.replacingOccurrences(of: "\\u0041", with: "A") }

    private static func object(_ value: String, tail: String = "") -> String {
        wire.map { "\"\($0)\":\(value)" }.joined(separator: ",") + tail
    }

    @Test func manyKeysKeepTheirOrder() {
        let scanned = topLevelJsonKeys(Array(("{" + Self.object("1") + "}").utf8))
        #expect(scanned == Self.decoded)
    }

    @Test func manyKeyManifestNamesTheFirstKey() {
        let wrong = String(repeating: "0", count: 40)
        let json = "{" + Self.object("\"\(wrong)\"") + "}"
        let files = Self.decoded.map { (name: $0, bytes: [UInt8]()) }
        let result = verifyManifest(files + [(name: manifestFileName, bytes: Array(json.utf8))])
        #expect(result == .failed(.hashMismatch(entryName: "k0")))
    }

    @Test func manyKeyPassJsonNamesTheUnknownStyle() {
        let json =
            #"{"formatVersion":1,"serialNumber":"s","description":"d","organizationName":"o","#
            + Self.object("1", tail: #","zzStyle":{}}"#)
        let config = ParserConfig(maxJsonKeys: Self.keyCount * 2)
        let result = decodePassJson([(name: passJsonFileName, bytes: Array(json.utf8))], config: config)
        #expect(result == .failed(.unknownPassStyle(raw: "zzStyle")))
    }
}

@Suite("Manifest caps")
struct ManifestCapTests {
    private let wrong = String(repeating: "0", count: 40)

    private func manifest(_ pairs: [(String, String)]) -> (name: String, bytes: [UInt8]) {
        let json = "{" + pairs.map { "\"\($0.0)\":\"\($0.1)\"" }.joined(separator: ",") + "}"
        return (name: manifestFileName, bytes: Array(json.utf8))
    }

    private func file(_ name: String) -> (name: String, bytes: [UInt8]) { (name: name, bytes: Array(name.utf8)) }

    private func declaring(_ files: [(name: String, bytes: [UInt8])]) -> (name: String, bytes: [UInt8]) {
        manifest(files.map { ($0.name, PkpassFixtures.sha1Hex($0.bytes)) })
    }

    @Test func aKeyOfCombiningMarksIsRefused() {
        let key = "a" + String(repeating: "\u{0301}\u{0316}", count: 16_384)
        let result = verifyManifest([manifest([(key, wrong)])])
        #expect(result == .failed(.invalidJson))
    }

    @Test func aNameOfExactlyTheCapIsAcceptedAndOneMoreIsRefused() {
        let atCap = file(String(repeating: "n", count: 1_024))
        #expect(verifyManifest([atCap, declaring([atCap])]) == .ok(manifestBytes: declaring([atCap]).bytes))
        let over = file(String(repeating: "n", count: 1_025))
        #expect(verifyManifest([over, declaring([over])]) == .failed(.invalidJson))
    }

    @Test func aManifestWithTheFullEntryCountVerifies() {
        let files = (0..<255).map { file("f\($0).json") }
        let declared = declaring(files)
        #expect(verifyManifest(files + [declared]) == .ok(manifestBytes: declared.bytes))
    }

    @Test func oneKeyMoreThanTheArchiveHasEntriesIsRefused() {
        let files = [file("a.json"), file("b.json")]
        let keys = files.map { ($0.name, PkpassFixtures.sha1Hex($0.bytes)) }
        let exact = manifest(keys + [("signature", wrong)])
        #expect(verifyManifest(files + [exact]) == .failed(.selfReferentialEntry))
        let over = manifest(keys + [("signature", wrong), ("c.json", wrong)])
        #expect(verifyManifest(files + [over]) == .failed(.invalidShape))
    }

    @Test func aKeyStartingWithAByteOrderMarkKeepsItsPlace() {
        let entries = [file("z.json"), file("a.json")]
        let result = verifyManifest(entries + [manifest([("\u{FEFF}z.json", wrong), ("a.json", wrong)])])
        #expect(result == .failed(.hashMismatch(entryName: "z.json")))
        #expect(topLevelJsonKeys(Array("{\"\u{FEFF}k\":1}".utf8)) == ["k"])
    }
}

/// Zero bytes, 4 MiB in all, counting what is read.
final class CountingInputStream: InputStream {
    private static let total = 4 * 1024 * 1024
    private(set) var bytesRead = 0
    private var status = Stream.Status.notOpen

    override var streamStatus: Stream.Status { status }
    override var hasBytesAvailable: Bool { bytesRead < Self.total }
    override func open() { status = .open }
    override func close() { status = .closed }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        let count = min(len, Self.total - bytesRead)
        buffer.update(repeating: 0, count: count)
        bytesRead += count
        return count
    }
}

@Suite("Stream source limit")
struct StreamSourceLimitTests {
    private let cap: Int64 = 64 * 1024

    @Test func streamStopsNearTheCap() {
        let stream = CountingInputStream()
        let parser = PassParserFactory.create(config: ParserConfig(maxArchiveBytes: cap))
        let result = parser.parse(source: .stream(stream, sizeHintBytes: nil))
        #expect(result == .malformed(reason: .resourceLimitExceeded(limit: .archiveSize)))
        #expect(stream.bytesRead > Int(cap))
        #expect(stream.bytesRead <= Int(cap) + 16 * 1024)
    }

    @Test func anUnderReportedHintIsNotTrusted() {
        let stream = CountingInputStream()
        let parser = PassParserFactory.create(config: ParserConfig(maxArchiveBytes: cap))
        let result = parser.parse(source: .stream(stream, sizeHintBytes: 10))
        #expect(result == .malformed(reason: .resourceLimitExceeded(limit: .archiveSize)))
        #expect(stream.bytesRead <= Int(cap) + 16 * 1024)
    }

    @Test func anOverCapHintIsRefusedBeforeAnyRead() {
        let stream = CountingInputStream()
        let parser = PassParserFactory.create(config: ParserConfig(maxArchiveBytes: cap))
        let result = parser.parse(source: .stream(stream, sizeHintBytes: cap + 1))
        #expect(result == .malformed(reason: .resourceLimitExceeded(limit: .archiveSize)))
        #expect(stream.bytesRead == 0)
    }

    @Test func aStreamExactlyAtTheCapIsNotRefusedForSize() {
        let stream = InputStream(data: Data(count: Int(cap)))
        let parser = PassParserFactory.create(config: ParserConfig(maxArchiveBytes: cap))
        let result = parser.parse(source: .stream(stream, sizeHintBytes: nil))
        #expect(result == .malformed(reason: .notAZipArchive))
    }
}
