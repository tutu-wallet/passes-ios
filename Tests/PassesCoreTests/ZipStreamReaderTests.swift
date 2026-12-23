import Foundation
import Testing

@testable import PassesCore

private typealias Entry = ZipFixture.Entry

private func limits(
    archive: Int64 = 1 << 30, total: Int64 = 1 << 30, entry: Int64 = 1 << 30, entries: Int = 1000,
    directories: Int? = nil
) -> ZipStreamLimits {
    ZipStreamLimits(
        maxArchiveBytes: archive, maxInflatedBytes: total, maxEntryBytes: entry, maxEntries: entries,
        maxDirectoryEntries: directories)
}

private struct Outcome {
    let result: ZipReadResult
    let entries: [ZipStreamEntry]
}

private func read(
    _ source: ZipSource, _ caps: ZipStreamLimits = limits(),
    handling: (String) -> ZipEntryHandling = { _ in .deliver() }
) -> Outcome {
    var entries: [ZipStreamEntry] = []
    let result = ZipStreamReader(limits: caps).read(source, handling: handling) { entry in
        entries.append(entry)
        return .proceed
    }
    return Outcome(result: result, entries: entries)
}

private func read(
    _ bytes: [UInt8], _ caps: ZipStreamLimits = limits(),
    handling: (String) -> ZipEntryHandling = { _ in .deliver() }
) -> Outcome {
    read(.data(Data(bytes)), caps, handling: handling)
}

private func rejection(_ result: ZipReadResult) -> ZipRejection? {
    if case .rejected(let reason, _) = result { return reason }
    return nil
}

/// One of each supported shape, small enough to cut and flip exhaustively.
private let mixed: [Entry] = [
    Entry("stored.txt", [UInt8]("stored bytes".utf8)),
    Entry("dir/"),
    Entry("deflated.txt", [UInt8](repeating: 7, count: 300), deflated: true),
    Entry("signed.bin", ZipFixture.noise(90), descriptor: .signed),
    Entry("unsigned.bin", ZipFixture.noise(70, seed: 2), descriptor: .unsigned),
    Entry("empty", [], descriptor: .signed),
]

private func expectContents(_ outcome: Outcome, _ entries: [Entry], sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(outcome.result == .completed(entries: entries.count), sourceLocation: sourceLocation)
    #expect(outcome.entries.map { [UInt8]($0.name.utf8) } == entries.map(\.name), sourceLocation: sourceLocation)
    let contents = outcome.entries.map { $0.data.map { [UInt8]($0) } }
    #expect(contents == entries.map(\.content), sourceLocation: sourceLocation)
}

@Suite("ZipStreamReader reading")
struct ZipStreamReaderReadingTests {
    @Test func readsEveryShapeFromDataStreamAndFileHandle() throws {
        let bytes = ZipFixture.zip(mixed)
        expectContents(read(bytes), mixed)
        expectContents(read(.stream(ScriptedStream(bytes))), mixed)
        expectContents(read(.stream(InputStream(data: Data(bytes)))), mixed)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try (Data("skip".utf8) + Data(bytes)).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let handle = try FileHandle(forReadingFrom: url)
        try handle.seek(toOffset: 4)
        expectContents(read(.fileHandle(handle)), mixed)
        #expect(try handle.offset() == UInt64(bytes.count + 4))
        try handle.close()
        #expect(rejection(read(.fileHandle(handle)).result) == .sourceUnreadable)
    }

    @Test func readsDataSliceWithNonZeroStartIndex() {
        let padded = Data([9, 9, 9]) + Data(ZipFixture.zip(mixed))
        expectContents(read(.data(padded.dropFirst(3))), mixed)
    }

    @Test func emptyArchiveCompletes() {
        #expect(read(ZipFixture.zip([])).result == .completed(entries: 0))
    }

