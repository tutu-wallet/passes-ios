import Foundation
import Testing

@testable import PassesCore

extension ZipFixture {
    /// `prefix` and four more bytes, the whole having CRC-32 `target`.
    static func steered(_ prefix: [UInt8], to target: UInt32) -> [UInt8] {
        let table = (0..<256).map { index -> UInt32 in
            (0..<8).reduce(UInt32(index)) { value, _ in value & 1 != 0 ? value >> 1 ^ 0xEDB8_8320 : value >> 1 }
        }
        var register = ~target
        var indexes: [Int] = []
        for _ in 0..<4 {
            let index = table.firstIndex { $0 >> 24 == register >> 24 } ?? 0
            indexes.insert(index, at: 0)
            register = (register ^ table[index]) << 8
        }
        register = ~checksum(prefix)
        return prefix
            + indexes.map { index in
                let byte = UInt8(truncatingIfNeeded: register) ^ UInt8(index)
                register = table[index] ^ register >> 8
                return byte
            }
    }
}

private let endSignatures: [UInt32] = [0x0605_4B50, 0x0606_4B50, 0x0706_4B50]
private let zeros = Data(count: 32 * 1024)

/// An archive as the pieces its sink was given, the many equal to `zeros` held once.
private final class Pieces {
    var all: [Data] = []
    var count: Int64 = 0

    func take(_ piece: Data) {
        all.append(piece == zeros ? zeros : piece)
        count += Int64(piece.count)
    }
}

private final class PieceStream: InputStream {
    private let pieces: [Data]
    private var piece = 0
    private var at = 0

    init(_ pieces: [Data]) {
        self.pieces = pieces
        super.init(data: Data())
    }

    override var streamStatus: Stream.Status { .open }
    override var hasBytesAvailable: Bool { piece < pieces.count }
    override func open() {}
    override func close() {}

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        guard piece < pieces.count else { return 0 }
        let data = pieces[piece]
        let count = min(len, data.count - at)
        data.copyBytes(to: buffer, from: (data.startIndex + at)..<(data.startIndex + at + count))
        at += count
        if at == data.count { (piece, at) = (piece + 1, 0) }
        return count
    }
}

private let limits = ZipStreamLimits(
    maxArchiveBytes: 1 << 30, maxInflatedBytes: 1 << 30, maxEntryBytes: 1 << 29, maxEntries: 8)

/// `size` zero bytes, never all in memory.
private func filler(_ size: Int) -> ZipInput {
    ZipInput {
        var left = size
        return ZipInput.Reading(size: Int64(size)) {
            let count = min(left, zeros.count)
            left -= count
            return count == zeros.count ? zeros : Data(count: count)
        }
    }
}

private func write(_ body: (ZipStreamWriter) throws -> Void) throws -> Pieces {
    let pieces = Pieces()
    let writer = ZipStreamWriter(limits: limits) { pieces.take($0) }
    try body(writer)
    try writer.finish()
    return pieces
}

private func read(_ pieces: [Data]) -> ZipReadResult {
    let reader = ZipStreamReader(limits: limits)
    return reader.read(.stream(PieceStream(pieces)), handling: { _ in .drain() }, onEntry: { _ in .proceed })
}

@Suite("ZIP records that spell an end signature", .serialized)
struct ZipStreamEndSignatureTests {
    @Test(arguments: endSignatures, ZipCompression.allCases)
    func inTheChecksum(signature: UInt32, compression: ZipCompression) throws {
        let content = Data(ZipFixture.steered([], to: signature))
        let archive = try write { try $0.add("a", data: content, compression: compression) }
        #expect(read(archive.all) == .completed(entries: 1))
    }

    /// The checksum ends `PK` and the compressed size begins with the rest.
    @Test(arguments: endSignatures, ZipCompression.allCases)
    func acrossTheChecksumAndTheSize(signature: UInt32, compression: ZipCompression) throws {
        let wanted = Int(signature >> 16)
        var content: [UInt8] = []
        var compressed = 0
        for length in (wanted - 40)...wanted where compressed != wanted {
            content = ZipFixture.steered(ZipFixture.noise(length - 4), to: signature << 16)
            let archive = try write { try $0.add("a", data: Data(content), compression: compression) }
            // Local header, name, data and, for a deflated entry, the descriptor.
            let directory = archive.all.dropLast().reduce(0) { $0 + $1.count }
            compressed = directory - 31 - (compression == .stored ? 0 : 16)
        }
        #expect(compressed == wanted)
        let archive = try write { try $0.add("a", data: Data(content), compression: compression) }
        #expect(read(archive.all) == .completed(entries: 1))
    }

    @Test(arguments: endSignatures, ZipCompression.allCases)
    func inTheSize(signature: UInt32, compression: ZipCompression) throws {
        let archive = try write { try $0.add("a", from: filler(Int(signature)), compression: compression) }
        #expect(read(archive.all) == .completed(entries: 1))
    }

    /// A locator signature from the date into the checksum, with disk 0 after it and `total` as the disk total.
    @Test(arguments: [1, 2])
    func aLocatorAcrossSearchedAndUnsearchedFields(total: Int) {
        let content = ZipFixture.steered([UInt8](repeating: 0, count: 65_532), to: 0x0706)
        let built = ZipFixture.build([.init("a", content)]) { $0[0].extra = [UInt8](repeating: 0, count: total) }
        var bytes = built.bytes
        bytes.replaceSubrange((built.directoryOffset + 14)..<(built.directoryOffset + 16), with: Array("PK".utf8))
        let refused = ZipReadResult.rejected(.centralDirectoryMismatch, entries: 1)
        #expect(read([Data(bytes)]) == (total == 1 ? refused : .completed(entries: 1)))
    }

    /// A 16-byte name puts the offset 20 bytes before the end record, where a ZIP64 locator is looked for.
    @Test(arguments: endSignatures, ZipCompression.allCases)
    func inALocalHeaderOffset(signature: UInt32, compression: ZipCompression) throws {
        let archive = try write {
            try $0.add("f", from: filler(Int(signature) - 31), compression: .stored)
            try $0.add("abcdefghijklmnop", data: Data("last".utf8), compression: compression)
        }
        #expect(read(archive.all) == .completed(entries: 2))
        let tail = [UInt8](archive.all.last ?? Data())
        let commented = signature == 0x0706_4B50
        // Two headers of 46 bytes and their names, the end record, and the comment where one is needed.
        #expect(tail.count == 46 + 1 + 46 + 16 + 22 + (commented ? 1 : 0))
        guard commented else { return }
        var bare = tail
        bare.remove(at: 46 + 1 + 46 + 16)
        bare[46 + 1 + 32] = 0
        bare[bare.count - 10] -= 1
        #expect(read(archive.all.dropLast() + [Data(bare)]) == .rejected(.centralDirectoryMismatch, entries: 2))
    }

    @Test(arguments: endSignatures, ZipCompression.allCases)
    func inTheDirectoryOffset(signature: UInt32, compression: ZipCompression) throws {
        let last = Data("last".utf8)
        let small = try write { try $0.add("b", data: last, compression: compression) }
        let after = Int(small.count) - (46 + 1 + 22)
        let archive = try write {
            try $0.add("a", from: filler(Int(signature) - 31 - after), compression: .stored)
            try $0.add("b", data: last, compression: compression)
        }
        let tail = [UInt8](archive.all.last ?? Data())
        #expect(tail.suffix(6).prefix(4).elementsEqual(ZipFixture.u32(Int(signature))))
        #expect(read(archive.all) == .completed(entries: 2))
    }
}
