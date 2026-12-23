import Foundation
import Testing

@testable import PassesCore

private typealias Entry = ZipFixture.Entry

private let endSignature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]

private func result(_ bytes: [UInt8]) -> ZipReadResult {
    let limits = ZipStreamLimits(
        maxArchiveBytes: 1 << 20, maxInflatedBytes: 1 << 20, maxEntryBytes: 1 << 20, maxEntries: 8)
    return ZipStreamReader(limits: limits).read(.data(Data(bytes))) { _ in .proceed }
}

private func bundle(_ bytes: [UInt8]) -> BundleReadResult {
    PassBundleReaderFactory.create().read(source: .bytes(Data(bytes))) { _ in .proceed }
}

@Suite("ZipStreamReader reads one archive")
struct ZipStreamOneArchiveTests {
    private let one = ZipFixture.zip([Entry("a", [1])])
    private let mismatch = ZipReadResult.rejected(.centralDirectoryMismatch, entries: 1)
    private let mismatchAfterTwo = ZipReadResult.rejected(.centralDirectoryMismatch, entries: 2)

    @Test(arguments: [[0x00], [0x09], [0x0A], [0x0D], [0x20], [0x0D, 0x0A, 0x00, 0x20, 0x09]] as [[UInt8]])
    func paddingMayFollowTheEndRecord(padding: [UInt8]) {
        #expect(result(one + padding) == .completed(entries: 1))
        #expect(bundle(one + padding) == .completed(accepted: 0, skipped: 1))
    }

    @Test func commentAndPaddingTogetherFitALongestComment() {
        for comment in [0, 7] {
            let archive = ZipFixture.build(
                [Entry("a", [1])], end: { $0.comment = [UInt8](repeating: 0x20, count: comment) }
            ).bytes
            let most = [UInt8](repeating: 0x20, count: 65_535 - comment)
            #expect(result(archive + most) == .completed(entries: 1))
            #expect(result(archive + most + [0x20]) == .rejected(.notAZipArchive, entries: 1))
        }
    }

    @Test func nothingElseMayFollowTheEndRecord() {
        let refused = ZipReadResult.rejected(.notAZipArchive, entries: 1)
        for byte: UInt8 in [0x01, 0x08, 0x0B, 0x0C, 0x1F, 0x21, 0x41, 0x50, 0xFF] {
            #expect(result(one + [byte]) == refused, "\(byte)")
        }
        #expect(result(one + [UInt8](repeating: 0x20, count: 40_000) + [0x41]) == refused)
        #expect(result(one + ZipFixture.zip([Entry("b", [2])])) == refused)
        #expect(bundle(one + [0x41]) == .rejected(reason: .notAZipArchive, accepted: 0, skipped: 1))
    }

    @Test func noSecondEndRecordFollowsTheFirst() {
        func commented(_ comment: [UInt8]) -> [UInt8] {
            ZipFixture.build([Entry("a", [1])], end: { $0.comment = comment }).bytes
        }
        #expect(result(commented(ZipFixture.zip([Entry("b", [2])]))) == mismatch)
        #expect(result(commented([0x20] + endSignature)) == mismatch)
        #expect(result(commented(endSignature + [0x20])) == mismatch)
        // A comment length of 0x4B50 puts half the signature in the fixed fields.
        let straddling = [0x05, 0x06] + [UInt8](repeating: 0x20, count: 0x4B50 - 2)
        #expect(result(commented(straddling)) == mismatch)
        #expect(result(commented([UInt8]("An ordinary comment. PK".utf8))) == .completed(entries: 1))
    }

    @Test(arguments: [0x0605_4B50, 0x0606_4B50, 0x0706_4B50])
    func noEndSignatureSitsInTheDirectoryOrTheEndRecord(signature: Int) {
        func listed(_ edit: (inout ZipFixture.Central) -> Void) -> ZipReadResult {
            result(ZipFixture.build([Entry("a", [1]), Entry("b", [1])], central: { edit(&$0[0]) }).bytes)
        }
        let bytes = ZipFixture.u32(signature)
        for around in [0, 1, 16, 40] {
            let filler = [UInt8](repeating: 9, count: around)
            #expect(listed { $0.comment = filler + bytes } == mismatchAfterTwo)
            #expect(listed { $0.comment = bytes + filler } == mismatchAfterTwo)
            #expect(listed { $0.extra = [0x99, 0x99, UInt8(around + 4), 0] + filler + bytes } == mismatchAfterTwo)
            let end = ZipFixture.build([Entry("a", [1])], end: { $0.comment = filler + bytes })
            #expect(result(end.bytes) == mismatch)
        }
        #expect(listed { $0.externalAttributes = signature } == mismatchAfterTwo)
        #expect(listed { $0.comment = bytes.dropLast() + [0] } == .completed(entries: 2))
    }

    @Test func theUTF8FlagMustAgree() {
        for (local, central) in [(0x800, 0), (0, 0x800)] {
            var entry = Entry("\u{E9}", [1])
            entry.flags = local
            let built = ZipFixture.build([entry], central: { $0[0].flags = central })
            #expect(result(built.bytes) == mismatch)
        }
        var flagged = Entry("\u{E9}", [1])
        flagged.flags = 0x800
        #expect(result(ZipFixture.zip([flagged])) == .completed(entries: 1))
        #expect(result(ZipFixture.zip([Entry("\u{E9}", [1])])) == .completed(entries: 1))
    }

    @Test func aUnicodePathFieldMustRepeatTheName() {
        func field(_ name: String) -> [UInt8] {
            let data = [1] + ZipFixture.u32(Int(ZipFixture.checksum([UInt8]("a".utf8)))) + [UInt8](name.utf8)
            return ZipFixture.u16(0x7075) + ZipFixture.u16(data.count) + data
        }
        func local(_ extra: [UInt8]) -> ZipReadResult {
            var entry = Entry("a", [1])
            entry.extra = extra
            return result(ZipFixture.zip([entry]))
        }
        func central(_ extra: [UInt8]) -> ZipReadResult {
            result(ZipFixture.build([Entry("a", [1])], central: { $0[0].extra = extra }).bytes)
        }
        let short = ZipFixture.u16(0x7075) + ZipFixture.u16(2) + [1, 0]
        for extra in [field("b"), field("a.pkpass"), field(""), short, field("a") + field("b")] {
            #expect(local(extra) == .rejected(.centralDirectoryMismatch, entries: 0))
            #expect(central(extra) == mismatch)
        }
        #expect(local(field("a")) == .completed(entries: 1))
        #expect(central(field("a")) == .completed(entries: 1))
    }

    /// A stream can take input without producing output, so only the archive cap ends this one.
    @Test func theArchiveCapBoundsAReadThatProducesNothing() {
        var entry = Entry("a", [], deflated: true)
        entry.payload = Array(repeating: [0x00, 0x00, 0x00, 0xFF, 0xFF], count: 40_000).flatMap { $0 } + [0x03, 0x00]
        let bytes = ZipFixture.zip([entry])
        #expect(result(bytes) == .completed(entries: 1))
        // A stream with no size hint, so nothing but the running count can refuse it.
        let stream = ScriptedStream(bytes)
        let limits = ZipStreamLimits(
            maxArchiveBytes: 100_000, maxInflatedBytes: 1 << 20, maxEntryBytes: 1 << 20, maxEntries: 8)
        let outcome = ZipStreamReader(limits: limits).read(.stream(stream)) { _ in .proceed }
        #expect(outcome == .rejected(.limitExceeded(.archiveSize), entries: 0))
        #expect(stream.pulled == 100_001)
    }
}
