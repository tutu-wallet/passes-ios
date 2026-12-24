import Foundation
import zlib

/// The state of one streaming read: local entries first, then the directory that must match them.
internal final class ZipWalk {
    enum Step {
        case entry(ZipStreamEntry)
        case finished
        case refused(ZipRejection)
    }

    /// What was actually read for one entry, held until the central directory is checked.
    private struct Record {
        let name: [UInt8]
        let utf8Flag: UInt16
        let method: UInt16
        let crc: UInt32
        let compressedSize: Int64
        let size: Int64
        let offset: Int64
    }

    private struct LocalHeader {
        let flags: UInt16
        let method: UInt16
        let crc: UInt32
        let compressedSize: Int64
        let size: Int64
        let name: [UInt8]

        var hasDescriptor: Bool { flags & 0x8 != 0 }
    }

    /// Counts, checks and optionally keeps the inflated bytes of one entry.
    private struct Body {
        let entryCap: Int64
        let keeps: Bool
        var size: Int64 = 0
        var crc: uLong = 0
        var data = Data()
    }

    private let limits: ZipStreamLimits
    private let sizeHint: Int64?
    private let reader: ArchiveByteReader
    private let inflater = ZlibInflater()
    private var output = [UInt8](repeating: 0, count: ArchiveByteReader.capacity)
    private var records: [Record] = []
    /// The last 20 bytes of the newest central header, where a ZIP64 locator would be looked for.
    private var directoryTail: [UInt8] = []
    private var names: Set<String> = []
    private var fileCount = 0
    private var directoryCount = 0
    /// Inflated bytes so far, over every entry.
    private(set) var inflatedBytes: Int64 = 0
    /// Compressed bytes pulled from the source so far.
    var pulledBytes: Int64 { reader.pulled }

    init(source: ZipSource, limits: ZipStreamLimits) {
        self.limits = limits
        switch source {
        case .data(let data): sizeHint = Int64(data.count)
        case .stream(_, let hint): sizeHint = hint
        case .fileHandle: sizeHint = nil
        }
        let declaredTooLarge = sizeHint.map { $0 > max(0, limits.maxArchiveBytes) } ?? false
        // A declared oversize source is not even opened.
        reader = ArchiveByteReader(
            source: declaredTooLarge ? .data(Data()) : source, maxBytes: limits.maxArchiveBytes)
    }

    /// Reads the next entry. Call again only after `.entry`.
    func next(handling: (String) -> ZipEntryHandling) -> Step {
        do {
            if let sizeHint, sizeHint > max(0, limits.maxArchiveBytes) {
                throw ZipRejection.limitExceeded(.archiveSize)
            }
            let offset = reader.offset
            let signature = try readSignature()
            switch signature {
            case Signature.localHeader:
                return .entry(try readEntry(at: offset, handling: handling))
            case Signature.centralHeader where offset > 0, Signature.endOfDirectory:
                try verifyDirectory(startingWith: signature, at: offset)
                return .finished
            case Signature.descriptor where offset == 0:
                // A split archive opens with this signature.
                throw ZipRejection.unsupported(.multiDisk)
            default:
                throw ZipRejection.notAZipArchive
            }
        } catch let reason as ZipRejection {
            return .refused(reason)
        } catch {
            return .refused(.notAZipArchive)
        }
    }

    private func readSignature() throws -> UInt32 {
        let available = try reader.fill(4)
        guard available >= 4 else {
            // Fewer than four bytes at the start were never an archive.
            throw reader.offset == 0 ? ZipRejection.notAZipArchive : ZipRejection.truncated
        }
        return Self.u32(try reader.take(4), 0)
    }

    // MARK: - Entries

    private func readEntry(at offset: Int64, handling: (String) -> ZipEntryHandling) throws -> ZipStreamEntry {
        let header = try readLocalHeader()
        let name = try register(header.name)
        let isDirectory = header.name.last == UInt8(ascii: "/")
        if header.method == Method.stored, header.hasDescriptor {
            throw ZipRejection.unsupported(.storedDataDescriptor)
        }

        var body: Body
        switch handling(name) {
        case .deliver(let cap): body = Body(entryCap: cap ?? limits.maxEntryBytes, keeps: true)
        case .drain(let cap): body = Body(entryCap: cap ?? limits.maxEntryBytes, keeps: false)
        }

        let dataStart = reader.offset
        if header.method == Method.stored {
            guard header.compressedSize == header.size else { throw ZipRejection.sizeMismatch }
            try copyStored(header.compressedSize, into: &body)
        } else {
            try inflateEntry(declared: header.hasDescriptor ? nil : header.compressedSize, into: &body)
        }
        let compressedSize = reader.offset - dataStart
        let crc = UInt32(truncatingIfNeeded: body.crc)

        if header.hasDescriptor {
            try readDescriptor(crc: crc, compressedSize: compressedSize, size: body.size)
        } else {
            guard compressedSize == header.compressedSize, body.size == header.size else {
                throw ZipRejection.sizeMismatch
            }
            guard crc == header.crc else { throw ZipRejection.checksumMismatch }
        }

        records.append(
            Record(
                name: header.name, utf8Flag: header.flags & Self.utf8Bit, method: header.method, crc: crc,
                compressedSize: compressedSize, size: body.size, offset: offset))
        if isDirectory { directoryCount += 1 } else { fileCount += 1 }
        return ZipStreamEntry(
            name: name, byteCount: body.size, data: body.keeps ? body.data : nil)
    }

