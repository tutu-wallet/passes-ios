import Foundation
import zlib

/// How an entry's bytes are written.
public enum ZipCompression: Sendable, Equatable, CaseIterable {
    /// As they are, with size and CRC-32 in the local header.
    case stored
    /// DEFLATE, with a data descriptor after the data.
    case deflated
}

/// Why the writer refused. Carries no entry name, path or content. `entry` counts `add` calls from zero.
public enum ZipWriteError: Error, Sendable, Equatable {
    /// A name `ZipStreamReader` would refuse, or one ending in `/`: directory entries are not written.
    case unsafeEntryName
    /// The name compares equal, as a Swift string, to that of an earlier entry.
    case duplicateEntryName
    /// A cap would be passed: `.entryCount`, `.entrySize`, `.inflatedSize` or `.archiveSize`.
    case limitExceeded(ZipLimit, entry: Int)
    /// 65,535 entries, or a size or archive of 4 GiB less one byte, which only ZIP64 can state.
    case zip64Required(entry: Int)
    /// An entry's file cannot be opened or read, is a symbolic link or is not a regular file.
    case sourceUnreadable
    /// A file changed while it was read, or its bytes differed between two reads.
    case sourceChanged
    /// The system zlib failed.
    case compressionFailed
    /// The writer has finished or failed, or `add` or `finish` was called from its own sink.
    case closed
}

/// Writes a ZIP to a sink, append only (`zip-writer-1`). Until `finish` returns the sink holds an incomplete
/// archive. A refusal that sent the sink nothing leaves the writer open; after any other throw it is closed.
public final class ZipStreamWriter {
    /// Checked before bytes reach the sink: `maxInflatedBytes` sums entry sizes before compression,
    /// `maxArchiveBytes` every byte written. `maxDirectoryEntries` is not used.
    public let limits: ZipStreamLimits

    private let sink: (Data) throws -> Void
    private let ceilings: ZipCeilings
    private let checksCancellation: Bool
    private let deflater = RawDeflater()
    private var isOpen = true
    /// Whether the call in progress has given the sink anything.
    private var sent = false
    private var calls = 0
    private var names: Set<String> = []
    private var directory: [UInt8] = []
    private var lastHeader = 0
    /// Whether the newest central header needs a comment if it stays the last.
    private var lastNeedsComment = false
    /// Bytes sent to the sink, which is also the next offset in the archive.
    private var position: Int64 = 0
    private var inflatedBytes: Int64 = 0
    /// What the entry in progress must still add after the bytes being sent.
    private var pending: Int64 = 0

    /// `sink` receives the archive's bytes in order; offsets in the archive count from the first of them.
    public convenience init(limits: ZipStreamLimits, sink: @escaping (Data) throws -> Void) {
        self.init(limits: limits, ceilings: ZipCeilings(), checksCancellation: true, sink: sink)
    }

    init(
        limits: ZipStreamLimits, ceilings: ZipCeilings = ZipCeilings(), checksCancellation: Bool = true,
        sink: @escaping (Data) throws -> Void
    ) {
        self.limits = limits
        self.ceilings = ceilings
        self.checksCancellation = checksCancellation
        self.sink = sink
    }

    /// Writes one entry, all of it before returning. `name` is checked by the reader's rules and never
    /// logged. Cancelling the current task throws `CancellationError`.
    public func add(_ name: String, data: Data, compression: ZipCompression = .deflated) throws {
        try add(name, from: .data(data), compression: compression)
    }

    /// As `add(_:data:compression:)`, streaming a regular file; a symbolic link is refused. A `.stored` file
    /// is read twice, and a `.deflated` one too when it comes near `maxArchiveBytes`.
    public func add(_ name: String, contentsOf file: URL, compression: ZipCompression = .deflated) throws {
        try add(name, from: .file(file), compression: compression)
    }

    /// Writes the central directory and end record. The archive is complete only once this returns.
    public func finish() throws {
        try whileOpen {
            try checkCancellation()
            if lastNeedsComment {
                directory[lastHeader + Self.commentLengthOffset] = 1
                directory.append(UInt8(ascii: " "))
                lastNeedsComment = false
            }
            let count = UInt16(names.count)
            var end = u32(0x0605_4B50)
            end += u16(0) + u16(0) + u16(count) + u16(count)
            end += u32(UInt32(directory.count)) + u32(UInt32(position)) + u16(0)
            // Room for these was held back as entries were written, so only an empty archive can fail here.
            let tail = Data(directory + end)
            guard position + Int64(tail.count) <= max(0, limits.maxArchiveBytes) else {
                throw ZipWriteError.limitExceeded(.archiveSize, entry: calls)
            }
            sent = true
            try sink(tail)
        }
        isOpen = false
    }

