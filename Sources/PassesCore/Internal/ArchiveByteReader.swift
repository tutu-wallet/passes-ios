import Foundation

/// Buffers a `ZipSource` and never pulls more than `maxBytes` from it, apart from one probe byte.
internal final class ArchiveByteReader {
    static let capacity = 32 * 1024

    private let source: ZipSource
    private let maxBytes: Int64
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
    private var start = 0
    private var end = 0
    private var atEnd = false
    /// Bytes pulled from the source so far.
    private(set) var pulled: Int64 = 0

    init(source: ZipSource, maxBytes: Int64) {
        self.source = source
        self.maxBytes = max(0, maxBytes)
        if case .stream(let stream, _) = source, stream.streamStatus == .notOpen { stream.open() }
    }

    deinit { buffer.deallocate() }

    /// Archive offset of the next unconsumed byte.
    var offset: Int64 { pulled - Int64(end - start) }

    /// The unconsumed bytes. Valid until the next `fill`.
    var buffered: UnsafeMutableBufferPointer<UInt8> {
        UnsafeMutableBufferPointer(start: buffer + start, count: end - start)
    }

    func consume(_ count: Int) {
        start += count
    }

    /// Reads until `count` bytes (at most `capacity`) are buffered or the source ends.
    @discardableResult
    func fill(_ count: Int) throws -> Int {
        while end - start < count, !atEnd {
            if start > 0 {
                buffer.update(from: buffer + start, count: end - start)
                end -= start
                start = 0
            }
            let budget = maxBytes - pulled
            if budget == 0 {
                var probe: UInt8 = 0
                if try pull(into: &probe, count: 1) > 0 { throw ZipRejection.limitExceeded(.archiveSize) }
                atEnd = true
            } else {
                let room = Int(min(Int64(Self.capacity - end), budget))
                let read = try pull(into: buffer + end, count: room)
                end += read
                pulled += Int64(read)
                atEnd = read == 0
            }
        }
        return end - start
    }

    /// Up to `count` bytes without consuming them; fewer only when the source ends.
    func peek(_ count: Int) throws -> [UInt8] {
        try fill(count)
        return Array(buffered.prefix(count))
    }

    /// Consumes exactly `count` bytes.
    func take(_ count: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        while out.count < count {
            guard try fill(1) > 0 else { throw ZipRejection.truncated }
            let n = min(count - out.count, end - start)
            out.append(contentsOf: buffered.prefix(n))
            consume(n)
        }
        return out
    }

    private func pull(into target: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let read: Int
        switch source {
        case .data(let data):
            let from = Int(pulled)
            read = max(0, min(count, data.count - from))
            if read > 0 {
                let lower = data.startIndex + from
                data.copyBytes(to: target, from: lower..<lower + read)
            }
        case .fileHandle(let handle):
            // Pooled so a long read does not accumulate the handle's autoreleased buffers.
            read = try autoreleasepool {
                do {
                    guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { return 0 }
                    guard chunk.count <= count else { throw ZipRejection.sourceUnreadable }
                    chunk.copyBytes(to: target, count: chunk.count)
                    return chunk.count
                } catch {
                    throw ZipRejection.sourceUnreadable
                }
            }
        case .stream(let stream, _):
            read = stream.read(target, maxLength: count)
        }
        guard read >= 0, read <= count else { throw ZipRejection.sourceUnreadable }
        return read
    }
}