    /// The local header after its signature.
    private func readLocalHeader() throws -> LocalHeader {
        let fixed = try reader.take(26)
        let flags = Self.u16(fixed, 2)
        let method = Self.u16(fixed, 4)
        try refuseEncryption(flags: flags)
        let compressedSize = Self.u32(fixed, 14)
        let size = Self.u32(fixed, 18)
        let name = try reader.take(Int(Self.u16(fixed, 22)))
        let extra = try reader.take(Int(Self.u16(fixed, 24)))
        // Beside 32-bit sizes the field is redundant, unless it widens a data descriptor.
        let widened = flags & 0x8 != 0 && Self.hasZip64Field(extra)
        if compressedSize == UInt32.max || size == UInt32.max || widened {
            throw ZipRejection.unsupported(.zip64)
        }
        try refuseOtherName(in: extra, than: name)
        guard method == Method.stored || method == Method.deflated else {
            throw ZipRejection.unsupported(.compressionMethod)
        }
        return LocalHeader(
            flags: flags, method: method, crc: Self.u32(fixed, 10),
            compressedSize: Int64(compressedSize), size: Int64(size), name: name)
    }

    /// The length limit and strict decoding, then the name rules, duplicates and counts.
    private func register(_ bytes: [UInt8]) throws -> String {
        guard bytes.count <= ZipStreamReader.maxNameBytes else { throw ZipRejection.unsafeEntryName }
        // Tools differ on whether a leading byte order mark belongs to the name.
        guard !bytes.starts(with: [0xEF, 0xBB, 0xBF]) else { throw ZipRejection.unsafeEntryName }
        // A repairing decode that does not round-trip was not UTF-8.
        // swiftlint:disable:next optional_data_string_conversion
        let name = String(decoding: bytes, as: UTF8.self)
        guard name.utf8.elementsEqual(bytes) else { throw ZipRejection.undecodableEntryName }
        if isUnsafeEntryName(name) { throw ZipRejection.unsafeEntryName }
        guard names.insert(name).inserted else { throw ZipRejection.duplicateEntryName }
        if bytes.last == UInt8(ascii: "/") {
            guard directoryCount < limits.maxDirectoryEntries else {
                throw ZipRejection.limitExceeded(.directoryEntryCount)
            }
        } else {
            guard fileCount < limits.maxEntries else { throw ZipRejection.limitExceeded(.entryCount) }
        }
        return name
    }

    // MARK: - Entry bytes

    /// Bytes this entry may still produce, and which cap sets that.
    private func allowance(for body: Body) -> (bytes: Int64, limit: ZipLimit) {
        let entry = max(0, body.entryCap) - body.size
        let total = max(0, limits.maxInflatedBytes) - inflatedBytes
        return entry <= total ? (entry, .entrySize) : (total, .inflatedSize)
    }

    /// The most to ask for at once: one byte past the allowance, so a cap is seen to be passed.
    private func window(for body: Body) -> Int {
        let left = allowance(for: body).bytes
        return left < Int64(output.count) ? Int(left) + 1 : output.count
    }

    /// Checks the caps before the bytes reach the entry's buffer.
    private func accept(_ bytes: UnsafeBufferPointer<UInt8>, into body: inout Body) throws {
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
        let (left, limit) = allowance(for: body)
        inflatedBytes += Int64(bytes.count)
        guard Int64(bytes.count) <= left else { throw ZipRejection.limitExceeded(limit) }
        body.size += Int64(bytes.count)
        body.crc = crc32(body.crc, base, uInt(bytes.count))
        if body.keeps { body.data.append(base, count: bytes.count) }
    }

    private func copyStored(_ length: Int64, into body: inout Body) throws {
        var remaining = length
        while remaining > 0 {
            guard try reader.fill(1) > 0 else { throw ZipRejection.truncated }
            let n = Int(min(remaining, Int64(min(reader.buffered.count, window(for: body)))))
            try accept(UnsafeBufferPointer(rebasing: reader.buffered.prefix(n)), into: &body)
            reader.consume(n)
            remaining -= Int64(n)
        }
    }

