import Foundation
import Testing

@testable import PassesCore

private typealias Entry = ZipFixture.Entry

/// The bytes of every entry, or `nil` unless the read completed.
private func readWhole(_ entries: [Entry]) -> [Data?]? {
    let limits = ZipStreamLimits(
        maxArchiveBytes: 1 << 30, maxInflatedBytes: 1 << 30, maxEntryBytes: 1 << 30, maxEntries: 8)
    var contents: [Data?] = []
    let result = ZipStreamReader(limits: limits).read(.data(Data(ZipFixture.zip(entries)))) { entry in
        contents.append(entry.data)
        return .proceed
    }
    return result == .completed(entries: entries.count) ? contents : nil
}

private func expectWhole(_ entries: [Entry], sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(readWhole(entries) == entries.map { Data($0.content) }, sourceLocation: sourceLocation)
}

@Suite("ZipStreamReader buffer boundaries")
struct ZipStreamBufferTests {
    @Test(arguments: [ZipFixture.Descriptor.signed, .unsigned])
    func descriptorFollowsStreamsAroundBufferSizes(descriptor: ZipFixture.Descriptor) {
        let capacity = ArchiveByteReader.capacity
        for size in [0, 1, capacity - 40, capacity - 1, capacity, capacity + 1, 3 * capacity + 17] {
            for content in [ZipFixture.noise(size), [UInt8](repeating: 0, count: size)] {
                let entries = [Entry("a", content, descriptor: descriptor), Entry("b", [1, 2, 3])]
                expectWhole(entries)
            }
        }
        // Slides the descriptor across the end of the input buffer one byte at a time.
        for size in (capacity - 80)...(capacity - 20) {
            let entries = [Entry("a", ZipFixture.noise(size), descriptor: descriptor), Entry("b", [1])]
            expectWhole(entries)
        }
    }

    /// The input can run out while the inflater still holds output for a full buffer, at sizes such as
    /// these past a multiple of the buffer.
    @Test(arguments: [1, 2, 3], [false, true])
    func declaredSizeEntriesAroundOutputBufferSizes(multiple: Int, mixedContent: Bool) {
        let base = multiple * ArchiveByteReader.capacity
        for extra in [0, 1, 2, 13, 14, 257, 515, 773, 1100] {
            var content = [UInt8](repeating: 0, count: base + extra)
            if mixedContent { content.replaceSubrange(0..<base / 2, with: ZipFixture.noise(base / 2)) }
            let entry = Entry("a", content, deflated: true)
            #expect(readWhole([entry]) == [Data(content)], "\(extra) past \(base)")
        }
    }

    /// The same case in fixed bytes, whatever the encoder here would write: 32,769 zeros.
    @Test func aStreamThatOutlastsItsInputIsReadWhole() {
        let content = [UInt8](repeating: 0, count: 32_769)
        var entry = Entry("a", content, deflated: true)
        entry.payload =
            [0xED, 0xC1, 0x01, 0x01, 0x00, 0x00, 0x00, 0x80, 0x90, 0xFE, 0xAF, 0xEE, 0x08, 0x0A]
            + [UInt8](repeating: 0, count: 31) + [0x68]
        #expect(readWhole([entry]) == [Data(content)])
    }

    @Test func unsignedDescriptorWhoseChecksumLooksLikeTheSignature() {
        let content = forge(prefix: [1, 2, 3], checksum: 0x0807_4B50)
        #expect(ZipFixture.checksum(content) == 0x0807_4B50)
        for descriptor in [ZipFixture.Descriptor.unsigned, .signed] {
            let entries = [Entry("a", content, descriptor: descriptor), Entry("b", [4])]
            expectWhole(entries)
        }
    }
}

/// Appends four bytes so the whole has the given CRC-32.
private func forge(prefix: [UInt8], checksum: UInt32) -> [UInt8] {
    let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 != 0 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
    }
    // Run the register backwards from the target to find the four table indexes it needs.
    var register = checksum ^ 0xFFFF_FFFF
    var indexes: [Int] = []
    for _ in 0..<4 {
        let index = table.firstIndex { $0 >> 24 == register >> 24 }!
        indexes.append(index)
        register = (register ^ table[index]) << 8
    }
    var bytes = prefix
    var state = ZipFixture.checksum(prefix) ^ 0xFFFF_FFFF
    for index in indexes.reversed() {
        let byte = UInt8(truncatingIfNeeded: state) ^ UInt8(index)
        bytes.append(byte)
        state = table[index] ^ (state >> 8)
    }
    return bytes
}