    @Test func inputSplitAtEveryByte() {
        let bytes = ZipFixture.zip(mixed)
        for split in 1..<bytes.count {
            expectContents(read(.stream(ScriptedStream(bytes, firstRead: split))), mixed)
        }
        for chunk in [1, 2, 3, 5, 7, 11, 13] {
            expectContents(read(.stream(ScriptedStream(bytes, chunk: chunk))), mixed)
        }
    }

    @Test func holdsNoMoreOfTheArchiveThanItHasReached() {
        let entries = (0..<20).map { Entry("\($0)", ZipFixture.noise(100_000, seed: UInt64($0))) }
        let stream = ScriptedStream(ZipFixture.zip(entries))
        var seen = 0
        _ = ZipStreamReader(limits: limits()).read(.stream(stream)) { _ in
            seen += 1
            #expect(stream.pulled <= seen * 100_100 + ArchiveByteReader.capacity)
            return .proceed
        }
        #expect(seen == 20)
    }

    @Test func stopEndsTheReadAndLeavesTheRestUnread() {
        var bytes = ZipFixture.zip([Entry("a", [1]), Entry("b", ZipFixture.noise(100_000))])
        bytes.removeLast(50_000)
        let stream = ScriptedStream(bytes)
        let result = ZipStreamReader(limits: limits()).read(.stream(stream)) { _ in .stop }
        #expect(result == .stopped(entries: 1))
        #expect(stream.pulled <= ArchiveByteReader.capacity)
        #expect(!stream.closed)
    }

    @Test func handlerErrorPropagates() {
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            _ = try ZipStreamReader(limits: limits()).read(.data(Data(ZipFixture.zip(mixed)))) { _ in throw Boom() }
        }
    }

    @Test func streamIsOpenedAndLeftOpen() {
        for bytes in [ZipFixture.zip(mixed), [0, 1, 2, 3, 4]] {
            let stream = ScriptedStream(bytes)
            _ = read(.stream(stream))
            #expect(stream.opened)
            #expect(!stream.closed)
        }
    }

    @Test func callerStreamFailureAnywhereIsSourceUnreadable() {
        let bytes = ZipFixture.zip(mixed)
        for point in 0...bytes.count {
            let outcome = read(.stream(ScriptedStream(bytes, failAfter: point)))
            #expect(rejection(outcome.result) == .sourceUnreadable, "after \(point)")
        }
    }

    @Test func descriptionsAndDumpsLeaveOutTheName() {
        let entry = read(ZipFixture.zip([Entry("secret.txt", [1])])).entries[0]
        var dumped = ""
        dump(entry, to: &dumped)
        for text in ["\(entry)", String(reflecting: entry), "\([entry])", dumped] {
            #expect(!text.contains("secret"))
        }
    }
}

@Suite("ZipStreamReader refusals")
struct ZipStreamReaderRefusalTests {
    @Test func everyTruncationPointIsReported() {
        let built = ZipFixture.build(mixed, end: { $0.comment = [UInt8]("note".utf8) })
        expectContents(read(built.bytes), mixed)
        for length in 0..<built.bytes.count {
            let outcome = read([UInt8](built.bytes.prefix(length)))
            let expected: ZipRejection = length < 4 ? .notAZipArchive : .truncated
            #expect(rejection(outcome.result) == expected, "length \(length)")
        }
        // Cut exactly between entries: everything before the cut was fine, and it is still refused.
        for (index, offset) in built.localOffsets.enumerated().dropFirst() {
            let outcome = read([UInt8](built.bytes.prefix(offset)))
            #expect(outcome.result == .rejected(.truncated, entries: index))
        }
    }

