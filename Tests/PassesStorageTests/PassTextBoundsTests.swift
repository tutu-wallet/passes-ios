import Foundation
import GRDB
@_spi(Testing) import PassesCore
import Testing

@testable import PassesStorage

/// The storage ceiling on write, and the parser's default caps held on rows as they load.
@Suite("Pass text bounds in storage", .serialized)
struct PassTextBoundsTests {
    private static let name = ParserConfig.defaultMaxNameChars
    private static let value = ParserConfig.defaultMaxValueChars

    private func open() throws -> (GrdbPassRepository, DatabaseQueue) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("walt_passes_bounds_\(UUID().uuidString).db")
        let queue = try GrdbDatabaseFactory.open(at: url)
        return (try GrdbPassRepository(dbQueue: queue, clock: { 1 }), queue)
    }

    private func pass(
        serial: String = "S", organization: String = "Org", field: PassField = PassField(key: "k", value: "v"),
        barcode: Barcode? = nil, locales: [PassLocale: LocalizedStrings] = [:]
    ) -> Pass {
        Pass(
            type: .generic, serialNumber: serial, description: "Desc", organizationName: organization,
            colors: PassColors(), frontFields: PassFields(), backFields: [field], barcode: barcode,
            locales: locales)
    }

    private let archive = Data([0x50, 0x4B])

    private func upsert(_ pass: Pass, _ repo: GrdbPassRepository) async -> StorageResult<PassRecordId> {
        await repo.upsert(ParsedPass(pass: pass, signatureStatus: .selfSigned, archiveBytes: archive))
    }

    private func roundTrip(_ pass: Pass) async throws -> (StoredPass, GrdbPassRepository, PassRecordId) {
        let (repo, _) = try open()
        guard case .success(let id) = await upsert(pass, repo), case .success(let stored) = await repo.load(id: id)
        else { throw Failed() }
        return (stored, repo, id)
    }

    private struct Failed: Error {}

    @Test func theTextCeilingIsInclusiveAndCountsLocaleTags() async throws {
        func withValue(_ length: Int, tag: String = "en") -> Pass {
            pass(locales: [PassLocale(tag): LocalizedStrings(entries: ["k": String(repeating: "x", count: length)])])
        }
        let room = PassTextBounds.maxEncodedBytes - (try PassBlob.encodedTextBytes(withValue(0)))
        #expect(try PassBlob.encodedTextBytes(withValue(room)) == PassTextBounds.maxEncodedBytes)
        #expect(try PassBlob.encodedTextBytes(withValue(0, tag: "entry")) == PassBlob.encodedTextBytes(withValue(3)))

        let (repo, _) = try open()
        #expect(await upsert(withValue(room + 1), repo) == .failure(error: .passRejected(kind: .textOversized)))
        #expect(await repo.passes.isEmpty)
        guard case .success = await upsert(withValue(room), repo) else {
            Issue.record("text at the ceiling should be stored")
            return
        }
    }

    @Test func overCapNamesAreShortenedAndTheArchiveIsUntouched() async throws {
        let long = String(repeating: "n", count: Self.name + 50)
        let shortened = String(repeating: "n", count: Self.name - 1) + "\u{2026}"
        let field = PassField(key: long, label: long, value: "v")
        let (stored, repo, id) = try await roundTrip(pass(serial: long, organization: long, field: field))
        #expect(stored.pass.serialNumber == shortened)
        #expect(stored.pass.organizationName == shortened)
        #expect(stored.pass.backFields.first?.key == shortened)
        #expect(stored.pass.backFields.first?.label == shortened)
        #expect(await repo.passes.first?.organizationName == shortened)
        #expect(await repo.loadArchiveBytes(id: id) == .success(value: archive))
    }

    @Test func aPassShortenedAsItLoadedIsEncodedAsLoaded() async throws {
        let long = String(repeating: "n", count: Self.name + 50)
        let value = String(repeating: "word ", count: Self.value)
        let field = PassField(key: long, label: long, value: value)
        let table = [PassLocale("en"): LocalizedStrings(entries: ["k": value])]
        let (stored, _, _) = try await roundTrip(pass(serial: long, field: field, locales: table))
        guard case .success(let data, true) = PassEncoder.encode(stored.pass),
            case .success(let parsed) = PassParserFactory.create().parse(source: .bytes(data))
        else {
            Issue.record("a loaded pass should encode and parse")
            return
        }
        #expect(parsed.pass == stored.pass)
    }

    private func expectExportable(_ pass: Pass, _ label: String) {
        #expect(PassEncoder.encode(pass) != .unrepresentable, "\(label)")
    }

    /// Rows of each kind the storage tests make, none of which may be refused as unrepresentable.
    @Test func noStoredRowIsUnrepresentable() async throws {
        let long = String(repeating: "n", count: Self.name + 50)
        let value = String(repeating: "word ", count: Self.value)
        let jamo = String(repeating: "\u{1100}", count: 32) + "\u{1161}\u{1100}"
        let flags = String(repeating: "\u{1F1E6}", count: 4200)
        let breaks = String(repeating: "\n", count: 200)
        let many = Dictionary(uniqueKeysWithValues: (0...ParserConfig.defaultMaxStringsEntries).map { ("k\($0)", "v") })
        let codes = ["AAA", "BBB", "CCC", "DDD", "EEE"].map {
            PassField(key: $0, value: "1", valueStyle: FieldValueStyle(currencyCode: $0))
        }
        let rows: [(String, Pass)] = [
            (
                "long names",
                pass(serial: long, organization: long, field: PassField(key: long, label: long, value: value))
            ),
            (
                "unknown charset",
                pass(barcode: Barcode(format: .qr, message: "n\u{E9}e", messageEncoding: "Shift_JIS", altText: long))
            ),
            ("long charset name", pass(barcode: Barcode(format: .qr, message: "m", messageEncoding: long))),
            ("emptied message", pass(barcode: Barcode(format: .aztec, message: value, messageEncoding: "utf-8"))),
            ("jamo", pass(serial: jamo, organization: jamo, field: PassField(key: jamo, label: jamo, value: jamo))),
            ("jamo table", pass(locales: [PassLocale("en"): LocalizedStrings(entries: ["v": jamo])])),
            ("flags", pass(field: PassField(key: "k", value: flags))),
            (
                "over the total",
                backPass((0..<20).map { PassField(key: "k\($0)", label: breaks, value: value) })
            ),
            ("currency codes", backPass(codes)),
            (
                "over-cap tables",
                pass(locales: [
                    PassLocale("de"): LocalizedStrings(entries: many),
                    PassLocale(long): LocalizedStrings(entries: ["k": "v"]),
                    PassLocale("fr"): LocalizedStrings(entries: [value: "v", "k": value, "kept": "\u{1}\u{0}"]),
                ])
            ),
        ]
        for (label, row) in rows {
            expectExportable(try await roundTrip(row).0.pass, label)
        }
    }

    /// Values no release writes, put straight into the row.
    @Test func aStoredRowWithUnknownValuesIsExportable() async throws {
        let (repo, queue) = try open()
        guard case .success(let id) = await upsert(pass(), repo) else { throw Failed() }
        let json = """
            {"type":"later","serialNumber":"S","description":"D","organizationName":"O","voided":false,
            "foreground":-1,"background":16777216,"label":2147483647,"header":[],"primary":[],"secondary":[],
            "auxiliary":[],"backFields":[{"key":"k","value":"v","textAlignment":"later",
            "valueStyle":{"dateStyle":"later","currencyCode":"usd"}}],
            "barcode":{"format":"later","message":"m","messageEncoding":"later"},"transitType":"later"}
            """
        try await queue.write { db in
            try db.execute(sql: "UPDATE passes SET pass_json = ? WHERE id = ?", arguments: [Data(json.utf8), id.value])
        }
        guard case .success(let stored) = await repo.load(id: id) else { throw Failed() }
        expectExportable(stored.pass, "unknown values")
    }

    @Test func textAtTheCapsIsLeftAlone() async throws {
        let name = String(repeating: "n", count: Self.name)
        let value = String(repeating: "v", count: Self.value)
        let original = pass(
            serial: name, organization: name, field: PassField(key: name, label: name, value: value),
            barcode: Barcode(format: .qr, message: value, messageEncoding: "utf-8", altText: name),
            locales: [PassLocale(name): LocalizedStrings(entries: [value: value])])
        #expect(try await roundTrip(original).0.pass == original)
    }

    private func loadedValue(_ value: String) async throws -> String? {
        try await roundTrip(pass(field: PassField(key: "k", value: value))).0.pass.backFields.first?.value
    }

    @Test func anOverCapValueIsCutAtASpaceSoNoLinkIsHalfShown() async throws {
        let head = String(repeating: "v", count: Self.value - 20)
        #expect(try await loadedValue(head + " https://example.com/a/long/path") == head + "\u{2026}")
    }

    @Test func aCutNeverLeavesAShorterNumber() async throws {
        let head = String(repeating: "v", count: Self.value - 20)
        let digits = String(repeating: "5", count: 40)
        #expect(try await loadedValue(head + " +1 (555) " + digits) == head + "\u{2026}")
        #expect(try await loadedValue(head + digits) == head + "\u{2026}")
    }

    @Test func aSpaceFarFromTheCapIsNotCutAt() async throws {
        let value = "a " + String(repeating: "v", count: Self.value)
        #expect(try await loadedValue(value) == "a " + String(repeating: "v", count: Self.value - 3) + "\u{2026}")
        let near = String(repeating: "v", count: Self.value - 257) + " " + String(repeating: "w", count: 300)
        #expect(try await loadedValue(near) == String(repeating: "v", count: Self.value - 257) + "\u{2026}")
    }

    @Test func aCutFallsBetweenCharacters() async throws {
        let head = String(repeating: "v", count: Self.value - 2)
        #expect(try await loadedValue(head + "e\u{0301}tail") == head + "\u{2026}")
    }

    @Test func overCapDescriptionAltTextAndEncodingAreShortened() async throws {
        let long = String(repeating: "n", count: Self.name + 50)
        let shortened = String(repeating: "n", count: Self.name - 1) + "\u{2026}"
        let barcode = Barcode(format: .qr, message: "m", messageEncoding: long, altText: long)
        let original = Pass(
            type: .generic, serialNumber: "S", description: long, organizationName: "Org", colors: PassColors(),
            frontFields: PassFields(), backFields: [], barcode: barcode)
        let stored = try await roundTrip(original).0.pass
        #expect(stored.description == shortened)
        #expect(stored.barcode?.altText == shortened)
        #expect(stored.barcode?.messageEncoding == shortened)
    }

    @Test func serialsThatShortenAlikeStayTwoRows() async throws {
        let shared = String(repeating: "s", count: Self.name - 1)
        let (repo, _) = try open()
        for tail in ["a", "b"] {
            guard case .success = await upsert(pass(serial: shared + tail + "tail"), repo) else { throw Failed() }
        }
        let serials = await repo.passes.map(\.serialNumber)
        #expect(serials == [shared + "\u{2026}", shared + "\u{2026}"])
    }

    @Test(arguments: [("ABC", true), ("née", false)])
    func aStoredUnknownCharsetDrawsOnlyAscii(message: String, drawn: Bool) async throws {
        let barcode = Barcode(format: .qr, message: message, messageEncoding: "Shift_JIS", altText: "alt")
        let stored = try #require(try await roundTrip(pass(barcode: barcode)).0.pass.barcode)
        #expect(stored == barcode)
        #expect((PassBarcodeBytes.bytes(for: stored) != nil) == drawn)
    }

    @Test func anOverCapBarcodeMessageIsEmptiedAndTheAltTextStays() async throws {
        let message = String(repeating: "m", count: Self.value + 1)
        let barcode = Barcode(format: .qr, message: message, messageEncoding: "utf-8", altText: "alt")
        let stored = try await roundTrip(pass(barcode: barcode)).0
        #expect(stored.pass.barcode?.message.isEmpty == true)
        #expect(stored.pass.barcode?.altText == "alt")
    }

    @Test func overCapStringsKeysAreLeftOutAndValuesShortened() async throws {
        let long = String(repeating: "x", count: Self.value + 1)
        let table = LocalizedStrings(entries: [long: "v", "k": long, "kept": "v\n\"/\u{1}\u{1F3AB}"])
        let stored = try await roundTrip(pass(locales: [PassLocale("en"): table])).0
        #expect(
            stored.pass.locales[PassLocale("en")]?.entries == [
                "k": String(repeating: "x", count: Self.value - 1) + "\u{2026}",
                "kept": "v\n\"/\u{1}\u{1F3AB}",
            ])
    }

    @Test func overCapLocalesAreDroppedAndThePassStillLoads() async throws {
        let many = Dictionary(
            uniqueKeysWithValues: (0...ParserConfig.defaultMaxStringsEntries).map { ("k\($0)", "v") })
        let locales: [PassLocale: LocalizedStrings] = [
            PassLocale("de"): LocalizedStrings(entries: many),
            PassLocale(String(repeating: "t", count: Self.name + 1)): LocalizedStrings(entries: ["k": "v"]),
            PassLocale("fr"): LocalizedStrings(entries: ["k": "v"]),
        ]
        let stored = try await roundTrip(pass(locales: locales)).0
        #expect(Array(stored.pass.locales.keys) == [PassLocale("fr")])
    }

    @Test func theLocaleCountAndTextBudgetKeepEnglishFirst() async throws {
        let small = LocalizedStrings(entries: ["k": "v"])
        var many = Dictionary(uniqueKeysWithValues: (100..<180).map { (PassLocale("a\($0)"), small) })
        many[PassLocale("en")] = small
        let counted = try await roundTrip(pass(locales: many)).0
        #expect(counted.pass.locales.count == ParserConfig.defaultMaxLocaleCount)
        #expect(counted.pass.locales[PassLocale("en")] != nil)

        let filler = String(repeating: "v", count: Self.value)
        let big = LocalizedStrings(entries: Dictionary(uniqueKeysWithValues: (0..<70).map { ("k\($0)", filler) }))
        let sized = try await roundTrip(pass(locales: [PassLocale("de"): big, PassLocale("en"): big])).0
        #expect(Array(sized.pass.locales.keys) == [PassLocale("en")])
    }

    private func backPass(_ fields: [PassField], locales: [PassLocale: LocalizedStrings] = [:]) -> Pass {
        Pass(
            type: .generic, serialNumber: "S", description: "D", organizationName: "Org", colors: PassColors(),
            frontFields: PassFields(), backFields: fields, locales: locales)
    }

    @Test func storedValuesPastTheTotalAreShortenedAndLabelsStay() async throws {
        let full = String(repeating: "v", count: 8000)
        let last = String(repeating: "w", count: ParserConfig.defaultMaxPassTextChars - 8 * 8000 - 9)
        var atTotal = (0..<8).map { PassField(key: "k\($0)", label: "L", value: full) }
        atTotal.append(PassField(key: "k8", label: "L", value: last))
        #expect(try await roundTrip(backPass(atTotal)).0.pass.backFields == atTotal)

        let over = atTotal + [PassField(key: "k9", label: "Label", value: "after")]
        let longer = atTotal.dropLast() + [PassField(key: "k8", label: "L", value: last + "w")]
        let cut = try await roundTrip(backPass(Array(longer))).0.pass.backFields
        #expect(cut.last?.value == String(last.dropLast()) + "\u{2026}")
        let after = try await roundTrip(backPass(over)).0.pass.backFields
        #expect(after.last?.label == "Label")
        #expect(after.last?.value == "\u{2026}")
        #expect(after.dropLast(2) == atTotal.dropLast()[...])
        // The value before gives up the room the later label and ellipsis need.
        #expect(after.dropLast().last?.value == String(last.dropLast(7)) + "\u{2026}")
    }

    @Test func aShortenedPassFitsTheTotalAndKeepsItsTranslations() async throws {
        let breaks = String(repeating: "\n", count: 200)
        let labels = (0..<10).map { PassField(key: "k\($0)", label: breaks, value: $0 == 9 ? "" : "v") }
        let table = [PassLocale("en"): LocalizedStrings(entries: ["x": "y"])]
        let full = (0..<10).map { PassField(key: "k\($0)", value: $0 == 9 ? "" : String(repeating: "v", count: 8000)) }
        for fields in [labels, full] {
            let stored = try await roundTrip(backPass(fields, locales: table)).0.pass
            #expect(stored.textFits(ParserConfig.defaultMaxPassTextChars))
            #expect(stored.locales == table)
            #expect(stored.backFields.last?.value.isEmpty == true)
        }
    }

    @Test func labelsAndAltTextAreNeverCutInsideANumber() async throws {
        let head = String(repeating: "n", count: 220)
        let long = head + " 1,234\u{2019}567\u{066C}890 123\u{FF0C}456 789 012 345 678 901 234 567 890"
        let barcode = Barcode(format: .qr, message: "m", messageEncoding: "utf-8", altText: long)
        let field = PassField(key: "k", label: long, value: "v")
        let stored = try await roundTrip(pass(field: field, barcode: barcode)).0.pass
        #expect(stored.backFields.first?.label == head + "\u{2026}")
        #expect(stored.barcode?.altText == head + "\u{2026}")
    }

    @Test func aStoredLocaleOverTheTotalIsLeftOut() async throws {
        let fields = (0..<16).map { PassField(key: "k\($0)", value: "v") }
        let table = { (length: Int) in
            LocalizedStrings(entries: ["v": String(repeating: "x", count: length)])
        }
        let each = ParserConfig.defaultMaxPassTextChars / 16
        let locales = [PassLocale("de"): table(each + 1), PassLocale("en"): table(each)]
        let stored = try await roundTrip(backPass(fields, locales: locales)).0.pass
        #expect(Array(stored.locales.keys) == [PassLocale("en")])
        #expect(stored.backFields == fields)
    }

    @Test func aLongTicketLoadsUnchanged() async throws {
        let part = String(repeating: String(repeating: "t", count: 74) + "\n", count: 80)
        let fields = (0..<5).map { PassField(key: "k\($0)", label: "Terms", value: part) }
        let tables = ["de", "en", "fr"].map { (PassLocale($0), LocalizedStrings(entries: ["Terms": $0])) }
        let ticket = backPass(fields, locales: Dictionary(uniqueKeysWithValues: tables))
        #expect(try await roundTrip(ticket).0.pass == ticket)
    }

    @Test func aStoredRowKeepsItsFirstFields() async throws {
        let field = { (key: String) in PassField(key: key, value: "v") }
        let original = Pass(
            type: .generic, serialNumber: "S", description: "D", organizationName: "Org", colors: PassColors(),
            frontFields: PassFields(header: [field("h")], primary: (0..<250).map { field("p\($0)") }),
            backFields: (0..<10).map { field("b\($0)") })
        let stored = try await roundTrip(original).0.pass
        #expect(stored.frontFields.header.count == 1)
        #expect(stored.frontFields.primary.count == 250)
        #expect(stored.backFields.map(\.key) == ["b0", "b1", "b2", "b3", "b4"])
    }

    @Test func aStoredRowWithLongTextLoadsShortened() async throws {
        let (repo, queue) = try open()
        guard case .success(let id) = await upsert(pass(), repo) else { throw Failed() }
        let sign = String(try #require(Unicode.Scalar(0x11241)))
        let runs = "a" + String(repeating: sign, count: 4000)
        let digits = String(repeating: "1" + String(repeating: "\u{0301}", count: 30), count: 290)
        let flags = String(repeating: "\u{1F1E6}", count: 4200)
        let values = [runs, digits, flags]
        let json = "{" + (0..<128).map { "\"k\($0)\":\"\(values[$0 % 3])\"" }.joined(separator: ",") + "}"
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO pass_locales (pass_id, locale_tag, strings_json) VALUES (?, 'en', ?)",
                arguments: [id.value, Data(json.utf8)])
        }
        let (loaded, cpu) = try await queue.read { db in
            let start = threadCPUMilliseconds()
            let loaded = try GrdbPassStore.load(byId: id, db)
            return (loaded, threadCPUMilliseconds() - start)
        }
        #expect(cpu < 3000, "cpu=\(cpu)ms")
        let entries = try #require(loaded?.pass.locales[PassLocale("en")]?.entries)
        #expect(entries.count == 128)
        #expect(entries["k0"] == "a" + String(repeating: sign, count: TextBounds.maxAttachedRun))
        #expect(entries["k1"] == "\u{2026}")
    }

    /// Rows written as bytes, past the parser and its caps.
    @Test func storedKeysAreMeasuredBeforeTheyAreCompared() async throws {
        let (repo, queue) = try open()
        guard case .success(let id) = await upsert(pass(), repo) else { throw Failed() }
        let marks = String(repeating: "\u{0301}", count: 100_000) + String(repeating: "\u{0316}", count: 100_000)
        let short = String(repeating: "\u{0301}", count: 2000) + String(repeating: "\u{0316}", count: 2000)
        let runs = (0..<200).map { "\"\($0)\(short)\":\"v\"" }.joined(separator: ",")
        let json = "{\"a\(marks)\":\"v\",\(runs),\"kept\":\"v\"}"
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO pass_locales (pass_id, locale_tag, strings_json) VALUES (?, 'en', ?)",
                arguments: [id.value, Data(json.utf8)])
        }
        let (loaded, cpu) = try await queue.read { db in
            let start = threadCPUMilliseconds()
            let loaded = try GrdbPassStore.load(byId: id, db)
            return (loaded, threadCPUMilliseconds() - start)
        }
        #expect(cpu < 3000, "cpu=\(cpu)ms")
        #expect(loaded?.pass.locales[PassLocale("en")]?.entries == ["kept": "v"])
    }
}

/// CPU time burned on the calling thread, which unlike wall clock ignores a busy machine.
private func threadCPUMilliseconds() -> Double {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return Double(time.tv_sec) * 1000 + Double(time.tv_nsec) / 1_000_000
}
