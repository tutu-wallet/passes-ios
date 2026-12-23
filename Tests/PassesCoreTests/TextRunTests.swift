import Foundation
import Testing

@testable import PassesCore

/// Long runs of attaching characters are shortened; text within the limit comes back byte for byte.
@Suite("Text runs")
struct TextRunTests {
    private static let run = TextBounds.maxAttachedRun
    private static let flags = TextBounds.maxFlagRun

    private func shortened(_ text: String) -> [UInt8] { Array(TextBounds.shorteningRuns(text).utf8) }

    private static let units: [[UInt32]] = [
        [0x0301], [0x0903], [0x11241], [0x20E2], [0x200D, 0x0301], [0xFE0F], [0x0E33],
    ]

    @Test(arguments: units)
    func anAttachedRunIsExactAtTheLimit(codePoints: [UInt32]) throws {
        let scalars = try codePoints.map { try #require(Unicode.Scalar($0)) }
        var unit = String.UnicodeScalarView()
        unit.append(contentsOf: scalars)
        let atLimit = "a" + String(repeating: String(unit), count: Self.run / scalars.count) + "b"
        #expect(shortened(atLimit) == Array(atLimit.utf8))
        let over = String(String.UnicodeScalarView(repeating: scalars[0], count: Self.run + 1))
        #expect(TextBounds.shorteningRuns("a" + over + "b").unicodeScalars.count <= Self.run + 2)
        #expect(TextBounds.shorteningRuns("a" + over + "b").hasSuffix("b"))
    }

    @Test func aRowOfPrependingSignsIsExactAtTheLimit() {
        let atLimit = String(repeating: "\u{070F}", count: Self.run + 1)
        #expect(shortened(atLimit + "x") == Array((atLimit + "x").utf8))
        #expect(shortened(atLimit + "\u{070F}x") == Array((atLimit + "x").utf8))
    }

    @Test func aFlagRowIsExactAtTheLimit() {
        let atLimit = String(repeating: "\u{1F1E6}", count: Self.flags)
        #expect(shortened(atLimit) == Array(atLimit.utf8))
        #expect(shortened(atLimit + "\u{1F1E6}x") == Array((atLimit + "x").utf8))
    }

    @Test(arguments: [
        // Korean in conjoining jamo, a row of flags, emoji sequences.
        String(repeating: "\u{1112}\u{1161}\u{11AB}\u{1100}\u{1173}\u{11AF}", count: 40),
        String(repeating: "\u{1F1F8}\u{1F1EA}", count: 48),
        String(repeating: "\u{1F469}\u{1F3FD}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466} ", count: 20),
        "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F} 1\u{FE0F}\u{20E3}",
        // Hebrew with cantillation, Tibetan, Devanagari, Tamil and Thai.
        "בְּרֵאשִׁ֖ית בָּרָ֣א אֱלֹהִ֑ים אֵ֥ת הַשָּׁמַ֖יִם וְאֵ֥ת הָאָֽרֶץ׃",
        "བསྒྲུབས་ རྒྱུད་ ཧཱུྃ་",
        "क्षत्रिय स्त्री श्रीमान् हिन्दी",
        "தமிழ்நாடு ஸ்ரீ",
        "น้ำใจ กำลัง",
    ])
    func realTextIsUnchanged(text: String) {
        #expect(shortened(text) == Array(text.utf8))
    }

    @Test func aJoinedChainLeavesNoLongCharacter() {
        let link = "\u{1F469}" + String(repeating: "\u{0301}", count: Self.run - 1) + "\u{200D}\u{0301}"
        let chain = TextBounds.shorteningRuns(String(repeating: link, count: 100))
        #expect(chain.allSatisfy { $0.unicodeScalars.count <= Self.run + 1 })
    }

    @Test func everyScalarTheLibraryAttachesCounts() {
        var missed: [String] = []
        for value in UInt32(0x20)...0x10FFFF {
            guard let scalar = Unicode.Scalar(value) else { continue }
            var pair = String.UnicodeScalarView("a".unicodeScalars)
            pair.append(scalar)
            if String(pair).count == 1, !TextBounds.attaches(scalar, after: "a") {
                missed.append(String(value, radix: 16))
            }
        }
        #expect(missed.isEmpty, "\(missed)")
        // And each that joins a copy of itself, the regional indicators having their own limit.
        let selfJoining = (UInt32(0x20)...0x10FFFF).compactMap(Unicode.Scalar.init).filter { scalar in
            var pair = String.UnicodeScalarView()
            pair.append(scalar)
            pair.append(scalar)
            return String(pair).count == 1 && !(0x1F1E6...0x1F1FF).contains(scalar.value)
        }
        #expect(selfJoining.filter { !TextBounds.attaches($0, after: $0) }.map { String($0.value, radix: 16) } == [])
        #expect(TextBounds.attaches("\u{1161}", after: "\u{1100}"))
        #expect(TextBounds.attaches("\u{11A8}", after: "\u{1161}"))
        #expect(TextBounds.attaches("\u{1100}", after: "\u{1100}"))
        #expect(!TextBounds.attaches("\u{1100}", after: "\u{11AB}"))
    }

    @Test func everyDrawableStringOfAPassIsShortenedAtParse() throws {
        let long = "a" + String(repeating: "\u{0903}", count: 40)
        let cut = "a" + String(repeating: "\u{0903}", count: Self.run)
        let text = PassText(
            description: long, label: long, value: "\"\(long)\"",
            message: long, encoding: "utf-8", altText: long)
        let strings = ZipBuilder.File("en.lproj/pass.strings", "\"k\" = \"\(long)\";")
        let result = parsePass([ZipBuilder.File(passJsonFileName, text.json), strings])
        guard case .success(let parsed) = result else {
            throw ParseFailed(result: result)
        }
        let pass = parsed.pass
        let field = try #require(pass.backFields.first)
        for drawn in [
            pass.description, field.label, field.value,
            pass.barcode?.altText, pass.locales[PassLocale("en")]?.entries["k"],
        ] {
            #expect(drawn.map { Array($0.utf8) } == Array(cut.utf8))
        }
        #expect(pass.barcode.map { Array($0.message.utf8) } == Array(long.utf8))
    }
}

/// Limits on how much one pass may hold.
@Suite("Pass quantity limits")
struct PassQuantityLimitTests {
    private func fields(_ counts: [Int]) -> [UInt8] {
        let names = ["headerFields", "primaryFields", "secondaryFields", "auxiliaryFields", "backFields"]
        let lists = zip(names, counts).map { name, count in
            "\"\(name)\":[" + (0..<count).map { "{\"key\":\"\($0)\",\"value\":1}" }.joined(separator: ",") + "]"
        }
        return [UInt8](
            ("{\"formatVersion\":1,\"serialNumber\":\"S\",\"organizationName\":\"O\",\"description\":\"D\","
                + "\"generic\":{\(lists.joined(separator: ","))}}").utf8)
    }

