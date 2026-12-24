import zlib

/// Inflate over the system zlib, which reports exactly how much input the stream used.
internal final class ZlibInflater {
    struct Step {
        let consumed: Int
        let produced: Int
        let finished: Bool
    }

    // zlib keeps a pointer back to the stream struct, so its address must not move.
    private let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
    private let ready: Bool

    /// Raw DEFLATE, as ZIP entries hold it, unless `windowBits` says otherwise.
    init(windowBits: Int32 = -MAX_WBITS) {
        stream.initialize(to: z_stream())
        let size = Int32(MemoryLayout<z_stream>.size)
        ready = inflateInit2_(stream, windowBits, ZLIB_VERSION, size) == Z_OK
    }

    deinit {
        if ready { inflateEnd(stream) }
        stream.deallocate()
    }

    /// Prepares for the next entry's stream.
    func reset() throws {
        guard ready, inflateReset(stream) == Z_OK else { throw ZipRejection.notAZipArchive }
    }

    func step(
        _ input: UnsafeMutableBufferPointer<UInt8>,
        into output: UnsafeMutableBufferPointer<UInt8>
    ) throws -> Step {
        stream.pointee.next_in = input.baseAddress
        stream.pointee.avail_in = uInt(input.count)
        stream.pointee.next_out = output.baseAddress
        stream.pointee.avail_out = uInt(output.count)
        let status = inflate(stream, Z_NO_FLUSH)
        let consumed = input.count - Int(stream.pointee.avail_in)
        let produced = output.count - Int(stream.pointee.avail_out)
        // Z_BUF_ERROR only says no progress was possible; with input left over that is corruption.
        let stalled = consumed == 0 && produced == 0 && !input.isEmpty
        guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR,
            status == Z_STREAM_END || !stalled
        else { throw ZipRejection.notAZipArchive }
        return Step(consumed: consumed, produced: produced, finished: status == Z_STREAM_END)
    }
}
