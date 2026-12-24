import Foundation
import zlib

/// Raw DEFLATE over the system zlib, into a fixed buffer.
final class RawDeflater {
    // zlib keeps a pointer back to the stream struct, so its address must not move.
    private let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
    private let output = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 32 * 1024)
    private let ready: Bool

    init() {
        stream.initialize(to: z_stream())
        let size = Int32(MemoryLayout<z_stream>.size)
        let status = deflateInit2_(
            stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, size)
        ready = status == Z_OK
    }

    deinit {
        if ready { deflateEnd(stream) }
        stream.deallocate()
        output.deallocate()
    }

    /// Prepares for the next entry's stream.
    func reset() throws {
        guard ready, deflateReset(stream) == Z_OK else { throw ZipWriteError.compressionFailed }
    }

    /// The most `size` bytes can deflate to.
    func bound(_ size: Int64) -> Int64 {
        Int64(deflateBound(stream, uLong(max(0, size))))
    }

    /// Takes all of `input`, handing each stretch of output to `sink`.
    func deflate(_ input: Data, finishing: Bool, into sink: (Data) throws -> Void) throws {
        try input.withUnsafeBytes { bytes in
            stream.pointee.next_in = UnsafeMutablePointer(mutating: bytes.bindMemory(to: UInt8.self).baseAddress)
            stream.pointee.avail_in = uInt(bytes.count)
            var status = Z_OK
            repeat {
                stream.pointee.next_out = output.baseAddress
                stream.pointee.avail_out = uInt(output.count)
                status = zlib.deflate(stream, finishing ? Z_FINISH : Z_NO_FLUSH)
                // Z_BUF_ERROR only says there was nothing left to do.
                guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
                    throw ZipWriteError.compressionFailed
                }
                let produced = output.count - Int(stream.pointee.avail_out)
                if produced > 0 { try sink(Data(bytes: output.baseAddress!, count: produced)) }
            } while stream.pointee.avail_out == 0 || (finishing && status == Z_OK)
        }
    }
}