    @Test func centralDirectoryMustMatchTheEntries() {
        let entries = [Entry("a", [1]), Entry("b", [2, 2])]
        let edits: [(String, (inout [ZipFixture.Central]) -> Void)] = [
            ("extra", { $0.append($0[1]) }),
            ("missing last", { $0.removeLast() }),
            ("missing all", { $0.removeAll() }),
            ("renamed", { $0[1].name = [UInt8]("c".utf8) }),
            ("reordered", { $0.swapAt(0, 1) }),
            ("method", { $0[0].method = 8 }),
            ("crc", { $0[0].crc ^= 1 }),
            ("compressed size", { $0[0].compressedSize += 1 }),
            ("size", { $0[0].size += 1 }),
            ("offset", { $0[1].offset += 1 }),
        ]
        for (label, edit) in edits {
            // The end record keeps the true count, so only the directory itself is at fault.
            let built = ZipFixture.build(
                entries, central: edit,
                end: {
                    $0.entries = 2
                    $0.entriesOnDisk = 2
                })
            let outcome = read(built.bytes)
            #expect(outcome.result == .rejected(.centralDirectoryMismatch, entries: 2), "\(label)")
        }
    }

    @Test(arguments: [0, 1])
    func everyEntryMustBeListed(listed: Int) {
        let built = ZipFixture.build(
            [Entry("a", [1]), Entry("b", [2, 2])], central: { $0.removeLast($0.count - listed) },
            end: {
                $0.entries = 2
                $0.entriesOnDisk = 2
            })
        #expect(read(built.bytes).result == .rejected(.centralDirectoryMismatch, entries: 2))
    }

    @Test func endRecordMustMatchTheDirectory() {
        let edits: [(inout ZipFixture.End) -> Void] = [
            { $0.entries += 1 }, { $0.entriesOnDisk += 1 }, { $0.directorySize += 1 }, { $0.directoryOffset += 1 },
        ]
        for edit in edits {
            let outcome = read(ZipFixture.build([Entry("a", [1])], end: edit).bytes)
            #expect(rejection(outcome.result) == .centralDirectoryMismatch)
        }
    }

    @Test func bytesOutsideTheArchiveAreRefused() {
        let bytes = ZipFixture.zip(mixed)
        #expect(rejection(read([0] + bytes).result) == .notAZipArchive)
        #expect(rejection(read([UInt8]("not a zip".utf8)).result) == .notAZipArchive)
        let directoryOnly = ZipFixture.build([Entry("a", [1])])
        let tail = [UInt8](directoryOnly.bytes.dropFirst(directoryOnly.directoryOffset))
        #expect(rejection(read(tail).result) == .notAZipArchive)
    }

    @Test(arguments: [false, true])
    func checksumAndSizesAreCheckedForEveryEntry(drain: Bool) {
        let content = [UInt8](repeating: 5, count: 100)
        var cases: [(Entry, ZipRejection)] = []
        for (deflated, descriptor): (Bool, ZipFixture.Descriptor) in [
            (false, .none), (true, .none), (true, .signed), (true, .unsigned),
        ] {
            let good = Entry("a", content, deflated: deflated, descriptor: descriptor)
            var bad = good
            bad.crc = ZipFixture.checksum(content) ^ 1
            cases.append((bad, .checksumMismatch))
            for delta in [-1, 1] {
                bad = good
                bad.size = content.count + delta
                cases.append((bad, .sizeMismatch))
                bad = good
                bad.compressedSize = (good.deflated ? ZipFixture.deflate(content).count : content.count) + delta
                cases.append((bad, .sizeMismatch))
            }
        }
        var huge = Entry("a", content, deflated: true)
        huge.size = 0xFFFF_FFFE
        cases.append((huge, .sizeMismatch))
        for (index, (entry, expected)) in cases.enumerated() {
            let outcome = read(
                ZipFixture.zip([entry]), limits(entry: 200),
                handling: { _ in drain ? .drain() : .deliver() })
            #expect(outcome.result == .rejected(expected, entries: 0), "case \(index)")
        }
    }