    func add(_ name: String, from input: ZipInput, compression: ZipCompression) throws {
        try whileOpen {
            defer { calls += 1 }
            try write(name, from: input, compression: compression)
        }
    }

    /// Closed while `work` runs, and for good if it throws once the sink has been called, or is cancelled.
    private func whileOpen(_ work: () throws -> Void) throws {
        guard isOpen else { throw ZipWriteError.closed }
        isOpen = false
        sent = false
        pending = 0
        do {
            try work()
        } catch let error as ZipWriteError where !sent {
            isOpen = true
            throw error
        }
        isOpen = true
    }

    private func write(_ name: String, from input: ZipInput, compression: ZipCompression) throws {
        try checkCancellation()
        let entry = calls
        let nameBytes = [UInt8](name.utf8)
        try check(name, nameBytes, entry: entry)
        let source = try input.open()
        try checkSize(source.size, entry: entry)

        let offset = position
        // Version 2.0, UTF-8 names, 1980-01-02 12:00.
        let method: UInt16 = compression == .stored ? 0 : 8
        let flags: UInt16 = compression == .stored ? 0x800 : 0x808
        let shared = u16(20) + u16(flags) + u16(method) + u16(0x6000) + u16(0x0022)
        let nameLength = u16(UInt16(nameBytes.count)) + u16(0)
        // Made by version 2.0 on Unix, an ordinary file readable by all, so that UTF-8 names are honoured.
        let record = { (sizes: [UInt8]) -> [UInt8] in
            var central = u32(0x0201_4B50) + u16(0x0314) + shared + sizes
            central += nameLength + u16(0) + u16(0) + u16(0) + u32(0o100644 << 16)
            return central + u32(UInt32(offset)) + nameBytes
        }
        let recordBytes = Int64(Self.centralBytes + nameBytes.count)

        let central: [UInt8]
        let size: Int64
        if compression == .stored {
            // Everything is known, and checked, before the header goes out.
            let first = try read(source, entry: entry) { _ in }
            guard source.isUnchanged() else { throw ZipWriteError.sourceChanged }
            let again = try input.open()
            guard again.size == first.size else { throw ZipWriteError.sourceChanged }
            size = first.size
            let sizes = u32(first.crc) + u32(UInt32(size)) + u32(UInt32(size))
            central = record(sizes)
            let header = u32(0x0403_4B50) + shared + sizes + nameLength + nameBytes
            pending = recordBytes + commentBytes(central)
            try checkRoom(Int64(header.count) + size, entry: entry)
            try send(Data(header), entry: entry)
            let second = try read(again, entry: entry) { try send($0, entry: entry) }
            guard second == first else { throw ZipWriteError.sourceChanged }
        } else {
            let header = u32(0x0403_4B50) + shared + u32(0) + u32(0) + u32(0) + nameLength + nameBytes
            pending = recordBytes + Int64(Self.descriptorSize)
            var reading = source
            let worst = Int64(header.count) + deflater.bound(source.size)
            if !fits(worst + 1) {
                // Near the cap the compressed size is found first, so that a refusal sends nothing.
                let measured = try compress(source, entry: entry) { _ in }
                guard source.isUnchanged() else { throw ZipWriteError.sourceChanged }
                // A size past 32 bits is refused just below.
                let compressedSize = u32(UInt32(truncatingIfNeeded: measured.compressed))
                let sizes = u32(measured.content.crc) + compressedSize + u32(UInt32(measured.content.size))
                pending += commentBytes(record(sizes))
                try checkRoom(Int64(header.count) + measured.compressed, entry: entry)
                reading = try input.open()
                guard reading.size == source.size else { throw ZipWriteError.sourceChanged }
            }
            try send(Data(header), entry: entry)
            let written = try compress(reading, entry: entry) { try send($0, entry: entry) }
            guard reading.isUnchanged() else { throw ZipWriteError.sourceChanged }
            size = written.content.size
            let sizes = u32(written.content.crc) + u32(UInt32(written.compressed)) + u32(UInt32(size))
            central = record(sizes)
            pending = recordBytes + commentBytes(central)
            try send(Data(u32(0x0807_4B50) + sizes), entry: entry)
        }

        lastHeader = directory.count
        lastNeedsComment = commentBytes(central) > 0
        directory += central
        names.insert(name)
        inflatedBytes += size
    }

