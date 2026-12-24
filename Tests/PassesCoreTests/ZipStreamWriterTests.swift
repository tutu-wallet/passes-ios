import Foundation
import Testing

@testable import PassesCore

private func limits(
    archive: Int64 = 1 << 30, total: Int64 = 1 << 30, entry: Int64 = 1 << 30, entries: Int = 100_000
) -> ZipStreamLimits {
    ZipStreamLimits(maxArchiveBytes: archive, maxInflatedBytes: total, maxEntryBytes: entry, maxEntries: entries)
}

private final class Output {
    var data = Data()
}

private func writer(
    _ output: Output, _ caps: ZipStreamLimits = limits(), ceilings: ZipCeilings = ZipCeilings()
) -> ZipStreamWriter {
    ZipStreamWriter(limits: caps, ceilings: ceilings) { output.data.append($0) }
}

private struct Item {
    let name: String
    let data: Data
    let compression: ZipCompression

    init(_ name: String, _ data: Data, _ compression: ZipCompression = .deflated) {
        self.name = name
        self.data = data
        self.compression = compression
    }
}

/// Larger than the writer's and reader's buffers, and not all of one byte.
private let large = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })

private let mixed: [Item] = [
    Item("z-first.bin", large, .stored), Item("a/second.bin", large), Item("empty-stored", Data(), .stored),
    Item("empty-deflated", Data()), Item("é 日本.txt", Data("text".utf8)),
]

private func archive(_ items: [Item], _ caps: ZipStreamLimits = limits()) throws -> Data {
    let output = Output()
    let zip = writer(output, caps)
    for item in items { try zip.add(item.name, data: item.data, compression: item.compression) }
    try zip.finish()
    return output.data
}

private func read(_ data: Data, _ caps: ZipStreamLimits = limits()) -> (ZipReadResult, [ZipStreamEntry]) {
    var entries: [ZipStreamEntry] = []
    let result = ZipStreamReader(limits: caps).read(.data(data)) { entry in
        entries.append(entry)
        return .proceed
    }
    return (result, entries)
}

private func holds(_ entries: [ZipStreamEntry], _ items: [Item]) -> Bool {
    entries.map(\.name) == items.map(\.name) && entries.map(\.data) == items.map(\.data)
}

/// The error `work` throws, when it is the writer's own.
private func refusal(_ work: () throws -> Void) -> ZipWriteError? {
    do {
        try work()
        return nil
    } catch {
        return error as? ZipWriteError
    }
}

private func temporaryFile(_ data: Data) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("zip-writer-\(UUID().uuidString)")
    try data.write(to: url)
    return url
}

/// Reads local headers only, front to back, as a reader that never looks at the central directory does.
private func readLocalHeaders(_ data: Data) throws -> [(name: String, method: Int, bytes: Data)] {
    let all = [UInt8](data)
    func number(_ at: Int, _ width: Int) -> Int { (0..<width).reduce(0) { $0 | Int(all[at + $1]) << (8 * $1) } }
    var at = 0
    var found: [(String, Int, Data)] = []
    while number(at, 4) == 0x0403_4B50 {
        let flags = number(at + 6, 2)
        let method = number(at + 8, 2)
        let nameEnd = at + 30 + number(at + 26, 2)
        let name = String(bytes: all[(at + 30)..<nameEnd], encoding: .utf8) ?? ""
        #expect(number(at + 28, 2) == 0)
        if method == 0 {
            #expect(flags & 8 == 0)
            let size = number(at + 18, 4)
            let bytes = Data(all[nameEnd..<(nameEnd + size)])
            #expect(number(at + 22, 4) == size)
            #expect(number(at + 14, 4) == Int(ZipFixture.checksum([UInt8](bytes))))
            found.append((name, method, bytes))
            at = nameEnd + size
        } else {
            #expect(flags & 8 != 0)
            let inflater = ZlibInflater()
            try inflater.reset()
            var input = Array(all[nameEnd...])
            var output = [UInt8](repeating: 0, count: 1 << 16)
            var out = Data()
            var used = 0
            var finished = false
            while !finished {
                let step = try input.withUnsafeMutableBufferPointer { source in
                    try output.withUnsafeMutableBufferPointer { target in
                        try inflater.step(
                            UnsafeMutableBufferPointer(rebasing: source[used...]), into: target)
                    }
                }
                out.append(contentsOf: output[0..<step.produced])
                used += step.consumed
                finished = step.finished
            }
            let descriptor = nameEnd + used
            #expect(number(descriptor, 4) == 0x0807_4B50)
            #expect(number(descriptor + 8, 4) == used)
            #expect(number(descriptor + 12, 4) == out.count)
            found.append((name, method, out))
            at = descriptor + 16
        }
    }
    #expect(number(at, 4) == 0x0201_4B50)
    return found
}