    @Test func declaredSizeStreamStillWantingInputIsRefused() {
        let content = [UInt8](repeating: 0, count: 3 * ArchiveByteReader.capacity)
        for short in 1...8 {
            var entry = Entry("a", content, deflated: true)
            entry.compressedSize = ZipFixture.deflate(content).count - short
            #expect(rejection(read(ZipFixture.zip([entry])).result) == .sizeMismatch, "\(short)")
        }
    }

    @Test func brokenDeflateStreamsAreRefused() {
        for payload: [UInt8] in [[0x07, 0, 0, 0], [0x01, 5, 0, 0, 0], [0xFF, 0xFF, 0xFF]] {
            var entry = Entry("a", [1], deflated: true)
            entry.payload = payload
            #expect(rejection(read(ZipFixture.zip([entry])).result) == .notAZipArchive)
        }
    }

    @Test func unsafeNamesAreRefused() {
        let names = [
            "", "/", "//", "../a", "a/../b", "..", ".", "a/./b", "a//b", "/abs", "a\\b", "C:\\x", "C:x", "../up/",
            "../\u{301}a", "a\\\u{301}b", "C:\u{301}", "a\0",
            "..\0", "a\0.pkpass", "a\u{1}", "a\nb", "a\u{1F}", "a\u{7F}",
        ]
        for name in names {
            let outcome = read(ZipFixture.zip([Entry(name, [1])]))
            #expect(outcome.result == .rejected(.unsafeEntryName, entries: 0), "\(name)")
        }
        for name in ["a", "a/", "a/b.txt", "..a", "a..", ".hidden", "en.lproj/", "a b", "a~", "a\u{80}"] {
            #expect(read(ZipFixture.zip([Entry(name)])).result == .completed(entries: 1), "\(name)")
        }
    }

    @Test func namesOverTheLengthLimitAreRefused() {
        let limit = ZipStreamReader.maxNameBytes
        for unit in ["a", "\u{E9}"] {
            let longest = String(repeating: unit, count: limit / unit.utf8.count)
            #expect(read(ZipFixture.zip([Entry(longest)])).result == .completed(entries: 1))
            #expect(rejection(read(ZipFixture.zip([Entry(longest + "a")])).result) == .unsafeEntryName)
        }
    }

    @Test func namesMustBeStrictUTF8() {
        for bytes: [UInt8] in [[0xFF], [0xC0, 0xAF], [0xED, 0xA0, 0x80], [0x61, 0xC3], [0xE9]] {
            for flags in [0, 0x800] {
                var entry = Entry("x", [1])
                entry.name = bytes
                entry.flags = flags
                #expect(rejection(read(ZipFixture.zip([entry])).result) == .undecodableEntryName)
            }
        }
        #expect(rejection(read(ZipFixture.zip([Entry("\u{FEFF}a")])).result) == .unsafeEntryName)
    }

    @Test func duplicateNamesAreRefused() {
        for (first, second) in [("a", "a"), ("d/", "d/"), ("\u{E9}", "e\u{301}")] {
            let outcome = read(ZipFixture.zip([Entry(first), Entry(second)]))
            #expect(outcome.result == .rejected(.duplicateEntryName, entries: 1))
        }
        #expect(read(ZipFixture.zip([Entry("a"), Entry("A")])).result == .completed(entries: 2))
    }

