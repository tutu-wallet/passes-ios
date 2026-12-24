import Foundation

/// The largest values the format states without ZIP64. Tests lower them.
struct ZipCeilings {
    var entries = Int(UInt16.max) - 1
    var bytes = Int64(UInt32.max) - 1
}

/// What one pass over an entry's bytes found, compared between the two reads of a stored file.
struct ZipContent: Equatable {
    let size: Int64
    let crc: UInt32
}

/// An entry's bytes, openable more than once.
struct ZipInput {
    struct Reading {
        /// The size the source states before it is read.
        let size: Int64
        /// The next piece, empty at the end.
        let next: () throws -> Data
        /// Whether a file has the size and modification time it was opened with.
        var isUnchanged: () -> Bool = { true }
    }

    let open: () throws -> Reading

    private static let pieceBytes = 32 * 1024

    static func data(_ data: Data) -> ZipInput {
        ZipInput {
            var from = data.startIndex
            return Reading(size: Int64(data.count)) {
                let to = from + min(pieceBytes, data.endIndex - from)
                defer { from = to }
                // A copy, so that every piece starts at index 0.
                return data.subdata(in: from..<to)
            }
        }
    }

    /// Errors are replaced: Foundation's carry the path.
    static func file(_ url: URL) -> ZipInput {
        ZipInput {
            guard url.isFileURL else { throw ZipWriteError.sourceUnreadable }
            // Non-blocking, so a pipe at this path is refused and not waited on.
            let descriptor = url.withUnsafeFileSystemRepresentation { path in
                path.map { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW) } ?? -1
            }
            guard descriptor >= 0 else { throw ZipWriteError.sourceUnreadable }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                throw ZipWriteError.sourceUnreadable
            }
            let opened = info
            let next = { () throws -> Data in
                do {
                    return try handle.read(upToCount: pieceBytes) ?? Data()
                } catch {
                    throw ZipWriteError.sourceUnreadable
                }
            }
            return Reading(size: opened.st_size, next: next) {
                var now = stat()
                return fstat(handle.fileDescriptor, &now) == 0 && now.st_size == opened.st_size
                    && now.st_mtimespec.tv_sec == opened.st_mtimespec.tv_sec
                    && now.st_mtimespec.tv_nsec == opened.st_mtimespec.tv_nsec
            }
        }
    }
}
