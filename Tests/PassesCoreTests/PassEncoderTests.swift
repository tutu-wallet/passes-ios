import Foundation
import Testing

@testable import PassesCore

/// A PNG signature and IHDR, which is all the parser reads of an image.
private func png(_ width: UInt32 = 2, _ height: UInt32 = 2) -> ImageBytes {
    var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8)
    for side in [width, height] { bytes += withUnsafeBytes(of: side.bigEndian, Array.init) }
    bytes += [8, 6, 0, 0, 0]
    return ImageBytes(bytes: Data(bytes))
}

private func pass(
    type: PassType = .generic, serial: String = "SN-42", description: String = "Fixture",
    organization: String = "Example Rail", expiration: PassInstant? = nil, colors: PassColors = PassColors(),
    front: PassFields = PassFields(primary: [PassField(key: "from", label: "From", value: "OSL")]),
    back: [PassField] = [], barcode: Barcode? = nil, images: [ImageRole: ImageBytes] = [:],
    locales: [PassLocale: LocalizedStrings] = [:], logoText: String? = nil, transit: TransitType? = nil,
    localized: [PassLocale: [ImageRole: ImageBytes]] = [:]
) -> Pass {
    Pass(
        type: type, serialNumber: serial, description: description, organizationName: organization,
        expirationDate: expiration, colors: colors, frontFields: front, backFields: back, barcode: barcode,
        images: images, locales: locales, logoText: logoText, transitType: transit, localizedImages: localized)
}

private let strings = LocalizedStrings(entries: ["From": "Von", "OSL": "Oslo"])

private let rich = pass(
    type: .boardingPass, expiration: PassInstant(epochMillis: 1_804_129_567_089),
    colors: PassColors(foreground: ColorValue(rgb: 0xFFFEFD), background: ColorValue(rgb: 0x010203)),
    back: [PassField(key: "fare", value: "12.50", valueStyle: FieldValueStyle(currencyCode: "NOK"))],
    barcode: Barcode(format: .aztec, message: "AZ-42", messageEncoding: "utf-8", altText: "ALT 42"),
    images: [.logo: png(), .iconRetina: png(4, 4), .strip: png(8, 2)],
    locales: [PassLocale("en"): strings, PassLocale("de"): strings], logoText: "Example", transit: .train,
    localized: [
        PassLocale("en"): [.thumbnail: png(3, 3), .thumbnailRetina: png(6, 6)],
        PassLocale("de"): [.thumbnail: png(3, 3)],
    ])

private func parse(_ data: Data, config: ParserConfig = ParserConfig()) -> ParsedPass? {
    guard case .success(let parsed) = PassParserFactory.create(config: config).parse(source: .bytes(data))
    else { return nil }
    return parsed
}

private func encoded(_ pass: Pass, config: ParserConfig = ParserConfig()) throws -> Data {
    guard case .success(let data, true) = PassEncoder.encode(pass, config: config) else { throw NotEncoded() }
    return data
}

private struct NotEncoded: Error {}

private func names(_ archive: Data) -> [String] {
    var found: [String] = []
    let limits = ZipStreamLimits(
        maxArchiveBytes: 1 << 24, maxInflatedBytes: 1 << 24, maxEntryBytes: 1 << 24, maxEntries: 1000)
    _ = ZipStreamReader(limits: limits).read(.data(archive)) { entry in
        found.append(entry.name)
        return .proceed
    }
    return found
}

private let atoms = [
    "a", "Z", "0", " ", "\"", "\\", "/", "\n", "\r", "\r\n", "\t", "\u{0}", "\u{1}", "\u{8}", "\u{C}", "\u{1F}",
    "\u{7F}", "\u{85}", "\u{2028}", "\u{2029}", "\u{FEFF}", "\u{FFFE}", "\u{FFFF}", "\u{10FFFF}", "é", "e\u{301}",
    "ß", "日本", "مرحبا", "שלום", "\u{202E}", "\u{200F}", "👩‍👩‍👧", "🇳🇴", "🚀", "\u{200D}", "\u{E33}", "{", "}",
    "[", "]", ":", ",", ";", "=", "/*", "*/", "//", "\\U0041", "\\n", "\\\"", "12.50", "1e400", "true", "null",
]

/// Every field of `Pass`, within the default limits, over text that strains the escaping.
private struct Generator {
    var random: SeededGenerator