    @Test func unsupportedFeaturesAreNamed() {
        func expect(
            _ feature: ZipUnsupportedFeature, _ bytes: [UInt8], sourceLocation: SourceLocation = #_sourceLocation
        ) {
            #expect(rejection(read(bytes).result) == .unsupported(feature), sourceLocation: sourceLocation)
        }
        let plain = Entry("a", [1])
        func entry(_ edit: (inout Entry) -> Void) -> [UInt8] {
            var copy = plain
            edit(&copy)
            return ZipFixture.zip([copy])
        }
        func central(_ edit: @escaping (inout ZipFixture.Central) -> Void) -> [UInt8] {
            ZipFixture.build([plain], central: { edit(&$0[0]) }).bytes
        }
        func end(_ edit: @escaping (inout ZipFixture.End) -> Void) -> [UInt8] {
            ZipFixture.build([plain], end: edit).bytes
        }
        let zip64Extra = ZipFixture.u16(1) + ZipFixture.u16(8) + [UInt8](repeating: 0, count: 8)
        for flag in [0x1, 0x40, 0x2000] {
            expect(.encryption, entry { $0.flags = flag })
            expect(.encryption, central { $0.flags = flag })
        }
        expect(.zip64, entry { $0.compressedSize = 0xFFFF_FFFF })
        expect(.zip64, entry { $0.size = 0xFFFF_FFFF })
        for descriptor in [ZipFixture.Descriptor.signed, .unsigned] {
            var widened = Entry("a", [1], descriptor: descriptor)
            widened.extra = [9, 9, 1, 0, 0] + zip64Extra
            expect(.zip64, ZipFixture.zip([widened]))
        }
        expect(.zip64, central { $0.compressedSize = 0xFFFF_FFFF })
        expect(.zip64, central { $0.size = 0xFFFF_FFFF })
        expect(.zip64, central { $0.offset = 0xFFFF_FFFF })
        expect(.zip64, central { $0.disk = 0xFFFF })
        expect(.zip64, end { $0.entries = 0xFFFF })
        expect(.zip64, end { $0.entriesOnDisk = 0xFFFF })
        expect(.zip64, end { $0.directoryOffset = 0xFFFF_FFFF })
        expect(.zip64, end { $0.directorySize = 0xFFFF_FFFF })
        let built = ZipFixture.build([plain])
        var zip64End = built.bytes
        zip64End.replaceSubrange(zip64End.count - 22..<zip64End.count - 18, with: ZipFixture.u32(0x0606_4B50))
        expect(.zip64, zip64End)
        expect(.multiDisk, central { $0.disk = 1 })
        expect(.multiDisk, end { $0.disk = 1 })
        expect(.multiDisk, end { $0.directoryDisk = 1 })
        expect(.multiDisk, ZipFixture.u32(0x0807_4B50) + built.bytes)
        for method in [1, 9, 12, 14, 93, 99] {
            expect(.compressionMethod, entry { $0.method = method })
        }
        for descriptor in [ZipFixture.Descriptor.signed, .unsigned] {
            var stored = Entry("a", [1], descriptor: descriptor)
            stored.method = 0
            stored.payload = [1]
            expect(.storedDataDescriptor, ZipFixture.zip([stored]))
        }
    }

    @Test func redundantZip64FieldIsIgnored() {
        let field = ZipFixture.u16(1) + ZipFixture.u16(8) + [UInt8](repeating: 0, count: 8)
        var local = Entry("a", [1], deflated: true)
        local.extra = field
        #expect(read(ZipFixture.zip([local])).result == .completed(entries: 1))
        let listed = ZipFixture.build([Entry("a", [1])], central: { $0[0].extra = field })
        #expect(read(listed.bytes).result == .completed(entries: 1))
    }

    @Test func randomDamageNeverTraps() {
        let good = ZipFixture.zip(mixed)
        var generator = SeededGenerator(state: 42)
        var refused = 0
        for round in 0..<20_000 {
            var bytes = good
            for _ in 0...(round % 4) {
                let at = Int.random(in: 0..<bytes.count, using: &generator)
                bytes[at] = UInt8.random(in: 0...255, using: &generator)
            }
            let outcome = read(bytes, limits(total: 4096, entry: 2048, entries: 8))
            if rejection(outcome.result) != nil { refused += 1 }
            #expect(outcome.entries.reduce(0) { $0 + ($1.data?.count ?? 0) } <= 4096)
        }
        #expect(refused > 10_000)
        for round in 0..<2_000 {
            let noise = ZipFixture.noise(round % 200, seed: UInt64(round))
            #expect(rejection(read([0x50, 0x4B, 0x03, 0x04] + noise).result) != nil)
        }
    }
}

