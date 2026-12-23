import Foundation
import GRDB
@_spi(Testing) import PassesCore
import Testing

@testable import PassesStorage

/// `logoText`, `transitType`, value styles and localized images at rest.
@Suite("Pass face fields in storage")
struct PassFaceStorageTests {
    private static let styled = FieldValueStyle(
        dateStyle: .medium, timeStyle: .short, isRelative: true, ignoresTimeZone: true, numberStyle: .percent,
        currencyCode: "EUR")

    private func pass(type: PassType = .boardingPass, images: Data = png()) -> Pass {
        let field = PassField(key: "k", label: "l", value: "12.50", valueStyle: Self.styled)
        return Pass(
            type: type, serialNumber: "S", description: "D", organizationName: "O", colors: PassColors(),
            frontFields: PassFields(primary: [field]), backFields: [field],
            logoText: "Example Air", transitType: type == .boardingPass ? .train : nil,
            localizedImages: [
                PassLocale("de"): [.logo: ImageBytes(bytes: images), .stripRetina: ImageBytes(bytes: images)],
                PassLocale("\u{00E9}"): [.logo: ImageBytes(bytes: images)],
                PassLocale("e\u{0301}"): [.logo: ImageBytes(bytes: images)],
            ])
    }

    private func withDatabase(_ body: (URL) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("walt_passes_face_\(UUID().uuidString).db")
        defer {
            for file in GrdbDatabaseFactory.protectedFileURLs(for: url) {
                try? FileManager.default.removeItem(at: file)
            }
        }
        try await body(url)
    }

    private func store(_ pass: Pass, _ repo: GrdbPassRepository) async throws -> PassRecordId {
        let parsed = ParsedPass(pass: pass, signatureStatus: .unsigned, archiveBytes: Data([1]))
        guard case .success(let id) = await repo.upsert(parsed) else { throw Failed() }
        return id
    }

    private func load(_ id: PassRecordId, _ repo: GrdbPassRepository) async throws -> Pass {
        guard case .success(let stored) = await repo.load(id: id) else { throw Failed() }
        return stored.pass
    }

    private struct Failed: Error {}

    private func imageRows(_ queue: DatabaseQueue) async throws -> Int {
        try await queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM pass_localized_images") ?? -1 }
    }

    @Test func allOfItRoundTrips() async throws {
        try await withDatabase { url in
            let repo = try GrdbPassRepository(dbQueue: GrdbDatabaseFactory.open(at: url))
            let id = try await store(pass(), repo)
            #expect(try await load(id, repo) == pass())
        }
    }

    @Test func aReplaceAndADeleteLeaveNoRows() async throws {
        try await withDatabase { url in
            let queue = try GrdbDatabaseFactory.open(at: url)
            let repo = try GrdbPassRepository(dbQueue: queue)
            let id = try await store(pass(), repo)
            #expect(try await imageRows(queue) == 4)
            _ = try await store(pass(), repo)
            #expect(try await imageRows(queue) == 4)
            _ = await repo.delete(id: id)
            #expect(try await imageRows(queue) == 0)
        }
    }

    @Test func deletedLocalizedImagesAreOverwritten() async throws {
        let mark = Data("LOCALIZED-IMAGE!".utf8)
        try await withDatabase { url in
            let repo = try GrdbPassRepository(dbQueue: GrdbDatabaseFactory.open(at: url))
            let id = try await store(pass(images: png() + mark.repeated(to: 20_000)), repo)
            let stored = try Data(contentsOf: url).range(of: mark) != nil
            #expect(stored)
            _ = await repo.delete(id: id)
            for file in GrdbDatabaseFactory.protectedFileURLs(for: url)
            where FileManager.default.fileExists(atPath: file.path) {
                let left = try Data(contentsOf: file).range(of: mark) != nil
                #expect(!left)
            }
        }
    }

    @Test func theTextCeilingCountsATagForEachImageRow() throws {
        let one = pass()
        let none = Pass(
            type: one.type, serialNumber: "S", description: "D", organizationName: "O", colors: PassColors(),
            frontFields: one.frontFields, backFields: one.backFields, logoText: one.logoText,
            transitType: one.transitType)
        #expect(try PassBlob.encodedTextBytes(one) - PassBlob.encodedTextBytes(none) == 2 + 2 + 2 + 3)
    }