    /// `declared` is the compressed size from the header, or `nil` when a descriptor follows.
    private func inflateEntry(declared: Int64?, into body: inout Body) throws {
        try inflater.reset()
        var remaining = declared ?? Int64.max
        var finished = false
        // A step that filled its output may hold more, which needs no new input.
        var outputFull = false
        while !finished {
            if !outputFull {
                // The stream wants more than its header declared.
                guard remaining > 0 else { throw ZipRejection.sizeMismatch }
                guard try reader.fill(1) > 0 else { throw ZipRejection.truncated }
            }
            let count = Int(min(remaining, Int64(reader.buffered.count)))
            let input = UnsafeMutableBufferPointer(rebasing: reader.buffered.prefix(count))
            let room = window(for: body)
            let step = try output.withUnsafeMutableBufferPointer { out -> ZlibInflater.Step in
                let target = UnsafeMutableBufferPointer(rebasing: out.prefix(room))
                let step = try inflater.step(input, into: target)
                try accept(UnsafeBufferPointer(rebasing: target.prefix(step.produced)), into: &body)
                return step
            }
            reader.consume(step.consumed)
            remaining -= Int64(step.consumed)
            finished = step.finished
            outputFull = step.produced == room
        }
    }

    /// The descriptor's signature is optional, so both layouts are tried against what was read.
    private func readDescriptor(crc: UInt32, compressedSize: Int64, size: Int64) throws {
        let bytes = try reader.peek(16)
        func matches(at start: Int) -> Bool {
            bytes.count >= start + 12 && Self.u32(bytes, start) == crc
                && Int64(Self.u32(bytes, start + 4)) == compressedSize
                && Int64(Self.u32(bytes, start + 8)) == size
        }
        let signed = bytes.count >= 4 && Self.u32(bytes, 0) == Signature.descriptor
        if signed, matches(at: 4) {
            reader.consume(16)
        } else if matches(at: 0) {
            reader.consume(12)
        } else {
            let start = signed ? 4 : 0
            guard bytes.count >= start + 12 else { throw ZipRejection.truncated }
            throw Self.u32(bytes, start) == crc ? ZipRejection.sizeMismatch : ZipRejection.checksumMismatch
        }
    }

    // MARK: - Central directory

    private func verifyDirectory(startingWith first: UInt32, at directoryStart: Int64) throws {
        var signature = first
        var listed = 0
        while signature == Signature.centralHeader {
            guard listed < records.count else { throw ZipRejection.centralDirectoryMismatch }
            try verifyCentralHeader(records[listed])
            listed += 1
            signature = try readSignature()
        }
        if signature == Signature.zip64End || signature == Signature.zip64Locator {
            throw ZipRejection.unsupported(.zip64)
        }
        guard signature == Signature.endOfDirectory else { throw ZipRejection.notAZipArchive }
        guard listed == records.count else { throw ZipRejection.centralDirectoryMismatch }
        try verifyEndRecord(at: directoryStart)
    }

    private func verifyCentralHeader(_ record: Record) throws {
        let fixed = try reader.take(42)
        try refuseEncryption(flags: Self.u16(fixed, 4))
        let compressedSize = Self.u32(fixed, 16)
        let size = Self.u32(fixed, 20)
        let disk = Self.u16(fixed, 30)
        let offset = Self.u32(fixed, 38)
        let name = try reader.take(Int(Self.u16(fixed, 24)))
        let extra = try reader.take(Int(Self.u16(fixed, 26)))
        let comment = try reader.take(Int(Self.u16(fixed, 28)))
        if [compressedSize, size, offset].contains(UInt32.max) || disk == UInt16.max {
            throw ZipRejection.unsupported(.zip64)
        }
        guard disk == 0 else { throw ZipRejection.unsupported(.multiDisk) }
        try refuseOtherName(in: extra, than: record.name)
        guard name == record.name, Self.u16(fixed, 4) & Self.utf8Bit == record.utf8Flag,
            Self.u16(fixed, 6) == record.method, Self.u32(fixed, 12) == record.crc,
            Int64(compressedSize) == record.compressedSize, Int64(size) == record.size,
            Int64(offset) == record.offset
        else { throw ZipRejection.centralDirectoryMismatch }
        // The checksum, sizes and offset may spell an end signature; the other fields may not.
        var searched = fixed
        for field in [12..<24, 38..<42] { searched.replaceSubrange(field, with: repeatElement(0, count: field.count)) }
        try refuseEndSignatures(in: searched + name + extra + comment)
        let header = fixed + name + extra + comment
        try refuseLocator(in: header)
        directoryTail = Array(header.suffix(20))
    }