    mutating func text(_ most: Int = 12) -> String {
        (0..<Int.random(in: 0...most, using: &random)).map { _ in pick(atoms) }.joined()
    }

    mutating func pick<T>(_ values: [T]) -> T { values[Int.random(in: 0..<values.count, using: &random)] }

    mutating func optional<T>(_ make: (inout Generator) -> T) -> T? { Bool.random(using: &random) ? make(&self) : nil }

    mutating func field() -> PassField {
        let style = FieldValueStyle(
            dateStyle: pick(DateStyle.allCases), timeStyle: pick(DateStyle.allCases),
            isRelative: Bool.random(using: &random), ignoresTimeZone: Bool.random(using: &random),
            numberStyle: optional { $0.pick(NumberStyle.allCases) },
            currencyCode: optional { $0.pick(["USD", "NOK", "EUR", "JPY"]) })
        return PassField(
            key: text(3), label: optional { $0.text() }, value: text(), textAlignment: pick(TextAlignment.allCases),
            valueStyle: pick([style, .none]))
    }

    mutating func fields() -> [PassField] {
        (0..<Int.random(in: 0...3, using: &random)).map { _ in field() }
    }

    mutating func barcode() -> Barcode {
        let message = text()
        var encodings = ["utf-8", "UTF-8", "iso-8859-1", "US-ASCII", "utf-16"]
        if message.unicodeScalars.allSatisfy(\.isASCII) { encodings.append(text(4)) }
        return Barcode(
            format: pick(BarcodeFormat.allCases), message: message, messageEncoding: pick(encodings),
            altText: optional { $0.text() })
    }

    mutating func images() -> [ImageRole: ImageBytes] {
        var images: [ImageRole: ImageBytes] = [:]
        for _ in 0..<Int.random(in: 1...3, using: &random) {
            images[pick(ImageRole.allCases)] = png(
                UInt32.random(in: 1...4096, using: &random), UInt32.random(in: 1...4096, using: &random))
        }
        return images
    }

    mutating func pass() -> Pass {
        let type = pick(PassType.allCases)
        let tags = ["en", "de", "zh-Hant", "ar", "he", "pt_BR", "x-é", "日本語", "q\"uote", "en-US", ".", "a b"]
        var locales: [PassLocale: LocalizedStrings] = [:]
        var localized: [PassLocale: [ImageRole: ImageBytes]] = [:]
        let labels = [text(), text()]
        for _ in 0..<Int.random(in: 0...3, using: &random) {
            var entries: [String: String] = [:]
            for _ in 0..<Int.random(in: 0...4, using: &random) { entries[pick(labels + [text()])] = text() }
            locales[PassLocale(pick(tags))] = LocalizedStrings(entries: entries)
        }
        for _ in 0..<Int.random(in: 0...2, using: &random) { localized[PassLocale(pick(tags))] = images() }
        let expiry = pick([Int64.min, .max, 0, -1, -62_198_755_200_001, 253_402_300_800_000])
        let anyExpiry = pick([expiry, Int64.random(in: .min ... .max, using: &random)])
        let color = { (g: inout Generator) in ColorValue(rgb: Int32.random(in: 0...0xFFFFFF, using: &g.random)) }
        return Pass(
            type: type, serialNumber: text(), description: text(), organizationName: text(),
            expirationDate: optional { _ in PassInstant(epochMillis: anyExpiry) },
            voided: Bool.random(using: &random),
            colors: PassColors(
                foreground: optional(color), background: optional(color), label: optional(color)),
            frontFields: PassFields(header: fields(), primary: fields(), secondary: fields(), auxiliary: fields()),
            backFields: fields() + [PassField(key: "l", label: labels[0], value: labels[1])],
            barcode: optional { $0.barcode() }, images: optional { $0.images() } ?? [:], locales: locales,
            logoText: optional { $0.text() },
            transitType: type == .boardingPass ? pick(TransitType.allCases) : nil, localizedImages: localized)
    }
}

@Suite("Pass encoder")
struct PassEncoderTests {
    /// The second encoding compares the strings byte for byte, which `==` on a `Pass` does not.
    @Test(arguments: 0..<4)
    func everyGeneratedPassReadsBackEqualAndUnsigned(batch: Int) {
        var failed: [Int] = []
        for seed in (batch * 60)..<((batch + 1) * 60) {
            var generator = Generator(random: SeededGenerator(state: UInt64(seed)))
            let original = generator.pass()
            guard let data = try? encoded(original), let back = parse(data), back.pass == original,
                back.signatureStatus == .unsigned, (try? encoded(back.pass)) == data
            else {
                failed.append(seed)
                continue
            }
        }
        #expect(failed == [])
    }

