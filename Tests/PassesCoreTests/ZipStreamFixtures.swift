import Foundation
import zlib

@testable import PassesCore

/// A ZIP writer whose every field can be made to lie.
enum ZipFixture {
    enum Descriptor { case none, signed, unsigned }

    struct Entry {
        var name: [UInt8]
        var content: [UInt8]
        var deflated: Bool
        var descriptor: Descriptor
        var flags = 0
        var method: Int?
        var extra: [UInt8] = []
        var payload: [UInt8]?
        var crc: UInt32?
        var compressedSize: Int?
        var size: Int?

        init(_ name: String, _ content: [UInt8] = [], deflated: Bool = false, descriptor: Descriptor = .none) {
            self.name = [UInt8](name.utf8)
            self.content = content
            self.deflated = deflated || descriptor != .none
            self.descriptor = descriptor
        }
    }

    struct Central {
        var name: [UInt8]
        var flags: Int
        var method: Int
        var crc: UInt32
        var compressedSize: Int
        var size: Int
        var offset: Int
        var disk = 0
        var extra: [UInt8] = []
        var externalAttributes = 0
        var comment: [UInt8] = []
    }

    struct End {
        var disk = 0
        var directoryDisk = 0
        var entriesOnDisk: Int
        var entries: Int
        var directorySize: Int
        var directoryOffset: Int
        var comment: [UInt8] = []
    }

    struct Built {
        var bytes: [UInt8]
        var localOffsets: [Int]
        var directoryOffset: Int
    }

    static func build(
        _ entries: [Entry],
        central editCentral: (inout [Central]) -> Void = { _ in },
        end editEnd: (inout End) -> Void = { _ in }
    ) -> Built {
        var out: [UInt8] = []
        var offsets: [Int] = []
        var directory: [Central] = []
        for entry in entries {
            let payload = entry.payload ?? (entry.deflated ? deflate(entry.content) : entry.content)
            let crc = entry.crc ?? checksum(entry.content)
            let compressedSize = entry.compressedSize ?? payload.count
            let size = entry.size ?? entry.content.count
            let described = entry.descriptor != .none
            let flags = entry.flags | (described ? 0x8 : 0)
            let method = entry.method ?? (entry.deflated ? 8 : 0)
            offsets.append(out.count)
            out += u32(0x0403_4B50) + u16(20) + u16(flags) + u16(method) + u32(0)
            out += u32(described ? 0 : Int(crc)) + u32(described ? 0 : compressedSize) + u32(described ? 0 : size)
            out += u16(entry.name.count) + u16(entry.extra.count) + entry.name + entry.extra
            out += payload
            if entry.descriptor == .signed { out += u32(0x0807_4B50) }
            if described { out += u32(Int(crc)) + u32(compressedSize) + u32(size) }
            directory.append(
                Central(
                    name: entry.name, flags: flags, method: method, crc: crc, compressedSize: compressedSize,
                    size: size, offset: offsets[offsets.count - 1]))
        }
        editCentral(&directory)
        let directoryOffset = out.count
        for record in directory {
            out += u32(0x0201_4B50) + u16(20) + u16(20) + u16(record.flags) + u16(record.method) + u32(0)
            out += u32(Int(record.crc)) + u32(record.compressedSize) + u32(record.size)
            out += u16(record.name.count) + u16(record.extra.count) + u16(record.comment.count)
            out += u16(record.disk) + u16(0) + u32(record.externalAttributes) + u32(record.offset)
            out += record.name + record.extra + record.comment
        }
        var end = End(
            entriesOnDisk: directory.count, entries: directory.count,
            directorySize: out.count - directoryOffset, directoryOffset: directoryOffset)
        editEnd(&end)
        out += u32(0x0605_4B50) + u16(end.disk) + u16(end.directoryDisk) + u16(end.entriesOnDisk)
        out += u16(end.entries) + u32(end.directorySize) + u32(end.directoryOffset)
        out += u16(end.comment.count) + end.comment
        return Built(bytes: out, localOffsets: offsets, directoryOffset: directoryOffset)
    }

    static func zip(_ entries: [Entry]) -> [UInt8] {
        build(entries).bytes
    }

    static func deflate(_ content: [UInt8]) -> [UInt8] {
        // An empty final fixed block; the Compression encoder has no output for no input.
        content.isEmpty ? [0x03, 0x00] : ZipBuilder.deflate(content)
    }

    static func checksum(_ content: [UInt8]) -> UInt32 {
        content.withUnsafeBufferPointer { UInt32(truncatingIfNeeded: crc32(0, $0.baseAddress, uInt($0.count))) }
    }

    /// Pseudo-random bytes, so DEFLATE cannot shrink them much.
    static func noise(_ count: Int, seed: UInt64 = 1) -> [UInt8] {
        var generator = SeededGenerator(state: seed)
        return (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
    }

    static func u16(_ value: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
    }

    static func u32(_ value: Int) -> [UInt8] {
        u16(value) + u16(value >> 16)
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A stream that can hand out short reads, fail part way, and record what was asked of it.
final class ScriptedStream: InputStream {
    private let bytes: [UInt8]
    private let firstRead: Int?
    private let chunk: Int
    private let failAfter: Int?
    private(set) var pulled = 0
    private(set) var opened = false
    private(set) var closed = false

    init(_ bytes: [UInt8], firstRead: Int? = nil, chunk: Int = .max, failAfter: Int? = nil) {
        self.bytes = bytes
        self.firstRead = firstRead
        self.chunk = chunk
        self.failAfter = failAfter
        super.init(data: Data())
    }

    override var streamStatus: Stream.Status { opened ? .open : .notOpen }
    override var hasBytesAvailable: Bool { pulled < bytes.count }
    override func open() { opened = true }
    override func close() { closed = true }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        if let failAfter, pulled >= failAfter { return -1 }
        var count = min(len, chunk, bytes.count - pulled)
        if let firstRead, pulled < firstRead { count = min(count, firstRead - pulled) }
        if let failAfter { count = min(count, failAfter - pulled) }
        for i in 0..<count { buffer[i] = bytes[pulled + i] }
        pulled += count
        return count
    }
}
