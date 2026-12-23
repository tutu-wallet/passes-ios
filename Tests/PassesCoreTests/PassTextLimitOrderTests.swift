import Foundation
import Testing

@testable import PassesCore

/// One test per place that uses pass text: the limit is applied first.
@Suite("Pass text limits come first", .serialized)
struct PassTextLimitOrderTests {
    /// One letter under a run of two alternating blocks of marks.
    static func marks(_ count: Int) -> String {
        var text = String.UnicodeScalarView("a".unicodeScalars)
        for index in 0..<count { text.append(index < count / 2 ? "\u{0301}" : "\u{0316}") }
        return String(text)
    }

    private static let huge = marks(300_000)
    private static let boundMilliseconds = 3000.0

    /// Only `body` is measured, so callers build their input first.
    private func within<T>(_ body: () -> T) -> T {
        let start = threadCPUMilliseconds()
        let result = body()
        let cpu = threadCPUMilliseconds() - start
        #expect(cpu < Self.boundMilliseconds, "cpu=\(cpu)ms")
        return result
    }

    private func parseWithin(_ archive: Data, config: ParserConfig = ParserConfig()) -> ParseResult {
        let parser = PassParserFactory.create(config: config)
        return within { parser.parse(source: .bytes(archive)) }
    }

    private func passJsonArchive(_ json: [UInt8]) -> Data {
        passArchive([ZipBuilder.File(passJsonFileName, json)])
    }

    @Test func aMarkRunAtTheLimitIsBoundedAndOneMoreIsNot() {
        #expect(TextBounds.hasBoundedMarkRuns(Self.marks(30)))
        #expect(!TextBounds.hasBoundedMarkRuns(Self.marks(31)))
        #expect(!TextBounds.hasBoundedMarkRuns(String(repeating: "\u{0F73}", count: 31)))
        #expect(TextBounds.hasBoundedMarkRuns(String(repeating: "e\u{0301}\u{0316}", count: 1000)))
    }

    @Test func stringsKeyOverTheCapIsRefused() {
        let result = parseWithin(stringsArchive([("en", "\"\(Self.huge)\" = \"v\";")]))
        #expect(result == limit(.valueLength))
    }

    @Test func stringsKeysWithLongMarkRunsAreLeftOut() {
        let body = (0..<120).map { "\"\($0)\(Self.marks(8000))\" = \"v\";" }.joined() + "\"kept\" = \"v\";"
        let result = parseWithin(stringsArchive([("en", body)]))
        guard case .success(let parsed) = result else {
            Issue.record("expected success")
            return
        }
        #expect(parsed.pass.locales[PassLocale("en")]?.entries == ["kept": "v"])
    }

    @Test func localeNameOverTheByteCapIsRefused() {
        let result = parseWithin(stringsArchive([(Self.marks(20_000), "")]))
        #expect(result == limit(.nameLength))
    }

    @Test func archiveEntryNameOverTheByteCapIsRefused() {
        let atCap = String(repeating: "n", count: ZipStreamReader.maxNameBytes - 4) + ".png"
        let over = "n" + atCap
        let json = ZipBuilder.File(passJsonFileName, PkpassFixtures.passJson())
        guard case .success = parsePass([json, ZipBuilder.File(atCap, "x")]) else {
            Issue.record("a name at the cap should parse")
            return
        }
        #expect(parsePass([json, ZipBuilder.File(over, "x")]) == limit(.nameLength))
    }

    @Test(arguments: ["", "\\u0301"])
    func jsonKeyOverTheByteCapIsRefused(escape: String) {
        let key = escape.isEmpty ? Self.huge : String(repeating: escape, count: 100_000)
        let result = parseWithin(passJsonArchive(PkpassFixtures.passJson(extra: ",\"\(key)\":1")))
        #expect(result == limit(.nameLength))
    }