private struct SinkFailure: Error, Equatable {
    let id = 7
}

@Suite("ZIP stream writer")
struct ZipStreamWriterTests {
    @Test func theKernelReaderReadsBackEveryEntryInCallOrder() throws {
        let (result, entries) = read(try archive(mixed))
        #expect(result == .completed(entries: mixed.count))
        #expect(holds(entries, mixed))
    }

    @Test func aReaderOfLocalHeadersOnlyReadsStoredAndDeflatedEntries() throws {
        let found = try readLocalHeaders(try archive(mixed))
        #expect(found.map(\.name) == mixed.map(\.name))
        #expect(found.map(\.method) == mixed.map { $0.compression == .stored ? 0 : 8 })
        #expect(found.map(\.bytes) == mixed.map(\.data))
    }

    @Test func aFileGivesTheSameBytesAsItsData() throws {
        let url = try temporaryFile(large)
        defer { try? FileManager.default.removeItem(at: url) }
        for compression in ZipCompression.allCases {
            let output = Output()
            let zip = writer(output)
            try zip.add("f", contentsOf: url, compression: compression)
            try zip.finish()
            let same = try output.data == archive([Item("f", large, compression)])
            #expect(same)
        }
    }

    @Test func offsetsCountFromTheArchiveNotFromWhatTheSinkAlreadyHeld() throws {
        let prefix = Data("something written before".utf8)
        let output = Output()
        output.data = prefix
        let zip = writer(output)
        for item in mixed { try zip.add(item.name, data: item.data, compression: item.compression) }
        try zip.finish()
        let after = Data(output.data.dropFirst(prefix.count))
        let same = try after == archive(mixed)
        #expect(same)
        #expect(read(after).0 == .completed(entries: mixed.count))
    }

    @Test func theSameEntriesGiveTheSameBytesWithOneFixedDate() throws {
        let first = try archive(mixed)
        let same = try archive(mixed) == first
        #expect(same)
        // Version 20, UTF-8, stored, 12:00 on 1980-01-02, and no extra field.
        #expect([UInt8](first.prefix(14)) == [0x50, 0x4B, 3, 4, 20, 0, 0, 8, 0, 0, 0, 0x60, 0x22, 0])
        #expect([UInt8](first[28..<30]) == [0, 0])
    }

    @Test func anArchiveNotFinishedDoesNotReadAsComplete() throws {
        let output = Output()
        let zip = writer(output)
        for item in mixed { try zip.add(item.name, data: item.data, compression: item.compression) }
        #expect(read(output.data).0 == .rejected(.truncated, entries: mixed.count))
    }

    @Test(arguments: [
        "", "/a", "a\\b", "..", "a/../b", "./a", "a//b", "C:x", "a\u{1}b", "dir/", "\u{FEFF}a",
        String(repeating: "n", count: ZipStreamReader.maxNameBytes + 1),
    ])
    func aNameTheReaderWouldRefuseIsNotWritten(name: String) throws {
        let output = Output()
        let zip = writer(output)
        #expect(refusal { try zip.add(name, data: Data()) } == .unsafeEntryName)
        #expect(output.data.isEmpty)
        try zip.finish()
        #expect(read(output.data).0 == .completed(entries: 0))
    }

    @Test func namesEqualAsSwiftStringsAreDuplicates() throws {
        let output = Output()
        let zip = writer(output)
        try zip.add("\u{E9}", data: Data())
        let before = output.data.count
        #expect(refusal { try zip.add("e\u{301}", data: Data()) } == .duplicateEntryName)
        #expect(output.data.count == before)
        try zip.add("other", data: Data())
        try zip.finish()
        #expect(read(output.data).0 == .completed(entries: 2))
    }