    @Test func fieldsAreCountedAcrossEveryList() {
        let atCap = parsePass([ZipBuilder.File(passJsonFileName, fields([1, 1, 1, 1, 252]))])
        guard case .success = atCap else {
            Issue.record("256 fields should parse, got \(atCap)")
            return
        }
        let over = parsePass([ZipBuilder.File(passJsonFileName, fields([1, 1, 1, 1, 253]))])
        #expect(over == limit(.fieldCount))
    }

    @Test func directoryEntriesCountTowardsTheEntryLimit() {
        let json = ZipBuilder.File(passJsonFileName, PkpassFixtures.passJson())
        let dirs = (0..<3).map { ZipBuilder.File("d\($0)/", "") }
        let manifest = ZipBuilder.File(manifestFileName, PkpassFixtures.manifest(for: [json]))
        let archive = Data(ZipBuilder.build([json] + dirs + [manifest]))
        let parse = { (maxEntries: Int) in
            PassParserFactory.create(config: ParserConfig(maxEntries: maxEntries)).parse(source: .bytes(archive))
        }
        guard case .success = parse(5) else {
            Issue.record("five entries should parse")
            return
        }
        #expect(parse(4) == limit(.entryCount))
    }

    @Test func repeatedStringsKeysCountAsTheyAreRead() {
        let repeated = { (count: Int) in String(repeating: "\"k\" = \"v\";", count: count) }
        let entries = ParserConfig(maxStringsEntries: 3)
        guard case .success = parseWithStrings([("en", repeated(3))], config: entries) else {
            Issue.record("three entries should parse")
            return
        }
        #expect(parseWithStrings([("en", repeated(4))], config: entries) == limit(.stringsEntryCount))
        let units = ParserConfig(maxStringsChars: 8)
        let split = [("de", repeated(2)), ("en", repeated(2))]
        guard case .success = parseWithStrings(split, config: units) else {
            Issue.record("eight units should parse")
            return
        }
        #expect(parseWithStrings([("de", repeated(2)), ("en", repeated(3))], config: units) == limit(.stringsSize))
    }
}

/// The total of a pass's labels and values, exact at the boundary.
@Suite("Pass text total")
struct PassTextTotalTests {
    private static let total = ParserConfig.defaultMaxPassTextChars

    /// Back fields holding `values`, with no label.
    private func passJson(_ values: [String]) -> ZipBuilder.File {
        let fields = values.map { "{\"key\":\"k\",\"value\":\"\($0)\"}" }.joined(separator: ",")
        return ZipBuilder.File(
            passJsonFileName,
            "{\"formatVersion\":1,\"serialNumber\":\"S\",\"organizationName\":\"O\",\"description\":\"D\","
                + "\"generic\":{\"backFields\":[\(fields)]}}")
    }

    /// Sixteen values adding up to `units`, each under the value cap.
    private func values(_ units: Int) -> [String] {
        let each = units / 16
        return (0..<16).map { String(repeating: "v", count: $0 == 15 ? units - 15 * each : each) }
    }