@Suite("ZipStreamReader caps")
struct ZipStreamReaderCapTests {
    private let cap: Int64 = 100_000

    /// Drives the walk directly to see how far it got before refusing.
    private func walk(
        _ bytes: [UInt8], _ caps: ZipStreamLimits, handling: ZipEntryHandling
    ) -> (rejection: ZipRejection?, inflated: Int64, pulled: Int64) {
        let walk = ZipWalk(source: .data(Data(bytes)), limits: caps)
        while true {
            switch walk.next(handling: { _ in handling }) {
            case .entry: continue
            case .finished: return (nil, walk.inflatedBytes, walk.pulledBytes)
            case .refused(let reason): return (reason, walk.inflatedBytes, walk.pulledBytes)
            }
        }
    }

    @Test(arguments: [ZipEntryHandling.deliver(), .drain()])
    func bombIsStoppedMidInflate(handling: ZipEntryHandling) {
        let content = [UInt8](repeating: 0, count: 64 << 20)
        for descriptor in [ZipFixture.Descriptor.none, .signed] {
            var bomb = ZipFixture.Entry("bomb", content, deflated: true, descriptor: descriptor)
            // A small declared size must not be what the cap is judged on.
            if descriptor == .none { bomb.size = 10 }
            let bytes = ZipFixture.zip([bomb])
            #expect(bytes.count > ArchiveByteReader.capacity)
            for (caps, limit) in [(limits(entry: cap), ZipLimit.entrySize), (limits(total: cap), .inflatedSize)] {
                let outcome = walk(bytes, caps, handling: handling)
                #expect(outcome.rejection == .limitExceeded(limit))
                #expect(outcome.inflated == cap + 1)
                #expect(outcome.pulled <= Int64(ArchiveByteReader.capacity))
            }
        }
    }

    @Test func storedEntryIsStoppedAtTheCap() {
        let bytes = ZipFixture.zip([Entry("a", ZipFixture.noise(500_000))])
        let outcome = walk(bytes, limits(entry: 1000), handling: .deliver())
        #expect(outcome.rejection == .limitExceeded(.entrySize))
        #expect(outcome.inflated == 1001)
        #expect(outcome.pulled <= Int64(ArchiveByteReader.capacity))
    }

    @Test(arguments: [false, true])
    func entryAndTotalCapsAreInclusive(deflated: Bool) {
        let entries = [
            Entry("a", [UInt8](repeating: 1, count: 100), deflated: deflated),
            Entry("d/", [UInt8](repeating: 2, count: 100), deflated: deflated),
            Entry("b", [UInt8](repeating: 3, count: 100), deflated: deflated),
        ]
        let bytes = ZipFixture.zip(entries)
        #expect(read(bytes, limits(total: 300, entry: 100)).result == .completed(entries: 3))
        #expect(read(bytes, limits(entry: 99)).result == .rejected(.limitExceeded(.entrySize), entries: 0))
        // Drained entries and directory payloads count towards the total too.
        let drained = read(bytes, limits(total: 299), handling: { _ in .drain() })
        #expect(drained.result == .rejected(.limitExceeded(.inflatedSize), entries: 2))
    }

    @Test func oneEntryCanHaveItsOwnCap() {
        let entries = [
            Entry("big", [UInt8](repeating: 1, count: 5000), deflated: true),
            Entry("small", [UInt8](repeating: 2, count: 100)),
        ]
        let bytes = ZipFixture.zip(entries)
        for drain in [false, true] {
            func handling(_ big: Int64?, _ small: Int64?) -> (String) -> ZipEntryHandling {
                { name in
                    let own = name == "big" ? big : small
                    return drain ? .drain(maxBytes: own) : .deliver(maxBytes: own)
                }
            }
            let raised = read(bytes, limits(entry: 100), handling: handling(5000, nil))
            #expect(raised.result == .completed(entries: 2))
            let lowered = read(bytes, limits(entry: 5000), handling: handling(nil, 99))
            #expect(lowered.result == .rejected(.limitExceeded(.entrySize), entries: 1))
            let total = read(bytes, limits(total: 4000, entry: 100), handling: handling(.max, nil))
            #expect(total.result == .rejected(.limitExceeded(.inflatedSize), entries: 0))
        }
    }