    /// The reader's name rules, no directory entries, and room for one more.
    private func check(_ name: String, _ bytes: [UInt8], entry: Int) throws {
        guard bytes.count <= ZipStreamReader.maxNameBytes, !bytes.starts(with: [0xEF, 0xBB, 0xBF]),
            bytes.last != UInt8(ascii: "/"), !isUnsafeEntryName(name)
        else { throw ZipWriteError.unsafeEntryName }
        guard !names.contains(name) else { throw ZipWriteError.duplicateEntryName }
        guard names.count < limits.maxEntries else { throw ZipWriteError.limitExceeded(.entryCount, entry: entry) }
        guard names.count < ceilings.entries else { throw ZipWriteError.zip64Required(entry: entry) }
    }

    /// One byte where the header, left last, would end in a ZIP64 locator signature 20 bytes before the end record.
    private func commentBytes(_ central: [UInt8]) -> Int64 {
        central.suffix(20).starts(with: [0x50, 0x4B, 0x06, 0x07]) ? 1 : 0
    }

    private func checkSize(_ size: Int64, entry: Int) throws {
        guard size <= max(0, limits.maxEntryBytes) else {
            throw ZipWriteError.limitExceeded(.entrySize, entry: entry)
        }
        guard size <= max(0, limits.maxInflatedBytes) - inflatedBytes else {
            throw ZipWriteError.limitExceeded(.inflatedSize, entry: entry)
        }
        guard size <= ceilings.bytes else { throw ZipWriteError.zip64Required(entry: entry) }
    }

    /// Reads `source` to its end within the caps, handing each piece to `body`.
    private func read(_ source: ZipInput.Reading, entry: Int, _ body: (Data) throws -> Void) throws -> ZipContent {
        var size: Int64 = 0
        var crc: uLong = 0
        var more = true
        while more {
            try checkCancellation()
            // Pooled so a long read does not accumulate the handle's autoreleased buffers.
            try autoreleasepool {
                let chunk = try source.next()
                if chunk.isEmpty {
                    more = false
                    return
                }
                size += Int64(chunk.count)
                guard size <= source.size else { throw ZipWriteError.sourceChanged }
                try checkSize(size, entry: entry)
                crc = chunk.withUnsafeBytes { crc32(crc, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count)) }
                try body(chunk)
            }
        }
        guard size == source.size else { throw ZipWriteError.sourceChanged }
        return ZipContent(size: size, crc: UInt32(truncatingIfNeeded: crc))
    }

    /// `read`, with the bytes deflated on their way to `output`.
    private func compress(
        _ source: ZipInput.Reading, entry: Int, into output: (Data) throws -> Void
    ) throws -> (content: ZipContent, compressed: Int64) {
        var compressed: Int64 = 0
        func count(_ piece: Data) throws {
            compressed += Int64(piece.count)
            try output(piece)
        }
        try deflater.reset()
        let content = try read(source, entry: entry) { try deflater.deflate($0, finishing: false, into: count) }
        try deflater.deflate(Data(), finishing: true, into: count)
        return (content, compressed)
    }

    /// Whether `count` more bytes, and what must follow them, stay within the caps.
    private func total(_ count: Int64) -> Int64 {
        position + count + pending + Int64(directory.count + Self.endBytes)
    }

    private func fits(_ count: Int64) -> Bool {
        total(count) <= min(max(0, limits.maxArchiveBytes), ceilings.bytes)
    }

    private func checkRoom(_ count: Int64, entry: Int) throws {
        guard total(count) <= max(0, limits.maxArchiveBytes) else {
            throw ZipWriteError.limitExceeded(.archiveSize, entry: entry)
        }
        guard total(count) <= ceilings.bytes else { throw ZipWriteError.zip64Required(entry: entry) }
    }

    private func send(_ data: Data, entry: Int) throws {
        guard !data.isEmpty else { return }
        try checkRoom(Int64(data.count), entry: entry)
        sent = true
        try sink(data)
        position += Int64(data.count)
    }

    private func checkCancellation() throws {
        if checksCancellation { try Task.checkCancellation() }
    }

    private static let centralBytes = 46
    private static let commentLengthOffset = 32
    private static let endBytes = 22
    private static let descriptorSize = 16
}

private func u16(_ value: UInt16) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
}

private func u32(_ value: UInt32) -> [UInt8] {
    u16(UInt16(truncatingIfNeeded: value)) + u16(UInt16(truncatingIfNeeded: value >> 16))
}

extension ZipStreamWriter: CustomStringConvertible, CustomReflectable {
    /// Holds no entry name, as its mirror does not.
    public var description: String { "ZipStreamWriter" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
