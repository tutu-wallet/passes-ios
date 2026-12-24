import Foundation

/// The caps of `ZipStreamReader`, and of `ZipStreamWriter` bar `maxDirectoryEntries`. Negative reads as zero.
public struct ZipStreamLimits: Sendable, Equatable {
    /// Compressed bytes of the whole archive, central directory, end record and padding included. It
    /// also bounds the work of a read, since a stream can take input without producing output.
    public let maxArchiveBytes: Int64
    /// Inflated bytes summed over every entry, drained ones too.
    public let maxInflatedBytes: Int64
    /// Inflated bytes of one entry, unless the entry's `ZipEntryHandling` says otherwise.
    public let maxEntryBytes: Int64
    /// Entries whose name does not end in `/`.
    public let maxEntries: Int
    /// Entries whose name ends in `/`, counted apart from `maxEntries`.
    public let maxDirectoryEntries: Int

    /// `maxDirectoryEntries` defaults to `maxEntries`.
    public init(
        maxArchiveBytes: Int64,
        maxInflatedBytes: Int64,
        maxEntryBytes: Int64,
        maxEntries: Int,
        maxDirectoryEntries: Int? = nil
    ) {
        self.maxArchiveBytes = maxArchiveBytes
        self.maxInflatedBytes = maxInflatedBytes
        self.maxEntryBytes = maxEntryBytes
        self.maxEntries = maxEntries
        self.maxDirectoryEntries = maxDirectoryEntries ?? maxEntries
    }
}

/// Where the archive bytes come from. The reader never closes a handle or a stream.
///
/// `@unchecked Sendable` as `PassSource` is: the caller must not use the handle or stream during a read.
public enum ZipSource: @unchecked Sendable {
    /// An archive already in memory.
    case data(Data)
    /// Read from the handle's current offset to the end.
    case fileHandle(FileHandle)
    /// Opened if not yet open. A `sizeHintBytes` over the archive cap is refused before any read.
    case stream(InputStream, sizeHintBytes: Int64? = nil)
}

/// What to do with one entry, decided from its name before its bytes are read.
/// A `maxBytes` replaces `ZipStreamLimits.maxEntryBytes` for this entry; the total cap still applies.
public enum ZipEntryHandling: Sendable, Equatable {
    /// Hand the inflated bytes to the caller.
    case deliver(maxBytes: Int64? = nil)
    /// Inflate, count and check the entry without keeping it. Passing a cap still refuses the archive.
    case drain(maxBytes: Int64? = nil)
}

/// One entry that passed its size and CRC-32 checks. The archive as a whole is verified only once
/// the read returns `.completed`.
///
/// `name` is untrusted text: do not log it or use it as a path. Descriptions leave it out.
public struct ZipStreamEntry: Sendable, Equatable {
    /// The entry name, checked against the zip-slip rules.
    public let name: String
    /// Inflated size.
    public let byteCount: Int64
    /// The inflated bytes, or `nil` for a drained entry.
    public let data: Data?

    /// Whether the name ends in `/`.
    public var isDirectory: Bool { name.utf8.last == UInt8(ascii: "/") }
}

extension ZipStreamEntry: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "ZipStreamEntry(byteCount: \(byteCount))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["byteCount": byteCount]) }
}

/// Whether to read on after an entry.
public enum ZipVisit: Sendable, Equatable {
    case proceed
    case stop
}

/// How a read ended. `entries` counts those handed to the caller before it did.
public enum ZipReadResult: Sendable, Equatable {
    /// Every entry was read, and the central directory and end record agree with them.
    case completed(entries: Int)
    /// The caller returned `.stop`. Nothing after that entry was read or verified.
    case stopped(entries: Int)
    /// The archive was refused. Entries already handed over stay handed over.
    case rejected(ZipRejection, entries: Int)
}

/// Why an archive was refused. Carries no text from the archive.
public enum ZipRejection: Error, Sendable, Equatable {
    /// Does not start as a ZIP (as any input of 0 to 3 bytes), has something other than NUL or white
    /// space after its end record, or has a malformed record or stream.
    case notAZipArchive
    /// The source ended before the archive did, including between two entries.
    case truncated
    /// The caller's handle or stream failed.
    case sourceUnreadable
    /// A name is not valid UTF-8.
    case undecodableEntryName
    /// A name is empty, absolute, has a `.`, `..` or empty segment, a backslash, a drive letter or a control character, or
    /// is longer than `ZipStreamReader.maxNameBytes`.
    case unsafeEntryName
    /// Two entries have names that compare equal as Swift strings.
    case duplicateEntryName
    /// An entry's bytes do not match its CRC-32.
    case checksumMismatch
    /// An entry's bytes do not match its declared sizes.
    case sizeMismatch
    /// The central directory or end record disagrees with the entries read.
    case centralDirectoryMismatch
    /// A ZIP feature this reader does not read.
    case unsupported(ZipUnsupportedFeature)
    /// A cap from `ZipStreamLimits` was passed.
    case limitExceeded(ZipLimit)
}

/// ZIP features refused by `ZipStreamReader`.
public enum ZipUnsupportedFeature: Sendable, Equatable, CaseIterable {
    case encryption
    case zip64
    case multiDisk
    /// Anything but stored and DEFLATE.
    case compressionMethod
    /// A stored entry with a data descriptor has no reliable end.
    case storedDataDescriptor
}

/// Which cap was passed.
public enum ZipLimit: Sendable, Equatable, CaseIterable {
    case archiveSize
    case entryCount
    case directoryEntryCount
    case entrySize
    case inflatedSize
}

/// Reads a ZIP front to back, one entry at a time, holding at most one entry's bytes.
///
/// Entries are read from their local headers in archive order. The central directory and end record
/// are then checked against them: same entries, order, names, offsets, sizes and checksums. Only
/// stored and DEFLATE entries are read. Central and end records that would lead a reader starting from the
/// end, or following a ZIP64 locator, elsewhere are refused. Entry content is not searched. Safe to call
/// concurrently on distinct sources.
public struct ZipStreamReader: Sendable {
    /// Longest entry name accepted, in UTF-8 bytes.
    public static let maxNameBytes = 1024

    /// The caps every read enforces.
    public let limits: ZipStreamLimits

    public init(limits: ZipStreamLimits) {
        self.limits = limits
    }

    /// Reads `source` once on the calling thread. Never throws for anything the archive or the
    /// source does; an error thrown by `onEntry` propagates unchanged.
    ///
    /// `handling` is asked once per entry, after its name is validated. Inflation caps apply while
    /// inflating, so declared sizes are never relied on.
    public func read<Failure: Error>(
        _ source: ZipSource,
        handling: (String) -> ZipEntryHandling = { _ in .deliver() },
        onEntry: (ZipStreamEntry) throws(Failure) -> ZipVisit
    ) throws(Failure) -> ZipReadResult {
        let walk = ZipWalk(source: source, limits: limits)
        var entries = 0
        while true {
            switch walk.next(handling: handling) {
            case .entry(let entry):
                entries += 1
                if try onEntry(entry) == .stop { return .stopped(entries: entries) }
            case .finished:
                return .completed(entries: entries)
            case .refused(let reason):
                return .rejected(reason, entries: entries)
            }
        }
    }
}