    @Test func handlingDecidesFromTheNameWhetherBytesAreKept() {
        var asked: [String] = []
        let outcome = read(
            ZipFixture.zip(mixed),
            handling: { name in
                asked.append(name)
                return name == "signed.bin" ? .deliver() : .drain()
            })
        #expect(asked == outcome.entries.map(\.name))
        #expect(outcome.entries.filter { $0.data != nil }.map(\.name) == ["signed.bin"])
        #expect(outcome.entries.map(\.byteCount) == mixed.map { Int64($0.content.count) })
        #expect(outcome.entries.map(\.isDirectory) == [false, true, false, false, false, false])
    }

    @Test func entryCountsAreCapped() {
        let bytes = ZipFixture.zip([Entry("a"), Entry("d/"), Entry("b"), Entry("e/")])
        #expect(read(bytes, limits(entries: 2)).result == .completed(entries: 4))
        #expect(read(bytes, limits(entries: 1)).result == .rejected(.limitExceeded(.entryCount), entries: 2))
        #expect(
            read(bytes, limits(entries: 2, directories: 1)).result
                == .rejected(.limitExceeded(.directoryEntryCount), entries: 3))
    }

    @Test func archiveCapIsInclusiveAndBoundsWhatIsRead() {
        let bytes = ZipFixture.zip([Entry("a", [1]), Entry("b", ZipFixture.noise(100_000))])
        let size = Int64(bytes.count)
        let over = ZipReadResult.rejected(.limitExceeded(.archiveSize), entries: 0)
        #expect(read(bytes, limits(archive: size)).result == .completed(entries: 2))
        #expect(read(.stream(ScriptedStream(bytes)), limits(archive: size)).result == .completed(entries: 2))
        #expect(read(bytes, limits(archive: size - 1)).result == over)

        let hinted = ScriptedStream(bytes)
        #expect(read(.stream(hinted, sizeHintBytes: size), limits(archive: size - 1)).result == over)
        #expect(!hinted.opened && hinted.pulled == 0)

        // A hint that understates, or none, leaves the streaming bound.
        for hint: Int64? in [nil, 1] {
            let stream = ScriptedStream(bytes)
            let outcome = read(.stream(stream, sizeHintBytes: hint), limits(archive: 1000))
            #expect(outcome.result == .rejected(.limitExceeded(.archiveSize), entries: 1))
            #expect(stream.pulled == 1001)
        }
    }

    @Test func extremeCapsNeitherTrapNorOverflow() {
        let bytes = ZipFixture.zip(mixed)
        let most = ZipStreamLimits(
            maxArchiveBytes: .max, maxInflatedBytes: .max, maxEntryBytes: .max, maxEntries: .max)
        expectContents(read(.stream(ScriptedStream(bytes)), most), mixed)
        let least = ZipStreamLimits(
            maxArchiveBytes: .min, maxInflatedBytes: .min, maxEntryBytes: .min, maxEntries: .min)
        #expect(rejection(read(bytes, least).result) == .limitExceeded(.archiveSize))
        #expect(rejection(read(bytes, limits(total: .min)).result) == .limitExceeded(.inflatedSize))
        #expect(rejection(read(bytes, limits(entry: .min)).result) == .limitExceeded(.entrySize))
        #expect(rejection(read(bytes, limits(entries: .min)).result) == .limitExceeded(.entryCount))
    }
}
