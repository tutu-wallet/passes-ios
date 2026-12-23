import Foundation

/// Caps applied by `PassBundleReader` to the outer layer of a bundle, before any inner archive
/// reaches `PassParser`.
///
/// `maxEntryBytes` defaults to `ParserConfig.defaultMaxArchiveBytes`, so raise both together.
/// `maxCumulativeBytes` bounds the sum of every entry's inflated bytes, accepted or skipped.
/// `maxArchiveBytes` caps the outer file, which also bounds the work of a read, and defaults to the
/// cumulative default. An entry over
/// `maxEntryBytes` refuses the whole bundle, even one the allowlist declined.
public struct BundleConfig: Sendable {
    public let maxArchiveBytes: Int64
    public let maxEntries: Int
    public let maxEntryBytes: Int64
    public let maxCumulativeBytes: Int64
    public let allowlist: BundleEntryAllowlist

    public init(
        maxArchiveBytes: Int64 = Self.defaultMaxArchiveBytes,
        maxEntries: Int = Self.defaultMaxEntries,
        maxEntryBytes: Int64 = Self.defaultMaxEntryBytes,
        maxCumulativeBytes: Int64 = Self.defaultMaxCumulativeBytes,
        allowlist: BundleEntryAllowlist = .pkpassOnly
    ) {
        self.maxArchiveBytes = maxArchiveBytes
        self.maxEntries = maxEntries
        self.maxEntryBytes = maxEntryBytes
        self.maxCumulativeBytes = maxCumulativeBytes
        self.allowlist = allowlist
    }

    public static let defaultMaxCumulativeBytes: Int64 = 256 * 1024 * 1024
    public static let defaultMaxArchiveBytes: Int64 = defaultMaxCumulativeBytes
    public static let defaultMaxEntries: Int = 200
    public static let defaultMaxEntryBytes: Int64 = ParserConfig.defaultMaxArchiveBytes
}

/// Decides from its name alone which outer entries are handed over with bytes. Declined entries
/// still count against every cap and are reported as skipped.
public struct BundleEntryAllowlist: Sendable {
    private let predicate: @Sendable (String) -> Bool

    public init(_ accepts: @escaping @Sendable (String) -> Bool) {
        predicate = accepts
    }

    public func accepts(_ name: String) -> Bool {
        predicate(name)
    }

    /// The default and Apple's `.pkpasses` shape: a root-level `<stem>.pkpass` with a non-empty
    /// stem, the extension compared ignoring ASCII case only.
    public static let pkpassOnly = BundleEntryAllowlist { name in
        let suffix = ".\(PassBundleReaderFactory.passEntryExtension)".utf8
        let bytes = name.utf8
        return !bytes.contains(UInt8(ascii: "/")) && bytes.count > suffix.count
            && bytes.suffix(suffix.count).map(asciiLowercased).elementsEqual(suffix)
    }
}

/// ASCII only: Unicode folding would let U+212A (Kelvin sign) match `k`.
private func asciiLowercased(_ byte: UInt8) -> UInt8 {
    (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 32 : byte
}

/// Which `BundleConfig` cap was passed.
public enum BundleLimit: Sendable, Equatable, CaseIterable {
    case archiveSize
    case entryCount
    case entrySize
    case cumulativeSize

    /// The configured ceiling: bytes for sizes, a count for entries.
    public func limitFrom(_ config: BundleConfig) -> Int64 {
        switch self {
        case .archiveSize: return config.maxArchiveBytes
        case .entryCount: return Int64(config.maxEntries)
        case .entrySize: return config.maxEntryBytes
        case .cumulativeSize: return config.maxCumulativeBytes
        }
    }
}