    /// Tools that search backwards from the end of the file must find the one real end record.
    private func refuseEndSignatures(in bytes: [UInt8]) throws {
        let ends = [Signature.endOfDirectory, Signature.zip64End, Signature.zip64Locator]
        if bytes.indices.dropLast(3).contains(where: { bytes[$0] == 0x50 && ends.contains(Self.u32(bytes, $0)) }) {
            throw ZipRejection.centralDirectoryMismatch
        }
    }

    /// A locator for disk 0 of 1 may be followed wherever it stands, unsearched fields included.
    private func refuseLocator(in header: [UInt8]) throws {
        let found = header.indices.dropLast(19).contains {
            header[$0] == 0x50 && Self.u32(header, $0) == Signature.zip64Locator && Self.u32(header, $0 + 4) == 0
                && Self.u32(header, $0 + 16) == 1
        }
        if found { throw ZipRejection.centralDirectoryMismatch }
    }

    private func verifyEndRecord(at directoryStart: Int64) throws {
        let directorySize = reader.offset - 4 - directoryStart
        let fixed = try reader.take(18)
        let disk = Self.u16(fixed, 0)
        let directoryDisk = Self.u16(fixed, 2)
        let onDisk = Self.u16(fixed, 4)
        let total = Self.u16(fixed, 6)
        let size = Self.u32(fixed, 8)
        let offset = Self.u32(fixed, 12)
        if [disk, directoryDisk, onDisk, total].contains(UInt16.max) || size == UInt32.max || offset == UInt32.max {
            throw ZipRejection.unsupported(.zip64)
        }
        guard disk == 0, directoryDisk == 0 else { throw ZipRejection.unsupported(.multiDisk) }
        guard Int(onDisk) == records.count, Int(total) == records.count, Int64(size) == directorySize,
            Int64(offset) == directoryStart
        else { throw ZipRejection.centralDirectoryMismatch }
        let comment = try reader.take(Int(Self.u16(fixed, 16)))
        if directoryTail.count == 20, Self.u32(directoryTail, 0) == Signature.zip64Locator {
            throw ZipRejection.centralDirectoryMismatch
        }
        // Without a comment or padding, a search from the end cannot start inside the record.
        let padded = try reader.fill(1) > 0
        if !comment.isEmpty || padded { try refuseEndSignatures(in: fixed + comment) }
        try consumePadding(atMost: Int(UInt16.max) - comment.count)
    }

    /// Only NUL and white space may follow the end record, no further than a longest comment reaches.
    private func consumePadding(atMost limit: Int) throws {
        var left = limit
        while try reader.fill(1) > 0 {
            left -= reader.buffered.count
            guard left >= 0, reader.buffered.allSatisfy({ [0x00, 0x09, 0x0A, 0x0D, 0x20].contains($0) }) else {
                throw ZipRejection.notAZipArchive
            }
            reader.consume(reader.buffered.count)
        }
    }

    // MARK: - Fields

    private enum Signature {
        static let localHeader: UInt32 = 0x0403_4B50
        static let centralHeader: UInt32 = 0x0201_4B50
        static let endOfDirectory: UInt32 = 0x0605_4B50
        static let descriptor: UInt32 = 0x0807_4B50
        static let zip64End: UInt32 = 0x0606_4B50
        static let zip64Locator: UInt32 = 0x0706_4B50
    }

    private enum Method {
        static let stored: UInt16 = 0
        static let deflated: UInt16 = 8
    }

    private func refuseEncryption(flags: UInt16) throws {
        // Bit 0 encrypted, bit 6 strong encryption, bit 13 masked headers.
        if flags & 0x2041 != 0 { throw ZipRejection.unsupported(.encryption) }
    }

    private static let utf8Bit: UInt16 = 0x800

    private static func extraFields(_ extra: [UInt8]) -> [(id: UInt16, data: ArraySlice<UInt8>)] {
        var fields: [(id: UInt16, data: ArraySlice<UInt8>)] = []
        var at = 0
        while at + 4 <= extra.count {
            let next = at + 4 + Int(u16(extra, at + 2))
            fields.append((u16(extra, at), extra[at + 4..<min(next, extra.count)]))
            at = next
        }
        return fields
    }

    private static func hasZip64Field(_ extra: [UInt8]) -> Bool {
        extraFields(extra).contains { $0.id == 0x0001 }
    }

    /// A Unicode path field (version, CRC-32, name) must not name the entry differently.
    private func refuseOtherName(in extra: [UInt8], than name: [UInt8]) throws {
        for field in Self.extraFields(extra) where field.id == 0x7075 {
            guard field.data.count >= 5, field.data.dropFirst(5).elementsEqual(name) else {
                throw ZipRejection.centralDirectoryMismatch
            }
        }
    }

    private static func u16(_ bytes: [UInt8], _ at: Int) -> UInt16 {
        UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
    }

    private static func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(u16(bytes, at)) | UInt32(u16(bytes, at + 2)) << 16
    }
}