    @Test func jsonKeyByteCapIsExactAndSeesNestedKeys() {
        func nested(_ key: String) -> [UInt8] {
            PkpassFixtures.passJson(extra: ",\"userInfo\":{\"a\":[{\"\(key)\":1}]}")
        }
        let atCap = String(repeating: "k", count: TextBounds.maxKeyBytes)
        #expect(enforceJsonLimits(nested(atCap), config: ParserConfig()) == nil)
        #expect(enforceJsonLimits(nested(atCap + "k"), config: ParserConfig()) == .textTooLong(limit: .nameLength))
        #expect(
            enforceJsonLimits(nested(Self.marks(31)), config: ParserConfig()) == .textTooLong(limit: .nameLength))
    }

    @Test func jsonKeyCountIsCapped() {
        func keys(_ count: Int) -> [UInt8] {
            [UInt8](("{" + (0..<count).map { "\"\($0)\":\"v,\"" }.joined(separator: ",") + "}").utf8)
        }
        let max = ParserConfig.defaultMaxJsonKeys
        #expect(enforceJsonLimits(keys(max), config: ParserConfig()) == nil)
        #expect(enforceJsonLimits(keys(max + 1), config: ParserConfig()) == .textTooLong(limit: .jsonKeyCount))
        let extra = ",\"userInfo\":{" + (0..<max).map { "\"\($0)\":1" }.joined(separator: ",") + "}"
        let file = ZipBuilder.File(passJsonFileName, PkpassFixtures.passJson(extra: extra))
        #expect(parsePass([file]) == limit(.jsonKeyCount))
    }

    /// As many long keys as the caps allow, alike but for a few characters.
    @Test func keysAtBothCapsParse() {
        let head = String(repeating: "p", count: 100)
        let tail = String(repeating: "p", count: 900)
        let keys = (0..<ParserConfig.defaultMaxJsonKeys - 16).map { "\"\(head)\(10_000 + $0)\(tail)\":1" }
        let extra = ",\"userInfo\":{" + keys.joined(separator: ",") + "}"
        let archive = passJsonArchive(PkpassFixtures.passJson(extra: extra))
        let result = parseWithin(archive, config: ParserConfig(maxEntryBytes: 8 * 1024 * 1024))
        guard case .success = result else {
            Issue.record("expected success, got \(result)")
            return
        }
    }

    @Test func manifestKeyWithALongMarkRunIsRefused() {
        let manifest = ZipBuilder.File(manifestFileName, "{\"\(Self.marks(400))\":\"\"}")
        let json = ZipBuilder.File(passJsonFileName, PkpassFixtures.passJson())
        let archive = ZipBuilder.build([json, manifest])
        let result = PassParserFactory.create().parse(source: .bytes(Data(archive)))
        #expect(result == .malformed(reason: .invalidManifest))
    }

    @Test func longLookedUpValuesAreIgnored() throws {
        let alignment = PassText(alignment: Self.huge)
        let encoding = PassText(encoding: Self.huge)
        let format = PassText(format: Self.huge)
        for (text, barcodeKept) in [(alignment, true), (encoding, false), (format, false)] {
            let result = parseWithin(passJsonArchive([UInt8](text.json.utf8)))
            guard case .success(let parsed) = result else {
                Issue.record("expected success")
                return
            }
            #expect((parsed.pass.barcode != nil) == barcodeKept)
        }
        let huge = Self.huge
        #expect(within { BarcodeMessageEncoding.of(huge) } == nil)
    }

    @Test func aLongMarkRunIsReturnedAsItIs() {
        let strings = LocalizedStrings(entries: ["k": "v"])
        let raw = Self.huge
        let found = within { strings.lookupOrSelf(raw) }
        #expect(found.utf8.count == raw.utf8.count)
        #expect(strings.lookupOrSelf("k") == "v")
    }
}

/// CPU time burned on the calling thread, which unlike wall clock ignores a busy machine.
private func threadCPUMilliseconds() -> Double {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return Double(time.tv_sec) * 1000 + Double(time.tv_nsec) / 1_000_000
}