    @Test func everyStyleTransitTypeAndImageRoleRoundTrips() throws {
        for type in PassType.allCases {
            let original = pass(type: type, transit: type == .boardingPass ? .generic : nil)
            #expect(parse(try encoded(original))?.pass == original)
        }
        for transit in TransitType.allCases {
            let original = pass(type: .boardingPass, transit: transit)
            #expect(parse(try encoded(original))?.pass == original)
        }
        let every = Dictionary(uniqueKeysWithValues: ImageRole.allCases.map { ($0, png()) })
        let original = pass(images: every, localized: [PassLocale("fr"): every])
        #expect(parse(try encoded(original))?.pass == original)
    }

    @Test func aLeadingByteOrderMarkSurvives() throws {
        let original = pass(description: "\u{FEFF}a", back: [PassField(key: "\u{FEFF}", value: "\u{FEFF}\u{FEFF}")])
        let back = parse(try encoded(original))?.pass
        #expect(back?.description.unicodeScalars.count == 2)
        #expect(back == original)
    }

    @Test func theArchiveHasAManifestNoSignatureAndAFixedOrder() throws {
        let data = try encoded(rich)
        #expect(
            names(data) == [
                "pass.json", "manifest.json", "logo.png", "icon@2x.png", "strip.png", "de.lproj/pass.strings",
                "en.lproj/pass.strings", "de.lproj/thumbnail.png", "en.lproj/thumbnail.png",
                "en.lproj/thumbnail@2x.png",
            ])
        #expect(parse(data)?.signatureStatus == .unsigned)
        let strict = PassParserFactory.create(config: .strict).parse(source: .bytes(data))
        #expect(strict == .tampered(reason: .signatureCryptoFailure))
    }

    @Test func equalPassesGiveEqualBytesWhateverOrderTheirTablesWereFilledIn() throws {
        var entries: [String: String] = [:]
        for index in 0..<40 { entries["k\(index)"] = "v" }
        var reversed: [String: String] = [:]
        for index in (0..<40).reversed() { reversed["k\(index)"] = "v" }
        let first = try encoded(pass(locales: [PassLocale("en"): LocalizedStrings(entries: entries)]))
        let second = try encoded(pass(locales: [PassLocale("en"): LocalizedStrings(entries: reversed)]))
        #expect(first == second)
        #expect(try encoded(rich) == encoded(rich))
    }

    @Test func aTagThatCannotNameADirectoryIsRefused() {
        let marked = "a" + String(repeating: "\u{301}", count: 31)
        for tag in ["", "en/US", "en\\US", "C:", "a\u{1}", "\u{FEFF}en", marked] {
            let asStrings = pass(locales: [PassLocale(tag): .empty])
            #expect(PassEncoder.encode(asStrings) == .invalidLocaleTag)
            let asImages = pass(localized: [PassLocale(tag): [.logo: png()]])
            #expect(PassEncoder.encode(asImages) == .invalidLocaleTag)
        }
        // Two spellings of one name.
        let twice = pass(locales: [PassLocale("\u{E9}"): .empty, PassLocale("e\u{301}"): .empty])
        #expect(PassEncoder.encode(twice) == .invalidLocaleTag)
    }

    @Test func whatTheParserWouldReadDifferentlyIsRefused() {
        let run = "a" + String(repeating: "\u{301}", count: 31)
        let long = String(repeating: "w", count: ParserConfig.defaultMaxNameChars + 1)
        let styled = { (code: String) in
            PassField(key: code, value: "1", valueStyle: FieldValueStyle(currencyCode: code))
        }
        let candidates = [
            pass(description: run),
            pass(back: [PassField(key: "k", value: run)]),
            pass(locales: [PassLocale("en"): LocalizedStrings(entries: ["k": run])]),
            pass(locales: [PassLocale("en"): LocalizedStrings(entries: [run: "v"])]),
            pass(images: [.logo: ImageBytes(bytes: Data([1, 2, 3]))]),
            pass(localized: [PassLocale("en"): [:]]),
            pass(back: [styled("usd")]),
            pass(back: [styled("DOLLAR")]),
            pass(back: ["AAA", "BBB", "CCC", "DDD", "EEE"].map(styled)),
            pass(colors: PassColors(foreground: ColorValue(rgb: -1))),
            pass(colors: PassColors(label: ColorValue(rgb: 0x100_0000))),
            pass(type: .boardingPass),
            pass(transit: .air),
            pass(barcode: Barcode(format: .qr, message: "æ", messageEncoding: long)),
        ]
        for (index, candidate) in candidates.enumerated() {
            #expect(PassEncoder.encode(candidate) == .unrepresentable, "candidate \(index)")
        }
    }

    @Test func aBarcodeTheParserDropsIsWrittenUnchangedAndSaidToBeUnread() throws {
        let barcode = Barcode(format: .pdf417, message: "n\u{E9}", messageEncoding: "windows-1251", altText: "alt")
        let original = pass(barcode: barcode)
        guard case .success(let data, let barcodeIsRead) = PassEncoder.encode(original) else { throw NotEncoded() }
        #expect(!barcodeIsRead)
        var json = ""
        let limits = ZipStreamLimits(
            maxArchiveBytes: 1 << 20, maxInflatedBytes: 1 << 20, maxEntryBytes: 1 << 20, maxEntries: 8)
        _ = ZipStreamReader(limits: limits).read(.data(data)) { entry in
            if entry.name == "pass.json" { json = String(bytes: entry.data ?? Data(), encoding: .utf8) ?? "" }
            return .proceed
        }
        let node =
            "{\"format\":\"PKBarcodeFormatPDF417\",\"message\":\"n\u{E9}\","
            + "\"messageEncoding\":\"windows-1251\",\"altText\":\"alt\"}"
        #expect(json.contains("\"barcode\":\(node),\"barcodes\":[\(node)]"))
        let back = try #require(parse(data)?.pass)
        #expect(back.barcode == nil)
        #expect(back.serialNumber == original.serialNumber && back.frontFields == original.frontFields)
    }

    @Test func theTextLimitsOfAnUnreadBarcodeStillHold() {
        let value = String(repeating: "\u{E9}", count: ParserConfig.defaultMaxValueChars + 1)
        let name = String(repeating: "n", count: ParserConfig.defaultMaxNameChars + 1)
        let message = pass(barcode: Barcode(format: .qr, message: value, messageEncoding: "later"))
        #expect(PassEncoder.encode(message) == .limitExceeded(.valueLength))
        let alt = pass(barcode: Barcode(format: .qr, message: "\u{E9}", messageEncoding: "later", altText: name))
        #expect(PassEncoder.encode(alt) == .limitExceeded(.nameLength))
    }

    /// Caps below the defaults, which only the read-back holds, so each must reach it.
    @Test func aCapBelowItsDefaultReachesTheReadBack() {
        let table = pass(locales: [PassLocale("en"): LocalizedStrings(entries: ["key": "value"])])
        let cases: [(ResourceLimit, Pass, ParserConfig)] = [
            (.nameLength, rich, ParserConfig(maxNameChars: 4)),
            (.valueLength, rich, ParserConfig(maxValueChars: 2)),
            (.fieldCount, rich, ParserConfig(maxFields: 1)),
            (.passTextLength, rich, ParserConfig(maxPassTextChars: 1)),
            (.imagePixelCount, rich, ParserConfig(maxImagePixelCount: 1)),
            (.stringsEntryCount, table, ParserConfig(maxStringsEntries: 0)),
            (.stringsSize, table, ParserConfig(maxStringsChars: 1)),
            (.jsonStringSize, rich, ParserConfig(maxJsonStringBytes: 2)),
            (.jsonDepth, rich, ParserConfig(maxJsonDepth: 1)),
            (.jsonKeyCount, rich, ParserConfig(maxJsonKeys: 1)),
            (.localeCount, rich, ParserConfig(maxLocaleCount: 0)),
        ]
        for (index, (limit, candidate, config)) in cases.enumerated() {
            #expect(PassEncoder.encode(candidate, config: config) == .limitExceeded(limit), "case \(index)")
        }
    }

    @Test func everyLimitOfTheParserIsNamed() {
        let long = String(repeating: "x", count: ParserConfig.defaultMaxNameChars + 1)
        let value = String(repeating: "v", count: ParserConfig.defaultMaxValueChars + 1)
        let table = { (text: String) in pass(locales: [PassLocale("en"): LocalizedStrings(entries: ["k": text])]) }
        let short = String(repeating: "x", count: 33)
        let fields = (0..<257).map { PassField(key: "\($0)", value: "v") }
        let wordy = (0..<9).map { PassField(key: "\($0)", value: String(repeating: "v", count: 8000)) }
        let cases: [(ResourceLimit, Pass, ParserConfig)] = [
            (.archiveSize, rich, ParserConfig(maxArchiveBytes: 64)),
            (.entryCount, rich, ParserConfig(maxEntries: 9)),
            (.entrySize, rich, ParserConfig(maxEntryBytes: 32)),
            (.inflatedSize, rich, ParserConfig(maxInflatedBytes: 64)),
            (.jsonDepth, rich, ParserConfig(maxJsonDepth: 2)),
            (.jsonStringSize, pass(description: short), ParserConfig(maxJsonStringBytes: 32)),
            (.jsonStringSize, table(short), ParserConfig(maxJsonStringBytes: 32)),
            (.jsonKeyCount, rich, ParserConfig(maxJsonKeys: 3)),
            (.fieldCount, pass(back: fields), ParserConfig()),
            (.passTextLength, pass(back: wordy), ParserConfig()),
            (.imagePixelCount, pass(images: [.logo: png(4097, 4096)]), ParserConfig()),
            (.imagePixelCount, pass(localized: [PassLocale("en"): [.logo: png(4097, 4096)]]), ParserConfig()),
            (.localeCount, rich, ParserConfig(maxLocaleCount: 1)),
            (.nameLength, pass(organization: long), ParserConfig()),
            (.nameLength, pass(logoText: long), ParserConfig()),
            (.nameLength, pass(locales: [PassLocale(long): .empty]), ParserConfig()),
            (.nameLength, pass(localized: [PassLocale(long): [.logo: png()]]), ParserConfig()),
            (.nameLength, pass(serial: "a" + String(repeating: "\u{301}", count: 31)), ParserConfig()),
            (.valueLength, pass(back: [PassField(key: "k", value: value)]), ParserConfig()),
            (.valueLength, table(value), ParserConfig()),
            (.stringsEntryCount, table("y"), ParserConfig(maxStringsEntries: 0)),
            (.stringsSize, table("yyyyyyyyyy"), ParserConfig(maxStringsChars: 10)),
        ]
        for (index, (limit, candidate, config)) in cases.enumerated() {
            #expect(PassEncoder.encode(candidate, config: config) == .limitExceeded(limit), "case \(index)")
        }
        // No signature is written, so the certificate cap cannot trip.
        #expect(Set(cases.map(\.0)) == Set(ResourceLimit.allCases).subtracting([.certificateCount]))
    }

    @Test func outputAtTheLimitsIsReadAtTheSameLimits() throws {
        let config = ParserConfig(maxEntries: 10, maxLocaleCount: 2)
        #expect(parse(try encoded(rich, config: config), config: config)?.pass == rich)
        _ = try encoded(rich, config: .strict)
    }

    @Test func aWholeSecondIsWrittenWithoutAFraction() throws {
        for (millis, written) in [(0, "1970-01-01T00:00:00Z"), (1, "1970-01-01T00:00:00.001Z")] as [(Int64, String)] {
            let data = try encoded(pass(expiration: PassInstant(epochMillis: millis)))
            var json = ""
            let limits = ZipStreamLimits(
                maxArchiveBytes: 1 << 20, maxInflatedBytes: 1 << 20, maxEntryBytes: 1 << 20, maxEntries: 8)
            _ = ZipStreamReader(limits: limits).read(.data(data)) { entry in
                if entry.name == "pass.json" { json = String(bytes: entry.data ?? Data(), encoding: .utf8) ?? "" }
                return .proceed
            }
            #expect(json.contains("\"expirationDate\":\"\(written)\""))
        }
    }

    /// A stored row is shortened as it loads; this is that shape.
    @Test func textShortenedToTheCapIsEncodedAsItIs() throws {
        let value = TextBounds.shortened(
            String(repeating: "word ", count: 3000), to: ParserConfig.defaultMaxValueChars)
        let original = pass(back: [PassField(key: "k", value: value)])
        #expect(parse(try encoded(original))?.pass == original)
    }

    @Test func textFormsOfARefusalCarryNoPassText() {
        let secret = "secret" + String(repeating: "\u{301}", count: 31)
        for candidate in [pass(description: secret), pass(locales: [PassLocale("secret/"): .empty])] {
            let result = PassEncoder.encode(candidate)
            #expect(!"\(result) \(String(reflecting: result))".contains("secret"))
        }
    }
}