    /// Written by the schema 9 kernel, before any of these keys existed.
    @Test func aRowStoredEarlierReadsEveryNewKeyAsAbsent() throws {
        let url = try #require(
            Bundle.module.url(forResource: "pass-json-schema9", withExtension: "json", subdirectory: "Fixtures"))
        let old = try PassBlob.decode(Data(contentsOf: url))
        #expect(old.serialNumber == "FIXTURE-1")
        #expect(old.logoText == nil)
        // A boarding pass that names no transit type is a generic one.
        #expect(old.transitType == .generic)
        #expect(old.allFields.count == 5)
        #expect(old.allFields.allSatisfy { $0.valueStyle == .none })
        #expect(old.localizedImages.isEmpty)
        #expect(old.frontFields.primary.first?.value == "12.5")
    }

    private func blob(type: String = "boardingPass", transit: String, style: String) -> Data {
        Data(
            #"""
            {"type":"\#(type)","serialNumber":"S","description":"D","organizationName":"O","voided":false,
             "header":[],"primary":[{"key":"k","value":"v","textAlignment":"natural","valueStyle":\#(style)}],
             "secondary":[],"auxiliary":[],"backFields":[],"transitType":\#(transit)}
            """#.utf8)
    }

    @Test(arguments: [#""hovercraft""#, "null"])
    func anUnknownStoredNameReadsAsAbsent(_ transit: String) throws {
        let style = #"{"dateStyle":"epic","numberStyle":"roman","currencyCode":"EURO","new":1}"#
        let decoded = try PassBlob.decode(blob(transit: transit, style: style))
        #expect(decoded.transitType == .generic)
        #expect(decoded.allFields.first?.valueStyle == FieldValueStyle.none)
    }

    @Test func aStoredTransitTypeIsKeptOnABoardingPassOnly() throws {
        let other = try PassBlob.decode(blob(type: "coupon", transit: #""air""#, style: "null"))
        #expect(other.transitType == nil)
        #expect(try PassBlob.decode(blob(transit: #""air""#, style: "null")).transitType == .air)
    }

    @Test func storedRowsAreHeldToTheCapsAsTheyLoad() async throws {
        let long = String(repeating: "n", count: ParserConfig.defaultMaxNameChars + 50)
        let fields = ["AAA", "BBB", "CCC", "DDD", "EEE"].map {
            PassField(key: $0, value: "1", valueStyle: FieldValueStyle(currencyCode: $0))
        }
        let original = Pass(
            type: .generic, serialNumber: "S", description: "D", organizationName: "O", colors: PassColors(),
            frontFields: PassFields(), backFields: fields, logoText: long,
            localizedImages: [PassLocale(long): [.logo: ImageBytes(bytes: png())]])
        try await withDatabase { url in
            let repo = try GrdbPassRepository(dbQueue: GrdbDatabaseFactory.open(at: url))
            let loaded = try await load(try await store(original, repo), repo)
            #expect(loaded.logoText?.utf16.count == ParserConfig.defaultMaxNameChars)
            #expect(loaded.localizedImages.isEmpty)
            #expect(loaded.backFields.map(\.valueStyle.currencyCode) == ["AAA", "BBB", "CCC", "DDD", nil])
        }
    }

    private func fixture(_ name: String, _ type: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: type, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    /// The database as the schema 9 build made it, from that build's own statements.
    private func makeSchema9(at url: URL) async throws {
        let sql = String(bytes: try fixture("schema9", "sql"), encoding: .utf8) ?? ""
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in
            try db.execute(sql: sql)
            try GrdbDatabaseFactory.writeVersion(db, 9)
        }
        try queue.close()
    }

    @Test func aRowStoredAtSchema9LoadsAfterTheUpgrade() async throws {
        let blob = try fixture("pass-json-schema9", "json")
        try await withDatabase { url in
            try await makeSchema9(at: url)
            let earlier = try DatabaseQueue(path: url.path)
            try await earlier.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO passes (id, type, serial_number, organization_name, description, voided,
                            signature_status_kind, pass_json, created_at_epoch_ms, updated_at_epoch_ms)
                        VALUES (1, 'boardingPass', 'FIXTURE-1', 'Example Lines', 'd', 0, 'unsigned', ?, 1, 1)
                        """, arguments: [blob])
                try db.execute(
                    sql: "INSERT INTO pass_images (pass_id, role, bytes) VALUES (1, 'logo', ?)",
                    arguments: [png()])
            }
            try earlier.close()
            let repo = try GrdbPassRepository(dbQueue: GrdbDatabaseFactory.open(at: url))
            let loaded = try await load(PassRecordId(1), repo)
            #expect(loaded.serialNumber == "FIXTURE-1")
            #expect(loaded.transitType == .generic)
            #expect(loaded.logoText == nil)
            #expect(loaded.localizedImages.isEmpty)
            #expect(loaded.images == [.logo: ImageBytes(bytes: png())])
        }
    }

    @Test func schema9MigratesToHoldLocalizedImages() async throws {
        try await withDatabase { url in
            try await makeSchema9(at: url)
            let repo = try GrdbPassRepository(dbQueue: GrdbDatabaseFactory.open(at: url))
            let id = try await store(pass(), repo)
            #expect(try await load(id, repo).localizedImages == pass().localizedImages)
        }
    }

    @Test func aFailedMigrationChangesNothing() async throws {
        try await withDatabase { url in
            try await makeSchema9(at: url)
            let earlier = try DatabaseQueue(path: url.path)
            try await earlier.write {
                try $0.execute(
                    sql: "CREATE TRIGGER stop BEFORE UPDATE ON schema_meta BEGIN SELECT RAISE(ABORT, 'stop'); END")
            }
            #expect(throws: (any Error).self) { _ = try GrdbDatabaseFactory.open(at: url) }
            let left = try await earlier.read { db in
                (try db.tableExists(Schema.Tables.passLocalizedImages), try GrdbDatabaseFactory.readVersion(db))
            }
            #expect(!left.0)
            #expect(left.1 == 9)
        }
    }

    private static let badImages: [(role: String, value: any DatabaseValueConvertible & Sendable)] = [
        ("icon", Data("GIF89a, not a PNG, though long enough".utf8)),
        ("strip", png(width: 5000, height: 5000)),
        ("footer", 7),
        ("thumbnail", "text"),
    ]

    @Test func aStoredImageTheParserWouldNotKeepIsSkipped() async throws {
        try await withDatabase { url in
            let queue = try GrdbDatabaseFactory.open(at: url)
            let repo = try GrdbPassRepository(dbQueue: queue)
            let id = try await store(pass(), repo)
            try await queue.write { db in
                for (role, value) in Self.badImages {
                    try db.execute(
                        sql: "INSERT INTO pass_images (pass_id, role, bytes) VALUES (?, ?, ?)",
                        arguments: [id.value, role, value])
                    try db.execute(
                        sql: """
                            INSERT INTO pass_localized_images (pass_id, locale_tag, role, bytes)
                            VALUES (?, 'fr', ?, ?)
                            """, arguments: [id.value, role, value])
                }
                try db.execute(
                    sql: "INSERT INTO pass_images (pass_id, role, bytes) VALUES (?, 'logo', ?)",
                    arguments: [id.value, png()])
            }
            let loaded = try await load(id, repo)
            #expect(loaded.images.keys.map(\.dbValue) == ["logo"])
            #expect(loaded.localizedImages[PassLocale("fr")] == nil)
            #expect(loaded.localizedImages.count == 3)
        }
    }

    @Test func storedImagesKeepSixtyFourLocales() async throws {
        try await withDatabase { url in
            let queue = try GrdbDatabaseFactory.open(at: url)
            let repo = try GrdbPassRepository(dbQueue: queue)
            let id = try await store(pass(), repo)
            try await queue.write { db in
                for index in 0..<70 {
                    try db.execute(
                        sql: """
                            INSERT INTO pass_localized_images (pass_id, locale_tag, role, bytes)
                            VALUES (?, ?, 'logo', ?)
                            """, arguments: [id.value, "x\(index)", png()])
                }
            }
            #expect(try await load(id, repo).localizedImages.count == ParserConfig.defaultMaxLocaleCount)
        }
    }
}

/// A PNG header declaring the given sides, which is all storage reads.
func png(width: UInt32 = 2, height: UInt32 = 2) -> Data {
    var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]
    bytes += Array("IHDR".utf8)
    for side in [width, height] { withUnsafeBytes(of: side.bigEndian) { bytes += $0 } }
    bytes += [8, 6, 0, 0, 0]
    return Data(bytes)
}