    @Test(arguments: ZipCompression.allCases)
    func aRefusalThatSentNothingLeavesTheWriterOpen(compression: ZipCompression) throws {
        let output = Output()
        let zip = writer(output, limits(archive: 2000, total: 1000, entry: 500, entries: 2))
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)")
        #expect(
            refusal { try zip.add("a", data: Data(count: 501), compression: compression) }
                == .limitExceeded(.entrySize, entry: 0))
        #expect(refusal { try zip.add("a", contentsOf: missing, compression: compression) } == .sourceUnreadable)
        let short = changing(large, large, stating: large.count + 1)
        #expect(refusal { try zip.add("a", from: short, compression: .stored) } == .limitExceeded(.entrySize, entry: 2))
        #expect(output.data.isEmpty)
        // The refused name is free again, and nothing of the refused entries is held against the caps.
        try zip.add("a", data: Data(count: 500), compression: compression)
        try zip.add("b", data: Data(count: 500), compression: compression)
        #expect(refusal { try zip.add("c", data: Data()) } == .limitExceeded(.entryCount, entry: 5))
        try zip.finish()
        #expect(read(output.data).0 == .completed(entries: 2))
    }

    /// Noise does not shrink, so a deflated entry passes the cap only once its data is known.
    @Test(arguments: ZipCompression.allCases)
    func theArchiveCapNeverClosesTheWriter(compression: ZipCompression) throws {
        let noise = Data(ZipFixture.noise(100_000))
        let whole = Int64(try archive([Item("a", noise, compression)]).count)
        for most in [whole, whole - 1, 1000] {
            let output = Output()
            let zip = writer(output, limits(archive: most))
            let error = refusal { try zip.add("a", data: noise, compression: compression) }
            #expect(error == (most == whole ? nil : .limitExceeded(.archiveSize, entry: 0)))
            #expect(output.data.isEmpty == (error != nil))
            if error != nil { try zip.add("b", data: Data("small".utf8), compression: compression) }
            try zip.finish()
            #expect(read(output.data).0 == .completed(entries: 1))
            #expect(Int64(output.data.count) <= most)
        }
        // Compressible data far over the cap before compression is still written.
        _ = try archive([Item("a", Data(count: 100_000), .deflated)], limits(archive: 1000))
    }

    @Test(arguments: ZipCompression.allCases)
    func theSinkIsGivenDataThatStartsAtZero(compression: ZipCompression) throws {
        var starts: Set<Int> = []
        let zip = ZipStreamWriter(limits: limits()) { starts.insert($0.startIndex) }
        try zip.add("a", data: large.dropFirst(7), compression: compression)
        try zip.finish()
        #expect(starts == [0])
    }

    @Test func entriesAreMadeByUnixAsOrdinaryFiles() throws {
        let data = [UInt8](try archive([Item("a", Data())]))
        let header = data.count - 22 - 47
        #expect(Array(data[header..<(header + 6)]) == [0x50, 0x4B, 1, 2, 0x14, 3])
        #expect(Array(data[(header + 38)..<(header + 42)]) == [0, 0, 0xA4, 0x81])
    }

    @Test func aSymbolicLinkIsNotFollowed() throws {
        let target = try temporaryFile(Data("target".utf8))
        let link = target.appendingPathExtension("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        defer { for url in [link, target] { try? FileManager.default.removeItem(at: url) } }
        let zip = writer(Output())
        #expect(refusal { try zip.add("a", contentsOf: link) } == .sourceUnreadable)
    }

    /// The sink's first call, the local header, is where the file is changed under the writer.
    @Test(arguments: ZipCompression.allCases)
    func aFileChangedWhileItIsWrittenClosesTheWriter(compression: ZipCompression) throws {
        let url = try temporaryFile(large)
        defer { try? FileManager.default.removeItem(at: url) }
        var altered = large
        altered[60_000] ^= 1
        var changed = false
        let zip = ZipStreamWriter(limits: limits()) { _ in
            guard !changed else { return }
            changed = true
            let handle = try FileHandle(forWritingTo: url)
            try handle.write(contentsOf: altered)
            try handle.close()
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
        }
        #expect(refusal { try zip.add("a", contentsOf: url, compression: compression) } == .sourceChanged)
        #expect(refusal { try zip.finish() } == .closed)
    }

    @Test func nothingFollowsFinish() throws {
        let output = Output()
        let zip = writer(output)
        try zip.finish()
        #expect(read(output.data).0 == .completed(entries: 0))
        #expect(refusal { try zip.add("a", data: Data()) } == .closed)
        #expect(refusal { try zip.finish() } == .closed)
    }

    @Test func theEntryCountLimitIsInclusive() throws {
        let items = [Item("a", Data()), Item("b", Data()), Item("c", Data())]
        for most in [3, 4] { _ = try archive(items, limits(entries: most)) }
        #expect(
            refusal { _ = try archive(items, limits(entries: 2)) } == .limitExceeded(.entryCount, entry: 2))
    }

    @Test(arguments: ZipCompression.allCases)
    func theEntrySizeAndTotalSizeLimitsAreInclusive(compression: ZipCompression) throws {
        let items = [Item("a", Data(count: 40_000), compression), Item("b", Data(count: 50_000), compression)]
        for most in [50_000, 50_001] as [Int64] { _ = try archive(items, limits(entry: most)) }
        #expect(
            refusal { _ = try archive(items, limits(entry: 49_999)) } == .limitExceeded(.entrySize, entry: 1))
        for most in [90_000, 90_001] as [Int64] { _ = try archive(items, limits(total: most)) }
        #expect(
            refusal { _ = try archive(items, limits(total: 89_999)) } == .limitExceeded(.inflatedSize, entry: 1))
    }

    @Test(arguments: ZipCompression.allCases)
    func theArchiveLimitCountsTheDirectoryAndTheSinkNeverPassesIt(compression: ZipCompression) throws {
        let items = [Item("a", large, compression), Item("bb", large, compression)]
        let size = Int64(try archive(items).count)
        for most in [size, size + 1] { _ = try archive(items, limits(archive: most)) }
        for most in [size - 1, size / 2, 40, 0] {
            let output = Output()
            let zip = writer(output, limits(archive: most))
            var added = 0
            let error = refusal {
                for item in items {
                    try zip.add(item.name, data: item.data, compression: compression)
                    added += 1
                }
                try zip.finish()
            }
            // Refused by an `add`, never by `finish`.
            #expect(added < items.count)
            #expect(error == .limitExceeded(.archiveSize, entry: added))
            #expect(Int64(output.data.count) <= most)
        }
    }

    @Test func whatOnlyZip64CouldStateIsRefused() throws {
        let zip = writer(Output(), ceilings: ZipCeilings(entries: 1))
        try zip.add("a", data: Data())
        #expect(refusal { try zip.add("b", data: Data()) } == .zip64Required(entry: 1))
        for data in [Data(count: 101), Data(count: 90)] {
            let small = writer(Output(), ceilings: ZipCeilings(bytes: 100))
            #expect(refusal { try small.add("a", data: data, compression: .stored) } == .zip64Required(entry: 0))
        }
        #expect(ZipCeilings().entries == 65_534)
        #expect(ZipCeilings().bytes == 0xFFFF_FFFE)
    }

    @Test(arguments: ZipCompression.allCases)
    func theSinksErrorComesBackUnchangedAndClosesTheWriter(compression: ZipCompression) throws {
        var calls = 0
        let zip = ZipStreamWriter(limits: limits()) { _ in
            calls += 1
            if calls == 2 { throw SinkFailure() }
        }
        #expect(throws: SinkFailure()) { try zip.add("a", data: large, compression: compression) }
        #expect(refusal { try zip.add("b", data: Data()) } == .closed)
        #expect(refusal { try zip.finish() } == .closed)
        #expect(calls == 2)
    }

    @Test func aSinkThatFailsAtTheDirectoryLeavesNoCompleteArchive() throws {
        let output = Output()
        var finishing = false
        let zip = ZipStreamWriter(limits: limits()) { piece in
            if finishing { throw SinkFailure() }
            output.data.append(piece)
        }
        try zip.add("a", data: large)
        finishing = true
        #expect(throws: SinkFailure()) { try zip.finish() }
        #expect(read(output.data).0 == .rejected(.truncated, entries: 1))
        #expect(refusal { try zip.finish() } == .closed)
    }

    @Test func aSinkCannotCallTheWriterThatIsCallingIt() throws {
        final class Box { var writer: ZipStreamWriter? }
        let box = Box()
        var inner: ZipWriteError?
        box.writer = ZipStreamWriter(limits: limits()) { _ in
            if inner == nil { inner = refusal { try box.writer?.add("again", data: Data()) } }
        }
        try box.writer?.add("a", data: large)
        #expect(inner == .closed)
        box.writer = nil
    }

    @Test(arguments: ZipCompression.allCases)
    func cancellationStopsAnEntryPartWay(compression: ZipCompression) async {
        await Task {
            var written = 0
            let zip = ZipStreamWriter(limits: limits()) { piece in
                written += piece.count
                withUnsafeCurrentTask { $0?.cancel() }
            }
            #expect(throws: CancellationError.self) {
                try zip.add("a", data: large, compression: compression)
            }
            #expect(written < large.count)
            #expect(refusal { try zip.finish() } == .closed)
        }.value
    }

    @Test func cancellationStopsFinish() async {
        await Task {
            let zip = writer(Output())
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(throws: CancellationError.self) { try zip.finish() }
        }.value
    }

    /// A source that gives `first` when opened once and `second` when opened again.
    private func changing(_ first: Data, _ second: Data, stating: Int? = nil) -> ZipInput {
        var opened = 0
        return ZipInput {
            opened += 1
            let data = opened == 1 ? first : second
            let reading = try ZipInput.data(data).open()
            return ZipInput.Reading(size: Int64(stating ?? data.count), next: reading.next)
        }
    }

    @Test func aStoredSourceThatDiffersBetweenTheTwoReadsIsRefused() {
        var altered = large
        altered[60_000] ^= 1
        for second in [altered, Data(large.dropLast()), large + Data([0])] {
            let output = Output()
            let zip = writer(output)
            let error = refusal { try zip.add("a", from: changing(large, second), compression: .stored) }
            #expect(error == .sourceChanged)
            // A size is seen before the header goes out; other bytes only after.
            let sentNothing = output.data.isEmpty
            #expect(sentNothing == (second.count != large.count))
            #expect(refusal { try zip.finish() } == (sentNothing ? nil : .closed))
        }
    }

    @Test(arguments: ZipCompression.allCases)
    func aSourceThatIsNotTheSizeItStatedIsRefused(compression: ZipCompression) {
        for stated in [large.count - 1, large.count + 1] {
            let zip = writer(Output())
            let source = changing(large, large, stating: stated)
            #expect(refusal { try zip.add("a", from: source, compression: compression) } == .sourceChanged)
        }
    }

    @Test(arguments: ZipCompression.allCases)
    func aSourceFailingPartWayIsRethrownAndNothingIsComplete(compression: ZipCompression) {
        let failing = ZipInput {
            var pieces = 0
            return ZipInput.Reading(size: 100_000) {
                pieces += 1
                if pieces == 2 { throw ZipWriteError.sourceUnreadable }
                return Data(count: 1000)
            }
        }
        let zip = writer(Output())
        #expect(refusal { try zip.add("a", from: failing, compression: compression) } == .sourceUnreadable)
        // A stored entry is read in full before anything of it is sent.
        #expect(refusal { try zip.finish() } == (compression == .stored ? nil : .closed))
    }

    @Test func aPathThatIsNoRegularFileIsRefused() throws {
        let directory = FileManager.default.temporaryDirectory
        let missing = directory.appendingPathComponent("zip-writer-missing-\(UUID().uuidString)")
        let pipe = directory.appendingPathComponent("zip-writer-pipe-\(UUID().uuidString)")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        defer { try? FileManager.default.removeItem(at: pipe) }
        for url in [missing, directory, pipe, URL(string: "https://example.invalid/a") ?? missing] {
            let zip = writer(Output())
            #expect(refusal { try zip.add("a", contentsOf: url) } == .sourceUnreadable)
        }
    }

    @Test func textFormsCarryNoEntryName() throws {
        let zip = writer(Output())
        try zip.add("secret-name", data: Data())
        var dumped = ""
        dump(zip, to: &dumped)
        #expect(!"\(zip) \(String(reflecting: zip)) \(dumped)".contains("secret"))
    }
}