    @Test func theTotalIsExact() {
        guard case .success = parsePass([passJson(values(Self.total))]) else {
            Issue.record("the total should parse")
            return
        }
        #expect(parsePass([passJson(values(Self.total + 1))]) == limit(.passTextLength))
    }

    @Test(arguments: [#"\n"#, #"\r"#, #"\r\n"#, #"\u2028"#, #"\u2029"#, #"\u000b"#, #"\u000c"#, #"\u0085"#])
    func aLineBreakCountsFortyAndCrlfOnce(escape: String) {
        let config = ParserConfig(maxPassTextChars: 81)
        guard case .success = parsePass([passJson(["a\(escape)\(escape)"])], config: config) else {
            Issue.record("two breaks and a letter should parse")
            return
        }
        #expect(parsePass([passJson(["ab\(escape)\(escape)"])], config: config) == limit(.passTextLength))
    }

    @Test func eachLocaleIsCountedByItself() {
        let config = ParserConfig(maxPassTextChars: 10)
        let strings = { (tag: String, length: Int) in
            let value = String(repeating: "x", count: length)
            return ZipBuilder.File("\(tag).lproj/pass.strings", "\"v\" = \"\(value)\";")
        }
        let json = passJson(["v"])
        guard case .success = parsePass([json, strings("de", 10), strings("en", 10)], config: config) else {
            Issue.record("two locales at the total should parse")
            return
        }
        let over = parsePass([json, strings("de", 1), strings("en", 11)], config: config)
        #expect(over == limit(.passTextLength))
    }

    @Test(arguments: ["serial", "organization", "key"])
    func aLongRunInWhatIdentifiesRefusesThePass(place: String) {
        func parse(_ marks: Int) -> ParseResult {
            let text = "a" + String(repeating: "\u{0903}", count: marks)
            var pass = PassText()
            if place == "serial" { pass.serial = text }
            if place == "organization" { pass.organization = text }
            if place == "key" { pass.key = text }
            return parsePass([ZipBuilder.File(passJsonFileName, pass.json)])
        }
        guard case .success(let parsed) = parse(TextBounds.maxAttachedRun) else {
            Issue.record("a run at the limit should parse")
            return
        }
        let kept = [parsed.pass.serialNumber, parsed.pass.organizationName, parsed.pass.backFields[0].key]
        #expect(kept.contains { $0.unicodeScalars.count == TextBounds.maxAttachedRun + 1 })
        #expect(parse(TextBounds.maxAttachedRun + 1) == limit(.nameLength))
    }

    @Test func aLongTicketImportsUnchanged() throws {
        let line = String(repeating: "terms ", count: 12) + "and "
        let terms = (0..<400).map { "\($0 % 10) \(line)".prefix(74) }.map(String.init)
        let parts = stride(from: 0, to: 400, by: 80).map { terms[$0..<$0 + 80].joined(separator: "\n") + "\n" }
        #expect(parts.reduce(0) { $0 + $1.utf16.count } == 30_000)
        let tables = ["de", "en", "fr"].map { ZipBuilder.File("\($0).lproj/pass.strings", "\"v\" = \"\($0)\";") }
        let result = parsePass([passJson(parts.map { $0.replacingOccurrences(of: "\n", with: "\\n") })] + tables)
        guard case .success(let parsed) = result else { throw ParseFailed(result: result) }
        #expect(parsed.pass.backFields.map(\.value) == parts)
        #expect(parsed.pass.locales.count == 3)
    }
}

/// Thai and Lao vowel sign am count more towards the total.
@Suite("Vowel sign am units")
struct VowelAmUnitTests {
    @Test(arguments: [0x0E33, 0x0EB3] as [UInt32])
    func itCountsFour(codePoint: UInt32) throws {
        let sign = String(try #require(Unicode.Scalar(codePoint)))
        #expect(TextBounds.drawnUnits("a" + sign + sign) == 9)
    }

    @Test func aLongThaiTextImportsUnchanged() throws {
        let sentence = "ผู้โดยสารต้องแสดงบัตรประจำตัวและตั๋วก่อนขึ้นรถทุกครั้ง "
        let part = String(repeating: sentence, count: 5_000 / sentence.utf16.count + 1)
        let parts = Array(repeating: part, count: 4)
        #expect(parts.reduce(0) { $0 + $1.utf16.count } >= 20_000)
        let fields = parts.map { "{\"key\":\"k\",\"value\":\"\($0)\"}" }.joined(separator: ",")
        let json =
            "{\"formatVersion\":1,\"serialNumber\":\"S\",\"organizationName\":\"O\",\"description\":\"D\","
            + "\"generic\":{\"backFields\":[\(fields)]}}"
        let result = parsePass([ZipBuilder.File(passJsonFileName, json)])
        guard case .success(let parsed) = result else { throw ParseFailed(result: result) }
        #expect(parsed.pass.backFields.map(\.value) == parts)
    }
}
